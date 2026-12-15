package gui

import "core:c"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:sync"
import "core:thread"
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
// = half the small brick's stud footprint. Full's cell is the granularity cell,
// and its preview grid is the reduced cell grid, so the map keeps the same
// world size at every granularity.
voxel_pitch :: proc(preset: hm.Brick_Preset, modter_size, modter_gran: int) -> f32 {
	if preset == .ModTerFull {
		return hm.modter_step_px(modter_gran)
	}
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

// Voxel_Job carries one preview rebuild across the worker thread boundary.
// The worker (voxel_worker) fills pv + the raw mesh buffers; the main thread
// (voxel_finish) does the GPU upload + state swap. Only plain data crosses:
// no model handles, no App pointer -- so the GUI never blocks and the GL
// context is only touched on the main thread.
Voxel_Job :: struct {
	key:         string, // params key this job was built from
	hm_path:     string, // heap-cloned snapshots below; worker only reads
	cm_path:     string,
	cs_path:     string,
	print_name:  string,
	target_w:    int,
	target_l:    int,
	max_z:       int,
	step:        int,
	bl_id:       int,
	preset:      hm.Brick_Preset,
	modter_size: int,
	modter_gran: int, // ModTer Full granularity (base cell studs)
	modter_smooth: int, // ModTer Full smoothing passes (0 = off)
	ground:      bool,
	gapfill:     bool,
	optimize:    bool,
	lod:         bool, // adaptive multi-size LOD (classic presets)
	budget:      int, // brick-budget autopilot target (0 = off)
	write_owner: bool,
	modter_wedges: bool, // Layered wedge census for the backing estimate
	flora:         bool, // flora post-process estimate (trees & rocks)
	flora_density: int, // flora thinning percent 1..100
	flora_biome:   int, // theme index, same IDs as the scatter biomes
	flora_seed:    u64, // scatter seed derived from the proc seed
	water_level:   int, // encoded water level setting (0 = legacy Auto)
	perceptual_colour: bool, // colour feature toggles (mirror App)
	colour_dither:     bool,
	playable:          bool,
	play_step:         int,
	// River networks + lake flooding (P3; mirror App fields/worker args).
	rivers:         bool,
	river_strength: int,
	river_width:    int,
	lakes:          bool,
	lake_level:     int,
	lake_level_pct: int,
	full_w:      int,
	full_h:      int,
	crop:        bool, // precise crop mode (utils/crop.odin)
	crop_x:      int,
	crop_y:      int,
	crop_w:      int,
	crop_h:      int,
	shade:       bool, // bake face shading into vertex colours (depth cue)
	// Paint-editor snapshot: heap clone of the edited heightmap RGBA
	// (worker resizes it, then frees it; never touches App memory).
	use_hm_override: bool,
	ov_rgba:         []u8,
	ov_w:            int,
	ov_h:            int,
	ov_h16:          []u16, // h16 twin of the height snapshot (nil = legacy 8-bit)
	// Biome-brush snapshot: same idea for the edited colormap RGBA.
	use_cm_override: bool,
	cm_rgba:         []u8,
	cm_w:            int,
	cm_h:            int,
	// Generate colour source: File uses the cm snapshot above; the auto
	// modes synthesise colours from the preview heights (same path as
	// generate, no colormap input needed).
	colour_source:   hm.Colour_Source,
	colour_theme:    int,
	cave_ops:        []hm.Cave_Op, // owned snapshot derived from App.cave_pts when cave_on
	cave_auto:       hm.Cave_Auto, // auto caves config snapshot (Full only)
	pv:          hm.Preview, // outputs (worker writes, main collects after join)
	ok:          bool,
	err:         string, // worker-owned error message (crop; freed in voxel_finish)
	cancel:      bool, // GUI thread sets (atomically) when a newer key supersedes this job
	cancelled:   bool, // worker sets when it aborted (main reads after join, never commits)
	verts:       [^]f32, // rl.MemAlloc'd, CPU-filled by the worker
	norms:       [^]f32,
	tex:         [^]f32,
	cols:        [^]u8, // mapped colours
	verts_raw:   [^]f32, // raw twin: own geometry buffers (models free
	norms_raw:   [^]f32, // their own CPU arrays on unload, never shared)
	tex_raw:     [^]f32,
	cols_raw:    [^]u8, // raw colormap colours (same vertex order/count)
	nverts:      int,
	pitch:       f32,
}

// voxel_build_buffers counts quads and fills MemAlloc'd vertex arrays from a
// preview grid, coloured from col_src (mapped or raw preview colours).
// Pure CPU work (MemAlloc is malloc-based, no GL calls), so the worker
// thread runs it and the main thread uploads the result. When shade is on,
// side faces are darkened per orientation (fixed light direction), so
// white maps still read with depth; tops stay full bright.
voxel_build_buffers :: proc(
	pv: ^hm.Preview,
	preset: hm.Brick_Preset,
	step: int,
	modter_size, modter_gran: int,
	shade: bool,
	col_src: []hm.ColorF,
) -> (
	verts: [^]f32,
	norms: [^]f32,
	tex: [^]f32,
	cols: [^]u8,
	nverts: int,
	pitch: f32,
) {
	if pv.heights == nil || pv.w <= 0 || pv.h <= 0 {
		return nil, nil, nil, nil, 0, 0
	}
	pitch = voxel_pitch(preset, modter_size, modter_gran)
	w, h := pv.w, pv.h
	at := proc(hs: []int, w, h, col, row: int) -> int {
		if col < 0 || col >= w || row < 0 || row >= h {
			return 0
		}
		return hs[row*w+col]
	}
	// Count quads first so the allocation is exact.
	is_mod := hm.preset_is_modter(preset)
	quads := w * h // tops
	for row in 0 ..< h {
		for col in 0 ..< w {
			hv := at(pv.heights, w, h, col, row)
			if hv > at(pv.heights, w, h, col+1, row) {
				quads += 1
			}
			if hv > at(pv.heights, w, h, col-1, row) {
				quads += 1
			}
			if hv > at(pv.heights, w, h, col, row+1) {
				quads += 1
			}
			if hv > at(pv.heights, w, h, col, row-1) {
				quads += 1
			}
		}
	}
	// Cave shell boxes (only when the preview grid matches the full cave
	// grid; otherwise they would be misaligned with the capped terrain mesh).
	draw_cave := len(pv.cave_boxes) > 0 && pv.cave_w == w && pv.cave_h == h
	if draw_cave {
		quads += len(pv.cave_boxes) * 6
	}
	nverts = quads * 6
	verts = ([^]f32)(rl.MemAlloc(c.uint(nverts * 3 * size_of(f32))))
	norms = ([^]f32)(rl.MemAlloc(c.uint(nverts * 3 * size_of(f32))))
	tex = ([^]f32)(rl.MemAlloc(c.uint(nverts * 2 * size_of(f32))))
	cols = ([^]u8)(rl.MemAlloc(c.uint(nverts * 4 * size_of(u8))))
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
			hv := pv.heights[row*w+col]
			y := voxel_y(hv, step, is_mod)
			x0 := ox + f32(col) * pitch
			x1 := x0 + pitch
			z0 := oz + f32(row) * pitch
			z1 := z0 + pitch
			r, g, b := col_of(col_src[row*w+col])
			// Fixed light from front-left-top: tops full bright, sides
			// darkened per orientation (lambert-ish). No-op when shade off.
			sh :: proc(r, g, b: u8, f: f32, on: bool) -> (u8, u8, u8) {
				if !on || f >= 1 {
					return r, g, b
				}
				return u8(f32(r) * f), u8(f32(g) * f), u8(f32(b) * f)
			}
			// top (note: y-up, counter-clockwise seen from above)
			voxel_push_quad(verts, norms, tex, cols, &vi,
				x0, y, z0, x0, y, z1, x1, y, z1, x1, y, z0,
				0, 1, 0, r, g, b)
			// sides where a neighbour is lower (OOB counts as 0: skirt)
			if nh := at(pv.heights, w, h, col+1, row); hv > nh {
				ny := voxel_y(nh, step, is_mod)
				sr, sg, sb := sh(r, g, b, 0.78, shade)
				voxel_push_quad(verts, norms, tex, cols, &vi,
					x1, ny, z1, x1, ny, z0, x1, y, z0, x1, y, z1,
					1, 0, 0, sr, sg, sb)
			}
			if nh := at(pv.heights, w, h, col-1, row); hv > nh {
				ny := voxel_y(nh, step, is_mod)
				sr, sg, sb := sh(r, g, b, 0.62, shade)
				voxel_push_quad(verts, norms, tex, cols, &vi,
					x0, ny, z0, x0, ny, z1, x0, y, z1, x0, y, z0,
					-1, 0, 0, sr, sg, sb)
			}
			if nh := at(pv.heights, w, h, col, row+1); hv > nh {
				ny := voxel_y(nh, step, is_mod)
				sr, sg, sb := sh(r, g, b, 0.86, shade)
				voxel_push_quad(verts, norms, tex, cols, &vi,
					x0, ny, z1, x1, ny, z1, x1, y, z1, x0, y, z1,
					0, 0, 1, sr, sg, sb)
			}
			if nh := at(pv.heights, w, h, col, row-1); hv > nh {
				ny := voxel_y(nh, step, is_mod)
				sr, sg, sb := sh(r, g, b, 0.55, shade)
				voxel_push_quad(verts, norms, tex, cols, &vi,
					x1, ny, z0, x0, ny, z0, x0, y, z0, x1, y, z0,
					0, 0, -1, sr, sg, sb)
			}
		}
	}
	if draw_cave {
		for box in pv.cave_boxes {
			y0 := voxel_y(box.bottom, step, is_mod)
			y1 := voxel_y(box.bottom + box.rise, step, is_mod)
			x0 := ox + f32(box.col) * pitch
			// box.size == gran, so one base-cell footprint = pitch
			x1 := x0 + pitch
			z0 := oz + f32(box.row) * pitch
			z1 := z0 + pitch
			r := u8(math.clamp(box.color.r, 0, 1) * 255)
			g := u8(math.clamp(box.color.g, 0, 1) * 255)
			b := u8(math.clamp(box.color.b, 0, 1) * 255)
			sh :: proc(r, g, b: u8, f: f32, on: bool) -> (u8, u8, u8) {
				if !on || f >= 1 {
					return r, g, b
				}
				return u8(f32(r) * f), u8(f32(g) * f), u8(f32(b) * f)
			}
			// top / bottom
			voxel_push_quad(verts, norms, tex, cols, &vi, x0, y1, z0, x0, y1, z1, x1, y1, z1, x1, y1, z0, 0, 1, 0, r, g, b)
			sr, sg, sb := sh(r, g, b, 0.55, shade)
			voxel_push_quad(verts, norms, tex, cols, &vi, x0, y0, z0, x1, y0, z0, x1, y0, z1, x0, y0, z1, 0, -1, 0, sr, sg, sb)
			// +X / -X
			sr, sg, sb = sh(r, g, b, 0.78, shade)
			voxel_push_quad(verts, norms, tex, cols, &vi, x1, y0, z1, x1, y0, z0, x1, y1, z0, x1, y1, z1, 1, 0, 0, sr, sg, sb)
			sr, sg, sb = sh(r, g, b, 0.62, shade)
			voxel_push_quad(verts, norms, tex, cols, &vi, x0, y0, z0, x0, y0, z1, x0, y1, z1, x0, y1, z0, -1, 0, 0, sr, sg, sb)
			// +Z / -Z
			sr, sg, sb = sh(r, g, b, 0.86, shade)
			voxel_push_quad(verts, norms, tex, cols, &vi, x0, y0, z1, x1, y0, z1, x1, y1, z1, x0, y1, z1, 0, 0, 1, sr, sg, sb)
			sr, sg, sb = sh(r, g, b, 0.55, shade)
			voxel_push_quad(verts, norms, tex, cols, &vi, x0, y0, z0, x0, y1, z0, x1, y1, z0, x1, y0, z0, 0, 0, -1, sr, sg, sb)
		}
	}
	return verts, norms, tex, cols, nverts, pitch
}

