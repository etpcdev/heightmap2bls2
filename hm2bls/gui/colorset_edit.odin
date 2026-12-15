package gui

import "core:c"
import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:strings"
import rl "vendor:raylib"
import hm "../utils"

// ---------------------------------------------------------------------------
// Generated-colourset preview + editor (Colour tab, "Preview/Edit")
// ---------------------------------------------------------------------------
// Gen fills App.cs_edit (64 colours, utils/colorset_edit.odin) and opens this
// modal; the file is only written on an explicit Save As. The modal shows all
// 64 slots grouped by the 5 DIV groups the writer emits (Nature 16 / Rock 12 /
// Water 8 / Builds 19 / Biome 9), and edits one slot at a time with the same
// slider + int_box widgets the rest of the app uses: R/G/B in 0..255, a large
// live swatch, a hex readout and Reset slot (back to the generated colour).
//
// Input/draw split: like the Help modal the panel is modal, so the frame's
// mouse edges are CAPTURED at the top of the frame (colorset_edit_capture) and
// swallowed for everything behind it; the widget pass then runs at the END of
// the frame, drawn on top, with those edges restored. That way the panel's own
// widgets work normally (typing, slider drags) while no panel behind ever sees
// the click. The slider drag survives the frame because widgets.odin skips its
// drag reset while ui.modal is set (the panels behind run with modal = true).
//
// State lives in App (session only, no heap): cs_edit (buffer + baseline),
// cs_edit_open, cs_edit_sel, cs_edit_rgb (the selected slot's live channels).

// Modal geometry. The preview pane takes the space the editor pane leaves.
CS_EDIT_W          :: 920
CS_EDIT_H          :: 620
CS_EDIT_PANE_W     :: 300
CS_EDIT_HEAD_H     :: 62 // title + caption + divider
CS_EDIT_FOOT_H     :: 44 // status line + Close
CS_CELL_W          :: 46
CS_CELL_H          :: 24 // swatch height
CS_CELL_PITCH_W    :: 48
CS_CELL_PITCH_H    :: 40 // swatch (24) + slot index (16)
CS_GROUP_HEAD_H    :: 20
CS_GROUP_GAP       :: 8

// The frame's mouse state, captured before the panels run and handed to the
// modal's pass at the end of the frame (see the header note).
_cs_edit_mouse:    rl.Vector2
_cs_edit_clicked:  bool
_cs_edit_released: bool
_cs_edit_down:     bool

cs_edit_rect :: proc() -> Rect {
	sw := int(rl.GetScreenWidth())
	sh := int(rl.GetScreenHeight())
	w := min(sw - 60, CS_EDIT_W)
	h := min(sh - 60, CS_EDIT_H)
	if w < 520 {
		w = sw
	}
	if h < 380 {
		h = sh
	}
	if w < 480 {
		w = 480
	}
	if h < 320 {
		h = 320
	}
	return Rect{x = (sw - w) / 2, y = (sh - h) / 2, w = w, h = h}
}

cs_edit_preview_rect :: proc(r: Rect) -> Rect {
	return Rect {
		x = r.x + 14,
		y = r.y + CS_EDIT_HEAD_H,
		w = r.w - 28 - CS_EDIT_PANE_W - 12,
		h = r.h - CS_EDIT_HEAD_H - CS_EDIT_FOOT_H,
	}
}

cs_edit_pane_rect :: proc(r: Rect) -> Rect {
	return Rect {
		x = r.x + r.w - 14 - CS_EDIT_PANE_W,
		y = r.y + CS_EDIT_HEAD_H,
		w = CS_EDIT_PANE_W,
		h = r.h - CS_EDIT_HEAD_H - CS_EDIT_FOOT_H,
	}
}

cs_edit_close_rect :: proc(r: Rect) -> Rect {
	return Rect{x = r.x + r.w - 102, y = r.y + r.h - 34, w = 88, h = 24}
}

// cs_edit_cell_rect is slot i's swatch inside a group block starting at
// base_y, wrapped at `cols` per row.
cs_edit_cell_rect :: proc(pr: Rect, base_y, i, cols: int) -> Rect {
	return Rect {
		x = pr.x + (i % cols) * CS_CELL_PITCH_W,
		y = base_y + (i / cols) * CS_CELL_PITCH_H,
		w = CS_CELL_W,
		h = CS_CELL_H,
	}
}

