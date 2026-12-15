package gui

import "core:c"
import "core:fmt"
import "core:math"
import "core:strings"
import rl "vendor:raylib"
import hm "../utils"

// ---------------------------------------------------------------------------
// Stamp library (gui side of utils/stamp_library.odin)
// ---------------------------------------------------------------------------
// A stamp is captured from the active editor selection (Height or Colour
// tab) and stored in the per-user presets/stamps folder. The modal lists
// saved stamps with a thumbnail, supports save / rename / delete, and arms
// an anchor-placement mode: the next canvas click on the active layer/source
// pastes the matching plane (Height -> hm_img heights+h16; Colour ->
// active File/Biome grid) with one undo snapshot, clipping cleanly at the
// image edges. See heightmap2bls/STAMP_LIBRARY.md.

ID_STAMP_NAME    :: 60
ID_ARM_STAMP_DEL :: 35

STAMP_MODAL_W :: 760
STAMP_MODAL_H :: 560

_stamp_mouse:    rl.Vector2
_stamp_clicked:  bool
_stamp_released: bool
_stamp_down:     bool

stamp_modal_capture :: proc(ui: ^UI) {
	_stamp_mouse = ui.mouse_pos
	_stamp_clicked = ui.mouse_clicked
	_stamp_released = ui.mouse_released
	_stamp_down = ui.mouse_down
	ui.mouse_clicked = false
	ui.mouse_released = false
	ui.mouse_down = false
}

stamp_modal_rect :: proc() -> Rect {
	sw := int(rl.GetScreenWidth())
	sh := int(rl.GetScreenHeight())
	w := min(sw - 40, STAMP_MODAL_W)
	h := min(sh - 40, STAMP_MODAL_H)
	if w < 520 {
		w = 520
	}
	if h < 360 {
		h = 360
	}
	return Rect{x = (sw - w) / 2, y = (sh - h) / 2, w = w, h = h}
}

// --- app state helpers -----------------------------------------------------

stamp_unload_preview :: proc(app: ^App) {
	if app.stamp_preview_tex.id != 0 {
		if rl.IsWindowReady() {
			rl.UnloadTexture(app.stamp_preview_tex)
		}
		app.stamp_preview_tex = {}
	}
	if len(app.stamp_preview_key) > 0 {
		delete(app.stamp_preview_key)
		app.stamp_preview_key = ""
	}
}

stamp_selected_free :: proc(app: ^App) {
	stamp_unload_preview(app)
	if app.stamp_has_sel {
		hm.stamp_free(&app.stamp_sel_stamp)
		app.stamp_has_sel = false
	}
}