// voxel_commit uploads worker-built buffers to the GPU and swaps the live
// models (mapped + raw twin, each with its own buffers). Main thread only:
// UploadMesh/LoadModelFromMesh need the GL context.
voxel_commit :: proc(
	app: ^App,
	verts: [^]f32,
	norms: [^]f32,
	tex: [^]f32,
	cols: [^]u8,
	verts_raw: [^]f32,
	norms_raw: [^]f32,
	tex_raw: [^]f32,
	cols_raw: [^]u8,
	nverts: int,
	pitch: f32,
) {
	if app.pv_has_model {
		rl.UnloadModel(app.pv_model)
		app.pv_has_model = false
	}
	if app.pv_has_raw {
		rl.UnloadModel(app.pv_model_raw)
		app.pv_has_raw = false
	}
	if nverts <= 0 {
		return
	}
	upload_one :: proc(verts, norms, tex: [^]f32, cols: [^]u8, nverts: int) -> (rl.Model, bool) {
		if verts == nil || cols == nil {
			return {}, false
		}
		mesh := rl.Mesh{
			vertexCount   = c.int(nverts),
			triangleCount = c.int(nverts / 3),
			vertices      = verts,
			texcoords     = tex,
			normals       = norms,
			colors        = cols,
		}
		// Hand-filled meshes are NOT auto-uploaded (unlike GenMesh*
		// results): upload explicitly so DrawModel has a VAO to bind.
		rl.UploadMesh(&mesh, false)
		return rl.LoadModelFromMesh(mesh), true
	}
	app.pv_model, app.pv_has_model = upload_one(verts, norms, tex, cols, nverts)
	app.pv_model_raw, app.pv_has_raw = upload_one(verts_raw, norms_raw, tex_raw, cols_raw, nverts)
	app.pv_span = max(f32(app.pv.w), f32(app.pv.h)) * pitch
	// Frame the map on first upload.
	if !app.pv_cam_set {
		maxh := f32(0)
		is_mod := hm.preset_is_modter(app.preset)
		for v in app.pv.heights {
			maxh = max(maxh, voxel_y(v, app.step, is_mod))
		}
		app.pv_target = rl.Vector3{0, maxh * 0.5, 0}
		span := max(f32(app.pv.w), f32(app.pv.h)) * pitch
		// Fit with breathing room: the map should sit inside the pane,
		// not bleed edge to edge (span*1.1 filled the frame exactly).
		app.pv_dist = max(span * 1.6, maxh * 2 + span * 0.6)
		app.pv_yaw = -0.8
		app.pv_pitch = 0.65
		app.pv_cam_set = true
	}
}

