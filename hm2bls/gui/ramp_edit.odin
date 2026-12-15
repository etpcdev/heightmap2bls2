package gui

import "core:c"
import "core:fmt"
import "core:strings"
import rl "vendor:raylib"
import hm "../utils"

// ---------------------------------------------------------------------------
// Colour-ramp editor (session override per theme; utils/biome_ramp.odin)
// ---------------------------------------------------------------------------
// Edits the selected theme's weighted ramp (up to 6 colours) in a local
// buffer, then "Preview on map" applies a session override and repaints the
// biome layer on the current heightmap (Auto-biome path). Compiled BIOME_TABLE
// is never mutated; Revert clears the override and reloads the table ramp.
// Closing the modal leaves an applied override active for the session; it is
// used by Auto-biome, Make and the biome scatter/solid brush via biomass
// lookup (biome_entry_ptr). With no override active, generation stays
// byte-identical to the table-only build.

RAMP_EDIT_W      :: 640
RAMP_EDIT_H      :: 380
RAMP_EDIT_HEAD_H :: 62
RAMP_EDIT_CELL_W :: 64
RAMP_EDIT_CELL_H :: 40
RAMP_EDIT_PITCH  :: 72

_ramp_edit_mouse:    rl.Vector2
_ramp_edit_clicked:  bool
_ramp_edit_released: bool
_ramp_edit_down:     bool

ramp_edit_rect :: proc() -> Rect {
	sw := int(rl.GetScreenWidth())
	sh := int(rl.GetScreenHeight())
	w := min(sw - 60, RAMP_EDIT_W)
	h := min(sh - 60, RAMP_EDIT_H)
	if w < 480 {
		w = 480
	}
	if h < 300 {
		h = 300
	}
	return Rect{x = (sw - w) / 2, y = (sh - h) / 2, w = w, h = h}
}

ramp_edit_close_rect :: proc(r: Rect) -> Rect {
	return Rect{x = r.x + r.w - 102, y = r.y + r.h - 34, w = 88, h = 24}
}

ramp_edit_pull :: proc(app: ^App) {
	sel := clamp(app.ramp_sel, 0, max(app.ramp_n, 1) - 1)
	app.ramp_sel = sel
	if sel >= 0 && sel < hm.RAMP_SLOTS {
		c := app.ramp_buf[sel]
		app.ramp_rgb = {int(c[0]), int(c[1]), int(c[2])}
	}
}

// ramp_edit_load_table copies the compiled ramp for app.ramp_theme?
// ramp_load_effective loads the effective ramp (override if active, else the
// compiled table) into the editor buffer.
ramp_load_effective :: proc(app: ^App) {
	app.ramp_theme = clamp(app.ramp_theme, 0, hm.BIOME_COUNT - 1)
	cols, n := hm.biome_ramp_effective_ramp(app.ramp_theme)
	app.ramp_buf = cols
	app.ramp_n = clamp(n, 1, hm.RAMP_SLOTS)
	app.ramp_sel = clamp(app.ramp_sel, 0, app.ramp_n - 1)
	ramp_edit_pull(app)
}

ramp_load_table :: proc(app: ^App) {
	app.ramp_theme = clamp(app.ramp_theme, 0, hm.BIOME_COUNT - 1)
	e := hm.BIOME_TABLE[app.ramp_theme]
	app.ramp_n = clamp(e.n, 1, hm.RAMP_SLOTS)
	app.ramp_buf = {}
	for i in 0 ..< app.ramp_n {
		app.ramp_buf[i] = {e.r[i], e.g[i], e.b[i]}
	}
	app.ramp_sel = clamp(app.ramp_sel, 0, app.ramp_n - 1)
	ramp_edit_pull(app)
}

ramp_edit_show :: proc(app: ^App) {
	app.preset_menu_open = false
	app.biome_menu_open = false
	app.ui_focus = 0
	app.ramp_theme = clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)
	app.ramp_sel = 0
	ramp_load_effective(app)
	app.ramp_open = true
}

ramp_edit_close :: proc(app: ^App, ui: ^UI) {
	app.ramp_open = false
	ui.focus = 0
	app.ui_focus = 0
	num_cancel_session()
}

ramp_edit_capture :: proc(ui: ^UI) {
	_ramp_edit_mouse = ui.mouse_pos
	_ramp_edit_clicked = ui.mouse_clicked
	_ramp_edit_released = ui.mouse_released
	_ramp_edit_down = ui.mouse_down
	ui.mouse_clicked = false
	ui.mouse_released = false
	ui.mouse_down = false
}

ramp_edit_select :: proc(app: ^App, slot: int) {
	n := max(app.ramp_n, 1)
	s := ((slot % n) + n) % n
	app.ramp_sel = s
	ramp_edit_pull(app)
}

