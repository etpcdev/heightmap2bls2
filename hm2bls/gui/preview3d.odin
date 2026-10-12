package gui

import "core:c"
import "core:fmt"
import "core:math"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import hm "../utils"

// Live voxel preview: one merged non-indexed triangle mesh (column tops +
// side walls where a neighbour is lower, skirted to zero at map edges),
// vertex-coloured from the mapped colours. Rebuilt only on refresh (see
// refresh_voxel), drawn every frame. Slopes show as steps by design.

// voxel_y maps a preview-grid height (plates) to world units. Deliberately
// exaggerated, NOT the true 0.2 plate pitch: modTer uses height * step / 4
// while classic presets render a third of the old shared scale
// (height*step/9) — at one shared divisor the narrow classic cells
// profiled like a wall next to modTer's panorama, and modTer itself
// profiled ~30-50% too tall against the game.
voxel_y :: proc(plates, step: int, is_modter: bool) -> f32 {
	s := max(step, 1)
	if is_modter {
		return f32(plates) * f32(s) / 4.0
	}
	return f32(plates) * f32(s) / 9.0
}

// voxel_pitch mirrors the pipeline: one cell = one small brick, world pitch
// = half the small brick's stud footprint.
voxel_pitch :: proc(preset: hm.Brick_Preset, modter_size: int) -> f32 {
	if hm.preset_is_modter(preset) {
		cube, _ := hm.modter_set(hm.modter_valid_size(modter_size))
		return f32(cube.shape_x) * 0.5
	}
	small, _ := hm.preset_bricks(preset)
	return f32(small.shape_x) * 0.5
}

// voxel_push_quad appends a coloured quad (as 2 triangles) to the buffers.
voxel_push_quad :: proc(
	v: [^]f32, n: [^]f32, t: [^]f32, col: [^]u8, vi: ^int,
	ax, ay, az, bx, by, bz, cx, cy, cz, dx, dy, dz: f32,
	nx, ny, nz: f32,
	r, g, b: u8,
) {
	// triangles (a,b,c) and (a,c,d); flat normal, per-vertex colour.
	xs := [6]f32{ax, bx, cx, ax, cx, dx}
	ys := [6]f32{ay, by, cy, ay, cy, dy}
	zs := [6]f32{az, bz, cz, az, cz, dz}
	for k in 0 ..< 6 {
		o := vi^ * 3
		v[o] = xs[k]
		v[o+1] = ys[k]
		v[o+2] = zs[k]
		n[o] = nx
		n[o+1] = ny
		n[o+2] = nz
		t[vi^*2] = 0
		t[vi^*2+1] = 0
		col[vi^*4] = r
		col[vi^*4+1] = g
		col[vi^*4+2] = b
		col[vi^*4+3] = 255
		vi^ += 1
	}
}

