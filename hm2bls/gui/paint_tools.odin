package gui

import "core:c"
import "core:fmt"
import "core:math"
import "core:strings"
import rl "vendor:raylib"
import hm "../utils"

// P3 editor tools UI: mirror/symmetry toggle + axis, terrain stamp picker,
// image-brush path/load/clear controls and the footprint cursor overlay.
// The pure math lives in utils/mirror.odin, utils/stamp_shapes.odin and
// utils/image_brush.odin; the brush/stroke wiring lives in paint.odin +
// paint_mirror.odin.

ID_IMG_BRUSH_PATH :: 53 // unique (50-52 are ramp editor boxes)

// draw_mirror_row draws the shared symmetry toggle + axis choice. Returns
// the y below the row. Default-off: off keeps the old stroke path intact.
draw_mirror_row :: proc(ui: ^UI, app: ^App, r: Rect, y: int) -> int {
	checkbox(ui, Rect{x = r.x + 8, y = y + 4, w = 92, h = 16}, "Mirror", &app.mirror_on,
		tip = "Symmetry painting: mirror every dab/stamp across the chosen axis or axes.")
	axis_names := [3]string{"Vertical", "Horizontal", "Both"}
	axis_tips := [3]string{
		"Mirror left <-> right (vertical axis).",
		"Mirror top <-> bottom (horizontal axis).",
		"Mirror left <-> right and top <-> bottom together.",
	}
	ax0 := r.x + 104
	total := r.x + r.w - 8 - ax0
	bw := (total - 8) / 3
	for i in 0 ..< 3 {
		b := Rect{x = ax0 + i * (bw + 4), y = y, w = bw, h = 24}
		on := app.mirror_on && app.mirror_axis == hm.Mirror_Axis(i)
		bg := col_accent if on else col_field_bg
		fg := col_white if on else col_text_dim
		if button(ui, b, axis_names[i], bg, fg, tip = axis_tips[i]) {
			app.mirror_axis = hm.Mirror_Axis(i)
		}
	}
	return y + 30
}

// canvas_mirror_rings draws dim mirror-image rings at the reflected cursor
// cells so symmetry painting shows every landing spot.
canvas_mirror_rings :: proc(
	img: ^hm.ImageRGBA,
	rect: Rect,
	v: hm.Canvas_View,
	axis: hm.Mirror_Axis,
	px, py: int,
	rad: f32,
	base: rl.Color,
) {
	if img == nil || img.rgba == nil {
		return
	}
	scale, ox, oy := canvas_fit(img, rect, v)
	pts, n := hm.mirror_orbit(img.width, img.height, px, py, axis, true)
	dim := rl.Color{base.r, base.g, base.b, 130}
	for i in 1 ..< n {
		cx := ox + (f32(pts[i].x) + 0.5) * scale
		cy := oy + (f32(pts[i].y) + 0.5) * scale
		canvas_brush_ring(cx, cy, rad, dim)
	}
}

// Placeholder hooks used by the image-brush and stamp slices; filled in by
// the following sections of this file.
img_brush_active :: proc(app: ^App) -> bool {
	return app.img_brush_on && app.img_brush_loaded && app.img_brush_img.rgba != nil
}

// --- Image brush ----------------------------------------------------------

img_brush_unload :: proc(app: ^App) {
	if app.img_brush_img.rgba != nil {
		delete(app.img_brush_img.rgba)
	}
	if app.img_brush_img.h16 != nil {
		delete(app.img_brush_img.h16)
	}
	app.img_brush_img = {}
	app.img_brush_loaded = false
	app.img_brush_on = false
}

img_brush_clear :: proc(app: ^App) {
	img_brush_unload(app)
	app.status = "image brush cleared"
	app.status_ok = true
}

img_brush_load :: proc(app: ^App) -> bool {
	path := strings.trim_space(app.img_brush_path)
	if len(path) == 0 {
		app.status = "image brush: type or browse a PNG path first"
		app.status_ok = false
		return false
	}
	img, ok := hm.load_image_rgba(path, 0, 0)
	if !ok || img.rgba == nil {
		app.status = strings.clone(fmt.tprintf("cannot load image brush: %s", path), context.allocator)
		app.status_ok = false
		return false
	}
	img_brush_unload(app)
	app.img_brush_img = img
	app.img_brush_loaded = true
	app.img_brush_on = true
	app.stamp_on = false
	if img.h16 != nil {
		app.status = strings.clone(fmt.tprintf("image brush loaded: %dx%d (h16 height)", img.width, img.height), context.allocator)
	} else {
		app.status = strings.clone(fmt.tprintf("image brush loaded: %dx%d (grey height / RGB colour)", img.width, img.height), context.allocator)
	}
	app.status_ok = true
	return true
}