// job_cancelled reports the GUI thread's cancel request for a live job
// (atomic load: the main thread stores while the worker polls).
job_cancelled :: proc(job: ^Voxel_Job) -> bool {
	return sync.atomic_load(&job.cancel)
}

// voxel_worker runs preview_compute + mesh building off the GUI thread. It
// touches no App state and makes no raylib/GL calls: with the default
// init_context it inherits the heap allocator plus a fresh per-thread temp
// allocator (auto-cleaned on thread death), so all utils procs are safe.
voxel_worker :: proc(data: rawptr) {
	job := (^Voxel_Job)(data)
	ov := hm.ImageRGBA{}
	if job.use_hm_override && job.ov_rgba != nil {
		ov = hm.ImageRGBA{width = job.ov_w, height = job.ov_h, pixel_bytes = 4, rgba = job.ov_rgba}
		if job.ov_h16 != nil && len(job.ov_h16) == job.ov_w * job.ov_h {
			ov.h16 = job.ov_h16
		}
	}
	cmov := hm.ImageRGBA{}
	if job.use_cm_override && job.cm_rgba != nil {
		cmov = hm.ImageRGBA{width = job.cm_w, height = job.cm_h, pixel_bytes = 4, rgba = job.cm_rgba}
	}
	ok := false
	if job.crop {
		params := hm.Generate_Params{
			hm_path = job.hm_path,
			cm_path = job.cm_path,
			cs_path = job.cs_path,
			target_w = job.target_w,
			target_l = job.target_l,
			max_z = job.max_z,
			step = job.step,
			bl_id = job.bl_id,
			do_ground = job.ground,
			do_gapfill = job.gapfill,
			do_optimize = job.optimize,
			preset = job.preset,
			write_owner = job.write_owner,
			modter_wedges = job.modter_wedges,
			modter_size = job.modter_size,
			modter_gran = job.modter_gran,
			modter_smooth = job.modter_smooth,
			print_name = job.print_name,
			hm_override = ov,
			use_hm_override = job.use_hm_override,
			cm_override = cmov,
			use_cm_override = job.use_cm_override,
			perceptual_colour = job.perceptual_colour,
			colour_dither = job.colour_dither,
			colour_source = job.colour_source,
			colour_theme = job.colour_theme,
			colour_seed = 0,
			lod = job.lod,
			budget = job.budget,
			playable = job.playable,
			play_step = job.play_step,
			cave_ops = job.cave_ops,
			cave_auto = job.cave_auto,
			water_level = job.water_level,
			rivers = job.rivers,
			river_strength = job.river_strength,
			river_width = job.river_width,
			lakes = job.lakes,
			lake_level = job.lake_level,
			lake_level_pct = job.lake_level_pct,
			cancel = &job.cancel,
		}
		res := hm.crop_compute(params, job.crop_x, job.crop_y, job.crop_w, job.crop_h)
		ok = res.ok
		if len(res.err) > 0 {
			job.err = res.err
			res.err = ""
		}
		if len(res.bricks) > 0 {
			delete(res.bricks)
			res.bricks = ""
		}
		if res.cancelled {
			hm.preview_free(&res.pv)
			job.pv = {}
			job.ok = false
			job.cancelled = true
		} else {
			job.pv = res.pv
			job.ok = ok
		}
	} else {
		job.pv, ok = hm.preview_compute(
			job.hm_path, job.cm_path, job.cs_path,
			job.target_w, job.target_l, job.max_z, job.step,
			job.preset, job.modter_size, job.modter_gran, job.modter_smooth, job.bl_id,
			job.ground, job.gapfill, job.optimize, job.write_owner,
			job.modter_wedges,
			job.print_name,
			job.flora, job.flora_biome, job.flora_seed, f32(job.flora_density) / 100,
			job.full_w, job.full_h,
			ov, job.use_hm_override,
			cmov, job.use_cm_override,
			&job.cancel,
			job.perceptual_colour, job.colour_dither,
			job.colour_source, job.colour_theme,
			context.allocator,
			job.lod, job.budget,
			job.playable, job.play_step,
			job.cave_ops,
			job.water_level,
			job.rivers, job.river_strength, job.river_width,
			job.lakes, job.lake_level, job.lake_level_pct,
			job.cave_auto,
		)
		job.ok = ok
	}
	if job.ov_rgba != nil {
		delete(job.ov_rgba)
		job.ov_rgba = nil
	}
	if job.ov_h16 != nil {
		delete(job.ov_h16)
		job.ov_h16 = nil
	}
	if job.cm_rgba != nil {
		delete(job.cm_rgba)
		job.cm_rgba = nil
	}
	if job.cancelled {
		return
	}
	// Abort superseded work before the mesh build: the snapshots are
	// already freed above, the (possibly partial) grid frees here, and
	// the main thread discards the job without committing. Covers both
	// an abort inside preview_compute and a cancel that landed just
	// after it returned.
	if job_cancelled(job) {
		hm.preview_free(&job.pv)
		job.pv = {}
		job.ok = false
		job.cancelled = true
		return
	}
	if ok {
		verts, norms, tex, cols, nverts, pitch := voxel_build_buffers(&job.pv, job.preset, job.step, job.modter_size, job.modter_gran, job.shade, job.pv.colors)
		// Same check before the raw twin: dropping a superseded twin
		// build still needs the mapped buffers freed (they never reach
		// UploadMesh/UnloadModel on the abort path).
		if job_cancelled(job) {
			rl.MemFree(rawptr(verts))
			rl.MemFree(rawptr(norms))
			rl.MemFree(rawptr(tex))
			rl.MemFree(rawptr(cols))
			hm.preview_free(&job.pv)
			job.pv = {}
			job.ok = false
			job.cancelled = true
			return
		}
		job.verts = verts
		job.norms = norms
		job.tex = tex
		job.cols = cols
		job.nverts = nverts
		job.pitch = pitch
		// Raw-colour twin of the mesh (own buffers: models free their CPU
		// arrays on unload, so the twins never share) for a no-relaunch
		// Raw toggle.
		if job.pv.raw != nil {
			job.verts_raw, job.norms_raw, job.tex_raw, job.cols_raw, _, _ =
				voxel_build_buffers(&job.pv, job.preset, job.step, job.modter_size, job.modter_gran, job.shade, job.pv.raw)
		}
	}
}

