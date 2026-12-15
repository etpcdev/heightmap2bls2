package gui

import "core:c"
import "core:fmt"
import "core:math"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import hm "../utils"

// Caves tab: ONE regular tube/carve brush, auto caves, and a 3D cave editor
// (orbit/pan/zoom, add/select/drag points on the terrain, X/Y/Z axis handles,
// elastic smoothing of the rest of the cave when any point is dragged).
//
// The authored layer is a list of pure hm.Cave_Point control points (normalised
// source-image x/y + floor z in plates). They convert through
// hm.cave_ops_from_points into the exact same deterministic Tunnel ops used
// by the pipeline, preview and CLI (preview == save). The layer is session
// state (not Settings), cleared on a new heightmap like other edited grids,
// and only consumed when preset == ModTerFull and Enable caves is on.

ID_CAVE_RADIUS     :: 80
ID_CAVE_CLEAR      :: 81
ID_CAVE_AUTO_COUNT :: 82
ID_CAVE_AUTO_DEPTH :: 83
ID_CAVE_AUTO_SEED  :: 84

CAVE_UNDO_DEPTH :: 30
CAVE_RADIUS_MIN :: 2
CAVE_RADIUS_MAX :: 64
CAVE_CLEAR_MIN  :: 10
CAVE_CLEAR_MAX  :: 200

Cave_Drag_Mode :: enum {
	None,
	Point, // move in view plane (X/Z); Shift = vertical Y
	Axis_X,
	Axis_Y,
	Axis_Z,
}

cave_clone_pts :: proc(pts: []hm.Cave_Point) -> []hm.Cave_Point {
	if len(pts) == 0 {
		return nil
	}
	out := make([]hm.Cave_Point, len(pts))
	copy(out, pts)
	return out
}

cave_pts_clear_only :: proc(app: ^App) {
	clear(&app.cave_pts)
	app.cave_sel = -1
}

cave_drag_base_free :: proc(app: ^App) {
	if app.cave_drag_base != nil {
		delete(app.cave_drag_base)
		app.cave_drag_base = nil
	}
	app.cave_drag_active = false
	app.cave_drag_mode = .None
}

cave_clear_all :: proc(app: ^App) {
	cave_pts_clear_only(app)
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
	cave_drag_base_free(app)
	app.cave_seq = 0
}

cave_free :: proc(app: ^App) {
	cave_clear_all(app)
	delete(app.cave_undo)
	delete(app.cave_redo)
	delete(app.cave_pts)
}

cave_push_undo :: proc(app: ^App) {
	if len(app.cave_undo) >= CAVE_UNDO_DEPTH {
		old := app.cave_undo[0]
		ordered_remove(&app.cave_undo, 0)
		if old != nil {
			delete(old)
		}
	}
	append(&app.cave_undo, cave_clone_pts(app.cave_pts[:]))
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
	append(&app.cave_redo, cave_clone_pts(app.cave_pts[:]))
	snap := pop(&app.cave_undo)
	cave_pts_clear_only(app)
	if snap != nil {
		for p in snap {
			append(&app.cave_pts, p)
		}
		delete(snap)
	}
	if app.cave_sel >= len(app.cave_pts) {
		app.cave_sel = len(app.cave_pts) - 1
	}
	app.cave_seq += 1
	cave_drag_base_free(app)
	return true
}

cave_redo_op :: proc(app: ^App) -> bool {
	if len(app.cave_redo) == 0 {
		return false
	}
	append(&app.cave_undo, cave_clone_pts(app.cave_pts[:]))
	snap := pop(&app.cave_redo)
	cave_pts_clear_only(app)
	if snap != nil {
		for p in snap {
			append(&app.cave_pts, p)
		}
		delete(snap)
	}
	if app.cave_sel >= len(app.cave_pts) {
		app.cave_sel = len(app.cave_pts) - 1
	}
	app.cave_seq += 1
	cave_drag_base_free(app)
	return true
}

cave_changed :: proc(app: ^App) {
	app.cave_seq += 1
}

// cave_snapshot_ops derives the deterministic Tunnel ops for the authored
// points (caller owns the returned slice; nil when no points).
cave_snapshot_ops :: proc(app: ^App) -> []hm.Cave_Op {
	if len(app.cave_pts) == 0 {
		return nil
	}
	return hm.cave_ops_from_points(app.cave_pts[:], f32(app.cave_radius), app.cave_clear)
}