// colorset_edit_show opens the modal. With no buffer yet (nothing generated
// this session) it generates first, so Preview/Edit is never a dead button.
// Open dropdowns are closed first: they are drawn behind the modal and would
// otherwise keep polling the arrow keys the editor uses to cycle slots.
colorset_edit_show :: proc(app: ^App) {
	if !app.cs_edit.has_data {
		if !colorset_gen_to_buffer(app) {
			return
		}
	}
	app.preset_menu_open = false
	app.biome_menu_open = false
	app.ui_focus = 0 // no panel box keeps the keyboard behind the modal
	app.cs_edit_open = true
}

// cs_edit_select moves the edited slot (wrapping) and reloads the channel
// boxes from the buffer.
cs_edit_select :: proc(app: ^App, slot: int) {
	app.cs_edit_sel = hm.colorset_slot_step(slot, 0)
	cs_edit_pull(app)
}

// cs_edit_pull copies the selected slot's colour into the R/G/B controls.
cs_edit_pull :: proc(app: ^App) {
	app.cs_edit_rgb = hm.colorset_edit_slot_rgb(&app.cs_edit, app.cs_edit_sel)
}

// cs_edit_close hides the modal and drops the widget focus/session, so a
// half-typed value can never commit under a later box (int_box commits on
// lost focus) and keys stop landing in a box that no longer draws.
cs_edit_close :: proc(app: ^App, ui: ^UI) {
	app.cs_edit_open = false
	ui.focus = 0
	app.ui_focus = 0
	num_cancel_session()
}

// colorset_edit_capture takes this frame's mouse edges for the modal and
// clears them for everything drawn behind it. Called at the top of frame().
colorset_edit_capture :: proc(ui: ^UI) {
	_cs_edit_mouse = ui.mouse_pos
	_cs_edit_clicked = ui.mouse_clicked
	_cs_edit_released = ui.mouse_released
	_cs_edit_down = ui.mouse_down
	ui.mouse_clicked = false
	ui.mouse_released = false
	ui.mouse_down = false
}

// cs_edit_save writes the current buffer through an explicit Save As: the
// native dialog (seeded from the box path / a generated name), or the typed
// path when the session has no picker. Never overwrites silently, never
// touches the loaded Colorset row.
cs_edit_save :: proc(app: ^App) {
	if !app.cs_edit.has_data {
		app.status = "nothing generated yet — press Gen first"
		app.status_ok = false
		return
	}
	target, owned, ok := colorset_pick_save_target(app)
	if !ok {
		if owned {
			delete(target)
		}
		return
	}
	wrote := hm.colorset_write(target, app.cs_edit.colors[:])
	if wrote {
		// Clone before freeing: when the box path was used as-is, `target`
		// aliases app.cs_gen_path and deleting first would clone freed memory.
		fresh := strings.clone(target)
		delete(app.cs_gen_path)
		app.cs_gen_path = fresh
		app.cs_gen_cursor = len(app.cs_gen_path)
		app.status = strings.clone(fmt.tprintf(
			"colorset saved: %s (64 slots, 69 lines, %d edited)",
			filepath.base(app.cs_gen_path),
			hm.colorset_edit_edited_count(&app.cs_edit),
		))
		app.status_ok = true
	} else {
		app.status = strings.clone(fmt.tprintf("cannot write colourset: %s", target))
		app.status_ok = false
	}
	if owned {
		delete(target)
	}
}

// cs_edit_channel_row draws one 0..255 channel: label, slider, number box.
// The number box stays authoritative (typed values may overshoot until the
// buffer clamps them), the slider just follows.
cs_edit_channel_tip :: proc(label: string) -> string {
	switch label {
	case "R":
		return "Red channel 0-255: drag the slider or type a value."
	case "G":
		return "Green channel 0-255: drag the slider or type a value."
	case "B":
		return "Blue channel 0-255: drag the slider or type a value."
	}
	return "Channel value 0-255: drag the slider or type a value."
}