// voxel_launch snapshots the current settings and starts a worker. The
// caller must have checked !app.pv_busy.
voxel_launch :: proc(app: ^App, key: string, full_w, full_h: int) {
	job := new(Voxel_Job)
	job.key = strings.clone(key)
	job.hm_path = strings.clone(app.hm_path)
	job.cm_path = strings.clone(app.cm_path)
	job.cs_path = strings.clone(app.cs_path)
	job.print_name = strings.clone(app.print_name)
	job.target_w = app.target_w
	job.target_l = app.target_l
	job.max_z = app.max_z
	job.step = app.step
	job.bl_id = app.bl_id
	job.preset = app.preset
	job.modter_size = app.modter_size
	job.modter_gran = app.modter_gran
	job.modter_smooth = app.modter_smooth
	job.ground = app.ground
	job.gapfill = app.gapfill
	job.optimize = app.optimize
	job.lod = app.lod
	job.budget = app.budget
	job.write_owner = app.write_owner
	job.modter_wedges = app.modter_wedges
	job.flora = app.flora
	job.flora_density = app.flora_density
	job.flora_biome = app.biome_idx
	job.flora_seed = hm.flora_seed(app.proc_seed)
	job.water_level = hm.water_level_encode(app.water_auto, app.water_pct)
	job.perceptual_colour = app.perceptual_colour
	job.colour_dither = app.colour_dither
	job.playable = app.playable
	job.play_step = app.play_step
	job.rivers = app.rivers
	job.river_strength = app.river_strength
	job.river_width = app.river_width
	job.lakes = app.lakes
	job.lake_level = app.lake_level
	job.lake_level_pct = app.lake_level_pct
	job.full_w = full_w
	job.full_h = full_h
	job.crop = app.pv_crop
	job.crop_x = app.pv_crop_x
	job.crop_y = app.pv_crop_y
	job.crop_w = app.pv_crop_w
	job.crop_h = app.pv_crop_h
	job.shade = app.pv_shade
	job.colour_source = app.gen_colour
	job.colour_theme = app.biome_idx
	if app.cave_on && app.preset == .ModTerFull {
		if len(app.cave_pts) > 0 {
			job.cave_ops = cave_snapshot_ops(app)
		}
		if app.cave_auto {
			job.cave_auto = cave_auto_cfg(app)
		}
	}
	// Paint-editor snapshot: clone the live-edited pixels so the worker
	// never touches App memory. Freed by the worker after compute (with a
	// nil-guarded delete here in case it never ran).
	if app.paint_seq > 0 && app.hm_img.rgba != nil {
		job.use_hm_override = true
		job.ov_w = app.hm_img.width
		job.ov_h = app.hm_img.height
		job.ov_rgba = make([]u8, len(app.hm_img.rgba))
		copy(job.ov_rgba, app.hm_img.rgba)
		// h16 rides along as its OWN backing array (struct assignment
		// would only copy the slice header, aliasing live App memory).
		if app.hm_img.h16 != nil && len(app.hm_img.h16) == app.hm_img.width * app.hm_img.height {
			job.ov_h16 = make([]u16, len(app.hm_img.h16))
			copy(job.ov_h16, app.hm_img.h16)
		}
	}
	// Colour snapshot: the Biome layer when selected, else live-edited
	// file colours — mirrors the Generate precedence exactly. The auto
	// colour sources synthesise their grid in preview_compute instead.
	if app.gen_colour == .File {
		if app.colour_source == .Biome && app.bm_img.rgba != nil {
			job.use_cm_override = true
			job.cm_w = app.bm_img.width
			job.cm_h = app.bm_img.height
			job.cm_rgba = make([]u8, len(app.bm_img.rgba))
			copy(job.cm_rgba, app.bm_img.rgba)
		} else if app.cm_seq > 0 && app.cm_img.rgba != nil {
			// Biome-brush snapshot: clone the live-edited colours the same way.
			job.use_cm_override = true
			job.cm_w = app.cm_img.width
			job.cm_h = app.cm_img.height
			job.cm_rgba = make([]u8, len(app.cm_img.rgba))
			copy(job.cm_rgba, app.cm_img.rgba)
		}
	}
	app.pv_job = job
	app.pv_thread = thread.create_and_start_with_data(job, voxel_worker)
	app.pv_busy = true
}