ramp_edit_keys :: proc(app: ^App, ui: ^UI) {
	if ui.focus != 0 {
		return
	}
	if rl.IsKeyPressed(rl.KeyboardKey.LEFT) || rl.IsKeyPressed(rl.KeyboardKey.UP) {
		ramp_edit_select(app, app.ramp_sel - 1)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.RIGHT) || rl.IsKeyPressed(rl.KeyboardKey.DOWN) {
		ramp_edit_select(app, app.ramp_sel + 1)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.TAB) {
		back := rl.IsKeyDown(rl.KeyboardKey.LEFT_SHIFT) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_SHIFT)
		ui.focus = ramp_tab_next(ui.focus, back)
	}
}

ramp_tab_next :: proc(focus: int, back: bool) -> int {
	order := [3]int{ID_RAMP_R, ID_RAMP_G, ID_RAMP_B}
	for id, i in order {
		if id == focus {
			return order[(i + (2 if back else 1)) % 3]
		}
	}
	return order[2] if back else order[0]
}

// ramp_preview_on_map commits the editor buffer as the theme's session
// override and repaints the auto-biome layer on the current heightmap.
ramp_preview_on_map :: proc(app: ^App) {
	if app.gen_busy {
		app.status = "generation running (Cancel first)"
		app.status_ok = false
		return
	}
	if app.bm_busy {
		app.status = "biome paint running (Cancel first)"
		app.status_ok = false
		return
	}
	hm.biome_ramp_override_apply(app.ramp_theme, app.ramp_buf, app.ramp_n)
	app.biome_idx = app.ramp_theme
	if app.hm_img.rgba == nil {
		app.status = strings.clone(fmt.tprintf(
			"ramp override active for %s - load a heightmap to preview",
			hm.BIOME_TABLE[app.ramp_theme].name,
		))
		app.status_ok = true
		return
	}
	autobiome_apply(app)
}

