package gui

import "core:testing"
import rl "vendor:raylib"

// Headless proofs for the popup-menu input swallow and tooltip timing/clamp
// logic. Pure helpers only: no window or raylib device is opened.

@(test)
test_menu_outside_click_swallowed_both_edges :: proc(t: ^testing.T) {
	menu := Rect{x = 100, y = 100, w = 160, h = 104}
	// Click outside the menu on the press frame.
	eat := false
	dec, cap := menu_input_step(
		true, menu, rl.Vector2{40, 40}, true, false, true, &eat,
	)
	testing.expect_value(t, dec, Menu_Decision.Close_Outside)
	testing.expect(t, cap.swallow)
	testing.expect(t, eat) // latch: release frame must be eaten too

	// The frame after closing: a release over a widget behind must not
	// reach that widget (button activates on mouse_released).
	ui := UI{mouse_pos = rl.Vector2{40, 40}, mouse_released = true}
	dec2, cap2 := menu_input_step(
		false, menu, ui.mouse_pos, false, true, false, &eat,
	)
	testing.expect_value(t, dec2, Menu_Decision.Swallow)
	testing.expect(t, cap2.swallow)
	testing.expect(t, !eat)
	if cap2.swallow {
		ui.mouse_clicked = false
		ui.mouse_released = false
		ui.mouse_down = false
	}
	activated := point_in(ui.mouse_pos, Rect{x = 20, y = 20, w = 60, h = 40}) && ui.mouse_released
	testing.expect(t, !activated)

	// Normal click after the latch cleared passes through.
	dec3, cap3 := menu_input_step(
		false, menu, ui.mouse_pos, true, false, true, &eat,
	)
	testing.expect_value(t, dec3, Menu_Decision.None)
	testing.expect(t, !cap3.swallow)
}

@(test)
test_menu_inside_click_passes_to_popup_only :: proc(t: ^testing.T) {
	menu := Rect{x = 100, y = 100, w = 160, h = 104}
	eat := false
	// Press inside: background swallowed, popup gets the press.
	dec, cap := menu_input_step(
		true, menu, rl.Vector2{120, 110}, true, false, true, &eat,
	)
	testing.expect_value(t, dec, Menu_Decision.Swallow)
	testing.expect(t, cap.swallow && cap.pass)
	testing.expect(t, cap.clicked)
	testing.expect(t, !eat)
	// Release inside: still menu-owned; popup button fires, background not.
	dec2, cap2 := menu_input_step(
		true, menu, rl.Vector2{120, 110}, false, true, false, &eat,
	)
	testing.expect_value(t, dec2, Menu_Decision.Swallow)
	testing.expect(t, cap2.swallow && cap2.pass)
	testing.expect(t, cap2.released)
	testing.expect(t, !eat)
}

@(test)
test_menu_toggle_button_click_closes_without_clickthrough :: proc(t: ^testing.T) {
	menu := Rect{x = 100, y = 124, w = 160, h = 104}
	// The dropdown's own button sits above the list; clicking it while open
	// must close the menu (not reopen it via the button behind).
	eat := false
	dec, cap := menu_input_step(
		true, menu, rl.Vector2{120, 110}, true, false, true, &eat,
	)
	testing.expect_value(t, dec, Menu_Decision.Close_Outside)
	testing.expect(t, cap.swallow && eat)
}

@(test)
test_menu_release_latch_clears_when_button_up :: proc(t: ^testing.T) {
	menu := Rect{x = 0, y = 0, w = 50, h = 50}
	eat := true
	// Still held (press frame): keep swallowing and keep the latch.
	dec, cap := menu_input_step(
		false, menu, rl.Vector2{10, 10}, true, false, true, &eat,
	)
	testing.expect_value(t, dec, Menu_Decision.Swallow)
	testing.expect(t, cap.swallow && eat)
	// Released: swallow once, clear latch.
	dec2, cap2 := menu_input_step(
		false, menu, rl.Vector2{10, 10}, false, true, false, &eat,
	)
	testing.expect_value(t, dec2, Menu_Decision.Swallow)
	testing.expect(t, cap2.swallow && !eat)
}

@(test)
test_tooltip_delay_and_reset :: proc(t: ^testing.T) {
	h: Tip_Hover
	r := Rect{x = 10, y = 10, w = 80, h = 24}
	delay := 0.40
	testing.expect(t, !tip_hover_update(&h, "Raise heights", r, 100.0, delay))
	testing.expect(t, !tip_hover_update(&h, "Raise heights", r, 100.20, delay))
	testing.expect(t, !tip_hover_update(&h, "Raise heights", r, 100.39, delay))
	testing.expect(t, tip_hover_update(&h, "Raise heights", r, 100.40, delay))
	testing.expect(t, tip_hover_update(&h, "Raise heights", r, 100.90, delay))

	// Moving to another rect restarts the delay (even when the text has
	// the same length).
	r2 := Rect{x = 10, y = 40, w = 80, h = 24}
	testing.expect(t, !tip_hover_update(&h, "Raise heights", r2, 101.0, delay))
	testing.expect(t, !tip_hover_update(&h, "Raise heights", r2, 101.30, delay))
	testing.expect(t, tip_hover_update(&h, "Raise heights", r2, 101.40, delay))

	// Same rect but changed text also restarts the delay.
	testing.expect(t, !tip_hover_update(&h, "Lower heights", r2, 102.0, delay))
	testing.expect(t, !tip_hover_update(&h, "Lower heights", r2, 102.30, delay))
	testing.expect(t, tip_hover_update(&h, "Lower heights", r2, 102.40, delay))

	// Empty text (pointer left every control) clears the hover.
	r3 := Rect{x = -1, y = -1, w = 0, h = 0}
	testing.expect(t, !tip_hover_update(&h, "", r3, 103.0, delay))
	testing.expect(t, !h.active)
}

@(test)
test_tooltip_clamp_near_cursor :: proc(t: ^testing.T) {
	// Normal: sits just below-right of the cursor.
	x, y := tip_place(100, 100, 120, 26, 1200, 900)
	testing.expect_value(t, x, 100 + TIP_CURSOR_DX)
	testing.expect_value(t, y, 100 + TIP_CURSOR_DY)
	// Near right/bottom edge: clamped inside the window with margin.
	x2, y2 := tip_place(1190, 890, 120, 26, 1200, 900)
	testing.expect_value(t, x2, 1200 - 120 - TIP_MARGIN)
	testing.expect_value(t, y2, 900 - 26 - TIP_MARGIN)
	// Negative cursor (parked/outside): clamped to the top-left margin.
	x3, y3 := tip_place(-50, -50, 120, 26, 1200, 900)
	testing.expect_value(t, x3, TIP_MARGIN)
	testing.expect_value(t, y3, TIP_MARGIN)
	// Oversized box: anchored at the margin so its top-left stays readable.
	x4, y4 := tip_place(500, 400, 1400, 1000, 1200, 900)
	testing.expect_value(t, x4, TIP_MARGIN)
	testing.expect_value(t, y4, TIP_MARGIN)
}

@(test)
test_tooltip_copy_truncates_without_alloc :: proc(t: ^testing.T) {
	buf: [TIP_MAX_CHARS]u8
	n := tip_copy(&buf, "short")
	testing.expect_value(t, n, 5)
	testing.expect_value(t, string(buf[:n]), "short")

	src: [600]u8
	for i in 0 ..< len(src) {
		src[i] = 'a'
	}
	n2 := tip_copy(&buf, string(src[:]))
	testing.expect_value(t, n2, TIP_MAX_CHARS - 1)
	testing.expect_value(t, buf[n2], 0)
}