// voxel_finish joins a completed worker and commits its result (GPU upload
// + state swap + estimate text). Main thread only; call after is_done.
// A cancelled job is discarded silently (no stale commit, no built_key
// update, no failure hint): its buffers were already freed on the abort
// path, so only the grid remnants + job strings free here. Anything else
// commits whatever finished -- even a stale-but-complete job -- so
// MemAlloc'd buffers always reach UploadMesh/UnloadModel and never leak;
// the caller relaunches when the key has moved on.
voxel_finish :: proc(app: ^App) {
	thread.join(app.pv_thread)
	thread.destroy(app.pv_thread)
	app.pv_thread = nil
	app.pv_busy = false
	job := app.pv_job
	app.pv_job = nil
	if job.cancelled {
		hm.preview_free(&job.pv)
		delete(job.key)
	} else {
		delete(app.pv_built_key)
		app.pv_built_key = job.key
		job.key = "" // ownership moved to pv_built_key
		if job.ok {
			app.pv_hint = ""
			// Re-frame when entering/leaving precise crop or changing the
			// crop region; same-mode rebuilds keep the user's orbit/zoom.
			if job.crop != app.pv.precise ||
				(job.crop && (app.pv.crop_x != job.pv.crop_x ||
					app.pv.crop_y != job.pv.crop_y ||
					app.pv.crop_w != job.pv.crop_w ||
					app.pv.crop_h != job.pv.crop_h)) {
				app.pv_cam_set = false
			}
			hm.preview_free(&app.pv)
			app.pv = job.pv
			voxel_commit(app, job.verts, job.norms, job.tex, job.cols,
				job.verts_raw, job.norms_raw, job.tex_raw, job.cols_raw,
				job.nverts, job.pitch)
			app.pal_used = job.pv.used_slots
			app.pal_dom = job.pv.dom
			if app.pv.precise {
				delete(app.est_text)
				app.est_text = strings.clone(fmt.tprintf("Precise crop: %d bricks exact",
					app.pv.crop_bricks))
				cave_txt := ""
				if app.pv.est_cave > 0 {
					cave_txt = fmt.tprintf(" · cave %d", app.pv.est_cave)
				}
				delete(app.est_break)
				app.est_break = strings.clone(fmt.tprintf(
					"region %d,%d %dx%d of %dx%d · terrain bricks exact (no flora)%s",
					app.pv.crop_x, app.pv.crop_y, app.pv.crop_w, app.pv.crop_h,
					app.pv.crop_grid_w, app.pv.crop_grid_h, cave_txt))
				delete(app.stat_text)
				cstat := fmt.tprintf("h %d-%d · mean %.1f · column-top mesh (game orientation)",
					app.pv.hmin, app.pv.hmax, app.pv.hmean)
				if app.pv.play.active {
					r := app.pv.play
					verdict := "route ok" if r.route_ok else "NO route"
					cstat = fmt.tprintf("%s · play %s · cliffs %.1f%% (%d cells, limit %dpl)",
						cstat, verdict, r.cliff_after_pct, r.cliff_after_cells, r.climb_limit)
				}
				app.stat_text = strings.clone(cstat)
			} else {
				// Estimate line: total = terrain + flora (flora 0 when off,
				// so the off path reads exactly as before). Split line gains
				// the flora part only when this job had flora on.
				total := app.pv.est_bricks + app.pv.est_flora
				est_bytes := app.pv.est_bricks * app.pv.line_bytes + app.pv.header_bytes
				if job.flora {
					est_bytes = app.pv.est_bricks * app.pv.line_bytes +
						app.pv.est_flora * app.pv.flora_line_bytes +
						hm.header_bytes_for(total)
				}
				delete(app.est_text)
				app.est_text = strings.clone(fmt.tprintf("Est: ~%d bricks · ~%s",
					total, hm.format_bytes(est_bytes, context.temp_allocator)))
				// LOD / budget extras: appended only when active, so the line
				// reads exactly as before for default settings.
				lod_extra := ""
				if app.pv.lod_pct > 0 {
					lod_extra = fmt.tprintf(" · LOD %.0f%% cells", app.pv.lod_pct)
				}
				res_extra := ""
				if app.pv.eff_w > 0 && (app.pv.eff_w != app.pv.full_w || app.pv.eff_h != app.pv.full_h) {
					res_extra = fmt.tprintf(" · eff %dx%d", app.pv.eff_w, app.pv.eff_h)
				}
				delete(app.est_break)
				cave_extra := ""
				if app.pv.est_cave > 0 {
					cave_extra = fmt.tprintf(" · cave %d", app.pv.est_cave)
				}
				if job.flora {
					app.est_break = strings.clone(fmt.tprintf("top %d · fill %d · back %d%s · flora %d%s%s",
						app.pv.est_top, app.pv.est_fill, app.pv.est_back, cave_extra, app.pv.est_flora, res_extra, lod_extra))
				} else {
					app.est_break = strings.clone(fmt.tprintf("top %d · fill %d · back %d%s%s%s",
						app.pv.est_top, app.pv.est_fill, app.pv.est_back, cave_extra, res_extra, lod_extra))
				}
				delete(app.stat_text)
				stat := fmt.tprintf("h %d-%d · mean %.1f · steep %.1f%% (>%d)",
					app.pv.hmin, app.pv.hmax, app.pv.hmean, app.pv.steep_pct, app.pv.steep_drop)
				if app.pv.play.active {
					// Playability report line: route verdict + flagged cliff cells
					// and percent at the active climb limit.
					r := app.pv.play
					verdict := "route ok" if r.route_ok else "NO route"
					stat = fmt.tprintf("%s · play %s · cliffs %.1f%% (%d cells, limit %dpl)",
						stat, verdict, r.cliff_after_pct, r.cliff_after_cells, r.climb_limit)
				}
				app.stat_text = strings.clone(stat)
			}
		} else {
			hm.preview_free(&job.pv)
			if len(job.err) > 0 {
				app.pv_hint = job.err
				job.err = "" // ownership moved to pv_hint (leaked like other hints)
			} else {
				app.pv_hint = "preview failed (check heightmap/colormap/colorset)"
			}
		}
	}
	delete(job.hm_path)
	delete(job.cm_path)
	delete(job.cs_path)
	delete(job.print_name)
	if job.ov_rgba != nil {
		delete(job.ov_rgba)
	}
	if job.ov_h16 != nil {
		delete(job.ov_h16)
	}
	if job.cm_rgba != nil {
		delete(job.cm_rgba)
	}
	if job.cave_ops != nil {
		delete(job.cave_ops)
	}
	if len(job.err) > 0 {
		delete(job.err)
	}
	free(job)
}