cs_edit_channel_row :: proc(ui: ^UI, id: int, r: Rect, y: int, label: string, ch: ^int) -> bool {
	draw_label(label, r.x, y + 3, col_text_dim)
	track := Rect{x = r.x + 20, y = y, w = r.w - 20 - 62, h = 22}
	box := Rect{x = r.x + r.w - 58, y = y, w = 58, h = 22}
	moved := slider_int(ui, id, track, ch, 0, 255, false)
	typed := int_box(ui, id, box, ch, 0, 255, true)
	ch_tip := cs_edit_channel_tip(label)
	tip_rect(ui, Rect{x = r.x, y = y, w = r.w, h = 22}, ch_tip)
	tip_rect(ui, box, "Number box: click to type 0-255; Up/Down steps, Enter commits, Esc cancels.")
	return moved || typed
}

// cs_edit_keys handles the modal's keyboard: Left/Right (and Up/Down) cycle
// the slot unless a box has the focus, Tab cycles the three channel boxes.
cs_edit_keys :: proc(app: ^App, ui: ^UI) {
	if ui.focus != 0 {
		return // a channel/path box owns the keyboard (caret, typing)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.LEFT) || rl.IsKeyPressed(rl.KeyboardKey.UP) {
		cs_edit_select(app, app.cs_edit_sel - 1)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.RIGHT) || rl.IsKeyPressed(rl.KeyboardKey.DOWN) {
		cs_edit_select(app, app.cs_edit_sel + 1)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.PAGE_UP) {
		cs_edit_select(app, app.cs_edit_sel - 8)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.PAGE_DOWN) {
		cs_edit_select(app, app.cs_edit_sel + 8)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.TAB) {
		back := rl.IsKeyDown(rl.KeyboardKey.LEFT_SHIFT) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_SHIFT)
		ui.focus = cs_edit_tab_next(ui.focus, back)
	}
}

// cs_edit_tab_next steps the R -> G -> B boxes (wrapping); from anywhere else
// it enters at the first (or last, for Shift+Tab) so Tab always lands inside
// the modal. Pure so the harness can check the cycle without a window.
cs_edit_tab_next :: proc(focus: int, back: bool) -> int {
	order := [3]int{ID_CS_EDIT_R, ID_CS_EDIT_G, ID_CS_EDIT_B}
	for id, i in order {
		if id == focus {
			return order[(i + (2 if back else 1)) % 3]
		}
	}
	return order[2] if back else order[0]
}

// colorset_edit_panel is the modal's single widget pass: input + drawing, run
// last so it sits on top of every panel. Its `ui` carries the mouse state
// captured at the top of the frame and modal = false (the modal owns the
// keyboard itself).
colorset_edit_panel :: proc(ui: ^UI, app: ^App) {
	r := cs_edit_rect()
	// An outside click closes (the panels behind never saw this click).
	if ui.mouse_clicked && !point_in(ui.mouse_pos, r) {
		cs_edit_close(app, ui)
		return
	}
	cs_edit_keys(app, ui)

	// dim backdrop + panel
	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()
	rl.DrawRectangle(0, 0, c.int(sw), c.int(sh), rl.Color{0, 0, 0, 175})
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)

	// header
	draw_label("Colourset preview / editor", r.x + 14, r.y + 12, col_white)
	edited := hm.colorset_edit_edited_count(&app.cs_edit)
	caption := "64 slots - 5 DIV groups (Nature 16 / Rock 12 / Water 8 / Builds 19 / Biome 9)"
	if edited > 0 {
		caption = fmt.tprintf("%s - %d edited", caption, edited)
	}
	draw_label_fit(caption, r.x + 14, r.y + 32, r.w - 28, col_text_dim)
	if !app.cs_edit.has_data {
		draw_label("no colourset generated yet - press Gen on the Colour tab", r.x + 14, r.y + 32, col_warn)
	}
	draw_rect(Rect{x = r.x + 14, y = r.y + CS_EDIT_HEAD_H - 8, w = r.w - 28, h = 1}, col_border)

	cs_edit_draw_preview(ui, app, cs_edit_preview_rect(r))
	cs_edit_draw_editor(ui, app, cs_edit_pane_rect(r))

	// footer: status line + Close
	rc := cs_edit_close_rect(r)
	draw_label_fit(app.status, r.x + 14, r.y + r.h - 28, r.w - 130, col_ok if app.status_ok else col_warn)
	if button(ui, rc, "Close (Esc)", col_field_bg, col_text, tip = "Close the colourset editor (Esc).") {
		cs_edit_close(app, ui)
	}
}

