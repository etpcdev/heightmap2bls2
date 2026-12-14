package gui

// Canvas view glue: per-canvas zoom/pan state, the shared view controls
// (zoom buttons + heightmap overlay opacity) and the translucent heightmap
// overlay drawn on the colour canvases.
//
// The mapping math is pure and lives in utils/canvas_view.odin; this file
// only binds it to App state, the canvas rects and raylib drawing. Every
// canvas consumer (painter, stroke handler, brush ring, selection overlay
// and drag) resolves through canvas_fit, so they all name the same image
// pixel at any zoom — strokes land exactly under the cursor.
//
// Zoom/pan are session-local view state: they are never written to presets
// and never touch a grid (generation output is unaffected).

import "core:c"
import "core:fmt"
import rl "vendor:raylib"
import hm "../utils"

// Canvas_Slot names the three editor canvases that own a view.
Canvas_Slot :: enum {
	Height, // Height tab terrain canvas (paint_canvas)
	Colour_File, // Colour tab File grid canvas (biome_canvas, brush-painted)
	Colour_Biome, // Colour tab Biome layer canvas (bm_canvas, view/selection)
}

// ID_CANVAS_OVERLAY is the heightmap-overlay opacity slider's widget id
// (unique across the panel; see the ID_* table in paint.odin).
ID_CANVAS_OVERLAY :: 29

// Canvas rects from the last frame, per slot. The shared zoom buttons are
// laid out above the canvas, so they anchor/clamp against the rect the
// canvas reported last frame (stable unless the window resizes mid-click).
_canvas_rect:       [3]Rect
_canvas_rect_valid: [3]bool
_canvas_pan_slot:   int = -1 // slot currently middle-drag panning (-1 = none)

canvas_slot_img :: proc(app: ^App, s: Canvas_Slot) -> ^hm.ImageRGBA {
	switch s {
	case .Height:
		return &app.hm_img
	case .Colour_File:
		return &app.cm_img
	case .Colour_Biome:
		return &app.bm_img
	}
	return &app.hm_img
}

canvas_slot_view :: proc(app: ^App, s: Canvas_Slot) -> ^hm.Canvas_View {
	switch s {
	case .Height:
		return &app.cv_hm
	case .Colour_File:
		return &app.cv_cm
	case .Colour_Biome:
		return &app.cv_bm
	}
	return &app.cv_hm
}

// canvas_slot_active is the slot a shared Colour-tab control drives: the
// grid the source radio currently shows.
canvas_slot_active :: proc(app: ^App) -> Canvas_Slot {
	if app.colour_source == .Biome {
		return .Colour_Biome
	}
	return .Colour_File
}

// canvas_fit resolves an image's screen mapping inside a canvas rect.
// Drop-in for preview_fit at canvas call sites (preview slots keep
// preview_fit: they are not zoomable).
canvas_fit :: proc(img: ^hm.ImageRGBA, r: Rect, v: hm.Canvas_View) -> (scale, ox, oy: f32) {
	inner := paint_canvas_inner(r)
	f := hm.canvas_view_fit(img.width, img.height, inner.x, inner.y, inner.w, inner.h, v)
	return f.scale, f.ox, f.oy
}

// canvas_px_at maps a screen point to the image pixel under it for a
// canvas rect + view (ok false outside the image). Stroke handlers, the
// brush ring and the selection drag all use this one mapping.
canvas_px_at :: proc(img: ^hm.ImageRGBA, r: Rect, v: hm.Canvas_View, mx, my: f32) -> (px, py: int, ok: bool) {
	inner := paint_canvas_inner(r)
	f := hm.canvas_view_fit(img.width, img.height, inner.x, inner.y, inner.w, inner.h, v)
	return hm.canvas_fit_pixel(f, img.width, img.height, mx, my)
}