// pal_draw renders the colorset palette overlay: one column per DIV
// group (file order, left to right), title with used/total slots, white
// borders on the top-3 mapped slots (dominant colours). Skipped when the
// pane is too small to hold it.
pal_draw :: proc(app: ^App, inner: Rect) {
	g := &app.cs_pal
	if len(g.colors) == 0 || len(g.names) == 0 {
		return
	}
	cell := 14
	gap := 4
	rows := 0
	ncols := 0
	for c in g.counts {
		rows = max(rows, c)
		if c > 0 {
			ncols += 1
		}
	}
	if rows <= 0 || ncols <= 0 {
		return
	}
	title := fmt.tprintf("Palette %d/%d", app.pal_used, len(g.colors))
	c_title := strings.clone_to_cstring(title, context.temp_allocator)
	tw := fmeasure(c_title) + 16
	w := max(8 + ncols * (cell + gap) - gap + 8, tw)
	h := 8 + 18 + rows * (cell + gap) - gap + 8
	if w > inner.w - 16 || h > inner.h - 16 {
		return
	}
	x0 := inner.x + 8
	y0 := inner.y + inner.h - 8 - h
	draw_rect(Rect{x = x0, y = y0, w = w, h = h}, rl.Color{20, 21, 25, 230})
	draw_rect_outline(Rect{x = x0, y = y0, w = w, h = h}, col_border)
	draw_label(title, x0 + 8, y0 + 6, col_text_dim)
	cy := y0 + 8 + 18
	col := 0
	for gi in 0 ..< len(g.names) {
		if g.counts[gi] <= 0 {
			continue
		}
		cx := x0 + 8 + col * (cell + gap)
		col += 1
		for i in 0 ..< g.counts[gi] {
			slot := g.starts[gi] + i
			if slot < 0 || slot >= len(g.colors) {
				continue
			}
			col := g.colors[slot]
			cc := rl.Color{
				u8(math.clamp(col.r, 0, 1) * 255),
				u8(math.clamp(col.g, 0, 1) * 255),
				u8(math.clamp(col.b, 0, 1) * 255),
				u8(math.clamp(col.a, 0, 1) * 255),
			}
			yy := cy + i * (cell + gap)
			rl.DrawRectangle(c.int(cx), c.int(yy), c.int(cell), c.int(cell), cc)
			for d in app.pal_dom {
				if d == slot {
					rl.DrawRectangleLines(c.int(cx), c.int(yy), c.int(cell), c.int(cell), col_white)
				}
			}
		}
	}
}