// cs_edit_draw_preview renders all 64 slots, grouped by DIV group, with the
// slot indices under each swatch. A swatch click selects that slot.
cs_edit_draw_preview :: proc(ui: ^UI, app: ^App, pr: Rect) {
	rl.BeginScissorMode(c.int(pr.x), c.int(pr.y), c.int(pr.w), c.int(pr.h))
	defer rl.EndScissorMode()

	cols := max(1, (pr.w + 2) / CS_CELL_PITCH_W)
	y := pr.y
	base := 0
	for g in hm.COLORSET_GEN_GROUPS {
		first := base
		last := base + g.count - 1
		draw_label(fmt.tprintf("%s  (%d-%d)", g.name, first, last), pr.x, y, col_white)
		y += CS_GROUP_HEAD_H
		rows := (g.count + cols - 1) / cols
		for i in 0 ..< g.count {
			slot := base + i
			cell := cs_edit_cell_rect(pr, y, i, cols)
			if cell.y + CS_CELL_H > pr.y + pr.h {
				continue // off the pane (tiny window): stays unclickable
			}
			hit := Rect{x = cell.x, y = cell.y, w = cell.w, h = CS_CELL_H + 14}
			hover := point_in(ui.mouse_pos, hit)
			sel := slot == app.cs_edit_sel

			c := app.cs_edit.colors[slot]
			draw_rect(cell, rl.Color{swatch_u8(c.r), swatch_u8(c.g), swatch_u8(c.b), 255})
			draw_rect_outline(cell, col_border)
			if sel {
				draw_rect_outline(
					Rect{x = cell.x - 2, y = cell.y - 2, w = cell.w + 4, h = cell.h + 4},
					col_focus_ring,
				)
			} else if hover {
				draw_rect_outline(cell, col_white)
			}
			if hm.colorset_edit_slot_edited(&app.cs_edit, slot) {
				// edited marker: amber corner tag
				draw_rect(Rect{x = cell.x + cell.w - 6, y = cell.y + 2, w = 4, h = 4}, col_warn)
			}
			lbl := fmt.tprintf("%d", slot)
			lw := measure_slice(lbl)
			draw_label(lbl, cell.x + (cell.w - lw) / 2, cell.y + CS_CELL_H + 1, col_white if sel else col_text_dim)

			if hover {
				tip_rect(ui, hit, fmt.tprintf("Select colourset slot %d (click, or Left/Right to cycle).", slot))
			}
			if ui.mouse_clicked && hover {
				cs_edit_select(app, slot)
			}
		}
		y += rows * CS_CELL_PITCH_H + CS_GROUP_GAP
		base += g.count
	}
}

