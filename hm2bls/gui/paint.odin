package gui

import "core:math"
import "core:strings"
import rl "vendor:raylib"
import hm "../utils"

// Paintable heightmap editor: click-drag on the 2D heightmap pane raises /
// lowers terrain with a soft brush. Strokes mutate app.hm_img.rgba in place
// (native file size); Generate and the voxel worker consume the edited grid
// via the hm_override seam when paint_seq > 0. Undo is stroke-coalesced
// snapshots (push on stroke start, fixed depth); PNG export is Save-As.

PAINT_UNDO_DEPTH :: 30
PAINT_SIZE_MIN   :: 1
PAINT_SIZE_MAX   :: 200
PAINT_STR_MIN    :: 1
PAINT_STR_MAX    :: 100

ID_PAINT_SIZE :: 20
ID_PAINT_STR  :: 21

// paint_clear drops all edit state. Called when a new heightmap loads and
// from app_free (stacks only; hm_img belongs to the texture path).
paint_clear :: proc(app: ^App) {
	for s in app.paint_undo {
		delete(s)
	}
	clear(&app.paint_undo)
	for s in app.paint_redo {
		delete(s)
	}
	clear(&app.paint_redo)
	app.paint_seq = 0
	app.edited = false
	app.painting = false
}

// preview_fit maps an image onto a pane's inner rect (same math as
// draw_preview): returns the uniform scale plus the letterbox origin.
preview_fit :: proc(img: ^hm.ImageRGBA, inner: Rect) -> (scale, ox, oy: f32) {
	fit_w := f32(inner.w) / f32(img.width)
	fit_h := f32(inner.h) / f32(img.height)
	scale = math.min(fit_w, fit_h)
	ox = f32(inner.x) + (f32(inner.w) - f32(img.width) * scale) / 2
	oy = f32(inner.y) + (f32(inner.h) - f32(img.height) * scale) / 2
	return scale, ox, oy
}

// paint_reupload pushes the whole grid to the GPU texture in place
// (undo/redo paths, where everything may have changed).
paint_reupload :: proc(app: ^App) {
	if app.hm_img.rgba == nil || app.hm_tex.id == 0 {
		return
	}
	rl.UpdateTexture(app.hm_tex, raw_data(app.hm_img.rgba))
}

// paint_reupload_rect pushes only the dirty pixel bbox (brush strokes).
// A full Unload/Load per dab churned a VRAM alloc + raylib log line every
// frame on large heightmaps; this uploads just the bbox, synchronously,
// from a temp row-gathered buffer.
paint_reupload_rect :: proc(app: ^App, x0, y0, x1, y1: int) {
	img := &app.hm_img
	if img.rgba == nil || app.hm_tex.id == 0 {
		return
	}
	lo_x := clamp(min(x0, x1), 0, img.width - 1)
	hi_x := clamp(max(x0, x1), 0, img.width - 1)
	lo_y := clamp(min(y0, y1), 0, img.height - 1)
	hi_y := clamp(max(y0, y1), 0, img.height - 1)
	w := hi_x - lo_x + 1
	h := hi_y - lo_y + 1
	buf := make([]u8, w*h*4, context.temp_allocator)
	for y in 0 ..< h {
		src := ((lo_y + y) * img.width + lo_x) * 4
		copy(buf[y*w*4:], img.rgba[src:src + w*4])
	}
	rl.UpdateTextureRec(app.hm_tex, rl.Rectangle{f32(lo_x), f32(lo_y), f32(w), f32(h)}, raw_data(buf))
}

// paint_brush_span returns the brush radius expanded by one pixel (the
// maximum extent a dab centred at (px, py) can touch).
paint_brush_span :: proc(app: ^App) -> int {
	r := app.paint_size
	if r < PAINT_SIZE_MIN {
		r = PAINT_SIZE_MIN
	}
	if r > PAINT_SIZE_MAX {
		r = PAINT_SIZE_MAX
	}
	return r + 1
}

// paint_begin_stroke snapshots the grid for undo (stroke-coalesced: one
// push per stroke, not per dab) and clears the redo stack.
paint_begin_stroke :: proc(app: ^App) {
	if app.hm_img.rgba == nil {
		return
	}
	if len(app.paint_undo) >= PAINT_UNDO_DEPTH {
		old := app.paint_undo[0]
		ordered_remove(&app.paint_undo, 0)
		delete(old)
	}
	snap := make([]u8, len(app.hm_img.rgba))
	copy(snap, app.hm_img.rgba)
	append(&app.paint_undo, snap)
	for s in app.paint_redo {
		delete(s)
	}
	clear(&app.paint_redo)
}

