package gui

import "core:c"
import "core:fmt"
import "core:math"
import "core:strings"
import rl "vendor:raylib"
import hm "../utils"

// Minimal Caves tab for the ModTer Full cave/arch slice.
//
// The authored layer is a list of pure hm.Cave_Op primitives (see
// utils/caves.odin): Carve paints tunnel segments (flat or stepped-arch
// cross-section), Portal lowers the terrain surface to the floor height at
// the cursor, Ring places an arch-ring portal frame on portal-cleared
// ground. Ops are stored in normalised map coordinates so Generate and the
// preview mirror/prepare them exactly like the height grid. The layer is
// session state (like the painted height/colour grids, not a Settings field)
// and is only consumed when preset == ModTerFull and Enable is on; off or
// any other preset keeps the classic output byte-identical.

ID_CAVE_FLOOR :: 60
ID_CAVE_CEIL  :: 61

Cave_Tool :: enum {
	Carve,
	Portal,
	Arch_Ring,
}

CAVE_UNDO_DEPTH :: 30

cave_source_px_to_studs :: proc(app: ^App, px: f32) -> f32 {
	if app.hm_img.width <= 0 {
		return px * 4.0
	}
	tw := app.target_w if app.target_w > 0 else app.hm_img.width
	return px * (f32(tw) * 4.0 / f32(app.hm_img.width))
}

cave_studs_to_source_px :: proc(app: ^App, studs: f32) -> f32 {
	if app.hm_img.width <= 0 {
		return studs / 4.0
	}
	tw := app.target_w if app.target_w > 0 else app.hm_img.width
	return studs * f32(app.hm_img.width) / (f32(tw) * 4.0)
}

cave_clone_ops :: proc(ops: []hm.Cave_Op) -> []hm.Cave_Op {
	if len(ops) == 0 {
		return nil
	}
	out := make([]hm.Cave_Op, len(ops))
	copy(out, ops)
	return out
}

cave_clear_ops_only :: proc(app: ^App) {
	clear(&app.cave_ops)
}

cave_clear_all :: proc(app: ^App) {
	clear(&app.cave_ops)
	for s in app.cave_undo {
		if s != nil {
			delete(s)
		}
	}
	clear(&app.cave_undo)
	for s in app.cave_redo {
		if s != nil {
			delete(s)
		}
	}
	clear(&app.cave_redo)
	app.cave_seq = 0
	app.cave_painting = false
	app.cave_last_ok = false
}

cave_free :: proc(app: ^App) {
	cave_clear_all(app)
	delete(app.cave_undo)
	delete(app.cave_redo)
	delete(app.cave_ops)
}

cave_push_undo :: proc(app: ^App) {
	if len(app.cave_undo) >= CAVE_UNDO_DEPTH {
		old := app.cave_undo[0]
		ordered_remove(&app.cave_undo, 0)
		if old != nil {
			delete(old)
		}
	}
	append(&app.cave_undo, cave_clone_ops(app.cave_ops[:]))
	for s in app.cave_redo {
		if s != nil {
			delete(s)
		}
	}
	clear(&app.cave_redo)
}

cave_undo_op :: proc(app: ^App) -> bool {
	if len(app.cave_undo) == 0 {
		return false
	}
	append(&app.cave_redo, cave_clone_ops(app.cave_ops[:]))
	snap := pop(&app.cave_undo)
	cave_clear_ops_only(app)
	if snap != nil {
		for op in snap {
			append(&app.cave_ops, op)
		}
		delete(snap)
	}
	app.cave_seq += 1
	app.cave_painting = false
	return true
}

cave_redo_op :: proc(app: ^App) -> bool {
	if len(app.cave_redo) == 0 {
		return false
	}
	append(&app.cave_undo, cave_clone_ops(app.cave_ops[:]))
	snap := pop(&app.cave_redo)
	cave_clear_ops_only(app)
	if snap != nil {
		for op in snap {
			append(&app.cave_ops, op)
		}
		delete(snap)
	}
	app.cave_seq += 1
	app.cave_painting = false
	return true
}