// voxel_upload rebuilds app.pv_model from the current preview grid. The old
// model (if any) is unloaded first. Vertex arrays use rl.MemAlloc so
// UnloadModel frees them correctly (Odin-allocated memory must never be
// handed to raylib free).
voxel_upload :: proc(app: ^App) {
	if app.pv_has_model {
		rl.UnloadModel(app.pv_model)
		app.pv_has_model = false
	}
	if app.pv.heights == nil || app.pv.w <= 0 || app.pv.h <= 0 {
		return
	}
	pitch := voxel_pitch(app.preset, app.modter_size)
	w, h := app.pv.w, app.pv.h
	at := proc(hs: []int, w, h, col, row: int) -> int {
		if col < 0 || col >= w || row < 0 || row >= h {
			return 0
		}
		return hs[row*w+col]
	}
	// Count quads first so the allocation is exact.
	is_mod := hm.preset_is_modter(app.preset)
	quads := w * h // tops
	for row in 0 ..< h {
		for col in 0 ..< w {
			hv := at(app.pv.heights, w, h, col, row)
			if hv > at(app.pv.heights, w, h, col+1, row) {
				quads += 1
			}
			if hv > at(app.pv.heights, w, h, col-1, row) {
				quads += 1
			}
			if hv > at(app.pv.heights, w, h, col, row+1) {
				quads += 1
			}
			if hv > at(app.pv.heights, w, h, col, row-1) {
				quads += 1
			}
		}
	}
	nverts := quads * 6
	verts := ([^]f32)(rl.MemAlloc(c.uint(nverts * 3 * size_of(f32))))
	norms := ([^]f32)(rl.MemAlloc(c.uint(nverts * 3 * size_of(f32))))
	tex := ([^]f32)(rl.MemAlloc(c.uint(nverts * 2 * size_of(f32))))
	cols := ([^]u8)(rl.MemAlloc(c.uint(nverts * 4 * size_of(u8))))
	vi := 0
	ox := -f32(w) * 0.5 * pitch
	oz := -f32(h) * 0.5 * pitch
	col_of := proc(c: hm.ColorF) -> (u8, u8, u8) {
		r := u8(math.clamp(c.r, 0, 1) * 255)
		g := u8(math.clamp(c.g, 0, 1) * 255)
		b := u8(math.clamp(c.b, 0, 1) * 255)
		return r, g, b
	}
	for row in 0 ..< h {
		for col in 0 ..< w {
			hv := app.pv.heights[row*w+col]
			y := voxel_y(hv, app.step, is_mod)
			x0 := ox + f32(col) * pitch
			x1 := x0 + pitch
			z0 := oz + f32(row) * pitch
			z1 := z0 + pitch
			r, g, b := col_of(app.pv.colors[row*w+col])
			// top (note: y-up, counter-clockwise seen from above)
			voxel_push_quad(verts, norms, tex, cols, &vi,
				x0, y, z0, x0, y, z1, x1, y, z1, x1, y, z0,
				0, 1, 0, r, g, b)
			// sides where a neighbour is lower (OOB counts as 0: skirt)
			if nh := at(app.pv.heights, w, h, col+1, row); hv > nh {
				ny := voxel_y(nh, app.step, is_mod)
				voxel_push_quad(verts, norms, tex, cols, &vi,
					x1, ny, z1, x1, ny, z0, x1, y, z0, x1, y, z1,
					1, 0, 0, r, g, b)
			}
			if nh := at(app.pv.heights, w, h, col-1, row); hv > nh {
				ny := voxel_y(nh, app.step, is_mod)
				voxel_push_quad(verts, norms, tex, cols, &vi,
					x0, ny, z0, x0, ny, z1, x0, y, z1, x0, y, z0,
					-1, 0, 0, r, g, b)
			}
			if nh := at(app.pv.heights, w, h, col, row+1); hv > nh {
				ny := voxel_y(nh, app.step, is_mod)
				voxel_push_quad(verts, norms, tex, cols, &vi,
					x0, ny, z1, x1, ny, z1, x1, y, z1, x0, y, z1,
					0, 0, 1, r, g, b)
			}
			if nh := at(app.pv.heights, w, h, col, row-1); hv > nh {
				ny := voxel_y(nh, app.step, is_mod)
				voxel_push_quad(verts, norms, tex, cols, &vi,
					x1, ny, z0, x0, ny, z0, x0, y, z0, x1, y, z0,
					0, 0, -1, r, g, b)
			}
		}
	}
	mesh := rl.Mesh{
		vertexCount   = c.int(nverts),
		triangleCount = c.int(nverts / 3),
		vertices      = verts,
		texcoords     = tex,
		normals       = norms,
		colors        = cols,
	}
	// Hand-filled meshes are NOT auto-uploaded (unlike GenMesh* results):
	// upload explicitly so DrawModel has a VAO to bind.
	rl.UploadMesh(&mesh, false)
	app.pv_model = rl.LoadModelFromMesh(mesh)
	app.pv_has_model = true
	app.pv_span = max(f32(w), f32(h)) * pitch
	// Frame the map on first upload.
	if !app.pv_cam_set {
		maxh := f32(0)
		for v in app.pv.heights {
			maxh = max(maxh, voxel_y(v, app.step, is_mod))
		}
		app.pv_target = rl.Vector3{0, maxh * 0.5, 0}
		span := max(f32(w), f32(h)) * pitch
		// Fit with breathing room: the map should sit inside the pane,
		// not bleed edge to edge (span*1.1 filled the frame exactly).
		app.pv_dist = max(span * 1.6, maxh * 2 + span * 0.6)
		app.pv_yaw = -0.8
		app.pv_pitch = 0.65
		app.pv_cam_set = true
	}
}

// size_line joins the live estimate and the last actual save size for the
// 3D pane header. Fields start empty (never delete a string literal), so
// fall back to "--" placeholders.
size_line :: proc(app: ^App) -> string {
	est := app.est_text if app.est_text != "" else "Est: --"
	size := app.size_text if app.size_text != "" else "Save: --"
	return fmt.tprintf("%s    %s", est, size)
}

