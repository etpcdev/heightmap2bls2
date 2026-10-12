package gui

import "core:c"
import "core:math"
import "core:math/rand"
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

// Paint_Mode selects the brush behaviour: Raise/Lower sculpt, Smudge
// smooths the terrain toward local averages, Noise roughens it with
// per-pixel random variation (the opposite of smudge).
Paint_Mode :: enum {
	Raise,
	Lower,
	Smudge,
	Noise,
}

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

// paint_undo_depth caps undo memory: a 1024² canvas costs 4MB per
// snapshot, so big images get fewer (min 5, max PAINT_UNDO_DEPTH).
paint_undo_depth :: proc(app: ^App) -> int {
	px := app.hm_img.width * app.hm_img.height
	if px <= 0 {
		return PAINT_UNDO_DEPTH
	}
	return clamp(64 * 1024 * 1024 / (px * 4), 5, PAINT_UNDO_DEPTH)
}

// paint_begin_stroke snapshots the grid for undo (stroke-coalesced: one
// push per stroke, not per dab) and clears the redo stack. Dabs are
// cumulative: every dab applies fully, even over just-painted pixels.
paint_begin_stroke :: proc(app: ^App) {
	if app.hm_img.rgba == nil {
		return
	}
	if len(app.paint_undo) >= paint_undo_depth(app) {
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
	if d < PAINT_STR_MIN || d > PAINT_STR_MAX {
		return
	}
	if app.paint_mode == .Lower {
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
			idx := y * img.width + x
			w := 0.5 + 0.5 * math.cos(math.PI * f32(math.sqrt(f64(dsq))) / den)
			v := int(img.rgba[idx * 4]) + int(math.round(f32(d) * w))
			v = clamp(v, 0, 255)
			o := idx * 4
			img.rgba[o] = u8(v)
			img.rgba[o + 1] = u8(v)
			img.rgba[o + 2] = u8(v)
		}
	}
}

// smudge_dab smooths the terrain: every pixel in the brush disc moves
// toward its neighbourhood average, mixed by strength (1..100) and the
// cosine falloff. Reads come from a snapshot of the region so the pass is
// order-independent (no directional streaking). The kernel radius scales
// with the brush, capped to keep huge brushes interactive.
smudge_dab :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	t := f32(clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)) / 100.0
	k := clamp(r / 6, 1, 5)
	slo_x := max(0, cx - r - k)
	shi_x := min(img.width - 1, cx + r + k)
	slo_y := max(0, cy - r - k)
	shi_y := min(img.height - 1, cy + r + k)
	sw := shi_x - slo_x + 1
	snap := make([]u8, (shi_y - slo_y + 1) * sw, context.temp_allocator)
	for y in slo_y ..= shi_y {
		for x in slo_x ..= shi_x {
			snap[(y - slo_y) * sw + (x - slo_x)] = img.rgba[(y * img.width + x) * 4]
		}
	}
	val := proc(snap: []u8, sw, slo_x, slo_y, x, y: int) -> int {
		return int(snap[(y - slo_y) * sw + (x - slo_x)])
	}
	r2 := r * r
	den := f32(r + 1)
	lo_x := max(0, cx - r)
	hi_x := min(img.width - 1, cx + r)
	lo_y := max(0, cy - r)
	hi_y := min(img.height - 1, cy + r)
	for y in lo_y ..= hi_y {
		for x in lo_x ..= hi_x {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			sum, n := 0, 0
			for ky in max(slo_y, y - k) ..= min(shi_y, y + k) {
				for kx in max(slo_x, x - k) ..= min(shi_x, x + k) {
					sum += val(snap, sw, slo_x, slo_y, kx, ky)
					n += 1
				}
			}
			old := val(snap, sw, slo_x, slo_y, x, y)
			avg := sum / n
			w := 0.5 + 0.5 * math.cos(math.PI*f32(math.sqrt(f64(dx*dx+dy*dy))) / den)
			v := old + int(math.round(f32(avg - old) * t * w))
			o := (y * img.width + x) * 4
			img.rgba[o] = u8(v)
			img.rgba[o + 1] = u8(v)
			img.rgba[o + 2] = u8(v)
		}
	}
}

// noise_dab roughens the terrain: every pixel in the brush disc gets an
// independent uniform offset in [-strength, +strength], scaled by the
// cosine falloff. The opposite of smudge (which pulls toward the average).
noise_dab :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	d := clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)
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
			off := int(math.round(f32(rand.int_range(-d, d + 1)) * w))
			if off == 0 {
				continue
			}
			idx := y * img.width + x
			v := clamp(int(img.rgba[idx * 4]) + off, 0, 255)
			o := idx * 4
			img.rgba[o] = u8(v)
			img.rgba[o + 1] = u8(v)
			img.rgba[o + 2] = u8(v)
		}
	}
}