cave_auto_cfg :: proc(app: ^App) -> hm.Cave_Auto {
	return hm.Cave_Auto{
		enabled = app.cave_auto,
		count = app.cave_auto_count,
		depth = app.cave_auto_depth,
		seed = u64(app.cave_auto_seed),
	}
}

// --- world mapping (matches the live 3D voxel preview) --------------------

cave_pv_valid :: proc(app: ^App) -> bool {
	return app.pv.heights != nil && app.pv.w > 0 && app.pv.h > 0 && app.pv.pitch > 0
}

cave_origin :: proc(app: ^App) -> (ox, oz, pitch: f32) {
	w, h := app.pv.w, app.pv.h
	pitch = app.pv.pitch
	ox = -f32(w) * 0.5 * pitch
	oz = -f32(h) * 0.5 * pitch
	return
}

cave_world_y :: proc(app: ^App, plates: int) -> f32 {
	return voxel_y(plates, app.step, hm.preset_is_modter(app.preset))
}

cave_world_pos :: proc(app: ^App, p: hm.Cave_Point) -> rl.Vector3 {
	ox, oz, pitch := cave_origin(app)
	colf := (1 - clamp(p.x, 0, 1)) * f32(app.pv.w)
	rowf := clamp(p.y, 0, 1) * f32(app.pv.h)
	return rl.Vector3{
		ox + colf * pitch,
		cave_world_y(app, int(math.round(f64(p.z)))),
		oz + rowf * pitch,
	}
}

cave_terrain_world_y :: proc(app: ^App, wx, wz: f32) -> (y: f32, ok: bool) {
	if !cave_pv_valid(app) {
		return 0, false
	}
	ox, oz, pitch := cave_origin(app)
	colf := (wx - ox) / pitch
	rowf := (wz - oz) / pitch
	if colf < 0 || colf >= f32(app.pv.w) || rowf < 0 || rowf >= f32(app.pv.h) {
		return 0, false
	}
	col := clamp(int(math.floor(f64(colf))), 0, app.pv.w - 1)
	row := clamp(int(math.floor(f64(rowf))), 0, app.pv.h - 1)
	plates := app.pv.heights[row*app.pv.w+col]
	return cave_world_y(app, plates), true
}

cave_terrain_plate_at :: proc(app: ^App, nx, ny: f32) -> (plate: int, ok: bool) {
	if !cave_pv_valid(app) {
		return 0, false
	}
	colf := (1 - clamp(nx, 0, 1)) * f32(app.pv.w)
	rowf := clamp(ny, 0, 1) * f32(app.pv.h)
	col := clamp(int(math.floor(f64(colf))), 0, app.pv.w - 1)
	row := clamp(int(math.floor(f64(rowf))), 0, app.pv.h - 1)
	return app.pv.heights[row*app.pv.w+col], true
}

cave_point_clamp :: proc(app: ^App, p: hm.Cave_Point) -> hm.Cave_Point {
	q := p
	q.x = clamp(q.x, 0, 1)
	q.y = clamp(q.y, 0, 1)
	gran := hm.modter_gran_valid(app.modter_gran)
	lift := hm.modter_gran_lift(gran)
	cover := hm.cave_cover_plates(gran)
	clear := max(hm.CAVE_MIN_CLEAR, (max(app.cave_clear, hm.CAVE_MIN_CLEAR) / hm.CAVE_QUANT) * hm.CAVE_QUANT)
	if plate, ok := cave_terrain_plate_at(app, q.x, q.y); ok {
		max_floor := plate - clear - cover
		max_floor = (max_floor / hm.CAVE_QUANT) * hm.CAVE_QUANT
		if max_floor < lift {
			max_floor = lift
		}
		q.z = clamp(q.z, f32(lift), f32(max_floor))
	} else {
		q.z = max(q.z, f32(lift))
	}
	return q
}

// --- camera + projection helpers ------------------------------------------