ramp_edit_panel :: proc(ui: ^UI, app: ^App) {
	r := ramp_edit_rect()
	if ui.mouse_clicked && !point_in(ui.mouse_pos, r) {
		ramp_edit_close(app, ui)
		return
	}
	ramp_edit_keys(app, ui)

	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()
	rl.DrawRectangle(0, 0, c.int(sw), c.int(sh), rl.Color{0, 0, 0, 175})
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)

	theme := clamp(app.ramp_theme, 0, hm.BIOME_COUNT - 1)
	active := hm.biome_ramp_override_active(theme)
	title := fmt.tprintf("Colour ramp - %s%s", hm.BIOME_TABLE[theme].name, "  (override active)" if active else "")
	draw_label(title, r.x + 14, r.y + 12, col_white)
	draw_label_fit(
		"edit the theme's ramp colours, Preview repaints the biome layer; compiled table stays unchanged",
		r.x + 14,
		r.y + 32,
		r.w - 28,
		col_text_dim,
	)
	draw_rect(Rect{x = r.x + 14, y = r.y + RAMP_EDIT_HEAD_H - 8, w = r.w - 28, h = 1}, col_border)

	// Swatch row: click / Left-Right to select a ramp slot.
	sy := r.y + RAMP_EDIT_HEAD_H + 10
	for i in 0 ..< app.ramp_n {
		cell := Rect {
			x = r.x + 16 + i * RAMP_EDIT_PITCH,
			y = sy,
			w = RAMP_EDIT_CELL_W,
			h = RAMP_EDIT_CELL_H,
		}
		hit := Rect{x = cell.x, y = cell.y, w = cell.w, h = cell.h + 16}
		hover := point_in(ui.mouse_pos, hit)
		sel := i == app.ramp_sel
		c := app.ramp_buf[i]
		draw_rect(cell, rl.Color{c[0], c[1], c[2], 255})
		draw_rect_outline(cell, col_border)
		if sel {
			draw_rect_outline(Rect{x = cell.x - 2, y = cell.y - 2, w = cell.w + 4, h = cell.h + 4}, col_focus_ring)
		} else if hover {
			draw_rect_outline(cell, col_white)
		}
		lbl := fmt.tprintf("slot %d", i)
		lw := measure_slice(lbl)
		draw_label(lbl, cell.x + (cell.w - lw) / 2, cell.y + cell.h + 2, col_white if sel else col_text_dim)
		if hover {
			tip_rect(ui, hit, fmt.tprintf("Select ramp slot %d (Left/Right also cycles).", i))
		}
		if ui.mouse_clicked && hover {
			ramp_edit_select(app, i)
		}
	}
	draw_rect(Rect{x = r.x + 14, y = sy + RAMP_EDIT_CELL_H + 26, w = r.w - 28, h = 1}, col_border)

	// Editor area: left = selected slot preview, right = R/G/B.
	sel := clamp(app.ramp_sel, 0, app.ramp_n - 1)
	ey := sy + RAMP_EDIT_CELL_H + 38
	c := app.ramp_buf[sel]
	swatch := Rect{x = r.x + 16, y = ey, w = 96, h = 56}
	draw_rect(swatch, rl.Color{c[0], c[1], c[2], 255})
	draw_rect_outline(swatch, col_border)
	tip_rect(ui, swatch, "Selected ramp slot colour (edit R/G/B on the right).")
	draw_label(fmt.tprintf("Slot %d", sel), swatch.x + swatch.w + 12, ey + 4, col_white)
	draw_label(fmt.tprintf("#%02X%02X%02X", c[0], c[1], c[2]), swatch.x + swatch.w + 12, ey + 22, col_text)
	tbl := hm.BIOME_TABLE[theme]
	tc := [3]u8{tbl.r[sel], tbl.g[sel], tbl.b[sel]}
	draw_label(
		fmt.tprintf("table #%02X%02X%02X", tc[0], tc[1], tc[2]),
		swatch.x + swatch.w + 12,
		ey + 40,
		col_text_dim,
	)

	// R/G/B controls on the right.
	rx := r.x + 320
	rw := r.w - 320 - 16
	chg := cs_edit_channel_row(ui, ID_RAMP_R, Rect{x = rx, y = ey, w = rw, h = 22}, ey, "R", &app.ramp_rgb[0])
	chg = cs_edit_channel_row(ui, ID_RAMP_G, Rect{x = rx, y = ey, w = rw, h = 22}, ey + 28, "G", &app.ramp_rgb[1]) || chg
	chg = cs_edit_channel_row(ui, ID_RAMP_B, Rect{x = rx, y = ey, w = rw, h = 22}, ey + 56, "B", &app.ramp_rgb[2]) || chg
	if chg {
		app.ramp_buf[sel] = {
			u8(clamp(app.ramp_rgb[0], 0, 255)),
			u8(clamp(app.ramp_rgb[1], 0, 255)),
			u8(clamp(app.ramp_rgb[2], 0, 255)),
		}
	}

	// Slot navigation + reset slot.
	by := ey + 92
	if button(ui, Rect{x = r.x + 16, y = by, w = 64, h = 24}, "< Prev", col_field_bg, col_text,
		tip = "Select the previous ramp slot (Left/Up also cycles).") {
		ramp_edit_select(app, app.ramp_sel - 1)
	}
	if button(ui, Rect{x = r.x + 86, y = by, w = 64, h = 24}, "Next >", col_field_bg, col_text,
		tip = "Select the next ramp slot (Right/Down also cycles).") {
		ramp_edit_select(app, app.ramp_sel + 1)
	}
	if button(ui, Rect{x = r.x + 156, y = by, w = 100, h = 24}, "Reset slot", col_field_bg, col_text,
		tip = "Reset this ramp slot to the compiled theme table colour.") {
		app.ramp_buf[sel] = tc
		ramp_edit_pull(app)
		app.status = strings.clone(fmt.tprintf("ramp slot %d reset to compiled table", sel))
		app.status_ok = true
	}

	// Apply / revert row.
	ay := by + 38
	if button(ui, Rect{x = r.x + 16, y = ay, w = 148, h = 26}, "Preview on map", col_accent, col_white,
		tip = "Apply this ramp as a session override for the theme and repaint the biome layer on the current heightmap.") {
		ramp_preview_on_map(app)
	}
	if button(ui, Rect{x = r.x + 172, y = ay, w = 136, h = 26}, "Revert to table", col_field_bg, col_text,
		tip = "Clear the session override and reload the compiled theme ramp.") {
		hm.biome_ramp_override_clear(theme)
		ramp_load_table(app)
		app.status = strings.clone(fmt.tprintf("ramp reverted to compiled table (%s)", hm.BIOME_TABLE[theme].name))
		app.status_ok = true
	}
	ov_txt := "override active (session)" if active else "using compiled table"
	draw_label(ov_txt, r.x + 320, ay + 6, col_warn if active else col_text_dim)
	draw_label(
		fmt.tprintf("overrides: %d theme(s)", hm.biome_ramp_override_count()),
		r.x + 320,
		ay + 26,
		col_text_dim,
	)

	rc := ramp_edit_close_rect(r)
	draw_label_fit(app.status, r.x + 14, r.y + r.h - 28, r.w - 130, col_ok if app.status_ok else col_warn)
	if button(ui, rc, "Close (Esc)", col_field_bg, col_text, tip = "Close the colour-ramp editor (Esc).") {
		ramp_edit_close(app, ui)
	}
}


