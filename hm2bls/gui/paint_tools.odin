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

ID_IMG_BRUSH_PATH :: 50

// draw_mirror_row draws the shared symmetry toggle + axis choice. Returns
// the y below the row. Default-off: off keeps the old stroke path intact.
draw_mirror_row :: proc(ui: ^UI, app: ^App, r: Rect, y: int) -> int {
	checkbox(ui, Rect{x = r.x + 8, y = y + 4, w = 92, h = 16}, "Mirror", &app.mirror_on)
	axis_names := [3]string{"Vertical", "Horizontal", "Both"}
	ax0 := r.x + 104
	total := r.x + r.w - 8 - ax0
	bw := (total - 8) / 3
	for i in 0 ..< 3 {
		b := Rect{x = ax0 + i * (bw + 4), y = y, w = bw, h = 24}
		on := app.mirror_on && app.mirror_axis == hm.Mirror_Axis(i)
		bg := col_accent if on else col_field_bg
		fg := col_white if on else col_text_dim
		if button(ui, b, axis_names[i], bg, fg) {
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