// canvas_begin normalises/clamps the slot's view for a canvas rect of this
// frame and records the rect for the shared zoom buttons. Call first thing
// in every canvas painter.
canvas_begin :: proc(app: ^App, s: Canvas_Slot, r: Rect) {
	_canvas_rect[int(s)] = r
	_canvas_rect_valid[int(s)] = true
	img := canvas_slot_img(app, s)
	v := canvas_slot_view(app, s)
	if img.width <= 0 || img.height <= 0 || img.rgba == nil {
		v^ = hm.canvas_view_reset()
		return
	}
	inner := paint_canvas_inner(r)
	v^ = hm.canvas_view_clamped(img.width, img.height, inner.w, inner.h, v^)
}

// canvas_clip scopes drawing to the pane so a zoomed image (and every
// overlay riding on it) cannot spill onto neighbouring widgets.
canvas_clip :: proc(r: Rect) {
	inner := paint_canvas_inner(r)
	rl.BeginScissorMode(c.int(inner.x), c.int(inner.y), c.int(inner.w), c.int(inner.h))
}

canvas_clip_end :: proc() {
	rl.EndScissorMode()
}

// canvas_zoom_step zooms the slot's canvas by `factor`, anchored at the
// cursor when it hovers that canvas (else the pane centre), so the pixel
// under the cursor stays put.
canvas_zoom_step :: proc(ui: ^UI, app: ^App, s: Canvas_Slot, factor: f32) {
	if !_canvas_rect_valid[int(s)] {
		return
	}
	r := _canvas_rect[int(s)]
	img := canvas_slot_img(app, s)
	v := canvas_slot_view(app, s)
	if img.rgba == nil || img.width <= 0 || img.height <= 0 {
		return
	}
	inner := paint_canvas_inner(r)
	mx := f32(inner.x) + f32(inner.w) / 2
	my := f32(inner.y) + f32(inner.h) / 2
	if point_in(ui.mouse_pos, inner) {
		mx = ui.mouse_pos.x
		my = ui.mouse_pos.y
	}
	z := hm.canvas_view_zoom(v^) * factor
	v^ = hm.canvas_view_zoom_at(img.width, img.height, inner.x, inner.y, inner.w, inner.h, v^, mx, my, z)
}

// canvas_zoom_reset returns the canvas to the fitted view.
canvas_zoom_reset :: proc(app: ^App, s: Canvas_Slot) {
	v := canvas_slot_view(app, s)
	v^ = hm.canvas_view_reset()
}

// canvas_nav_handle consumes canvas navigation input for one canvas:
// shift+wheel zooms at the cursor, middle-drag pans. The plain wheel
// (brush size) and ctrl+wheel (strength) stay with the stroke handlers;
// both read the same per-frame wheel value, so a shift-held notch is simply
// skipped there. Call before painting so a zoom lands on the same frame the
// stroke does.
canvas_nav_handle :: proc(ui: ^UI, app: ^App, s: Canvas_Slot, r: Rect) {
	img := canvas_slot_img(app, s)
	v := canvas_slot_view(app, s)
	if img.rgba == nil || img.width <= 0 || img.height <= 0 {
		return
	}
	inner := paint_canvas_inner(r)
	hover := point_in(ui.mouse_pos, r)
	if hover {
		if w := rl.GetMouseWheelMove(); w != 0 {
			if rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT) {
				factor := hm.CANVAS_WHEEL_STEP if w > 0 else 1 / hm.CANVAS_WHEEL_STEP
				z := hm.canvas_view_zoom(v^) * factor
				v^ = hm.canvas_view_zoom_at(img.width, img.height, inner.x, inner.y, inner.w, inner.h, v^, ui.mouse_pos.x, ui.mouse_pos.y, z)
			}
		}
	}
	if hover && rl.IsMouseButtonPressed(.MIDDLE) {
		_canvas_pan_slot = int(s)
	}
	if _canvas_pan_slot == int(s) {
		if rl.IsMouseButtonDown(.MIDDLE) {
			d := rl.GetMouseDelta()
			v.pan_x += d.x
			v.pan_y += d.y
			v^ = hm.canvas_view_clamped(img.width, img.height, inner.w, inner.h, v^)
		} else {
			_canvas_pan_slot = -1
		}
	}
}

