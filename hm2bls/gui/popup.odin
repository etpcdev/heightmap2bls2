package gui

import rl "vendor:raylib"

// ---------------------------------------------------------------------------
// Popup menu / dropdown input swallow (click-through fix)
// ---------------------------------------------------------------------------
// Popup lists (Brick preset dropdown, Make theme grid) are drawn last on
// top, but their widgets activate on mouse *release* while ordinary panel
// widgets also activate on release. Swallowing only the press frame let a
// click outside the menu close it and then activate the button behind it on
// the release frame (click-through).
//
// The rule now is a proper per-frame capture, like the modal editors:
//  - while a menu is open, ALL background mouse edges (clicked/released/
//    down) are cleared before any panel widget runs;
//  - a press inside the menu rect is captured and handed to the popup's own
//    draw pass at the end of the frame (so item selection still works);
//  - a press outside closes the menu and sets an `eat_release` latch so the
//    matching release frame is swallowed too (background sees neither half);
//  - the latch clears as soon as the button is up, so normal input resumes
//    on the next click.
// Keyboard navigation is untouched (menus poll keys directly in their draw
// pass; Esc closes in frame()).

Menu_Decision :: enum {
	None,
	Swallow, // menu-owned / latch input: background must not see it
	Close_Outside, // press outside the menu: close it, swallow, latch release
}

Popup_Capture :: struct {
	pass:     bool, // hand this frame's mouse state to the popup draw pass
	swallow:  bool, // clear background ui mouse edges this frame
	mouse:    rl.Vector2,
	clicked:  bool,
	released: bool,
	down:     bool,
}

// menu_input_step is the pure input state machine (headless-testable).
// `eat_release` is the cross-frame latch.
menu_input_step :: proc(
	menu_open: bool,
	menu_rect: Rect,
	mouse: rl.Vector2,
	clicked, released, down: bool,
	eat_release: ^bool,
) -> (
	decision: Menu_Decision,
	cap: Popup_Capture,
) {
	cap.mouse = mouse
	cap.clicked = clicked
	cap.released = released
	cap.down = down

	// Tail of a click that closed a menu on the press frame: swallow the
	// release so a button behind cannot fire on mouse-up.
	if eat_release^ {
		cap.swallow = true
		if released || !down {
			eat_release^ = false
		}
		return .Swallow, cap
	}
	if !menu_open {
		return .None, cap
	}
	if clicked {
		if point_in(mouse, menu_rect) {
			cap.pass = true
			cap.swallow = true
			return .Swallow, cap
		}
		// Outside press (including the dropdown's own button): close and
		// swallow both halves of the click.
		cap.swallow = true
		if !released {
			eat_release^ = true
		}
		return .Close_Outside, cap
	}
	// Menu stays open with no click: still own the mouse so nothing behind
	// (drags, presses, releases) sees input while the list is up.
	cap.pass = true
	cap.swallow = true
	return .Swallow, cap
}

// Frame-scoped capture result, consumed by the popup draw pass at the end
// of frame(). Mirrors the modal capture globals in colorset_edit/ramp_edit.
_popup_capture: Popup_Capture
_popup_eat_release: bool

popup_capture_frame :: proc(ui: ^UI, menu_open: bool, menu_rect: Rect) -> Menu_Decision {
	decision, cap := menu_input_step(
		menu_open,
		menu_rect,
		ui.mouse_pos,
		ui.mouse_clicked,
		ui.mouse_released,
		ui.mouse_down,
		&_popup_eat_release,
	)
	_popup_capture = cap
	if cap.swallow {
		ui.mouse_clicked = false
		ui.mouse_released = false
		ui.mouse_down = false
	}
	return decision
}

// popup_draw_ui prepares the UI handed to a menu's draw pass. When the menu
// owned input this frame, the captured edges are restored so item buttons
// activate; on the frame a menu opens (no capture yet) the mouse edges are
// cleared so the opening release cannot select an item underneath it.
popup_draw_ui :: proc(base: ^UI, was_open: bool) -> UI {
	pui := base^
	if was_open && _popup_capture.pass {
		pui.mouse_pos = _popup_capture.mouse
		pui.mouse_clicked = _popup_capture.clicked
		pui.mouse_released = _popup_capture.released
		pui.mouse_down = _popup_capture.down
	} else {
		pui.mouse_clicked = false
		pui.mouse_released = false
		pui.mouse_down = false
	}
	pui.tip_blocked = true // menus never show tooltips
	return pui
}