// Brick-count thresholds for the live estimate (never block generation;
// the estimate line just changes colour + gains a warning suffix).
// Boundaries are exclusive: exactly 350k reads normal, 350001 warns.
BRICK_WARN  :: 350_000 // orange: may strain non-dedicated servers
BRICK_LIMIT :: 1_000_000 // red: exceeds the game's brick limit

// brick_level maps an estimated brick count to 0 (normal), 1 (warn) or
// 2 (over the limit). Pure function so the exact boundaries are
// headless-testable.
brick_level :: proc(bricks: int) -> int {
	if bricks > BRICK_LIMIT {
		return 2
	}
	if bricks > BRICK_WARN {
		return 1
	}
	return 0
}

// est_total_bricks is the live estimate including flora (est_flora is 0
// when flora is off, so the off path is unchanged). Colour/warn levels
// read the total; the MAX_BRICKS generation preflight stays terrain-only
// by user decision (flora has no cap).
est_total_bricks :: proc(app: ^App) -> int {
	return app.pv.est_bricks + app.pv.est_flora
}

// est_line_color picks the estimate text colour from the preview's brick
// estimate (unknown/-- reads normal text).
est_line_color :: proc(app: ^App) -> rl.Color {
	if app.est_text == "" {
		return col_text
	}
	switch brick_level(est_total_bricks(app)) {
	case 2:
		return col_danger
	case 1:
		return col_warn
	}
	return col_text
}

// est_warn_suffix is the short warning appended to the estimate at the
// warn/limit levels ("" when normal or unknown).
est_warn_suffix :: proc(app: ^App) -> string {
	if app.est_text == "" {
		return ""
	}
	switch brick_level(est_total_bricks(app)) {
	case 2:
		return "  — exceeds the game brick limit"
	case 1:
		return "  — may be unstable on non-dedicated servers"
	}
	return ""
}

// flora_warn_suffix is the short warning appended when the flora part of
// the estimate passes the generate-time warn threshold (same spirit as
// the generate warning, short enough for the header line).
flora_warn_suffix :: proc(app: ^App) -> string {
	if app.est_text == "" {
		return ""
	}
	if app.pv.est_flora > hm.FLORA_WARN_BRICKS {
		return "  — flora may be unstable (lower density)"
	}
	return ""
}