stamp_preview_build :: proc(app: ^App) {
	stamp_unload_preview(app)
	if !app.stamp_has_sel || !rl.IsWindowReady() {
		return
	}
	st := &app.stamp_sel_stamp
	if st.width <= 0 || st.height <= 0 || st.mask == nil || len(st.mask) != st.width * st.height {
		return
	}
	max_side := 256
	pw := st.width
	ph := st.height
	if pw > max_side || ph > max_side {
		if pw >= ph {
			ph = max(1, int(math.round(f32(ph) * f32(max_side) / f32(pw))))
			pw = max_side
		} else {
			pw = max(1, int(math.round(f32(pw) * f32(max_side) / f32(ph))))
			ph = max_side
		}
	}
	buf := make([]u8, pw * ph * 4)
	defer delete(buf)
	for y in 0 ..< ph {
		sy := clamp(int((f64(y) + 0.5) * f64(st.height) / f64(ph)), 0, st.height - 1)
		for x in 0 ..< pw {
			sx := clamp(int((f64(x) + 0.5) * f64(st.width) / f64(pw)), 0, st.width - 1)
			si := sy * st.width + sx
			o := (y * pw + x) * 4
			if st.mask[si] == 0 {
				buf[o] = 26
				buf[o+1] = 28
				buf[o+2] = 34
				buf[o+3] = 255
				continue
			}
			if st.has_colour && st.colour_rgba != nil && len(st.colour_rgba) == st.width * st.height * 4 {
				so := si * 4
				buf[o] = st.colour_rgba[so]
				buf[o+1] = st.colour_rgba[so+1]
				buf[o+2] = st.colour_rgba[so+2]
				buf[o+3] = 255
			} else if st.has_height && st.height_rgba != nil && len(st.height_rgba) == st.width * st.height * 4 {
				so := si * 4
				buf[o] = st.height_rgba[so]
				buf[o+1] = st.height_rgba[so+1]
				buf[o+2] = st.height_rgba[so+2]
				buf[o+3] = 255
			} else {
				buf[o] = 200
				buf[o+1] = 200
				buf[o+2] = 200
				buf[o+3] = 255
			}
		}
	}
	img := rl.Image {
		data     = raw_data(buf),
		width    = c.int(pw),
		height   = c.int(ph),
		mipmaps  = 1,
		format   = rl.PixelFormat.UNCOMPRESSED_R8G8B8A8,
	}
	tex := rl.LoadTextureFromImage(img)
	if tex.id == 0 {
		return
	}
	rl.SetTextureFilter(tex, .POINT)
	app.stamp_preview_tex = tex
	if app.stamp_sel >= 0 && app.stamp_sel < len(app.stamp_names) {
		app.stamp_preview_key = strings.clone(app.stamp_names[app.stamp_sel])
	}
}

stamp_load_selected :: proc(app: ^App) {
	stamp_selected_free(app)
	if app.stamp_sel < 0 || app.stamp_sel >= len(app.stamp_names) {
		return
	}
	name := app.stamp_names[app.stamp_sel]
	st, ok := hm.stamp_load(name)
	if !ok {
		return
	}
	app.stamp_sel_stamp = st
	app.stamp_has_sel = true
	stamp_preview_build(app)
}

stamp_refresh_list :: proc(app: ^App, pick_name: string = "") {
	keep := ""
	if len(pick_name) > 0 {
		keep = strings.clone(pick_name, context.temp_allocator)
	} else if app.stamp_sel >= 0 && app.stamp_sel < len(app.stamp_names) {
		keep = strings.clone(app.stamp_names[app.stamp_sel], context.temp_allocator)
	}
	for n in app.stamp_names {
		delete(n)
	}
	delete(app.stamp_names)
	app.stamp_names = hm.stamp_list()
	idx := -1
	if len(keep) > 0 {
		for n, i in app.stamp_names {
			if n == keep {
				idx = i
				break
			}
		}
	}
	if idx < 0 {
		if app.stamp_sel < 0 {
			app.stamp_sel = 0
		}
		if app.stamp_sel >= len(app.stamp_names) {
			app.stamp_sel = max(len(app.stamp_names) - 1, 0)
		}
	} else {
		app.stamp_sel = idx
	}
	stamp_load_selected(app)
}

stamp_select :: proc(app: ^App, idx: int) {
	if idx < 0 || idx >= len(app.stamp_names) {
		return
	}
	if idx == app.stamp_sel && app.stamp_has_sel {
		return
	}
	app.stamp_sel = idx
	stamp_load_selected(app)
}

stamp_set_name_buf :: proc(app: ^App, name: string) {
	if len(app.stamp_name_buf) > 0 {
		delete(app.stamp_name_buf)
	}
	app.stamp_name_buf = strings.clone(name)
	app.stamp_name_cursor = len(app.stamp_name_buf)
}

stamp_modal_open :: proc(app: ^App, ui: ^UI, focus_name := false) {
	app.preset_menu_open = false
	app.biome_menu_open = false
	num_cancel_session()
	app.stamp_open = true
	app.stamp_list_scroll = 0
	if focus_name {
		ui.focus = ID_STAMP_NAME
		app.ui_focus = ID_STAMP_NAME
		app.stamp_name_cursor = len(app.stamp_name_buf)
	} else {
		ui.focus = 0
		app.ui_focus = 0
	}
	stamp_refresh_list(app)
}