// voxel_draw renders the 3D pane: orbit camera + model, clipped to r.
// Left-drag orbits, wheel zooms, right-drag pans on the ground plane.
voxel_draw :: proc(app: ^App, r: Rect) {
	draw_rect_outline(r, col_border)
	inner := Rect{x = r.x + 1, y = r.y + 40, w = r.w - 2, h = r.h - 41}
	if inner.w < 50 || inner.h < 50 {
		return
	}
	draw_label("3D voxel preview — drag: orbit, wheel: zoom, right-drag: pan (steps, not slopes)", r.x + 8, r.y + 4, col_text_dim)
	draw_label(size_line(app), r.x + 8, r.y + 22, col_text)

	mp := rl.GetMousePosition()
	inside := int(mp.x) >= inner.x && int(mp.x) < inner.x + inner.w &&
		int(mp.y) >= inner.y && int(mp.y) < inner.y + inner.h
	if inside {
		d := rl.GetMouseDelta()
		if rl.IsMouseButtonDown(rl.MouseButton.LEFT) {
			app.pv_yaw -= d.x * 0.006
			app.pv_pitch = math.clamp(app.pv_pitch + d.y * 0.005, 0.08, 1.45)
		}
		if rl.IsMouseButtonDown(rl.MouseButton.RIGHT) {
			// pan on the ground plane, scaled by distance (horizontal
			// verified; vertical sign flipped: drag-down pulls the view
			// down, matching grab-the-world behaviour)
			s := app.pv_dist / 800
			cy, sy := math.cos(app.pv_yaw), math.sin(app.pv_yaw)
			app.pv_target.x -= (d.x * cy) * s
			app.pv_target.z -= (d.x * -sy) * s
			app.pv_target.x += (d.y * -sy) * s
			app.pv_target.z += (d.y * -cy) * s
		}
		if wh := rl.GetMouseWheelMove(); wh != 0 {
			app.pv_dist = math.clamp(app.pv_dist * (1 - wh * 0.1), 4, 20000)
		}
	}

	cy, sy := math.cos(app.pv_yaw), math.sin(app.pv_yaw)
	cp := math.cos(app.pv_pitch)
	pos := rl.Vector3{
		app.pv_target.x + app.pv_dist * cp * sy,
		app.pv_target.y + app.pv_dist * math.sin(app.pv_pitch),
		app.pv_target.z + app.pv_dist * cp * cy,
	}
	cam := rl.Camera3D{
		position   = pos,
		target     = app.pv_target,
		up         = rl.Vector3{0, 1, 0},
		fovy       = 45,
		projection = rl.CameraProjection.PERSPECTIVE,
	}
	rl.BeginScissorMode(c.int(inner.x), c.int(inner.y), c.int(inner.w), c.int(inner.h))
	rl.ClearBackground(col_field_bg)
	// Capture BEFORE BeginMode3D: that call pushes its own perspective,
	// so capturing after would "restore" 3D state into the 2D path.
	old_proj := rlgl.GetMatrixProjection()
	rl.BeginMode3D(cam)
	// Viewport = pane (GL y is bottom-up): without this the camera target
	// lands at the WINDOW centre, which is up-left of the pane, so big
	// maps render shifted with dead space on the right. Restored below.
	sw := int(rl.GetScreenWidth())
	sh := int(rl.GetScreenHeight())
	rlgl.Viewport(c.int(inner.x), c.int(sh - inner.y - inner.h), c.int(inner.w), c.int(inner.h))
	// The stock perspective far plane (1000 units) clips large-cell maps
	// (a 64x preview spans ~4000 units), so install our own projection
	// whose far plane tracks the zoom distance; restored below so later
	// 2D drawing is unaffected.
	aspect := f32(inner.w) / f32(max(inner.h, 1))
	far := app.pv_dist * 4 + app.pv_span * 2 + 100
	near := max(app.pv_dist / 1000, 0.1)
	rlgl.SetMatrixProjection(rl.MatrixPerspective(45 * math.RAD_PER_DEG, aspect, near, far))
	if app.pv_has_model {
		rl.DrawModel(app.pv_model, rl.Vector3{0, 0, 0}, 1, col_white)
	}
	rl.EndMode3D()
	rlgl.SetMatrixProjection(old_proj)
	rlgl.Viewport(0, 0, c.int(sw), c.int(sh))
	rl.EndScissorMode()
	if !app.pv_has_model {
		hint := app.pv_hint if app.pv_hint != "" else "loading preview…"
		draw_label(hint, inner.x + 8, inner.y + 8, col_text_dim)
	}
}