// paint_dab stamps the soft brush once at pixel (cx, cy). Cosine falloff,
// clamped to 0..255, RGB kept equal (grey) so height reads stay exact.
paint_dab :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := app.paint_size
	if r < PAINT_SIZE_MIN {
		r = PAINT_SIZE_MIN
	}
	if r > PAINT_SIZE_MAX {
		r = PAINT_SIZE_MAX
	}
	d := app.paint_strength
	if d < PAINT_STR_MIN {
		d = PAINT_STR_MIN
	}
	if d > PAINT_STR_MAX {
		d = PAINT_STR_MAX
	}
	if !app.paint_raise {
		d = -d
	}
	r2 := r * r
	den := f32(r + 1)
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			dsq := dx * dx + dy * dy
			if dsq > r2 {
				continue
			}
			w := 0.5 + 0.5 * math.cos(math.PI * f32(math.sqrt(f64(dsq))) / den)
			v := int(img.rgba[(y * img.width + x) * 4]) + int(math.round(f32(d) * w))
			v = clamp(v, 0, 255)
			o := (y * img.width + x) * 4
			img.rgba[o] = u8(v)
			img.rgba[o + 1] = u8(v)
			img.rgba[o + 2] = u8(v)
		}
	}
}

// paint_segment stamps along the drag vector so fast moves draw solid
// lines instead of dotted dabs.
paint_segment :: proc(app: ^App, x0, y0, x1, y1: int) {
	dx := x1 - x0
	dy := y1 - y0
	dist := math.sqrt(f64(dx * dx + dy * dy))
	step := max(1, app.paint_size / 3)
	n := max(1, int(dist / f64(step)))
	for i in 0 ..= n {
		t := f64(i) / f64(n)
		paint_dab(app, x0 + int(math.round(f64(dx) * t)), y0 + int(math.round(f64(dy) * t)))
	}
}

// paint_undo_op / paint_redo_op restore snapshots, re-upload, and bump the
// preview key. Return false when the stack is empty.
paint_undo_op :: proc(app: ^App) -> bool {
	if len(app.paint_undo) == 0 || app.hm_img.rgba == nil {
		return false
	}
	cur := make([]u8, len(app.hm_img.rgba))
	copy(cur, app.hm_img.rgba)
	append(&app.paint_redo, cur)
	snap := pop(&app.paint_undo)
	if len(snap) == len(app.hm_img.rgba) {
		copy(app.hm_img.rgba, snap)
		delete(snap)
	} else {
		delete(app.hm_img.rgba)
		app.hm_img.rgba = snap
	}
	paint_reupload(app)
	app.paint_seq += 1
	app.edited = true
	return true
}

paint_redo_op :: proc(app: ^App) -> bool {
	if len(app.paint_redo) == 0 || app.hm_img.rgba == nil {
		return false
	}
	cur := make([]u8, len(app.hm_img.rgba))
	copy(cur, app.hm_img.rgba)
	append(&app.paint_undo, cur)
	snap := pop(&app.paint_redo)
	if len(snap) == len(app.hm_img.rgba) {
		copy(app.hm_img.rgba, snap)
		delete(snap)
	} else {
		delete(app.hm_img.rgba)
		app.hm_img.rgba = snap
	}
	paint_reupload(app)
	app.paint_seq += 1
	app.edited = true
	return true
}

// paint_export offers Save-As for the edited grid (source file untouched).
paint_export :: proc(app: ^App) {
	if app.hm_img.rgba == nil {
		app.status = "nothing to export (no heightmap)"
		app.status_ok = false
		return
	}
	if sel, ok := browse_file("Export edited heightmap", app.hm_path, true); ok {
		if hm.save_image_png(sel, app.hm_img) {
			app.status = strings.clone(strings.concatenate({"exported ", sel}, context.temp_allocator))
			app.status_ok = true
		} else {
			app.status = strings.clone(strings.concatenate({"export failed: ", sel}, context.temp_allocator))
			app.status_ok = false
		}
	} else if dialog_tool() == .None {
		app.status = "no system file dialog found (install zenity)"
		app.status_ok = false
	}
}