stamp_modal_close :: proc(app: ^App, ui: ^UI) {
	app.stamp_open = false
	ui.focus = 0
	app.ui_focus = 0
	num_cancel_session()
	stamp_selected_free(app)
}

stamp_app_free :: proc(app: ^App) {
	stamp_unload_preview(app)
	if app.stamp_has_sel {
		hm.stamp_free(&app.stamp_sel_stamp)
		app.stamp_has_sel = false
	}
	for n in app.stamp_names {
		delete(n)
	}
	delete(app.stamp_names)
	app.stamp_names = nil
	hm.stamp_free(&app.stamp_place)
	if len(app.stamp_place_name) > 0 {
		delete(app.stamp_place_name)
		app.stamp_place_name = ""
	}
	if len(app.stamp_name_buf) > 0 {
		delete(app.stamp_name_buf)
		app.stamp_name_buf = ""
	}
	app.stamp_open = false
	app.stamp_place_on = false
}

// --- capture / library actions ---------------------------------------------

// stamp_save_selection captures the active selection of target t as a
// named stamp and persists it. Selection mask + grids must agree in size;
// whichever of height/colour matches the selection grid is captured.
stamp_save_selection :: proc(app: ^App, t: Sel_Target) -> bool {
	s := sel_target_sel(app, t)
	g := sel_grid_ptr(app, t)
	if g == nil || g.rgba == nil {
		if t == .Height {
			app.status = "no heightmap loaded"
		} else if app.colour_source == .Biome {
			app.status = "no biome layer (Auto-biome first)"
		} else {
			app.status = "no colormap loaded"
		}
		app.status_ok = false
		return false
	}
	if !s.active || s.mask == nil || len(s.mask) != s.img_w * s.img_h {
		app.status = "nothing selected - drag a selection first"
		app.status_ok = false
		return false
	}
	if s.img_w != g.width || s.img_h != g.height {
		app.status = "selection out of date (image changed)"
		app.status_ok = false
		return false
	}
	found, x0, y0, x1, y1 := sel_mask_bbox(s)
	if !found {
		app.status = "nothing selected - drag a selection first"
		app.status_ok = false
		return false
	}
	name := strings.trim_space(app.stamp_name_buf)
	if !hm.stamp_name_ok(name) {
		app.status = "bad stamp name (a-z 0-9 - _ space, max 48)"
		app.status_ok = false
		return false
	}
	st, ok := hm.stamp_capture(
		name,
		x0, y0, x1, y1,
		s.mask, s.img_w, s.img_h,
		&app.hm_img,
		sel_grid_ptr(app, .Colour),
		int(app.colour_source),
	)
	if !ok {
		app.status = "cannot capture selection (empty or too large)"
		app.status_ok = false
		return false
	}
	defer hm.stamp_free(&st)
	if !hm.stamp_save(&st) {
		app.status = "cannot save stamp (write failed)"
		app.status_ok = false
		return false
	}
	stamp_refresh_list(app, name)
	app.status = strings.clone(fmt.tprintf("stamp saved: %s (%dx%d)", name, st.width, st.height))
	app.status_ok = true
	return true
}

stamp_save_clicked :: proc(app: ^App) {
	t: Sel_Target
	switch app.paint_target {
	case .Height:
		t = .Height
	case .Colour:
		t = .Colour
	case .Make, .Flora, .Caves, .History:
		app.status = "save a stamp from the Height or Colour tab selection"
		app.status_ok = false
		return
	}
	_ = stamp_save_selection(app, t)
}