cave_camera :: proc(app: ^App) -> rl.Camera3D {
	cy, sy := math.cos(app.cave_cam_yaw), math.sin(app.cave_cam_yaw)
	cp := math.cos(app.cave_cam_pitch)
	pos := rl.Vector3{
		app.cave_cam_target.x + app.cave_cam_dist * cp * sy,
		app.cave_cam_target.y + app.cave_cam_dist * math.sin(app.cave_cam_pitch),
		app.cave_cam_target.z + app.cave_cam_dist * cp * cy,
	}
	return rl.Camera3D{
		position = pos,
		target = app.cave_cam_target,
		up = rl.Vector3{0, 1, 0},
		fovy = 45,
		projection = rl.CameraProjection.PERSPECTIVE,
	}
}

cave_view_basis :: proc(cam: rl.Camera3D) -> (pos, right, up, fwd: rl.Vector3) {
	pos = cam.position
	fwd = rl.Vector3Normalize(rl.Vector3Subtract(cam.target, cam.position))
	right = rl.Vector3Normalize(rl.Vector3CrossProduct(fwd, cam.up))
	up = rl.Vector3CrossProduct(right, fwd)
	return
}

cave_world_to_screen :: proc(cam: rl.Camera3D, inner: Rect, world: rl.Vector3) -> (sp: rl.Vector2, ok: bool) {
	pos, right, up, fwd := cave_view_basis(cam)
	rel := rl.Vector3Subtract(world, pos)
	vx := rl.Vector3DotProduct(rel, right)
	vy := rl.Vector3DotProduct(rel, up)
	vz := rl.Vector3DotProduct(rel, fwd)
	if vz <= 0.05 {
		return {}, false
	}
	aspect := f32(inner.w) / f32(max(inner.h, 1))
	f := f32(1.0 / math.tan(f64(cam.fovy) * 0.5 * math.RAD_PER_DEG))
	ndc_x := vx * f / aspect / vz
	ndc_y := vy * f / vz
	return rl.Vector2{
		f32(inner.x) + (ndc_x * 0.5 + 0.5) * f32(inner.w),
		f32(inner.y) + (1 - (ndc_y * 0.5 + 0.5)) * f32(inner.h),
	}, true
}

cave_mouse_ray :: proc(cam: rl.Camera3D, inner: Rect, mouse: rl.Vector2) -> (dir: rl.Vector3, ok: bool) {
	if inner.w <= 0 || inner.h <= 0 {
		return {}, false
	}
	pos, right, up, fwd := cave_view_basis(cam)
	u := (mouse.x - f32(inner.x)) / f32(inner.w) * 2 - 1
	v := 1 - (mouse.y - f32(inner.y)) / f32(inner.h) * 2
	aspect := f32(inner.w) / f32(max(inner.h, 1))
	tan := math.tan(f64(cam.fovy) * 0.5 * math.RAD_PER_DEG)
	d := rl.Vector3Add(fwd, rl.Vector3Scale(right, f32(f64(u) * f64(aspect) * tan)))
	d = rl.Vector3Add(d, rl.Vector3Scale(up, f32(f64(v) * tan)))
	return rl.Vector3Normalize(d), true
}

cave_pick_terrain :: proc(app: ^App, cam: rl.Camera3D, inner: Rect, mouse: rl.Vector2) -> (nx, ny: f32, ok: bool) {
	if !cave_pv_valid(app) {
		return 0, 0, false
	}
	dir, dok := cave_mouse_ray(cam, inner, mouse)
	if !dok {
		return 0, 0, false
	}
	ox, oz, pitch := cave_origin(app)
	min_x := ox
	max_x := ox + f32(app.pv.w) * pitch
	min_z := oz
	max_z := oz + f32(app.pv.h) * pitch
	max_t := app.cave_cam_dist * 4 + app.pv_span * 2 + 500
	step := max(app.pv_span / 384, 0.2)
	prev_t := f32(0)
	for t := step; t <= max_t; t += step {
		wp := rl.Vector3Add(cam.position, rl.Vector3Scale(dir, t))
		if wp.x >= min_x && wp.x < max_x && wp.z >= min_z && wp.z < max_z {
			if ty, tok := cave_terrain_world_y(app, wp.x, wp.z); tok && wp.y <= ty {
				// refine between prev_t and t
				lo_t, hi_t := prev_t, t
				for _ in 0 ..< 12 {
					mid := (lo_t + hi_t) * 0.5
					mp := rl.Vector3Add(cam.position, rl.Vector3Scale(dir, mid))
					if my, mok := cave_terrain_world_y(app, mp.x, mp.z); mok && mp.y > my {
						lo_t = mid
					} else {
						hi_t = mid
					}
				}
				hp := rl.Vector3Add(cam.position, rl.Vector3Scale(dir, (lo_t + hi_t) * 0.5))
				colf := (hp.x - ox) / pitch
				rowf := (hp.z - oz) / pitch
				return clamp(1 - colf / f32(app.pv.w), 0, 1), clamp(rowf / f32(app.pv.h), 0, 1), true
			}
		}
		prev_t = t
	}
	return 0, 0, false
}