img_brush_browse :: proc(app: ^App) {
	if sel, ok := browse_file("Load brush image", app.img_brush_path, false); ok {
		if len(app.img_brush_path) > 0 {
			delete(app.img_brush_path)
		}
		app.img_brush_path = sel
		app.img_brush_cursor = len(sel)
		_ = img_brush_load(app)
	} else if dialog_tool() == .None {
		app.status = "no system file picker available — type or paste the path"
		app.status_ok = false
	}
}

// img_brush_stamp applies the loaded image at (cx, cy) to the active tab's
// grid: Height = grayscale relief/flat height stamp; Colour File = RGB
// colour stamp. Deterministic; mirror-aware; callers already took the
// stroke undo snapshot and bump seq on release.
img_brush_stamp :: proc(app: ^App, cx, cy: int) {
	if !img_brush_active(app) {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	if app.paint_target == .Height {
		if app.hm_img.rgba == nil {
			return
		}
		sign := f32(1)
		absolute := false
		switch app.paint_mode {
		case .Lower:
			sign = -1
		case .Flat:
			absolute = true
		case .Raise, .Smudge, .Noise:
		}
		hm.image_brush_stamp_height(
			&app.hm_img,
			&app.img_brush_img,
			cx, cy, r,
			clamp(app.paint_strength, 0, 100),
			sign,
			absolute,
			app.mirror_on,
			app.mirror_axis,
		)
		return
	}
	if app.paint_target == .Colour && app.colour_source == .File {
		if app.cm_img.rgba == nil {
			return
		}
		hm.image_brush_stamp_colour(
			&app.cm_img,
			&app.img_brush_img,
			cx, cy, r,
			clamp(app.paint_strength, 0, 100),
			app.mirror_on,
			app.mirror_axis,
		)
	}
}

// draw_image_brush_overlay draws the exact footprint rectangle + brush
// ring at the cursor (and dim mirror ghosts) so the image stamp landing
// area and scale are visible at any zoom/pan.
draw_image_brush_overlay :: proc(
	img: ^hm.ImageRGBA,
	rect: Rect,
	v: hm.Canvas_View,
	src: ^hm.ImageRGBA,
	px, py, brush_size: int,
	mirror_on: bool,
	axis: hm.Mirror_Axis,
) {
	if img == nil || img.rgba == nil || src == nil || src.rgba == nil {
		return
	}
	scale, ox, oy := canvas_fit(img, rect, v)
	fw, fh := hm.image_brush_footprint(src.width, src.height, max(1, brush_size))
	if fw <= 0 || fh <= 0 {
		return
	}
	rad := f32(max(1, brush_size)) * scale
	if rad < 3 {
		rad = 3
	}
	pts, np := hm.mirror_orbit(img.width, img.height, px, py, axis, mirror_on)
	for k in 0 ..< np {
		col := col_accent_hover
		if k > 0 {
			col = rl.Color{col_accent_hover.r, col_accent_hover.g, col_accent_hover.b, 130}
		}
		cx := ox + (f32(pts[k].x) + 0.5) * scale
		cy := oy + (f32(pts[k].y) + 0.5) * scale
		canvas_brush_ring(cx, cy, rad, col)
		rx := ox + f32(pts[k].x - fw / 2) * scale
		ry := oy + f32(pts[k].y - fh / 2) * scale
		rw := f32(fw) * scale
		rh := f32(fh) * scale
		if rw < 2 {
			rw = 2
		}
		if rh < 2 {
			rh = 2
		}
		rl.DrawRectangleLines(c.int(math.floor(rx)), c.int(math.floor(ry)), c.int(math.ceil(rw)), c.int(math.ceil(rh)), col)
	}
}

// draw_image_brush_row draws the typed path box + native browse + Load /
// Clear / Img ON-OFF controls shared by the Height and Colour File tabs.
// The Size slider doubles as the footprint size (ring + rectangle follow).
draw_image_brush_row :: proc(ui: ^UI, app: ^App, r: Rect, y: int) -> int {
	avail := r.w - 16
	browse_w := 28
	load_w := 46
	clear_w := 50
	toggle_w := 86
	gap := 4
	path_w := max(60, avail - browse_w - load_w - clear_w - toggle_w - 4 * gap)
	x := r.x + 8
	_ = text_box(ui, ID_IMG_BRUSH_PATH, Rect{x = x, y = y, w = path_w, h = 24}, &app.img_brush_path, &app.img_brush_cursor,
		tip = "PNG image path for the image brush/stamp (type or browse).")
	x += path_w + gap
	if button(ui, Rect{x = x, y = y, w = browse_w, h = 24}, "...", col_field_bg, col_text,
		tip = "Browse for an image to use as the brush/stamp.") {
		img_brush_browse(app)
	}
	x += browse_w + gap
	if button(ui, Rect{x = x, y = y, w = load_w, h = 24}, "Load", col_field_bg, col_text,
		tip = "Load the brush image from the path.") {
		_ = img_brush_load(app)
	}
	x += load_w + gap
	if button(ui, Rect{x = x, y = y, w = clear_w, h = 24}, "Clear", col_field_bg, col_text,
		tip = "Unload the image brush and return to painting.") {
		img_brush_clear(app)
	}
	x += clear_w + gap
	on := img_brush_active(app)
	label := "Img: ON" if on else "Img: OFF"
	bg := col_accent if on else col_field_bg
	fg := col_white if on else col_text_dim
	if button(ui, Rect{x = x, y = y, w = toggle_w, h = 24}, label, bg, fg,
		tip = "Toggle the loaded image as the active brush/stamp (Size = footprint).") {
		if app.img_brush_loaded && app.img_brush_img.rgba != nil {
			app.img_brush_on = !app.img_brush_on
			if app.img_brush_on {
				app.stamp_on = false
			}
		} else {
			_ = img_brush_load(app)
		}
	}
	return y + 30
}

// --- Terrain brush stamps -------------------------------------------------

// draw_stamp_row draws the stamp shape picker for the Height tab:
// Off / Crater / Ridge / Cliff / Plateau / Arch. Selecting a shape arms
// stamp mode and turns the image brush off (one active shape tool).
draw_stamp_row :: proc(ui: ^UI, app: ^App, r: Rect, y: int) -> int {
	names := [6]string{"Off", "Crater", "Ridge", "Cliff", "Plateau", "Arch"}
	stamp_tips := [6]string{
		"Brush mode: turn terrain stamps off.",
		"Crater stamp: rimmed depression inside the brush radius.",
		"Ridge stamp: raised horizontal ridge along X.",
		"Cliff stamp: vertical escarpment (left lowered, right raised).",
		"Plateau stamp: flat-topped raised plateau.",
		"Arch stamp: four small islands inside the brush radius.",
	}
	bw := (r.w - 16 - 20) / 6
	for i in 0 ..< 6 {
		b := Rect{x = r.x + 8 + i * (bw + 4), y = y, w = bw, h = 24}
		on := false
		if i == 0 {
			on = !app.stamp_on
		} else {
			on = app.stamp_on && app.stamp_shape == hm.Stamp_Shape(i - 1)
		}
		bg := col_accent if on else col_field_bg
		fg := col_white if on else col_text_dim
		if button(ui, b, names[i], bg, fg, tip = stamp_tips[i]) {
			if i == 0 {
				app.stamp_on = false
			} else {
				app.stamp_on = true
				app.stamp_shape = hm.Stamp_Shape(i - 1)
				app.img_brush_on = false
			}
		}
	}
	return y + 30
}

// height_stamp_at applies the active terrain stamp once at (px, py).
// Deterministic formula from utils/stamp_shapes.odin; mirror-aware;
// stroke undo/seq/status are handled by paint_handle.
height_stamp_at :: proc(app: ^App, px, py: int) {
	if app.hm_img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	str := clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)
	hm.stamp_apply_height(
		&app.hm_img,
		app.stamp_shape,
		px, py, r, str,
		app.mirror_on,
		app.mirror_axis,
	)
}