stamp_rename_clicked :: proc(app: ^App) {
	if !app.stamp_has_sel || app.stamp_sel < 0 || app.stamp_sel >= len(app.stamp_names) {
		app.status = "select a stamp first"
		app.status_ok = false
		return
	}
	old := strings.clone(app.stamp_names[app.stamp_sel], context.temp_allocator)
	new := strings.trim_space(app.stamp_name_buf)
	if !hm.stamp_name_ok(new) {
		app.status = "bad stamp name (a-z 0-9 - _ space, max 48)"
		app.status_ok = false
		return
	}
	if new == old {
		app.status = "stamp name unchanged"
		app.status_ok = true
		return
	}
	if !hm.stamp_rename(old, new) {
		app.status = "cannot rename (name exists or file error)"
		app.status_ok = false
		return
	}
	stamp_set_name_buf(app, new)
	stamp_refresh_list(app, new)
	app.status = strings.clone(fmt.tprintf("stamp renamed: %s -> %s", old, new))
	app.status_ok = true
}

stamp_delete_clicked :: proc(app: ^App) {
	if !app.stamp_has_sel || app.stamp_sel < 0 || app.stamp_sel >= len(app.stamp_names) {
		app.status = "select a stamp first"
		app.status_ok = false
		return
	}
	name := strings.clone(app.stamp_names[app.stamp_sel], context.temp_allocator)
	if !hm.stamp_delete(name) {
		app.status = strings.clone(fmt.tprintf("cannot delete stamp: %s", name))
		app.status_ok = false
		return
	}
	stamp_refresh_list(app)
	app.status = strings.clone(fmt.tprintf("stamp deleted: %s", name))
	app.status_ok = true
}

stamp_arm_place :: proc(app: ^App, ui: ^UI) {
	if !app.stamp_has_sel || app.stamp_sel < 0 || app.stamp_sel >= len(app.stamp_names) {
		app.status = "select a stamp first"
		app.status_ok = false
		return
	}
	name := strings.clone(app.stamp_names[app.stamp_sel], context.temp_allocator)
	st, ok := hm.stamp_load(name)
	if !ok {
		app.status = strings.clone(fmt.tprintf("cannot load stamp: %s", name))
		app.status_ok = false
		return
	}
	hm.stamp_free(&app.stamp_place)
	if len(app.stamp_place_name) > 0 {
		delete(app.stamp_place_name)
	}
	app.stamp_place = st
	app.stamp_place_name = strings.clone(name)
	app.stamp_place_on = true
	stamp_modal_close(app, ui)
	app.status = strings.clone(fmt.tprintf("stamp '%s' ready - click canvas anchor (Esc cancels)", name))
	app.status_ok = true
}

stamp_cancel_place :: proc(app: ^App) {
	hm.stamp_free(&app.stamp_place)
	if len(app.stamp_place_name) > 0 {
		delete(app.stamp_place_name)
		app.stamp_place_name = ""
	}
	app.stamp_place_on = false
	app.status = "stamp placement cancelled"
	app.status_ok = true
}

// --- placement (canvas click / paste / undoable apply) ---------------------