cave_cam_frame :: proc(app: ^App) {
	if !cave_pv_valid(app) {
		return
	}
	if app.cave_cam_set {
		return
	}
	maxh := f32(0)
	for v in app.pv.heights {
		maxh = max(maxh, cave_world_y(app, v))
	}
	app.cave_cam_target = rl.Vector3{0, maxh * 0.45, 0}
	span := max(f32(app.pv.w), f32(app.pv.h)) * app.pv.pitch
	app.cave_cam_dist = max(span * 1.5, maxh * 2 + span * 0.5)
	app.cave_cam_yaw = -0.8
	app.cave_cam_pitch = 0.62
	app.cave_cam_set = true
}

// --- input handling --------------------------------------------------------

cave_drag_target :: proc(
	app: ^App,
	cam: rl.Camera3D,
	inner: Rect,
	base_p: hm.Cave_Point,
) -> hm.Cave_Point {
	mode := app.cave_drag_mode
	d := rl.GetMouseDelta()
	tgt := base_p
	switch mode {
	case .Point:
		ox, oz, pitch := cave_origin(app)
		// world point from base normalized x/y
		wx := ox + (1 - base_p.x) * f32(app.pv.w) * pitch
		wz := oz + base_p.y * f32(app.pv.h) * pitch
		shift := rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT)
		if shift {
			// vertical Y drag: pixels -> world units via projected Y axis
			p0, ok0 := cave_world_to_screen(cam, inner, rl.Vector3{wx, cave_world_y(app, int(math.round(f64(base_p.z)))), wz})
			p1, ok1 := cave_world_to_screen(cam, inner, rl.Vector3{wx, cave_world_y(app, int(math.round(f64(base_p.z)))) + 1, wz})
			if ok0 && ok1 {
				dy := p1.y - p0.y
				if math.abs(dy) > 0.0001 {
					world_dy := d.y / dy
					plates_dy := world_dy * 4.0 / f32(max(app.step, 1))
					tgt.z = base_p.z + plates_dy
				}
			}
		} else {
			s := app.cave_cam_dist / 900
			cy, sy := math.cos(app.cave_cam_yaw), math.sin(app.cave_cam_yaw)
			dx := (d.x * cy + d.y * sy) * s
			dz := (-d.x * sy + d.y * cy) * s
			nwx := wx + dx
			nwz := wz + dz
			tgt.x = clamp(1 - (((nwx - ox) / pitch) / f32(app.pv.w)), 0, 1)
			tgt.y = clamp((((nwz - oz) / pitch) / f32(app.pv.h)), 0, 1)
		}
	case .Axis_X, .Axis_Y, .Axis_Z:
		wp := cave_world_pos(app, base_p)
		axis := rl.Vector3{0, 0, 0}
		switch mode {
		case .Axis_X:
			axis = rl.Vector3{1, 0, 0}
		case .Axis_Y:
			axis = rl.Vector3{0, 1, 0}
		case .Axis_Z:
			axis = rl.Vector3{0, 0, 1}
		case .Point, .None:
		}
		p0, ok0 := cave_world_to_screen(cam, inner, wp)
		p1, ok1 := cave_world_to_screen(cam, inner, rl.Vector3Add(wp, axis))
		if ok0 && ok1 {
			sx, sy := p1.x - p0.x, p1.y - p0.y
			l := math.sqrt(f32(sx * sx + sy * sy))
			if l > 0.001 {
				uu := (d.x * (sx / l) + d.y * (sy / l)) / l
				switch mode {
				case .Axis_X:
					ox, _, pitch := cave_origin(app)
					colf := (1 - base_p.x) * f32(app.pv.w)
					colf = clamp(colf + uu / pitch, 0, f32(app.pv.w))
					tgt.x = 1 - colf / f32(app.pv.w)
				case .Axis_Z:
					_, oz, pitch := cave_origin(app)
					rowf := base_p.y * f32(app.pv.h)
					rowf = clamp(rowf + uu / pitch, 0, f32(app.pv.h))
					tgt.y = rowf / f32(app.pv.h)
				case .Axis_Y:
					plates_dy := uu * 4.0 / f32(max(app.step, 1))
					tgt.z = base_p.z + plates_dy
				case .Point, .None:
				}
			}
		}
	case .None:
	}
	return cave_point_clamp(app, tgt)
}

