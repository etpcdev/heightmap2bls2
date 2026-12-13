package utils

import "core:math"

// Canvas view: the pure screen<->image mapping behind the editor canvases
// (Height terrain, Colour tab File grid, Colour tab Biome layer). View
// state only — zoom/pan never read or write a grid, never influence
// generation, and never round-trip through presets (the GUI keeps them
// session-local, like brush settings).
//
// The mapping is one uniform scale plus a letterboxed origin, exactly like
// preview_fit, with zoom multiplying the fit scale and pan offsetting it.
// Every canvas consumer (painter, stroke handler, brush ring, selection
// overlay + drag) resolves through this module, so they all name the same
// image pixel at any zoom.

// Canvas_View is one canvas's zoom + pan. zoom 1 = the image fitted
// (letterboxed) inside the pane; pan is a screen-pixel offset from that
// centred position. Normalise with canvas_view_clamped (a zero value reads
// as fit because the zoom is clamped to >= CANVAS_ZOOM_MIN).
Canvas_View :: struct {
	zoom:  f32,
	pan_x: f32,
	pan_y: f32,
}

CANVAS_ZOOM_MIN   :: f32(1.0) // fit — the image is never smaller than that
CANVAS_ZOOM_MAX   :: f32(24.0) // ~2.4 screen px per image px on a 4033 map
CANVAS_ZOOM_STEP  :: f32(1.25) // button step (- / +)
CANVAS_WHEEL_STEP :: f32(1.15) // per wheel notch (shift+wheel)

// Canvas_Fit is the resolved mapping for one frame:
//   screen = origin + image_px * scale
Canvas_Fit :: struct {
	scale: f32,
	ox:    f32,
	oy:    f32,
}

// canvas_view_reset is the fit view (zoom 1, no pan). Stored explicitly
// (not a zero value) so zoom readouts show 100% rather than 0%.
canvas_view_reset :: proc() -> Canvas_View {
	return Canvas_View{zoom = CANVAS_ZOOM_MIN}
}

// canvas_view_zoom is the effective (clamped) zoom factor.
canvas_view_zoom :: proc(v: Canvas_View) -> f32 {
	return clamp(v.zoom, CANVAS_ZOOM_MIN, CANVAS_ZOOM_MAX)
}

// canvas_view_fit resolves the image->screen mapping for an img_w x img_h
// image drawn inside the pane (px, py, pw, ph) with view v.
canvas_view_fit :: proc(img_w, img_h, px, py, pw, ph: int, v: Canvas_View) -> Canvas_Fit {
	if img_w <= 0 || img_h <= 0 || pw <= 0 || ph <= 0 {
		return Canvas_Fit{scale = 1}
	}
	fit := math.min(f32(pw) / f32(img_w), f32(ph) / f32(img_h))
	s := fit * canvas_view_zoom(v)
	return Canvas_Fit {
		scale = s,
		ox = f32(px) + (f32(pw) - f32(img_w) * s) / 2 + v.pan_x,
		oy = f32(py) + (f32(ph) - f32(img_h) * s) / 2 + v.pan_y,
	}
}

// canvas_fit_screen maps continuous image coords (pixel units, so
// (x + 0.5, y + 0.5) is the centre of pixel x, y) to screen coords.
canvas_fit_screen :: proc(f: Canvas_Fit, ix, iy: f32) -> (sx, sy: f32) {
	return f.ox + ix * f.scale, f.oy + iy * f.scale
}

// canvas_fit_pixel maps a screen point to the image pixel containing it
// (floor, top-left origin). ok is false outside the image bounds.
canvas_fit_pixel :: proc(f: Canvas_Fit, img_w, img_h: int, sx, sy: f32) -> (px, py: int, ok: bool) {
	if f.scale <= 0 || img_w <= 0 || img_h <= 0 {
		return 0, 0, false
	}
	px = int(math.floor((sx - f.ox) / f.scale))
	py = int(math.floor((sy - f.oy) / f.scale))
	return px, py, px >= 0 && py >= 0 && px < img_w && py < img_h
}

// canvas_view_clamped normalises zoom and pulls pan back so the image can
// never leave the pane: a zoomed axis keeps the pane fully covered (pan
// limited to one image-width minus the pane), an axis that still fits is
// centred (pan 0). This is what makes edge pixels reachable at any zoom.
canvas_view_clamped :: proc(img_w, img_h, pw, ph: int, v: Canvas_View) -> Canvas_View {
	out := v
	out.zoom = canvas_view_zoom(v)
	if img_w <= 0 || img_h <= 0 || pw <= 0 || ph <= 0 {
		out.pan_x = 0
		out.pan_y = 0
		return out
	}
	fit := math.min(f32(pw) / f32(img_w), f32(ph) / f32(img_h))
	s := fit * out.zoom
	iw := f32(img_w) * s
	ih := f32(img_h) * s
	if iw <= f32(pw) {
		out.pan_x = 0
	} else {
		lim := (iw - f32(pw)) / 2
		out.pan_x = clamp(out.pan_x, -lim, lim)
	}
	if ih <= f32(ph) {
		out.pan_y = 0
	} else {
		lim := (ih - f32(ph)) / 2
		out.pan_y = clamp(out.pan_y, -lim, lim)
	}
	return out
}

// canvas_view_zoom_at sets the zoom factor while keeping the image point
// currently under screen (mx, my) pinned there (cursor-anchored zoom). Pan
// is clamped afterwards, so zooming out to fit re-centres; zooming in holds
// the anchor unless the image hits a pane edge.
canvas_view_zoom_at :: proc(
	img_w, img_h, px, py, pw, ph: int,
	v: Canvas_View,
	mx, my, zoom: f32,
) -> Canvas_View {
	old := canvas_view_fit(img_w, img_h, px, py, pw, ph, v)
	next := v
	next.zoom = zoom
	if old.scale <= 0 {
		return canvas_view_clamped(img_w, img_h, pw, ph, next)
	}
	cur := canvas_view_fit(img_w, img_h, px, py, pw, ph, next)
	// Image point under the cursor in the old mapping, re-pinned in the
	// new one by solving origin_new = m - point * scale_new for the pan.
	ix := (mx - old.ox) / old.scale
	iy := (my - old.oy) / old.scale
	next.pan_x += mx - (cur.ox + ix * cur.scale)
	next.pan_y += my - (cur.oy + iy * cur.scale)
	return canvas_view_clamped(img_w, img_h, pw, ph, next)
}