// stamp_place_apply pastes the armed stamp onto target t at anchor
// (ax, ay) = stamp top-left destination cell. Pushes one undo snapshot,
// reuploads the dirty rect and bumps the target's seq. Returns false on
// refused/off-grid/no-plane (no grid change, no undo pushed).
stamp_place_apply :: proc(app: ^App, t: Sel_Target, ax, ay: int) -> bool {
	if !app.stamp_place_on {
		return false
	}
	st := &app.stamp_place
	if app.gen_busy {
		app.status = "generation running (Cancel first)"
		app.status_ok = false
		return false
	}
	if t == .Colour && app.colour_source == .Biome && app.bm_busy {
		app.status = "biome paint running (Cancel first)"
		app.status_ok = false
		return false
	}
	g := sel_grid_ptr(app, t)
	if g == nil || g.rgba == nil {
		if t == .Height {
			app.status = "no heightmap loaded"
		} else if app.colour_source == .Biome {
			app.status = "no biome layer (Auto-biome first)"
		} else {
			app.status = "no colormap loaded"
		}
		app.status_ok = false
		return false
	}
	if t == .Height && !st.has_height {
		app.status = "stamp has no height plane"
		app.status_ok = false
		return false
	}
	if t == .Colour && !st.has_colour {
		app.status = "stamp has no colour plane"
		app.status_ok = false
		return false
	}
	if st.width <= 0 || st.height <= 0 || st.mask == nil || len(st.mask) != st.width * st.height {
		app.status = "stamp data invalid (re-save it)"
		app.status_ok = false
		return false
	}
	if hm.stamp_paste_count(st, g.width, g.height, ax, ay) == 0 {
		app.status = strings.clone(fmt.tprintf("stamp is off-grid at %d,%d", ax, ay))
		app.status_ok = false
		return false
	}
	sel_push_undo(app, t)
	res: hm.Stamp_Apply_Result
	pst: hm.Stamp_Paste_Status
	if t == .Height {
		res, pst = hm.stamp_paste_height(g, st, ax, ay)
	} else {
		res, pst = hm.stamp_paste_colour(g, st, ax, ay)
	}
	if pst != .Ok {
		// Preconditions above make this unreachable; report without
		// claiming a placement (grid untouched when apply refuses early).
		app.status = strings.clone(fmt.tprintf("stamp paste failed (%s)", hm.stamp_paste_status_name(pst)))
		app.status_ok = false
		return false
	}
	sel_reupload_rect(app, t, res.x0, res.y0, res.x1, res.y1)
	sel_bump_seq(app, t)
	name := app.stamp_place_name if len(app.stamp_place_name) > 0 else "stamp"
	layer := History_Layer.Height if t == .Height else sel_colour_history_layer(app)
	noun := "height" if t == .Height else sel_colour_history_noun(app)
	history_record(app, fmt.tprintf("Stamp library '%s' %s %dx%d at %d,%d", name, noun,
		res.x1 - res.x0 + 1, res.y1 - res.y0 + 1, ax, ay), {layer})
	if res.clipped > 0 {
		app.status = strings.clone(fmt.tprintf("stamp '%s' placed at %d,%d (%d px clipped)", name, ax, ay, res.clipped))
	} else {
		app.status = strings.clone(fmt.tprintf("stamp '%s' placed at %d,%d", name, ax, ay))
	}
	app.status_ok = true
	return true
}

stamp_canvas_handle :: proc(ui: ^UI, app: ^App, r: Rect, t: Sel_Target) {
	if !app.stamp_place_on {
		return
	}
	g := sel_grid_ptr(app, t)
	if g == nil || g.rgba == nil {
		return
	}
	v := app.cv_hm
	if t == .Colour {
		v = app.cv_bm if app.colour_source == .Biome else app.cv_cm
	}
	inner := paint_canvas_inner(r)
	px, py, on := canvas_px_at(g, r, v, ui.mouse_pos.x, ui.mouse_pos.y)
	if !on || !point_in(ui.mouse_pos, inner) {
		return
	}
	if ui.mouse_clicked {
		_ = stamp_place_apply(app, t, px, py)
	}
}