cave_interact_view :: proc(ui: ^UI, app: ^App, inner: Rect, cam: rl.Camera3D) {
	if !cave_pv_valid(app) {
		return
	}
	hover := point_in(ui.mouse_pos, inner)
	// Orbit / pan / zoom (right drag orbit, middle drag pan, wheel zoom).
	if hover {
		d := rl.GetMouseDelta()
		if rl.IsMouseButtonDown(.RIGHT) {
			app.cave_cam_yaw -= d.x * 0.006
			app.cave_cam_pitch = clamp(app.cave_cam_pitch + d.y * 0.005, 0.08, 1.45)
		}
		if rl.IsMouseButtonDown(.MIDDLE) {
			s := app.cave_cam_dist / 800
			cy, sy := math.cos(app.cave_cam_yaw), math.sin(app.cave_cam_yaw)
			app.cave_cam_target.x -= (d.x * cy) * s
			app.cave_cam_target.z -= (d.x * -sy) * s
			app.cave_cam_target.x += (d.y * -sy) * s
			app.cave_cam_target.z += (d.y * -cy) * s
		}
		if wh := rl.GetMouseWheelMove(); wh != 0 {
			app.cave_cam_dist = clamp(app.cave_cam_dist * (1 - wh * 0.1), 4, 20000)
		}
	}
	// Delete selected point (keyboard; text focus wins).
	if app.cave_sel >= 0 && app.cave_sel < len(app.cave_pts) && !ui.modal && ui.focus == 0 {
		if rl.IsKeyPressed(.DELETE) || rl.IsKeyPressed(.BACKSPACE) {
			cave_push_undo(app)
			ordered_remove(&app.cave_pts, app.cave_sel)
			if app.cave_sel >= len(app.cave_pts) {
				app.cave_sel = len(app.cave_pts) - 1
			}
			cave_changed(app)
			app.status = "cave point deleted"
			app.status_ok = true
		}
	}
	if !hover {
		if app.cave_drag_active && !rl.IsMouseButtonDown(.LEFT) {
			cave_drag_base_free(app)
		}
		return
	}
	if rl.IsMouseButtonPressed(.LEFT) {
		// 1. selected point axis handles (X red / Y green / Z blue)
		if app.cave_sel >= 0 && app.cave_sel < len(app.cave_pts) {
			base_p := app.cave_pts[app.cave_sel]
			wp := cave_world_pos(app, base_p)
			ax_len := max(app.pv_span * 0.06, 3)
			axes := [3]rl.Vector3{{ax_len, 0, 0}, {0, ax_len, 0}, {0, 0, ax_len}}
			modes := [3]Cave_Drag_Mode{.Axis_X, .Axis_Y, .Axis_Z}
			for k in 0 ..< 3 {
				if sp, sok := cave_world_to_screen(cam, inner, rl.Vector3Add(wp, axes[k])); sok {
					dx := ui.mouse_pos.x - sp.x
					dy := ui.mouse_pos.y - sp.y
					if dx * dx + dy * dy <= 12 * 12 {
						cave_push_undo(app)
						cave_drag_base_free(app)
						app.cave_drag_base = cave_clone_pts(app.cave_pts[:])
						app.cave_drag_active = true
						app.cave_drag_mode = modes[k]
						app.cave_drag_idx = app.cave_sel
						return
					}
				}
			}
		}
		// 2. pick a point (nearest projected within 12 px)
		best := -1
		best_d := f32(12 * 12)
		for p, i in app.cave_pts {
			if sp, sok := cave_world_to_screen(cam, inner, cave_world_pos(app, p)); sok {
				dx := ui.mouse_pos.x - sp.x
				dy := ui.mouse_pos.y - sp.y
				dd := dx * dx + dy * dy
				if dd <= best_d {
					best_d = dd
					best = i
				}
			}
		}
		if best >= 0 {
			app.cave_sel = best
			cave_push_undo(app)
			cave_drag_base_free(app)
			app.cave_drag_base = cave_clone_pts(app.cave_pts[:])
			app.cave_drag_active = true
			app.cave_drag_mode = .Point
			app.cave_drag_idx = best
			return
		}
		// 3. add a new point on the terrain (one regular tube brush)
		if app.preset != .ModTerFull {
			app.status = "caves are ModTer Full only - switch preset to Full"
			app.status_ok = false
			return
		}
		if nx, ny, hit := cave_pick_terrain(app, cam, inner, ui.mouse_pos); hit {
			if !app.cave_on {
				app.cave_on = true
				cave_changed(app)
			}
			cave_push_undo(app)
			plate, _ := cave_terrain_plate_at(app, nx, ny)
			gran := hm.modter_gran_valid(app.modter_gran)
			cover := hm.cave_cover_plates(gran)
			clear := max(hm.CAVE_MIN_CLEAR, (max(app.cave_clear, hm.CAVE_MIN_CLEAR) / hm.CAVE_QUANT) * hm.CAVE_QUANT)
			lift := hm.modter_gran_lift(gran)
			z := plate - clear - cover
			z = (z / hm.CAVE_QUANT) * hm.CAVE_QUANT
			if z < lift {
				z = lift
			}
			p := cave_point_clamp(app, hm.Cave_Point{x = nx, y = ny, z = f32(z)})
			append(&app.cave_pts, p)
			app.cave_sel = len(app.cave_pts) - 1
			cave_changed(app)
			app.status = "cave point added - drag the point or its X/Y/Z handles"
			app.status_ok = true
		}
	}
	if app.cave_drag_active {
		if rl.IsMouseButtonDown(.LEFT) && app.cave_drag_base != nil && app.cave_drag_idx >= 0 && app.cave_drag_idx < len(app.cave_drag_base) {
			// Restore the pre-drag snapshot then apply elastic smoothing from it.
			if len(app.cave_pts) == len(app.cave_drag_base) {
				copy(app.cave_pts[:], app.cave_drag_base)
				idx := app.cave_drag_idx
				target := cave_drag_target(app, cam, inner, app.cave_drag_base[idx])
				hm.cave_apply_point_drag(app.cave_pts[:], idx, target)
				for i in 0 ..< len(app.cave_pts) {
					app.cave_pts[i] = cave_point_clamp(app, app.cave_pts[i])
				}
			}
		} else {
			cave_drag_base_free(app)
			cave_changed(app)
			app.status = "cave point moved (elastic smoothing applied)"
			app.status_ok = true
		}
	}
}