cave_make_op :: proc(
	app: ^App,
	x0, y0, x1, y1: int,
) -> hm.Cave_Op {
	if app.hm_img.width <= 0 || app.hm_img.height <= 0 {
		return {}
	}
	w, h := f32(app.hm_img.width), f32(app.hm_img.height)
	u0 := (f32(x0) + 0.5) / w
	v0 := (f32(y0) + 0.5) / h
	u1 := (f32(x1) + 0.5) / w
	v1 := (f32(y1) + 0.5) / h
	rad_px := f32(max(app.paint_size, 1))
	radius_studs := cave_source_px_to_studs(app, rad_px)
	floor := max(0, (app.cave_floor / hm.CAVE_QUANT) * hm.CAVE_QUANT)
	ceil := max(floor + hm.CAVE_QUANT, ((app.cave_ceil + hm.CAVE_QUANT - 1) / hm.CAVE_QUANT) * hm.CAVE_QUANT)
	switch app.cave_tool {
	case .Carve:
		return hm.Cave_Op{
			kind = .Tunnel,
			x0 = u0,
			y0 = v0,
			x1 = u1,
			y1 = v1,
			radius = radius_studs,
			floor = floor,
			ceil = ceil,
			arch = app.cave_arch,
		}
	case .Portal:
		return hm.Cave_Op{
			kind = .Portal,
			x0 = u0,
			y0 = v0,
			x1 = u0,
			y1 = v0,
			radius = radius_studs,
			floor = floor,
		}
	case .Arch_Ring:
		return hm.Cave_Op{
			kind = .Arch_Ring,
			x0 = u0,
			y0 = v0,
			x1 = u0,
			y1 = v0,
			radius = radius_studs,
			floor = floor,
			ceil = ceil,
		}
	}
	return {}
}

cave_changed :: proc(app: ^App) {
	app.cave_seq += 1
}

cave_add_click :: proc(app: ^App, px, py: int) {
	append(&app.cave_ops, cave_make_op(app, px, py, px, py))
	cave_changed(app)
}

cave_add_drag :: proc(app: ^App, lx, ly, px, py: int) {
	if app.cave_tool == .Carve {
		append(&app.cave_ops, cave_make_op(app, lx, ly, px, py))
		cave_changed(app)
		return
	}
	step := max(1, app.paint_size / 2)
	dx, dy := px - lx, py - ly
	dist := math.sqrt(f64(dx * dx + dy * dy))
	n := max(1, int(dist / f64(step)))
	for i in 1 ..= n {
		t := f64(i) / f64(n)
		x := lx + int(math.round(f64(dx) * t))
		y := ly + int(math.round(f64(dy) * t))
		append(&app.cave_ops, cave_make_op(app, x, y, x, y))
	}
	cave_changed(app)
}

// cave_handle paints/places cave ops on the heightmap canvas (Caves tab).
cave_handle :: proc(ui: ^UI, app: ^App, r: Rect) {
	if app.hm_img.rgba == nil {
		return
	}
	px, py, on_img := canvas_px_at(&app.hm_img, r, app.cv_hm, ui.mouse_pos.x, ui.mouse_pos.y)
	valid := on_img && point_in(ui.mouse_pos, paint_canvas_inner(r))
	if ui.mouse_clicked && valid {
		if app.gen_busy {
			app.status = "generation running (Cancel first)"
			app.status_ok = false
			return
		}
		if !app.cave_on {
			app.cave_on = true
			cave_changed(app)
		}
		if app.preset != .ModTerFull {
			app.status = "caves are ModTer Full only - switch preset to Full"
			app.status_ok = false
		}
		cave_push_undo(app)
		app.cave_painting = true
		app.cave_last_x = px
		app.cave_last_y = py
		app.cave_last_ok = true
		cave_add_click(app, px, py)
	} else if ui.mouse_down && app.cave_painting && valid {
		lx, ly := app.cave_last_x, app.cave_last_y
		if app.cave_last_ok && (px != lx || py != ly) {
			cave_add_drag(app, lx, ly, px, py)
			app.cave_last_x = px
			app.cave_last_y = py
			app.cave_last_ok = true
		} else if !app.cave_last_ok {
			cave_add_click(app, px, py)
			app.cave_last_x = px
			app.cave_last_y = py
			app.cave_last_ok = true
		}
	} else if ui.mouse_down && app.cave_painting && !valid {
		app.cave_last_ok = false
	}
	if !ui.mouse_down && app.cave_painting {
		app.cave_painting = false
		app.status = "cave layer edited - Generate/preview uses it when enabled"
		app.status_ok = true
	}
}

cave_overlay :: proc(app: ^App, r: Rect) {
	if app.hm_img.rgba == nil || len(app.cave_ops) == 0 {
		return
	}
	scale, ox, oy := canvas_fit(&app.hm_img, r, app.cv_hm)
	img_w, img_h := f32(app.hm_img.width), f32(app.hm_img.height)
	for op in app.cave_ops {
		sx := ox + op.x0 * img_w * scale
		sy := oy + op.y0 * img_h * scale
		ex := ox + op.x1 * img_w * scale
		ey := oy + op.y1 * img_h * scale
		rp := cave_studs_to_source_px(app, op.radius) * scale
		switch op.kind {
		case .Tunnel:
			rl.DrawLineEx(rl.Vector2{sx, sy}, rl.Vector2{ex, ey}, 2, col_accent)
			rl.DrawCircleLines(c.int(sx), c.int(sy), rp, col_accent)
			if ex != sx || ey != sy {
				rl.DrawCircleLines(c.int(ex), c.int(ey), rp, col_accent)
			}
		case .Portal:
			rl.DrawCircleLines(c.int(sx), c.int(sy), rp, col_warn)
		case .Arch_Ring:
			rl.DrawCircleLines(c.int(sx), c.int(sy), rp, col_white)
			outer := rp + cave_studs_to_source_px(app, f32(hm.modter_gran_valid(app.modter_gran))) * scale
			rl.DrawCircleLines(c.int(sx), c.int(sy), outer, col_white)
		}
	}
}