// stamp_place_overlay draws the anchor footprint (clipped to the image
// and pane by the caller's canvas clip) while placement is armed.
stamp_place_overlay :: proc(
	img: ^hm.ImageRGBA,
	r: Rect,
	v: hm.Canvas_View,
	st: ^hm.Stamp,
	target_height: bool,
) {
	if img == nil || img.rgba == nil || img.width <= 0 || img.height <= 0 {
		return
	}
	if st == nil || st.mask == nil || st.width <= 0 || st.height <= 0 {
		return
	}
	if target_height && !st.has_height {
		return
	}
	if !target_height && !st.has_colour {
		return
	}
	mp := rl.GetMousePosition()
	inner := paint_canvas_inner(r)
	px, py, on := canvas_px_at(img, r, v, mp.x, mp.y)
	if !on || !point_in(mp, inner) {
		return
	}
	x0 := max(px, 0)
	y0 := max(py, 0)
	x1 := min(px + st.width - 1, img.width - 1)
	y1 := min(py + st.height - 1, img.height - 1)
	if x0 > x1 || y0 > y1 {
		return
	}
	scale, ox, oy := canvas_fit(img, r, v)
	rx := f32(ox + f32(x0) * scale)
	ry := f32(oy + f32(y0) * scale)
	rw := f32(x1 - x0 + 1) * scale
	rh := f32(y1 - y0 + 1) * scale
	rl.DrawRectangle(c.int(math.floor(rx)), c.int(math.floor(ry)), c.int(math.ceil(rw)), c.int(math.ceil(rh)), rl.Color{255, 170, 60, 42})
	rl.DrawRectangleLinesEx(rl.Rectangle{rx, ry, rw, rh}, 1, col_warn)
	ax := f32(ox + f32(px) * scale)
	ay := f32(oy + f32(py) * scale)
	rl.DrawLine(c.int(ax), c.int(ay), c.int(ax) + 6, c.int(ay), col_warn)
	rl.DrawLine(c.int(ax), c.int(ay), c.int(ax), c.int(ay) + 6, col_warn)
}

// --- modal panel -----------------------------------------------------------

stamp_draw_preview :: proc(app: ^App, box: Rect) {
	draw_rect(box, col_panel)
	draw_rect_outline(box, col_border)
	if !app.stamp_has_sel || app.stamp_preview_tex.id == 0 {
		draw_label("no preview", box.x + 8, box.y + 8, col_text_dim)
		return
	}
	tex := app.stamp_preview_tex
	inner_w := f32(box.w - 8)
	inner_h := f32(box.h - 8)
	scale := math.min(inner_w / f32(tex.width), inner_h / f32(tex.height))
	dw := f32(tex.width) * scale
	dh := f32(tex.height) * scale
	ox := f32(box.x + 4) + (inner_w - dw) / 2
	oy := f32(box.y + 4) + (inner_h - dh) / 2
	rl.DrawTextureEx(tex, rl.Vector2{ox, oy}, 0, scale, col_white)
	rl.DrawRectangleLines(c.int(ox), c.int(oy), c.int(dw), c.int(dh), col_border)
}