// --- 3D viewport rendering -------------------------------------------------

cave_axis_colors := [3]rl.Color{{220, 80, 80, 255}, {90, 210, 110, 255}, {90, 140, 240, 255}}

cave_editor_draw :: proc(ui: ^UI, app: ^App, r: Rect) {
	draw_rect(r, col_field_bg)
	draw_rect_outline(r, col_border)
	if r.w < 60 || r.h < 60 {
		return
	}
	cave_cam_frame(app)
	cam := cave_camera(app)
	cave_interact_view(ui, app, r, cam)
	// Rebuild camera in case orbit/pan/zoom changed it this frame.
	cam = cave_camera(app)
	rl.BeginScissorMode(c.int(r.x), c.int(r.y), c.int(r.w), c.int(r.h))
	rl.ClearBackground(col_field_bg)
	old_proj := rlgl.GetMatrixProjection()
	rl.BeginMode3D(cam)
	sw := int(rl.GetScreenWidth())
	sh := int(rl.GetScreenHeight())
	rlgl.Viewport(c.int(r.x), c.int(sh - r.y - r.h), c.int(r.w), c.int(r.h))
	aspect := f32(r.w) / f32(max(r.h, 1))
	far := app.cave_cam_dist * 4 + app.pv_span * 2 + 100
	near := max(app.cave_cam_dist / 1000, 0.1)
	rlgl.SetMatrixProjection(rl.MatrixPerspective(45 * math.RAD_PER_DEG, aspect, near, far))
	if app.pv_has_model {
		rl.DrawModel(app.pv_model, rl.Vector3{0, 0, 0}, 1, col_white)
	}
	// Cave tubes + control points + selected gizmo.
	tube_col := rl.Color{255, 190, 60, 230}
	hline := rl.Color{60, 120, 220, 255}
	for p, i in app.cave_pts {
		if i == 0 {
			continue
		}
		a := cave_world_pos(app, app.cave_pts[i-1])
		b := cave_world_pos(app, p)
		rad := clamp(f32(app.cave_radius) * 0.5, 0.25, 64)
		rl.DrawCylinderEx(a, b, rad, rad, 10, rl.Color{255, 190, 60, 150})
		rl.DrawLine3D(a, b, tube_col)
	}
	for p, i in app.cave_pts {
		wp := cave_world_pos(app, p)
		sel := i == app.cave_sel
		rad := clamp(app.pv.pitch * (0.32 if sel else 0.22), 0.4, 12)
		rl.DrawSphere(wp, rad, col_warn if sel else hline)
		rl.DrawSphereWires(wp, rad, 6, 6, col_white if sel else col_accent)
	}
	if app.cave_sel >= 0 && app.cave_sel < len(app.cave_pts) {
		wp := cave_world_pos(app, app.cave_pts[app.cave_sel])
		ax_len := max(app.pv_span * 0.06, 3)
		axes := [3]rl.Vector3{{ax_len, 0, 0}, {0, ax_len, 0}, {0, 0, ax_len}}
		hr := clamp(app.pv.pitch * 0.18, 0.25, 6)
		for k in 0 ..< 3 {
			ep := rl.Vector3Add(wp, axes[k])
			rl.DrawLine3D(wp, ep, cave_axis_colors[k])
			rl.DrawSphere(ep, hr, cave_axis_colors[k])
		}
	}
	rl.EndMode3D()
	rlgl.SetMatrixProjection(old_proj)
	rlgl.Viewport(0, 0, c.int(sw), c.int(sh))
	rl.EndScissorMode()
	draw_rect_outline(r, col_border)
	if !app.pv_has_model {
		draw_label("terrain preview loading...", r.x + 8, r.y + 8, col_text_dim)
	}
	if app.preset != .ModTerFull {
		draw_label("caves are ModTer Full only", r.x + 8, r.y + 8, col_warn)
	}
	// Overlay control legend.
	draw_label(
		"L-click terrain: add point · click point: select · drag point: XZ (Shift: Y) · drag axis handles: X/Y/Z",
		r.x + 6, r.y + 4, col_text_dim,
	)
	draw_label(
		"R-drag: orbit · M-drag: pan · wheel: zoom · Del: delete point",
		r.x + 6, r.y + r.h - 22, col_text_dim,
	)
	if len(app.cave_pts) > 0 && app.cave_sel >= 0 && app.cave_sel < len(app.cave_pts) {
		p := app.cave_pts[app.cave_sel]
		txt := fmt.tprintf("point %d/%d · x %.3f y %.3f · floor %dpl", app.cave_sel + 1, len(app.cave_pts), p.x, p.y, int(math.round(f64(p.z))))
		draw_label(txt, r.x + 6, r.y + 22, col_text)
	}
}