// paint_handle runs the stroke state machine over the heightmap pane.
// Call with the same rect passed to draw_preview; picker clicks are
// suppressed while the tool is on, so strokes never pop dialogs.
paint_handle :: proc(ui: ^UI, app: ^App, r: Rect) {
	if !app.paint_tool || app.hm_img.rgba == nil {
		return
	}
	inner := Rect{x = r.x + 4, y = r.y + 24, w = r.w - 8, h = r.h - 28}
	scale, ox, oy := preview_fit(&app.hm_img, inner)
	mx := ui.mouse_pos.x
	my := ui.mouse_pos.y
	px := int(math.floor((mx - ox) / scale))
	py := int(math.floor((my - oy) / scale))
	valid := px >= 0 && py >= 0 && px < app.hm_img.width && py < app.hm_img.height

	if ui.mouse_clicked && valid {
		paint_begin_stroke(app)
		app.painting = true
		app.paint_last_x = px
		app.paint_last_y = py
		app.paint_last_ok = true
		paint_dab(app, px, py)
		sp := paint_brush_span(app)
		paint_reupload_rect(app, px - sp, py - sp, px + sp, py + sp)
	} else if ui.mouse_down && app.painting && valid {
		lx, ly := app.paint_last_x, app.paint_last_y
		if app.paint_last_ok {
			paint_segment(app, lx, ly, px, py)
		} else {
			paint_dab(app, px, py)
		}
		app.paint_last_x = px
		app.paint_last_y = py
		app.paint_last_ok = true
		sp := paint_brush_span(app)
		paint_reupload_rect(app, min(lx, px) - sp, min(ly, py) - sp, max(lx, px) + sp, max(ly, py) + sp)
	} else if ui.mouse_down && app.painting && !valid {
		// dragged off the image: keep the stroke open, resume on re-entry
		app.paint_last_ok = false
	}
	if !ui.mouse_down && app.painting {
		app.painting = false
		app.paint_seq += 1
		app.edited = true
		app.status = "painted - Generate uses edited heights"
		app.status_ok = true
	}
}

// paint_toolbar draws the one-row editor bar across the preview area.
paint_toolbar :: proc(ui: ^UI, app: ^App, r: Rect) {
	x := r.x
	paint_label := "Paint: off" if !app.paint_tool else "Paint: ON"
	paint_bg := col_field_bg if !app.paint_tool else col_accent
	paint_fg := col_text_dim if !app.paint_tool else col_white
	if button(ui, Rect{x = x, y = r.y, w = 80, h = r.h}, paint_label, paint_bg, paint_fg) {
		app.paint_tool = !app.paint_tool
	}
	x += 84
	mode_label := "Lower" if !app.paint_raise else "Raise"
	if button(ui, Rect{x = x, y = r.y, w = 80, h = r.h}, mode_label, col_field_bg, col_text) {
		app.paint_raise = !app.paint_raise
	}
	x += 84
	draw_label("Size", x, r.y + (r.h - 16) / 2, col_text_dim)
	x += 40
	if app.paint_size < PAINT_SIZE_MIN {
		app.paint_size = PAINT_SIZE_MIN
	}
	if app.paint_size > PAINT_SIZE_MAX {
		app.paint_size = PAINT_SIZE_MAX
	}
	_ = int_box(ui, ID_PAINT_SIZE, Rect{x = x, y = r.y, w = 48, h = r.h}, &app.paint_size)
	x += 52
	draw_label("Str", x, r.y + (r.h - 16) / 2, col_text_dim)
	x += 28
	if app.paint_strength < PAINT_STR_MIN {
		app.paint_strength = PAINT_STR_MIN
	}
	if app.paint_strength > PAINT_STR_MAX {
		app.paint_strength = PAINT_STR_MAX
	}
	_ = int_box(ui, ID_PAINT_STR, Rect{x = x, y = r.y, w = 44, h = r.h}, &app.paint_strength)
	x += 48
	if button(ui, Rect{x = x, y = r.y, w = 60, h = r.h}, "Undo", col_field_bg, col_text) {
		if !paint_undo_op(app) {
			app.status = "nothing to undo"
			app.status_ok = false
		}
	}
	x += 64
	if button(ui, Rect{x = x, y = r.y, w = 60, h = r.h}, "Redo", col_field_bg, col_text) {
		if !paint_redo_op(app) {
			app.status = "nothing to redo"
			app.status_ok = false
		}
	}
	x += 64
	if button(ui, Rect{x = x, y = r.y, w = 76, h = r.h}, "Export", col_field_bg, col_text) {
		paint_export(app)
	}
	x += 80
	if app.edited {
		draw_label("*edited", x, r.y + (r.h - 16) / 2, col_warn)
	}
}