// canvas_zoom_row draws the zoom controls (- / + / Fit + readout) for one
// canvas and returns the y below the row. Shared by the Height tab and both
// Colour canvases.
canvas_zoom_row :: proc(ui: ^UI, app: ^App, r: Rect, y: int, s: Canvas_Slot) -> int {
	draw_label("Zoom", r.x + 8, y + 4, col_text_dim)
	bx := r.x + 48
	if button(ui, Rect{x = bx, y = y, w = 26, h = 24}, "-", col_field_bg, col_text,
		tip = "Zoom out (Shift+wheel over the canvas zooms at the cursor).") {
		canvas_zoom_step(ui, app, s, 1 / hm.CANVAS_ZOOM_STEP)
	}
	if button(ui, Rect{x = bx + 30, y = y, w = 26, h = 24}, "+", col_field_bg, col_text,
		tip = "Zoom in (Shift+wheel over the canvas zooms at the cursor).") {
		canvas_zoom_step(ui, app, s, hm.CANVAS_ZOOM_STEP)
	}
	if button(ui, Rect{x = bx + 60, y = y, w = 40, h = 24}, "Fit", col_field_bg, col_text,
		tip = "Fit the whole image back into the canvas.") {
		canvas_zoom_reset(app, s)
	}
	z := hm.canvas_view_zoom(canvas_slot_view(app, s)^)
	draw_label(fmt.tprintf("%d%%", int(z * 100 + 0.5)), bx + 106, y + 4, col_text if z > 1 else col_text_dim)
	draw_label("shift+wheel zoom - mmb pan", bx + 168, y + 4, col_text_dim)
	return y + 30
}

// canvas_overlay_row draws the heightmap-overlay opacity slider (0 = pure
// biome colours, 100 = the heightmap itself) and returns the y below.
canvas_overlay_row :: proc(ui: ^UI, app: ^App, r: Rect, y: int) -> int {
	paint_slider_row(ui, "Hmap", &app.hm_overlay, ID_CANVAS_OVERLAY,
		Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, 0, 100, 48,
		tip = "Heightmap overlay opacity on colour canvases (view only; 0 = pure colours).")
	return y + 30
}

// canvas_height_overlay draws the loaded heightmap as a translucent guide
// over a colour canvas. VIEW ONLY: neither grid is read or written, the
// texture is simply tinted. The heightmap texture is stretched onto the
// colour grid's fitted rect (the same full-cover resize Generate applies to
// both images), so the guide lines up with the biome colours at any zoom.
// Call inside canvas_clip.
canvas_height_overlay :: proc(app: ^App, g: ^hm.ImageRGBA, r: Rect, v: hm.Canvas_View) {
	if app.hm_overlay <= 0 || app.hm_tex.id == 0 || app.hm_img.rgba == nil {
		return
	}
	if g.rgba == nil || g.width <= 0 || g.height <= 0 {
		return
	}
	scale, ox, oy := canvas_fit(g, r, v)
	a := u8(clamp(app.hm_overlay * 255 / 100, 0, 255))
	src := rl.Rectangle{0, 0, f32(app.hm_img.width), f32(app.hm_img.height)}
	dst := rl.Rectangle{ox, oy, f32(g.width) * scale, f32(g.height) * scale}
	rl.DrawTexturePro(app.hm_tex, src, dst, rl.Vector2{0, 0}, 0, rl.Color{255, 255, 255, a})
}

// canvas_brush_ring draws the brush cursor at screen (cx, cy) with screen
// radius rad: a dark halo under the accent ring, so the cursor stays
// readable over the bright heightmap overlay.
canvas_brush_ring :: proc(cx, cy, rad: f32, color: rl.Color) {
	rl.DrawCircleLines(c.int(cx), c.int(cy), rad + 1, rl.Color{0, 0, 0, 150})
	rl.DrawCircleLines(c.int(cx), c.int(cy), rad, color)
	rl.DrawCircle(c.int(cx), c.int(cy), 2, color)
}