// paint_stamp applies one dab of the active tool; paint_stamp_segment
// interpolates along a drag vector for solid lines at speed.
paint_stamp :: proc(app: ^App, px, py: int) {
	if app.paint_mode == .Smudge {
		smudge_dab(app, px, py)
	} else if app.paint_mode == .Noise {
		noise_dab(app, px, py)
	} else {
		paint_dab(app, px, py)
	}
}

paint_stamp_segment :: proc(app: ^App, x0, y0, x1, y1: int) {
	dx := x1 - x0
	dy := y1 - y0
	dist := math.sqrt(f64(dx * dx + dy * dy))
	step := max(1, app.paint_size / 3)
	n := max(1, int(dist / f64(step)))
	for i in 0 ..= n {
		t := f64(i) / f64(n)
		paint_stamp(app, x0 + int(math.round(f64(dx) * t)), y0 + int(math.round(f64(dy) * t)))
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

// paint_canvas_inner is the drawable area inside a canvas rect (shared by
// the canvas painter, the stroke handler and the cursor overlay so all
// three agree on the mapping).
paint_canvas_inner :: proc(r: Rect) -> Rect {
	return Rect{x = r.x + 2, y = r.y + 2, w = r.w - 4, h = r.h - 4}
}

// paint_handle runs the stroke state machine over a canvas rect.
// Invalid brush values (cleared int_box while typing) simply don't paint.
paint_handle :: proc(ui: ^UI, app: ^App, r: Rect) {
	if app.hm_img.rgba == nil {
		return
	}
	if app.paint_size < PAINT_SIZE_MIN || app.paint_strength < PAINT_STR_MIN {
		return
	}
	inner := paint_canvas_inner(r)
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
		paint_stamp(app, px, py)
		sp := paint_brush_span(app)
		paint_reupload_rect(app, px - sp, py - sp, px + sp, py + sp)
	} else if ui.mouse_down && app.painting && valid {
		lx, ly := app.paint_last_x, app.paint_last_y
		if !(app.paint_last_ok && px == lx && py == ly) {
			// Held still: no movement, no stamp (prevents 60fps buildup).
			if app.paint_last_ok {
				paint_stamp_segment(app, lx, ly, px, py)
			} else {
				paint_stamp(app, px, py)
			}
			app.paint_last_x = px
			app.paint_last_y = py
			app.paint_last_ok = true
			sp := paint_brush_span(app)
			paint_reupload_rect(app, min(lx, px) - sp, min(ly, py) - sp, max(lx, px) + sp, max(ly, py) + sp)
		}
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
	// Mouse wheel over the canvas resizes the brush (up = bigger);
	// with Ctrl held it adjusts strength instead.
	if point_in(ui.mouse_pos, r) {
		if w := rl.GetMouseWheelMove(); w != 0 {
			if rl.IsKeyDown(rl.KeyboardKey.LEFT_CONTROL) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_CONTROL) {
				app.paint_strength = clamp(app.paint_strength + int(w) * 2, PAINT_STR_MIN, PAINT_STR_MAX)
			} else {
				app.paint_size = clamp(app.paint_size + int(w) * 2, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
			}
		}
	}
}

// paint_set_open docks/undocks the editor column, growing the window to
// fit it (raylib is single-window: the editor lives in-process).
paint_set_open :: proc(app: ^App, open: bool) {
	if app.paint_open == open {
		return
	}
	app.paint_open = open
	h := int(rl.GetScreenHeight())
	if open {
		rl.SetWindowSize(WIN_W + EDITOR_W, c.int(h))
		rl.SetWindowMinSize(WIN_W, 780)
	} else {
		app.painting = false
		rl.SetWindowSize(WIN_W, c.int(h))
		rl.SetWindowMinSize(960, 780)
	}
}

// paint_slider_row: compact label + slider + int_box row for the editor
// column. The box stays authoritative (free typing, even transient 0);
// the slider thumb just clamps for display, like the map-dimension rows.
paint_slider_row :: proc(ui: ^UI, label: string, value: ^int, id: int, r: Rect, lo, hi: int) {
	draw_label(label, r.x, r.y + (r.h - 16) / 2, col_text_dim)
	box_w := 56
	slider := Rect{x = r.x + 48, y = r.y, w = r.w - 48 - 4 - box_w, h = r.h}
	box := Rect{x = slider.x + slider.w + 4, y = r.y, w = box_w, h = r.h}
	slider_int(ui, id, slider, value, lo, hi, false)
	int_box(ui, id, box, value)
}

// paint_canvas draws the editable heightmap fitted into the canvas rect.
paint_canvas :: proc(app: ^App, r: Rect) {
	draw_rect_outline(r, col_border)
	if app.hm_img.rgba == nil {
		draw_label("no heightmap", r.x + 8, r.y + 8, col_text_dim)
		return
	}
	inner := paint_canvas_inner(r)
	scale, ox, oy := preview_fit(&app.hm_img, inner)
	rl.DrawTextureEx(app.hm_tex, rl.Vector2{ox, oy}, 0, scale, col_white)
	fw := int(math.floor(f32(app.hm_img.width) * scale))
	fh := int(math.floor(f32(app.hm_img.height) * scale))
	rl.DrawRectangleLines(c.int(ox), c.int(oy), c.int(fw), c.int(fh), col_border)
}

// paint_cursor_overlay draws the brush ring around the mouse when it hovers
// the canvas (radius = brush size in image px, scaled to screen).
paint_cursor_overlay :: proc(ui: ^UI, app: ^App, r: Rect) {
	if app.hm_img.rgba == nil {
		return
	}
	inner := paint_canvas_inner(r)
	scale, ox, oy := preview_fit(&app.hm_img, inner)
	px := int(math.floor((ui.mouse_pos.x - ox) / scale))
	py := int(math.floor((ui.mouse_pos.y - oy) / scale))
	if px < 0 || py < 0 || px >= app.hm_img.width || py >= app.hm_img.height {
		return
	}
	cx := ox + (f32(px) + 0.5) * scale
	cy := oy + (f32(py) + 0.5) * scale
	rad := f32(max(1, app.paint_size)) * scale
	if rad < 3 {
		rad = 3
	}
	rl.DrawCircleLines(c.int(cx), c.int(cy), rad, col_accent_hover)
	rl.DrawCircle(c.int(cx), c.int(cy), 2, col_accent_hover)
}

// paint_editor_pane draws the docked editor column: header, tool rows,
// and the canvas (strokes + ring on top).
paint_editor_pane :: proc(ui: ^UI, app: ^App, r: Rect) {
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)

	draw_label("Paint editor", r.x + 8, r.y + 6, col_white)
	close_r := Rect{x = r.x + r.w - 36, y = r.y + 4, w = 28, h = 22}
	if button(ui, close_r, "X", col_field_bg, col_text) {
		paint_set_open(app, false)
		return
	}

	y := r.y + 34
	paint_slider_row(ui, "Size", &app.paint_size, ID_PAINT_SIZE, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	y += 30
	paint_slider_row(ui, "Str", &app.paint_strength, ID_PAINT_STR, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PAINT_STR_MIN, PAINT_STR_MAX)
	y += 30

	mode_names := [4]string{"Raise", "Lower", "Smudge", "Noise"}
	mode_w := (r.w - 16 - 12) / 4
	for i in 0 ..< 4 {
		b := Rect{x = r.x + 8 + i * (mode_w + 4), y = y, w = mode_w, h = 24}
		bg := col_field_bg
		fg := col_text_dim
		if app.paint_mode == Paint_Mode(i) {
			bg = col_accent
			fg = col_white
		}
		if button(ui, b, mode_names[i], bg, fg) {
			app.paint_mode = Paint_Mode(i)
		}
	}
	y += 30

	if button(ui, Rect{x = r.x + 8, y = y, w = 80, h = 24}, "Undo", col_field_bg, col_text) {
		if !paint_undo_op(app) {
			app.status = "nothing to undo"
			app.status_ok = false
		}
	}
	if button(ui, Rect{x = r.x + 92, y = y, w = 80, h = 24}, "Redo", col_field_bg, col_text) {
		if !paint_redo_op(app) {
			app.status = "nothing to redo"
			app.status_ok = false
		}
	}
	y += 30

	if button(ui, Rect{x = r.x + 8, y = y, w = 110, h = 24}, "Export PNG", col_field_bg, col_text) {
		paint_export(app)
	}
	if app.edited {
		draw_label("*edited", r.x + 126, y + 4, col_warn)
	}
	y += 30
	draw_label("drag to paint - wheel: size, ctrl+wheel: str", r.x + 8, y, col_text_dim)
	y += 20

	canvas := Rect{x = r.x + 8, y = y, w = r.w - 16, h = r.y + r.h - 8 - y}
	if canvas.h < 100 {
		return
	}
	paint_canvas(app, canvas)
	paint_handle(ui, app, canvas)
	paint_cursor_overlay(ui, app, canvas)
}