cave_cursor_overlay :: proc(ui: ^UI, app: ^App, r: Rect) {
	if app.hm_img.rgba == nil || !app.cave_on {
		return
	}
	px, py, ok := canvas_px_at(&app.hm_img, r, app.cv_hm, ui.mouse_pos.x, ui.mouse_pos.y)
	if !ok || !point_in(ui.mouse_pos, paint_canvas_inner(r)) {
		return
	}
	scale, ox, oy := canvas_fit(&app.hm_img, r, app.cv_hm)
	cx := ox + (f32(px) + 0.5) * scale
	cy := oy + (f32(py) + 0.5) * scale
	rad := f32(max(1, app.paint_size)) * scale
	if rad < 3 {
		rad = 3
	}
	canvas_brush_ring(cx, cy, rad, col_accent)
}

caves_tab :: proc(ui: ^UI, app: ^App, r: Rect, y0: int) {
	y := y0
	checkbox(ui, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 20}, "Enable caves (ModTer Full only)", &app.cave_on)
	y += 26
	// tool row
	tool_names := [3]string{"Carve", "Portal", "Ring"}
	tool_w := (r.w - 16 - 8) / 3
	for i in 0 ..< 3 {
		b := Rect{x = r.x + 8 + i * (tool_w + 4), y = y, w = tool_w, h = 24}
		bg := col_accent if app.cave_tool == Cave_Tool(i) else col_field_bg
		fg := col_white if app.cave_tool == Cave_Tool(i) else col_text_dim
		if button(ui, b, tool_names[i], bg, fg) {
			app.cave_tool = Cave_Tool(i)
		}
	}
	y += 30
	checkbox(ui, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 20}, "Arch profile (stepped ceiling)", &app.cave_arch)
	y += 26
	paint_slider_row(ui, "Size", &app.paint_size, ID_PAINT_SIZE, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	y += 30
	paint_slider_row(ui, "Floor", &app.cave_floor, ID_CAVE_FLOOR, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, 0, 1000, 48)
	y += 30
	paint_slider_row(ui, "Ceil", &app.cave_ceil, ID_CAVE_CEIL, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, 10, 1000, 48)
	y += 30
	if button(ui, Rect{x = r.x + 8, y = y, w = 80, h = 24}, "Undo", col_field_bg, col_text) {
		if !cave_undo_op(app) {
			app.status = "nothing to undo"
			app.status_ok = false
		}
	}
	if button(ui, Rect{x = r.x + 92, y = y, w = 80, h = 24}, "Redo", col_field_bg, col_text) {
		if !cave_redo_op(app) {
			app.status = "nothing to redo"
			app.status_ok = false
		}
	}
	if button(ui, Rect{x = r.x + 176, y = y, w = 80, h = 24}, "Clear", col_field_bg, col_text) {
		if len(app.cave_ops) > 0 {
			cave_push_undo(app)
			cave_clear_ops_only(app)
			cave_changed(app)
			app.status = "cave layer cleared"
			app.status_ok = true
		}
	}
	y += 30
	draw_label(
		fmt.tprintf("ops %d · floor %d · ceil %d · Full only", len(app.cave_ops), app.cave_floor, app.cave_ceil),
		r.x + 8,
		y,
		col_text_dim,
	)
	y += 20
	if app.preset != .ModTerFull {
		draw_label("preset is not ModTer Full - layer ignored", r.x + 8, y, col_warn)
		y += 18
	} else if !app.cave_on {
		draw_label("enable + drag on canvas to carve", r.x + 8, y, col_text_dim)
		y += 18
	} else {
		draw_label("drag: carve/place · wheel: size", r.x + 8, y, col_text_dim)
		y += 18
	}
	canvas := Rect{x = r.x + 8, y = y, w = r.w - 16, h = r.y + r.h - 8 - y}
	if canvas.h < 100 {
		return
	}
	canvas_nav_handle(ui, app, .Height, canvas)
	paint_canvas(app, canvas)
	cave_overlay(app, canvas)
	cave_handle(ui, app, canvas)
	if !app.cave_on {
		// Clear status hint colour only; still allow overlay view.
	}
	cave_cursor_overlay(ui, app, canvas)
}