// cs_edit_draw_editor is the right pane: the selected slot, its live swatch +
// hex, the R/G/B rows, Prev/Next + Reset, and the Save As row.
cs_edit_draw_editor :: proc(ui: ^UI, app: ^App, pn: Rect) {
	sel := clamp(app.cs_edit_sel, 0, hm.COLORSET_SLOTS - 1)
	gi := hm.colorset_edit_group_of(sel)
	gname := "?"
	if gi >= 0 {
		gname = hm.COLORSET_GEN_GROUPS[gi].name
	}

	draw_label(fmt.tprintf("Slot %d  -  %s", sel, gname), pn.x, pn.y, col_white)
	if hm.colorset_edit_slot_edited(&app.cs_edit, sel) {
		draw_label("edited", pn.x + pn.w - 50, pn.y, col_warn)
	}

	// large live swatch + hex readout
	sy := pn.y + 22
	sw := Rect{x = pn.x, y = sy, w = 168, h = 56}
	c := app.cs_edit.colors[sel]
	draw_rect(sw, rl.Color{swatch_u8(c.r), swatch_u8(c.g), swatch_u8(c.b), 255})
	draw_rect_outline(sw, col_border)
	tip_rect(ui, sw, "Selected slot colour preview (edit R/G/B below).")
	r8 := clamp(app.cs_edit_rgb[0], 0, 255)
	g8 := clamp(app.cs_edit_rgb[1], 0, 255)
	b8 := clamp(app.cs_edit_rgb[2], 0, 255)
	draw_label(fmt.tprintf("#%02X%02X%02X", r8, g8, b8), sw.x + sw.w + 12, sy + 4, col_text)
	draw_label(fmt.tprintf("%d %d %d", r8, g8, b8), sw.x + sw.w + 12, sy + 22, col_text_dim)
	gen := hm.colorset_edit_generated_rgb(&app.cs_edit, sel)
	draw_label(fmt.tprintf("a %.2f", clamp(c.a, 0, 1)), sw.x + sw.w + 12, sy + 40, col_text_dim)
	draw_label(
		fmt.tprintf("gen #%02X%02X%02X", gen[0], gen[1], gen[2]),
		sw.x + sw.w + 12,
		sy + 58,
		col_text_dim,
	)

	// R / G / B (0..255) - the buffer takes the clamped value live
	cy := sy + sw.h + 16
	chg := cs_edit_channel_row(ui, ID_CS_EDIT_R, pn, cy, "R", &app.cs_edit_rgb[0])
	chg = cs_edit_channel_row(ui, ID_CS_EDIT_G, pn, cy + 28, "G", &app.cs_edit_rgb[1]) || chg
	chg = cs_edit_channel_row(ui, ID_CS_EDIT_B, pn, cy + 56, "B", &app.cs_edit_rgb[2]) || chg
	if chg {
		_ = hm.colorset_edit_set_rgb(
			&app.cs_edit,
			sel,
			app.cs_edit_rgb[0],
			app.cs_edit_rgb[1],
			app.cs_edit_rgb[2],
		)
	}

	// Prev / Next / Reset slot
	by := cy + 56 + 30
	if button(ui, Rect{x = pn.x, y = by, w = 66, h = 24}, "< Prev", col_field_bg, col_text,
		tip = "Select the previous slot (Left/Up also cycles).") {
		cs_edit_select(app, sel - 1)
	}
	if button(ui, Rect{x = pn.x + 72, y = by, w = 66, h = 24}, "Next >", col_field_bg, col_text,
		tip = "Select the next slot (Right/Down also cycles).") {
		cs_edit_select(app, sel + 1)
	}
	if button(ui, Rect{x = pn.x + 144, y = by, w = 96, h = 24}, "Reset slot", col_field_bg, col_text,
		tip = "Reset the selected slot to its generated colour.") {
		if hm.colorset_edit_reset_slot(&app.cs_edit, sel) {
			cs_edit_pull(app)
			app.status = strings.clone(fmt.tprintf("slot %d reset to the generated colour", sel))
			app.status_ok = true
		} else {
			cs_edit_pull(app) // keep the boxes in sync even on a no-op
		}
	}

	// Save As (explicit: nothing is written until this press)
	dy := by + 24 + 16
	draw_rect(Rect{x = pn.x, y = dy, w = pn.w, h = 1}, col_border)
	draw_label("Save As: 64 colours + 5 DIV headers (69 lines)", pn.x, dy + 8, col_text_dim)
	pbox := Rect{x = pn.x, y = dy + 30, w = pn.w - 96, h = 24}
	_ = text_box(ui, ID_CS_EDIT_PATH, pbox, &app.cs_gen_path, &app.cs_gen_cursor,
		tip = "Output path for Save As (used when no system file picker is available).")
	sbtn := Rect{x = pbox.x + pbox.w + 6, y = pbox.y, w = 90, h = 24}
	if button(ui, sbtn, "Save As...", col_go, col_white, col_go_hover,
		tip = "Write the 64-colour colourset (69 lines) to a file via Save dialog or this path.") {
		cs_edit_save(app)
	}
	draw_label("click a swatch, or Left/Right to cycle", pn.x, pbox.y + 30, col_text_dim)

	// Per-map solver: k-means 64 colours over the current colour grid. Fills
	// the buffer + Reset baseline; Save As writes it like a generated one.
	draw_rect(Rect{x = pn.x, y = pbox.y + 52, w = pn.w, h = 1}, col_border)
	solve_y := pbox.y + 60
	if button(ui, Rect{x = pn.x, y = solve_y, w = 156, h = 24}, "Solve from map", col_accent, col_white,
		tip = "Replace the palette with 64 k-means colours solved from the current colour grid.") {
		if colorset_solve_to_buffer(app) {
			cs_edit_pull(app)
		}
	}
	draw_label("64 k-means colours", pn.x + 164, solve_y + 4, col_text_dim)
	draw_label("minimises map error", pn.x, solve_y + 28, col_text_dim)
}

// swatch_u8 rounds a 0..1 channel to 0..255 for a raylib colour.
swatch_u8 :: proc(v: f32) -> u8 {
	return u8(clamp(int(math.round(clamp(v, 0, 1) * 255)), 0, 255))
}