// voxel_draw renders the 3D pane: orbit camera + model, clipped to r.
// Left-drag orbits, wheel zooms, right-drag pans on the ground plane.
voxel_draw :: proc(ui: ^UI, app: ^App, r: Rect) {
	draw_rect_outline(r, col_border)
	header_h := 76 if !app.pv_crop else 96
	inner := Rect{x = r.x + 1, y = r.y + header_h, w = r.w - 2, h = r.h - header_h - 1}
	if inner.w < 50 || inner.h < 50 {
		return
	}
	title := "3D voxel preview (steps, not slopes)"
	title_col := col_text_dim
	if app.pv_crop {
		title = "PRECISE CROP — exact .bls bricks (game grid)"
		title_col = col_accent
	}
	draw_label(title, r.x + 8, r.y + 4, title_col)
	checkbox(ui, Rect{x = r.x + r.w - 92, y = r.y + 2, w = 84, h = 16}, "Shade", &app.pv_shade,
		tip = "Shade 3D faces for a depth cue (helps read white maps).")
	checkbox(ui, Rect{x = r.x + r.w - 92 - 70, y = r.y + 2, w = 70, h = 16}, "Raw", &app.pv_show_raw,
		tip = "Show raw pre-palette-mapping pixel colours in the 3D preview.")
	checkbox(ui, Rect{x = r.x + r.w - 92 - 140, y = r.y + 2, w = 70, h = 16}, "Pal", &app.pv_show_pal,
		tip = "Show the colourset palette overlay in the 3D viewport corner.")
	checkbox(ui, Rect{x = r.x + r.w - 92 - 210, y = r.y + 2, w = 66, h = 16}, "Water", &app.pv_show_water,
		tip = "Show a translucent water plane at the water level (view only).")
	checkbox(ui, Rect{x = r.x + r.w - 92 - 280, y = r.y + 2, w = 66, h = 16}, "Crop", &app.pv_crop,
		tip = "Precise crop: compute the region at full pipeline resolution (exact .bls bricks).")
	est_y := r.y + 22
	if app.pv_crop {
		cy := r.y + 20
		cx := r.x + 8
		draw_label("X", cx, cy + 2, col_text_dim)
		cx += 14
		_ = int_box(ui, ID_CROP_X, Rect{x = cx, y = cy, w = 46, h = 18}, &app.pv_crop_x,
			tip = "Crop X origin in generation-grid cells (game orientation; pixels for classic/Layered, base cells for Full).")
		cx += 50
		draw_label("Y", cx, cy + 2, col_text_dim)
		cx += 14
		_ = int_box(ui, ID_CROP_Y, Rect{x = cx, y = cy, w = 46, h = 18}, &app.pv_crop_y,
			tip = "Crop Y origin in generation-grid cells (game orientation).")
		cx += 50
		draw_label("W", cx, cy + 2, col_text_dim)
		cx += 16
		_ = int_box(ui, ID_CROP_W, Rect{x = cx, y = cy, w = 46, h = 18}, &app.pv_crop_w,
			tip = "Crop width in generation-grid cells (snapped outward to alignment; max 128x128 cells).")
		cx += 50
		draw_label("H", cx, cy + 2, col_text_dim)
		cx += 14
		_ = int_box(ui, ID_CROP_H, Rect{x = cx, y = cy, w = 46, h = 18}, &app.pv_crop_h,
			tip = "Crop height in generation-grid cells (snapped outward to alignment; max 128x128 cells).")
		cx += 54
		draw_label("crop cells (x,y,w,h) · snapped to preset alignment", cx, cy + 2, col_text_dim)
		est_y = r.y + 42
	}
	tip_rect(ui, inner, "3D preview: left-drag orbit, right-drag pan, mouse wheel zoom.")
	// Estimate reads orange past 350k, red past 1M (+ warning suffix);
	// the exact save size beside it always stays normal text.
	est := app.est_text if app.est_text != "" else "Est: --"
	size := app.size_text if app.size_text != "" else "Save: --"
	eline := fmt.tprintf("%s%s%s", est, est_warn_suffix(app), flora_warn_suffix(app))
	draw_label(eline, r.x + 8, est_y, est_line_color(app))
	c_eline := strings.clone_to_cstring(eline, context.temp_allocator)
	ew := fmeasure(c_eline)
	draw_label(size, r.x + 8 + ew + 16, est_y, col_text)
	// Breakdown of the estimate (parts sum to ~N by construction).
	brk := app.est_break if app.est_break != "" else "top -- · fill -- · back --"
	draw_label(brk, r.x + 8, est_y + 18, col_text_dim)
	// Terrain sparkline: 16 histogram bars + min/max/mean/steep text.
	// Flat maps read as one tall bar, spiky maps spread across bins.
	stx := r.x + 8
	sty := est_y + 36
	hmax_bin := 0
	for b in app.pv.hist {
		hmax_bin = max(hmax_bin, b)
	}
	if app.stat_text != "" && hmax_bin > 0 {
		for i in 0 ..< 16 {
			bh := 2
			if hmax_bin > 0 {
				bh = max(2, app.pv.hist[i] * 14 / hmax_bin)
			}
			rl.DrawRectangle(c.int(stx + i * 8), c.int(sty + 14 - bh), 6, c.int(bh), col_text_dim)
		}
		draw_label(app.stat_text, stx + 16 * 8 + 8, sty, col_text_dim)
	} else {
		draw_label("h -- · mean -- · steep --", stx, sty, col_text_dim)
	}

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
	if app.pv_show_raw && app.pv_has_raw {
		rl.DrawModel(app.pv_model_raw, rl.Vector3{0, 0, 0}, 1, col_white)
	} else if app.pv_has_model {
		rl.DrawModel(app.pv_model, rl.Vector3{0, 0, 0}, 1, col_white)
	}
	// Water plane toggle (view-only): translucent surface at the resolved
	// water level, using the same voxel_y exaggeration as the terrain so the
	// plane sits exactly where the height grid meets the setting. A quarter
	// plate lift keeps a sea-level plane visible over coplanar seafloor cells
	// without reaching the next land plate.
	if app.pv_show_water && app.pv.water_valid && app.pv_has_model {
		is_mod := hm.preset_is_modter(app.preset)
		wy := voxel_y(app.pv.water_plate, app.step, is_mod)
		wy += voxel_y(1, app.step, is_mod) * 0.25
		size := rl.Vector2{f32(app.pv.w) * app.pv.pitch, f32(app.pv.h) * app.pv.pitch}
		rl.BeginBlendMode(rl.BlendMode.ALPHA)
		rl.DrawPlane(rl.Vector3{0, wy, 0}, size, rl.Color{56, 152, 224, 96})
		rl.EndBlendMode()
	}
	rl.EndMode3D()
	rlgl.SetMatrixProjection(old_proj)
	rlgl.Viewport(0, 0, c.int(sw), c.int(sh))
	// Palette overlay inside the viewport scissor (bottom-left): DIV
	// groups as columns, file order left to right.
	if app.pv_show_pal {
		pal_draw(app, inner)
	}
	rl.EndScissorMode()
	if app.pv_crop {
		// Clear mode indicator: accent border + corner tag inside the pane.
		rl.DrawRectangleLinesEx(
			rl.Rectangle{f32(inner.x), f32(inner.y), f32(inner.w), f32(inner.h)},
			2,
			col_accent,
		)
		tag := "PRECISE CROP"
		c_tag := strings.clone_to_cstring(tag, context.temp_allocator)
		tw := fmeasure(c_tag)
		draw_rect(Rect{x = inner.x + inner.w - tw - 20, y = inner.y + 6, w = tw + 12, h = 20}, rl.Color{20, 21, 25, 220})
		draw_label(tag, inner.x + inner.w - tw - 14, inner.y + 8, col_accent)
	}
	if !app.pv_has_model || (app.pv_crop && app.pv_hint != "") {
		hint := app.pv_hint if app.pv_hint != "" else "loading preview…"
		hc := col_text_dim if !app.pv_has_model else col_warn
		draw_label(hint, inner.x + 8, inner.y + 8, hc)
	}
	if app.pv_busy {
		draw_label("rebuilding preview…", inner.x + 8, inner.y + 8, col_text_dim)
	}
}