// --- Caves tab -------------------------------------------------------------

caves_tab :: proc(ui: ^UI, app: ^App, r: Rect, y0: int) {
	y := y0
	checkbox(ui, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 20}, "Enable caves (ModTer Full only)", &app.cave_on,
		tip = "Master switch for the authored cave brush and Auto caves (ModTer Full only).")
	y += 24
	auto_before := app.cave_auto
	checkbox(ui, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 20}, "Auto caves (heightmap-aware)", &app.cave_auto,
		tip = "Auto-generate winding cave systems under hills/ridges from the terrain heights, with bounded entrance mouths. Deterministic from seed.")
	if app.cave_auto != auto_before {
		if app.cave_auto {
			app.cave_on = true
			if app.preset != .ModTerFull {
				app.status = "auto caves are ModTer Full only - switch preset to Full"
				app.status_ok = false
			} else {
				app.status = "auto caves enabled - preview/generate carve them on Full"
				app.status_ok = true
			}
		}
	}
	y += 24
	paint_slider_row(ui, "Count", &app.cave_auto_count, ID_CAVE_AUTO_COUNT, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 22}, 1, hm.CAVE_AUTO_COUNT_MAX, 56,
		tip = "How many cave systems Auto caves tries to place under hills.")
	y += 26
	paint_slider_row(ui, "Depth", &app.cave_auto_depth, ID_CAVE_AUTO_DEPTH, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 22}, 0, 400, 56,
		tip = "Extra plates below the minimum-cover floor (minimum cover = one terrain shell + shell thickness + clear height).")
	y += 26
	draw_label("Seed", r.x + 8, y + 3, col_text_dim)
	_ = int_box(ui, ID_CAVE_AUTO_SEED, Rect{x = r.x + 64, y = y, w = 110, h = 22}, &app.cave_auto_seed, -2147483648, 2147483647, true, true,
		tip = "Deterministic Auto caves RNG seed (same terrain + settings + seed gives identical caves).")
	draw_label("one brush: tube (radius / clear height)", r.x + 184, y + 3, col_text_dim)
	y += 28
	paint_slider_row(ui, "Radius", &app.cave_radius, ID_CAVE_RADIUS, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 22}, CAVE_RADIUS_MIN, CAVE_RADIUS_MAX, 56,
		tip = "Tube brush radius in studs (minimum footprint is one base cell = 4x4 at gran 4).")
	y += 26
	paint_slider_row(ui, "Height", &app.cave_clear, ID_CAVE_CLEAR, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 22}, CAVE_CLEAR_MIN, CAVE_CLEAR_MAX, 56,
		tip = "Clear tube height in plates (quantised to 10; minimum 10 plates = one 4-stud layer).")
	y += 28
	btn_w := (r.w - 16 - 3 * 4) / 4
	if button(ui, Rect{x = r.x + 8, y = y, w = btn_w, h = 22}, "Undo", col_field_bg, col_text,
		tip = "Undo the last cave point edit (Ctrl+Z).") {
		if !cave_undo_op(app) {
			app.status = "nothing to undo"
			app.status_ok = false
		}
	}
	if button(ui, Rect{x = r.x + 8 + (btn_w + 4), y = y, w = btn_w, h = 22}, "Redo", col_field_bg, col_text,
		tip = "Redo the last undone cave edit (Ctrl+Y / Ctrl+Shift+Z).") {
		if !cave_redo_op(app) {
			app.status = "nothing to redo"
			app.status_ok = false
		}
	}
	if button(ui, Rect{x = r.x + 8 + 2 * (btn_w + 4), y = y, w = btn_w, h = 22}, "Del pt", col_field_bg, col_text,
		tip = "Delete the selected cave control point (also Delete / Backspace).") {
		if app.cave_sel >= 0 && app.cave_sel < len(app.cave_pts) {
			cave_push_undo(app)
			ordered_remove(&app.cave_pts, app.cave_sel)
			if app.cave_sel >= len(app.cave_pts) {
				app.cave_sel = len(app.cave_pts) - 1
			}
			cave_changed(app)
			app.status = "cave point deleted"
			app.status_ok = true
		}
	}
	if button(ui, Rect{x = r.x + 8 + 3 * (btn_w + 4), y = y, w = btn_w, h = 22}, "Clear", col_field_bg, col_text,
		tip = "Clear all authored cave points (undoable).") {
		if len(app.cave_pts) > 0 {
			cave_push_undo(app)
			cave_pts_clear_only(app)
			cave_changed(app)
			app.status = "cave points cleared"
			app.status_ok = true
		}
	}
	y += 28
	info := fmt.tprintf("points %d · radius %d studs · height %dpl · auto %d caves", len(app.cave_pts), app.cave_radius, app.cave_clear, app.cave_auto_count)
	draw_label_fit(info, r.x + 8, y, r.w - 16, col_text_dim)
	y += 18
	if app.preset != .ModTerFull {
		draw_label("preset is not ModTer Full - cave layer ignored", r.x + 8, y, col_warn)
		y += 18
	} else if !app.cave_on {
		draw_label("enable caves, or turn on Auto caves", r.x + 8, y, col_text_dim)
		y += 18
	} else if len(app.cave_pts) == 0 && !app.cave_auto {
		draw_label("click terrain to add cave points (one tube brush)", r.x + 8, y, col_text_dim)
		y += 18
	} else {
		draw_label("3D cave editor - drag points / axis handles to sculpt", r.x + 8, y, col_text_dim)
		y += 18
	}
	view := Rect{x = r.x + 8, y = y, w = r.w - 16, h = r.y + r.h - 8 - y}
	if view.h < 110 {
		return
	}
	cave_editor_draw(ui, app, view)
}