stamp_modal_panel :: proc(ui: ^UI, app: ^App) {
	if !app.stamp_open {
		return
	}
	r := stamp_modal_rect()
	if ui.mouse_clicked && !point_in(ui.mouse_pos, r) {
		stamp_modal_close(app, ui)
		return
	}
	// dim backdrop + panel
	rl.DrawRectangle(0, 0, c.int(rl.GetScreenWidth()), c.int(rl.GetScreenHeight()), rl.Color{0, 0, 0, 175})
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)

	draw_label("Stamp library", r.x + 14, r.y + 10, col_white)
	draw_label_fit("select an area on Height/Colour, save it by name, then Place on canvas and click the anchor",
		r.x + 14, r.y + 30, r.w - 70, col_text_dim)
	close_r := Rect{x = r.x + r.w - 38, y = r.y + 8, w = 28, h = 24}
	if button(ui, close_r, "X", col_field_bg, col_text, tip = "Close the stamp library (Esc).") {
		stamp_modal_close(app, ui)
		return
	}
	draw_rect(Rect{x = r.x + 14, y = r.y + 52, w = r.w - 28, h = 1}, col_border)

	footer_h := 88
	body_y := r.y + 62
	body_h := r.h - 62 - footer_h
	if body_h < 100 {
		body_h = 100
	}

	// --- left: stamp list --------------------------------------------------
	list_w := clamp(r.w * 36 / 100, 190, 260)
	list := Rect{x = r.x + 14, y = body_y, w = list_w, h = body_h}
	draw_rect(list, col_field_bg)
	draw_rect_outline(list, col_border)
	draw_label(fmt.tprintf("Stamps (%d)", len(app.stamp_names)), list.x + 8, list.y + 6, col_text_dim)
	tip_rect(ui, list, "Saved stamps: click a row to preview, or scroll the list with the mouse wheel.")
	list_inner := Rect{x = list.x + 4, y = list.y + 26, w = list.w - 10, h = list.h - 32}
	if list_inner.h > 8 {
		row_h := 24
		row_pitch := row_h + 2
		content_h := len(app.stamp_names) * row_pitch
		max_scroll := max(f32(0), f32(content_h - list_inner.h))
		if w := rl.GetMouseWheelMove(); w != 0 && point_in(ui.mouse_pos, list) {
			app.stamp_list_scroll = clamp(app.stamp_list_scroll - w * 30, 0, max_scroll)
		}
		app.stamp_list_scroll = clamp(app.stamp_list_scroll, 0, max_scroll)
		rl.BeginScissorMode(c.int(list_inner.x), c.int(list_inner.y), c.int(list_inner.w), c.int(list_inner.h))
		for n, i in app.stamp_names {
			ry := list_inner.y + i * row_pitch - int(app.stamp_list_scroll)
			if ry + row_h < list_inner.y || ry > list_inner.y + list_inner.h {
				continue
			}
			row := Rect{x = list_inner.x, y = ry, w = list_inner.w, h = row_h}
			hover := point_in(ui.mouse_pos, row) && point_in(ui.mouse_pos, list_inner)
			selected := i == app.stamp_sel && app.stamp_has_sel
			bg := col_field_bg
			if selected {
				bg = col_accent
			} else if hover {
				bg = col_border
			}
			fg := col_white if selected else col_text
			draw_rect(row, bg)
			draw_rect_outline(row, col_border)
			draw_label_fit(n, row.x + 6, row.y + 4, row.w - 12, fg)
			if hover {
				tip_rect(ui, row, fmt.tprintf("Select stamp '%s' (preview it or Place on canvas).", n))
			}
			if hover && ui.mouse_released {
				stamp_select(app, i)
			}
		}
		rl.EndScissorMode()
		if max_scroll > 0 {
			track := Rect{x = list_inner.x + list_inner.w - 5, y = list_inner.y, w = 5, h = list_inner.h}
			draw_rect(track, col_panel)
			thumb_h := max(16, int(f32(list_inner.h) * f32(list_inner.h) / f32(max(content_h, 1))))
			thumb_y := list_inner.y + int(app.stamp_list_scroll / max_scroll * f32(list_inner.h - thumb_h))
			draw_rect(Rect{x = track.x, y = thumb_y, w = track.w, h = thumb_h}, col_accent)
		}
	}

	// --- right: preview + metadata ----------------------------------------
	right_x := list.x + list.w + 12
	detail := Rect{x = right_x, y = body_y, w = r.x + r.w - 14 - right_x, h = body_h}
	draw_rect(detail, col_field_bg)
	draw_rect_outline(detail, col_border)
	if detail.w > 20 && detail.h > 20 {
		prev_side := min(232, max(80, detail.h - 104))
		prev_side = min(prev_side, detail.w - 20)
		prev_box := Rect{x = detail.x + 10, y = detail.y + 10, w = prev_side, h = prev_side}
		stamp_draw_preview(app, prev_box)
		my := prev_box.y + prev_box.h + 10
		if app.stamp_has_sel {
			st := &app.stamp_sel_stamp
			draw_label_fit(st.name, detail.x + 12, my, detail.w - 24, col_white)
			my += 20
			draw_label_fit(fmt.tprintf("%dx%d px - %d covered", st.width, st.height, st.mask_count),
				detail.x + 12, my, detail.w - 24, col_text)
			my += 18
			hp := "none"
			if st.has_h16 {
				hp = "H16"
			} else if st.has_height {
				hp = "H8"
			}
			cp := "none"
			if st.has_colour {
				cp = "Biome" if st.colour_source == 1 else "File"
			}
			draw_label_fit(fmt.tprintf("height %s  colour %s", hp, cp), detail.x + 12, my, detail.w - 24, col_text)
			my += 18
			draw_label_fit(fmt.tprintf("captured from %d,%d", st.origin_x, st.origin_y),
				detail.x + 12, my, detail.w - 24, col_text_dim)
			my += 18
		} else if len(app.stamp_names) == 0 {
			draw_label_fit("no stamps yet - select an area, type a name, Save selection",
				detail.x + 12, my, detail.w - 24, col_text_dim)
			my += 18
		} else {
			draw_label_fit("cannot load selected stamp", detail.x + 12, my, detail.w - 24, col_warn)
			my += 18
		}
		folder := hm.stamps_dir(context.temp_allocator)
		if my + 16 < detail.y + detail.h - 4 {
			draw_label_fit(strings.concatenate({"folder: ", folder}, context.temp_allocator),
				detail.x + 12, my, detail.w - 24, col_text_dim)
		}
	}

	// --- footer: name + actions -------------------------------------------
	draw_rect(Rect{x = r.x + 14, y = r.y + r.h - footer_h, w = r.w - 28, h = 1}, col_border)
	fy := r.y + r.h - footer_h + 8
	avail := r.w - 28
	save_w := 118
	rename_w := 74
	del_w := 70
	gap := 4
	label_w := 44
	box_x := r.x + 14 + label_w
	box_w := max(80, avail - label_w - save_w - rename_w - del_w - 4 * gap)
	draw_label("Name", r.x + 14, fy + 4, col_text_dim)
	_ = text_box(ui, ID_STAMP_NAME, Rect{x = box_x, y = fy, w = box_w, h = 24}, &app.stamp_name_buf, &app.stamp_name_cursor,
		tip = "Name for saving or renaming a stamp.")
	bx := box_x + box_w + gap
	if button(ui, Rect{x = bx, y = fy, w = save_w, h = 24}, "Save selection", col_go, col_white, col_go_hover,
		tip = "Save the current canvas selection as a stamp under this name.") {
		stamp_save_clicked(app)
	}
	bx += save_w + gap
	if button(ui, Rect{x = bx, y = fy, w = rename_w, h = 24}, "Rename", col_field_bg, col_text,
		tip = "Rename the selected stamp to the name in the box.") {
		stamp_rename_clicked(app)
	}
	bx += rename_w + gap
	if arm_button(ui, &app.arm, ID_ARM_STAMP_DEL, Rect{x = bx, y = fy, w = del_w, h = 24}, "Delete", "Delete?",
		tip = "Delete the selected stamp from disk (press twice to confirm).") {
		stamp_delete_clicked(app)
	}

	fy2 := fy + 34
	close_r2 := Rect{x = r.x + r.w - 14 - 72, y = fy2, w = 72, h = 24}
	place_w := 150
	place_r2 := Rect{x = close_r2.x - 8 - place_w, y = fy2, w = place_w, h = 24}
	maxmsg := place_r2.x - (r.x + 14) - 8
	if maxmsg > 40 {
		msg := app.status
		col := col_ok if app.status_ok else col_warn
		if len(msg) == 0 {
			msg = "select a stamp, then Place on canvas"
			col = col_text_dim
		}
		draw_label_fit(msg, r.x + 14, fy2 + 4, maxmsg, col)
	}
	if button(ui, place_r2, "Place on canvas",
		col_accent if app.stamp_has_sel else col_disabled,
		col_white if app.stamp_has_sel else col_text_dim,
		tip = "Arm placement: click the canvas to paste this stamp at that anchor (Esc cancels).") {
		stamp_arm_place(app, ui)
		return
	}
	if button(ui, close_r2, "Close", col_field_bg, col_text, tip = "Close the stamp library (Esc).") {
		stamp_modal_close(app, ui)
		return
	}
}
