package utils

import "core:fmt"
import "core:math"
import "core:strings"
import "core:time"

// Precise crop preview: run the REAL pipeline stages (height/colour prep,
// colour source/FX, gapfill, optimize/LOD, ModTer wedge/Layered or ModTer
// Full autotile, emission) so the bricks inside a capped region match the
// saved .bls brick-for-brick.
//
// Coordinates: x/y/w/h are generation-grid cells in game orientation (the
// grid AFTER the pipeline's X mirror) — pixels for classic/Layered presets,
// base cells (gran/4 px per axis) for ModTer Full. With a brick budget the
// grid is the budget's chosen effective grid, so coordinates are in that
// grid (the reported snapped region and grid_w/h say which). The requested
// rectangle is clipped to the map and snapped outward to the preset's merge
// alignment (classic optimize block size, Full's largest possible piece
// span; LOD uses 1) and capped at PREVIEW_CROP_MAX_CELLS cells.
//
// A brick belongs to the crop when its emitted world CENTER lies inside the
// region's world rectangle [pitch*x, pitch*(x+w)) x [pitch*y, pitch*(y+h)).
// This is the same rule the proof filter uses; a merged/piece brick that
// straddles a boundary is included whole or excluded whole, never split.
//
// Stage strategy:
//   * image load/resize, colour source + mapping + FX, height finalize and
//     classic gapfill run through the shared pipeline procs on the full grid
//     (global min/max grounding, Full smoothing, colour FX must match save);
//   * classic optimize / LOD / wedge census run through the shared stage
//     procs (full grid for LOD because its groups are globally greedy, cheap
//     linear passes otherwise);
//   * the heavy brick emission is filtered to the region (classic) or runs
//     the real ModTer tiler on a padded grid window plus a dependency halo
//     and emits only pieces whose center falls in the region (Full);
//   * the voxel mesh shown in the 3D pane is the preview model's per-cell
//     column mesh (step-shaped columns, game orientation), not decoded
//     ramp/wedge/corner solids; the brick lines and exact count are the real
//     pipeline output. Flora (when enabled) is not part of the crop.

PREVIEW_CROP_MAX_CELLS :: 128 * 128

Crop_Result :: struct {
	ok:          bool,
	cancelled:   bool,
	err:         string, // owned heap message when ok=false and !cancelled
	bricks:      string, // owned CRLF brick lines (terrain only)
	brick_count: int,
	pv:          Preview,
	x:           int, // snapped region in generation cells (game grid)
	y:           int,
	w:           int,
	h:           int,
	grid_w:      int, // full generation grid dims (cells; effective after budget)
	grid_h:      int,
}

crop_result_destroy :: proc(r: ^Crop_Result) {
	if len(r.err) > 0 {
		delete(r.err)
	}
	if len(r.bricks) > 0 {
		delete(r.bricks)
	}
	preview_free(&r.pv)
	r^ = {}
}

// full_align_span is the largest piece span the Full tiler can produce for a
// granularity (k * gran <= 64 studs, k power of two up to 16, base 1).
full_align_span :: proc(gran: int) -> int {
	g := modter_gran_valid(gran)
	for s := 16; s >= 2; s >>= 1 {
		if s * g <= MODTER_MAX_SIZE {
			return s
		}
	}
	return 1
}

// crop_snap_region clips the requested rect to the grid, then snaps the
// edges outward to the merge alignment (map edges stay at the map edge).
crop_snap_region :: proc(rx, ry, rw, rh, gw, gh, ax, ay: int) -> (x0, y0, x1, y1: int) {
	if rw <= 0 || rh <= 0 || gw <= 0 || gh <= 0 {
		return 0, 0, 0, 0
	}
	axv := max(ax, 1)
	ayv := max(ay, 1)
	cx0 := clamp(rx, 0, gw)
	cy0 := clamp(ry, 0, gh)
	cx1 := clamp(rx + rw, 0, gw)
	cy1 := clamp(ry + rh, 0, gh)
	if cx1 <= cx0 || cy1 <= cy0 {
		return 0, 0, 0, 0
	}
	x0 = (cx0 / axv) * axv
	y0 = (cy0 / ayv) * ayv
	x1 = ((cx1 + axv - 1) / axv) * axv
	y1 = ((cy1 + ayv - 1) / ayv) * ayv
	x1 = min(x1, gw)
	y1 = min(y1, gh)
	if x1 < x0 {
		x1 = x0
	}
	if y1 < y0 {
		y1 = y0
	}
	return x0, y0, x1, y1
}

crop_dom_counts :: proc(slot_n: [64]int) -> (used: int, dom: [3]int) {
	dom = [3]int{-1, -1, -1}
	for s in 0 ..< 64 {
		if slot_n[s] == 0 {
			continue
		}
		used += 1
		for k in 0 ..< 3 {
			if dom[k] < 0 || slot_n[s] > slot_n[dom[k]] {
				if k <= 1 {
					dom[2] = dom[1]
				}
				if k == 0 {
					dom[1] = dom[0]
					dom[0] = s
				} else if k == 1 {
					dom[1] = s
				} else {
					dom[2] = s
				}
				break
			}
		}
	}
	return used, dom
}

// crop_fill_pv_stats fills the display Preview's hist/hmin/hmax/mean/steep
// from the crop grid (same binning/threshold as preview.odin, for shared UI
// header use and the palette overlay).
crop_fill_pv_stats :: proc(pv: ^Preview, brick_h: int, is_modter: bool) {
	if len(pv.heights) == 0 {
		return
	}
	w, h := pv.w, pv.h
	hmin, hmax := pv.heights[0], pv.heights[0]
	hsum := 0
	for v in pv.heights {
		hmin = min(hmin, v)
		hmax = max(hmax, v)
		hsum += v
	}
	steep := 0
	for row in 0 ..< h {
		for col in 0 ..< w {
			hv := pv.heights[row*w+col]
			drop := false
			if row > 0 && hv-pv.heights[(row-1)*w+col] > brick_h {
				drop = true
			}
			if row < h - 1 && hv-pv.heights[(row+1)*w+col] > brick_h {
				drop = true
			}
			if col > 0 && hv-pv.heights[row*w+col-1] > brick_h {
				drop = true
			}
			if col < w - 1 && hv-pv.heights[row*w+col+1] > brick_h {
				drop = true
			}
			if is_modter {
				if row > 0 && col > 0 && hv-pv.heights[(row-1)*w+col-1] > brick_h {
					drop = true
				}
				if row > 0 && col < w - 1 && hv-pv.heights[(row-1)*w+col+1] > brick_h {
					drop = true
				}
				if row < h - 1 && col > 0 && hv-pv.heights[(row+1)*w+col-1] > brick_h {
					drop = true
				}
				if row < h - 1 && col < w - 1 && hv-pv.heights[(row+1)*w+col+1] > brick_h {
					drop = true
				}
			}
			if drop {
				steep += 1
			}
		}
	}
	hist := [16]int{}
	span := hmax - hmin
	for v in pv.heights {
		b := 0
		if span > 0 {
			b = 15 * (v - hmin) / span
		}
		hist[b] += 1
	}
	pv.hist = hist
	pv.hmin = hmin
	pv.hmax = hmax
	pv.hmean = f32(hsum) / f32(len(pv.heights))
	pv.steep_pct = 100 * f32(steep) / f32(w * h)
	pv.steep_drop = brick_h
}

crop_center_inside :: proc(x, y, lo_x, hi_x, lo_y, hi_y: f32) -> bool {
	return x >= lo_x && x < hi_x && y >= lo_y && y < hi_y
}

// crop_cave_volume_crop slices a game-oriented Cave_Volume to the tiler
// window so cave_build_plan sees the same local grid as the windowed plan.
// Caller owns the returned volume (cave_volume_destroy).
crop_cave_volume_crop :: proc(
	src: ^Cave_Volume,
	x0, y0, w, h: int,
	allocator := context.allocator,
) -> Cave_Volume {
	v := cave_volume_alloc(w, h, src.layers, allocator)
	if src == nil || src.w <= 0 || src.h <= 0 || len(src.portal) != src.w * src.h {
		return v
	}
	for row in 0 ..< h {
		sr := y0 + row
		if sr < 0 || sr >= src.h {
			continue
		}
		for col in 0 ..< w {
			sc := x0 + col
			if sc < 0 || sc >= src.w {
				continue
			}
			si := sr*src.w + sc
			di := row*w + col
			v.portal[di] = src.portal[si]
			v.ring_lo[di] = src.ring_lo[si]
			v.ring_hi[di] = src.ring_hi[si]
			for k in 0 ..< min(v.words, src.words) {
				v.bits[di*v.words+k] = src.bits[si*src.words+k]
			}
		}
	}
	return v
}

// crop_compute runs the precise crop pipeline. `p` carries every generation
// setting exactly as generate() consumes it (out_path/flora are ignored;
// times stage stamps are filled when provided).
crop_compute :: proc(
	p: Generate_Params,
	req_x, req_y, req_w, req_h: int,
) -> (
	res: Crop_Result,
) {
	t0 := time.now()

	// Same target validation as generate before any allocation.
	if p.target_w < 0 || p.target_l < 0 {
		res.err = fmt.aprintf("invalid target size %dx%d (0 = native)", p.target_w, p.target_l)
		return res
	}
	if p.target_w > 0 && p.target_l > 0 &&
		i64(p.target_w) * i64(p.target_l) > i64(MAX_PIXELS) {
		res.err = fmt.aprintf(
			"too big: target %dx%d exceeds the %d column limit",
			p.target_w,
			p.target_l,
			MAX_PIXELS,
		)
		return res
	}

	is_modter := preset_is_modter(p.preset)
	is_full := p.preset == .ModTerFull
	full_gran := modter_gran_valid(p.modter_gran)
	small, large := preset_bricks(p.preset)
	wedge: BrickDef
	needs_cm := p.colour_source == .File
	cm_opts := Color_Map_Opts{perceptual = p.perceptual_colour, dither = p.colour_dither}

	// --- load heightmap (or paint-editor override) ---
	hm_img, hm_err, hm_ok := load_hm_at(p, p.target_w, p.target_l)
	if !hm_ok {
		res.err = fmt.aprintf("%s", hm_err)
		return res
	}
	defer {
		if hm_img.rgba != nil {
			delete(hm_img.rgba)
		}
		if hm_img.h16 != nil {
			delete(hm_img.h16)
		}
	}
	w, h := hm_img.width, hm_img.height
	if w <= 0 || h <= 0 {
		res.err = fmt.aprintf("heightmap is empty")
		return res
	}
	if w * h > MAX_PIXELS && (p.budget <= 0 || is_full) {
		res.err = fmt.aprintf(
			"too big: %dx%d = %d columns (limit %d), set Width/Height to downscale",
			w,
			h,
			w * h,
			MAX_PIXELS,
		)
		return res
	}

	// --- load colormap (File source only; auto sources need none) ---
	if needs_cm && p.cm_path == "" && !(p.use_cm_override && p.cm_override.rgba != nil) {
		res.err = fmt.aprintf("no colormap selected")
		return res
	}
	cm_img: ImageRGBA
	defer {
		if cm_img.rgba != nil {
			delete(cm_img.rgba)
		}
		if cm_img.h16 != nil {
			delete(cm_img.h16)
		}
	}
	if needs_cm {
		ci, cerr, cok := load_cm_at(p, w, h)
		if !cok {
			res.err = fmt.aprintf("%s", cerr)
			return res
		}
		cm_img = ci
		if cm_img.width != w || cm_img.height != h {
			res.err = fmt.aprintf("colormap size mismatch after resize")
			return res
		}
	}

	// --- load colorset ---
	if p.cs_path == "" {
		res.err = fmt.aprintf("no colorset selected")
		return res
	}
	cs, cs_ok := load_colorset(p.cs_path)
	if !cs_ok {
		res.err = fmt.aprintf("cannot load colorset: %s", p.cs_path)
		return res
	}
	defer colorset_destroy(&cs)
	if p.times != nil {
		p.times.load = time.duration_seconds(time.since(t0))
	}
	if gen_cancelled(p) {
		res.cancelled = true
		return res
	}
	t1 := time.now()

	// --- brick-budget autopilot (classic/Layered only, same as generate) ---
	if !is_full && p.budget > 0 {
		choice, cerr := budget_choose(p, &cs, w, h)
		if cerr != "" {
			if cerr == "cancelled" || gen_cancelled(p) {
				res.cancelled = true
			} else {
				res.err = fmt.aprintf("%s", cerr)
			}
			return res
		}
		if choice.w != w || choice.h != h {
			delete(hm_img.rgba)
			delete(hm_img.h16)
			hm_img = {}
			hi, herr, hok := load_hm_at(p, choice.w, choice.h)
			if !hok {
				res.err = fmt.aprintf("%s", herr)
				return res
			}
			hm_img = hi
			w, h = hm_img.width, hm_img.height
			if w * h > MAX_PIXELS {
				res.err = fmt.aprintf(
					"too big: %dx%d = %d columns (limit %d), set Width/Height to downscale",
					w,
					h,
					w * h,
					MAX_PIXELS,
				)
				return res
			}
			if needs_cm {
				delete(cm_img.rgba)
				delete(cm_img.h16)
				cm_img = {}
				ci, cerr2, cok := load_cm_at(p, w, h)
				if !cok {
					res.err = fmt.aprintf("%s", cerr2)
					return res
				}
				cm_img = ci
				if cm_img.width != w || cm_img.height != h {
					res.err = fmt.aprintf("colormap size mismatch after resize")
					return res
				}
			}
		}
	}
	if gen_cancelled(p) {
		res.cancelled = true
		return res
	}
	if is_modter && !print_name_valid(p.print_name) {
		res.err = fmt.aprintf(
			"invalid print name '%s': must be one word without quotes or control characters",
			p.print_name,
		)
		return res
	}

	// --- generation grid dims / preset geometry ---
	grid_w, grid_h := w, h
	scale := 1
	if is_full {
		scale = modter_gran_scale(full_gran)
		grid_w = (w + scale - 1) / scale
		grid_h = (h + scale - 1) / scale
		pieces := modter_pieces(full_gran)
		small = pieces.cube[MT_HFULL]
		large = small
	} else if is_modter {
		cube, wdef := modter_set(modter_valid_size(p.modter_size))
		small, large = cube, cube
		wedge = wdef
	}

	align_x, align_y := 1, 1
	if is_full {
		align_x = full_align_span(full_gran)
		align_y = align_x
	} else if p.do_optimize && !is_modter && !p.lod {
		akx, aky := merge_ratio(small, large)
		if akx >= 2 && aky >= 2 {
			align_x, align_y = akx, aky
		}
	}

	x0, y0, x1, y1 := crop_snap_region(req_x, req_y, req_w, req_h, grid_w, grid_h, align_x, align_y)
	if x1 <= x0 || y1 <= y0 {
		res.err = fmt.aprintf(
			"crop region is empty or outside the %dx%d cell grid",
			grid_w,
			grid_h,
		)
		return res
	}
	tw, th := x1-x0, y1-y0
	if tw * th > PREVIEW_CROP_MAX_CELLS {
		res.err = fmt.aprintf(
			"crop region too large: %dx%d cells (limit %d cells)",
			tw,
			th,
			PREVIEW_CROP_MAX_CELLS,
		)
		return res
	}

	pitch_x := f32(small.shape_x) * 0.5
	pitch_y := f32(small.shape_y) * 0.5
	if is_full {
		pitch_x = modter_step_px(full_gran)
		pitch_y = pitch_x
	}
	lo_x := pitch_x * f32(x0)
	hi_x := pitch_x * f32(x1)
	lo_y := pitch_y * f32(y0)
	hi_y := pitch_y * f32(y1)

	out_h: []int
	out_c: []ColorF
	out_raw: []ColorF
	brick_count := 0
	slot_n: [64]int
	crop_cave_count := 0
	crop_cave_boxes: []Preview_Box
	crop_play: Play_Report
	crop_water_plate := 0
	crop_water_valid := false

	if is_full {
		// --- ModTer Full: full-grid surface prep (global max_z/ground/
		// smooth + colour FX must match save), then the real tiler on a
		// padded grid window and emit only pieces centered in the region. ---
		hf, hf_ok := heights_f32_from_image(hm_img, context.temp_allocator)
		if !hf_ok {
			res.err = fmt.aprintf("height conversion failed")
			return res
		}
		px_cols: []u8
		synth: []u8
		if needs_cm {
			pc, cok := map_colors_opts(cm_img, cs, cm_opts, context.temp_allocator)
			if !cok {
				res.err = fmt.aprintf("colour mapping failed")
				return res
			}
			px_cols = pc
			if gen_cancelled(p) {
				res.cancelled = true
				return res
			}
		} else {
			synth = synth_colours(hf, w, h, p.colour_source, p.colour_theme, p.colour_seed, p.cancel)
			if synth == nil {
				res.cancelled = true
				return res
			}
			img := ImageRGBA{width = w, height = h, pixel_bytes = 4, rgba = synth}
			pc, cok := map_colors_opts(img, cs, cm_opts, context.temp_allocator)
			if !cok {
				res.err = fmt.aprintf("colour mapping failed")
				return res
			}
			px_cols = pc
			if gen_cancelled(p) {
				res.cancelled = true
				return res
			}
		}
		plates := make([]f32, w*h, context.temp_allocator)
		have_h16 := hm_img.h16 != nil && len(hm_img.h16) == w*h
		if have_h16 {
			for i in 0 ..< w*h {
				plates[i] = hf[i] * 255.0
			}
		} else {
			for i in 0 ..< w*h {
				plates[i] = math.round(hf[i] * 255.0)
			}
		}
		cw, ch := grid_w, grid_h
		hf_cell := modter_reduce_heights(plates, w, h, cw, ch, scale, context.temp_allocator)
		cc := modter_reduce_colours(px_cols, w, h, cw, ch, scale, context.temp_allocator)
		surf := modter_prepare_heights(
			hf_cell,
			cw,
			ch,
			p.max_z,
			full_gran,
			p.modter_smooth,
			context.temp_allocator,
			p.cancel,
		)
		if surf == nil {
			if gen_cancelled(p) {
				res.cancelled = true
				return res
			}
			res.err = fmt.aprintf("surface preparation failed")
			return res
		}
		// Playability pass and optional caves run on the full cell grid in
		// source orientation, before the X mirror (exact generate order).
		if p.playable {
			crop_play = playability_apply(surf, cw, ch, full_gran, p.play_step, MODTER_QUANTUM)
		}
		cave_vol := Cave_Volume{}
		defer cave_volume_destroy(&cave_vol)
		have_caves := len(p.cave_ops) > 0 || p.cave_auto.enabled
		if have_caves {
			if len(p.cave_ops) > 0 {
				cave_vol = cave_rasterize(p.cave_ops, cw, ch, full_gran)
				_ = cave_apply_tunnel_mouths(surf, cw, ch, full_gran, p.cave_ops, &cave_vol)
			}
			if p.cave_auto.enabled {
				auto_vol := cave_auto_build(surf, cw, ch, full_gran, p.cave_auto)
				cave_volume_merge(&cave_vol, &auto_vol)
				cave_volume_destroy(&auto_vol)
			}
			_ = cave_apply_portals(surf, cw, ch, &cave_vol, full_gran)
			cave_clamp_volume(&cave_vol, surf, cw, ch, full_gran)
		}
		mirror_columns(surf, cw, ch)
		mirror_columns(cc, cw, ch)
		if have_caves {
			cave_mirror_columns(&cave_vol)
		}
		cave_mask: []u8 = nil
		if have_caves {
			cave_mask = cave_shell_mask(&cave_vol)
		}
		defer if cave_mask != nil {
			delete(cave_mask)
		}
		fwtr_full := flora_water_for(surf, cw, ch, p.water_level)
		crop_water_plate = fwtr_full.sea if fwtr_full.valid else 0
		crop_water_valid = fwtr_full.valid
		if gen_cancelled(p) {
			res.cancelled = true
			return res
		}
		if p.times != nil {
			p.times.mapping = time.duration_seconds(time.since(t1))
		}
		t2 := time.now()

		span := align_x
		margin := 3 * span + 4
		wx0 := max(0, x0 - margin)
		wx0 = (wx0 / span) * span
		wy0 := max(0, y0 - margin)
		wy0 = (wy0 / span) * span
		wx1 := min(cw, x1 + margin)
		wy1 := min(ch, y1 + margin)
		ww, wh := wx1-wx0, wy1-wy0
		if ww <= 0 || wh <= 0 {
			res.err = fmt.aprintf("crop window is empty")
			return res
		}
		win_s := make([]int, ww*wh, context.temp_allocator)
		win_c := make([]u8, ww*wh, context.temp_allocator)
		for r in 0 ..< wh {
			gbase := (wy0 + r) * cw + wx0
			lbase := r * ww
			for c in 0 ..< ww {
				win_s[lbase+c] = surf[gbase+c]
				win_c[lbase+c] = cc[gbase+c]
			}
		}
		win_mask: []u8 = nil
		if cave_mask != nil {
			win_mask = make([]u8, ww*wh, context.temp_allocator)
			for r in 0 ..< wh {
				gbase := (wy0 + r) * cw + wx0
				lbase := r * ww
				for c in 0 ..< ww {
					win_mask[lbase+c] = cave_mask[gbase+c]
				}
			}
		}
		plan, tiled_cancelled := modter_tile(win_s, win_c, ww, wh, full_gran, p.do_gapfill, p.cancel, win_mask)
		defer modter_plan_destroy(&plan)
		if tiled_cancelled || gen_cancelled(p) {
			res.cancelled = true
			return res
		}
		if have_caves && !cave_volume_empty(&cave_vol) {
			win_vol := crop_cave_volume_crop(&cave_vol, wx0, wy0, ww, wh)
			defer cave_volume_destroy(&win_vol)
			if !cave_volume_empty(&win_vol) {
				_, _, _ = cave_build_plan(&plan, &win_vol)
			}
		}

		bb := strings.builder_make()
		prt := p.print_name
		for pi in 0 ..< len(plan.pieces) {
			if pi % 4096 == 0 && gen_cancelled(p) {
				strings.builder_destroy(&bb)
				res.cancelled = true
				return res
			}
			pc := plan.pieces[pi]
			gcol := wx0 + pc.col
			grow := wy0 + pc.row
			bx := cell_center(gcol, pitch_x, pc.span)
			by := cell_center(grow, pitch_y, pc.span)
			if !crop_center_inside(bx, by, lo_x, hi_x, lo_y, hi_y) {
				continue
			}
			ci := int(pc.color)
			pstep := modter_step(pc.size)
			cube := modter_plan_def(
				&plan,
				Modter_Piece{size = pc.size, kind = MT_CUBE, class = MT_HFULL},
			)
			if pc.backing {
				bottom := pc.pbot - pstep
				brick_line(&bb, cube.ui_name, bx, by, brick_z(bottom, pstep), 0, ci, p.bl_id, p.write_owner, prt)
				brick_count += 1
			}
			b := pc.pbot
			for _ in 0 ..< pc.fillers {
				b -= pstep
				brick_line(&bb, cube.ui_name, bx, by, brick_z(b, pstep), 0, ci, p.bl_id, p.write_owner, prt)
				brick_count += 1
			}
			if pc.fill_last >= 0 {
				ld := modter_plan_def(
					&plan,
					Modter_Piece{size = pc.size, kind = MT_CUBE, class = pc.fill_last},
				)
				lh := ld.shape_z
				brick_line(&bb, ld.ui_name, bx, by, brick_z(b - lh, lh), 0, ci, p.bl_id, p.write_owner, prt)
				brick_count += 1
			}
			def := modter_plan_def(&plan, pc)
			brick_line(&bb, def.ui_name, bx, by, brick_z(pc.pbot, def.shape_z), pc.angle, ci, p.bl_id, p.write_owner, prt)
			brick_count += 1
		}
		// Optional cave/arch shell bricks (local window plan; filtered by
		// the same center rule, and carried as Preview_Box for the crop mesh).
		cave_boxes_list := make([dynamic]Preview_Box)
		defer delete(cave_boxes_list)
		for cbi in 0 ..< len(plan.cave_bricks) {
			if cbi % 4096 == 0 && gen_cancelled(p) {
				strings.builder_destroy(&bb)
				res.cancelled = true
				return res
			}
			cb := plan.cave_bricks[cbi]
			gcol := wx0 + cb.col
			grow := wy0 + cb.row
			bx := cell_center(gcol, pitch_x, 1)
			by := cell_center(grow, pitch_y, 1)
			if !crop_center_inside(bx, by, lo_x, hi_x, lo_y, hi_y) {
				continue
			}
			def := cave_brick_def(&plan, cb)
			brick_line(&bb, def.ui_name, bx, by, brick_z(cb.bottom, def.shape_z), cb.angle, int(cb.color), p.bl_id, p.write_owner, prt)
			brick_count += 1
			crop_cave_count += 1
			ci := clamp(int(cb.color), 0, max(cs.count - 1, 0))
			col := cs.colors[ci] if cs.count > 0 else ColorF{1, 1, 1, 1}
			append(&cave_boxes_list, Preview_Box{
				col = gcol - x0,
				row = grow - y0,
				bottom = cb.bottom,
				rise = cb.rise,
				size = cb.size,
				color = col,
			})
		}
		if len(cave_boxes_list) > 0 {
			boxes := make([]Preview_Box, len(cave_boxes_list))
			copy(boxes, cave_boxes_list[:])
			crop_cave_boxes = boxes
		}
		res.bricks = strings.to_string(bb)

		// Display grid: the prepared Full surface in the region (game
		// orientation), mapped colours + raw sampled source colours.
		out_h = make([]int, tw*th)
		out_c = make([]ColorF, tw*th)
		out_raw = make([]ColorF, tw*th)
		for tr in 0 ..< th {
			grow := y0 + tr
			for tc in 0 ..< tw {
				gcol := x0 + tc
				gi := grow*cw + gcol
				ci := int(cc[gi])
				o := tr*tw + tc
				out_h[o] = surf[gi]
				if ci < cs.count {
					out_c[o] = cs.colors[ci]
				} else {
					out_c[o] = ColorF{r = 1, g = 0, b = 1, a = 0}
				}
				if ci >= 0 && ci < 64 {
					slot_n[ci] += 1
				}
				img_cell_col := cw - 1 - gcol
				px := min(img_cell_col*scale + scale/2, w - 1)
				py := min(grow*scale + scale/2, h - 1)
				raw_src := cm_img.rgba if needs_cm else synth
				off := (py*w + px) * 4
				if raw_src != nil && off + 3 < len(raw_src) {
					out_raw[o] = ColorF{
						r = f32(raw_src[off]) / 255,
						g = f32(raw_src[off+1]) / 255,
						b = f32(raw_src[off+2]) / 255,
						a = f32(raw_src[off+3]) / 255,
					}
				} else {
					out_raw[o] = out_c[o]
				}
			}
		}
		if p.times != nil {
			p.times.emit = time.duration_seconds(time.since(t2))
			p.times.write = 0
		}
	} else {
		// --- classic / ModTer Layered: shared classic_prepare (colour source,
		// colour FX, finalize, mirror, gapfill) on the full grid, then shared
		// optimize/LOD/wedge stages and region-filtered emission. ---
		g, gerr, gok := classic_prepare(p, cs, hm_img, cm_img)
		if !gok {
			if gerr == "cancelled" || gen_cancelled(p) {
				res.cancelled = true
			} else {
				res.err = fmt.aprintf("%s", gerr)
			}
			return res
		}
		defer cp_grid_destroy(&g)
		crop_play = g.play
		fwtr_full := flora_water_for(g.heights, g.w, g.h, p.water_level)
		crop_water_plate = fwtr_full.sea if fwtr_full.valid else 0
		crop_water_valid = fwtr_full.valid
		if p.times != nil {
			p.times.mapping = time.duration_seconds(time.since(t1))
		}
		t2 := time.now()

		kx, ky := merge_ratio(small, large)
		lod_on := p.lod && !is_modter && !is_full
		lod_plan: Lod_Plan
		defer lod_plan_destroy(&lod_plan)
		if lod_on {
			lod_plan = lod_plan_build(
				g.heights,
				g.indices,
				g.stacks,
				g.w,
				g.h,
				small,
				large,
				&cs,
				max(p.step, 1),
				LOD_COLOUR_DRIFT,
			)
		}
		if gen_cancelled(p) {
			res.cancelled = true
			return res
		}
		use_large: []bool
		skip: []bool
		defer {
			if use_large != nil {
				delete(use_large)
			}
			if skip != nil {
				delete(skip)
			}
		}
		if p.do_optimize && !is_modter && !lod_on {
			use_large, skip = classic_optimize(g.heights, g.indices, g.stacks, g.w, g.h, small, large)
		}
		wedge_angle: []int
		defer {
			if wedge_angle != nil {
				delete(wedge_angle)
			}
		}
		if is_modter && !is_full && p.modter_wedges {
			wedge_angle = modter_layered_wedges(g.heights, g.w, g.h)
		}
		if gen_cancelled(p) {
			res.cancelled = true
			return res
		}

		pad := 1
		if p.do_optimize || lod_on {
			pad = max(max(kx, ky), 1) + 1
		}
		ex0 := max(0, x0 - pad)
		ey0 := max(0, y0 - pad)
		ex1 := min(g.w, x1 + pad)
		ey1 := min(g.h, y1 + pad)
		bb := strings.builder_make()
		prt := p.print_name if is_modter else ""
		for row in ey0 ..< ey1 {
			if row % 16 == 0 && gen_cancelled(p) {
				strings.builder_destroy(&bb)
				res.cancelled = true
				return res
			}
			for col in ex0 ..< ex1 {
				idx := row*g.w + col
				if skip != nil && skip[idx] {
					continue
				}
				if lod_on {
					if ai := lod_plan.anchor[idx]; ai >= 0 {
						gr := lod_plan.groups[ai]
						gx := cell_center(gr.col, g.pitch_x, gr.kx)
						gy := cell_center(gr.row, g.pitch_y, gr.ky)
						if !crop_center_inside(gx, gy, lo_x, hi_x, lo_y, hi_y) {
							continue
						}
						for s in 0 ..< gr.bricks {
							bottom := gr.top - (gr.bricks-1-s)*large.shape_z
							brick_line(&bb, large.ui_name, gx, gy, brick_z(bottom, large.shape_z), 0, gr.color, p.bl_id, p.write_owner, prt)
							brick_count += 1
						}
						continue
					}
					if lod_plan.covered[idx] {
						continue
					}
				}
				top := g.heights[idx]
				count := g.stacks[idx]
				ci := int(g.indices[idx])
				wa := -1
				if wedge_angle != nil {
					wa = wedge_angle[idx]
				}
				if wa >= 0 {
					bx := cell_center(col, g.pitch_x, 1)
					by := cell_center(row, g.pitch_y, 1)
					if !crop_center_inside(bx, by, lo_x, hi_x, lo_y, hi_y) {
						continue
					}
					if count < 2 {
						bbottom := top - small.shape_z
						brick_line(&bb, small.ui_name, bx, by, brick_z(bbottom, small.shape_z), 0, ci, p.bl_id, p.write_owner, prt)
						brick_count += 1
					}
					for s in 0 ..< count - 1 {
						bottom := top - (count-1-s)*small.shape_z
						brick_line(&bb, small.ui_name, bx, by, brick_z(bottom, small.shape_z), 0, ci, p.bl_id, p.write_owner, prt)
						brick_count += 1
					}
					brick_line(&bb, wedge.ui_name, bx, by, brick_z(top, wedge.shape_z), wa, ci, p.bl_id, p.write_owner, prt)
					brick_count += 1
				} else {
					def := small
					bx := cell_center(col, g.pitch_x, 1)
					by := cell_center(row, g.pitch_y, 1)
					if use_large != nil && use_large[idx] {
						def = large
						bx = cell_center(col, g.pitch_x, kx)
						by = cell_center(row, g.pitch_y, ky)
					}
					if !crop_center_inside(bx, by, lo_x, hi_x, lo_y, hi_y) {
						continue
					}
					for s in 0 ..< count {
						bottom := top - (count-1-s)*small.shape_z
						brick_line(&bb, def.ui_name, bx, by, brick_z(bottom, def.shape_z), 0, ci, p.bl_id, p.write_owner, prt)
						brick_count += 1
					}
				}
			}
		}
		res.bricks = strings.to_string(bb)

		// Display grid: pipeline final heights + mapped colours in the region
		// (game orientation); raw = source colormap sample for File (mapped
		// colour fallback for auto sources, whose grid classic_prepare does
		// not retain).
		out_h = make([]int, tw*th)
		out_c = make([]ColorF, tw*th)
		out_raw = make([]ColorF, tw*th)
		for tr in 0 ..< th {
			grow := y0 + tr
			for tc in 0 ..< tw {
				gcol := x0 + tc
				gi := grow*g.w + gcol
				ci := int(g.indices[gi])
				o := tr*tw + tc
				out_h[o] = g.heights[gi]
				if ci < cs.count {
					out_c[o] = cs.colors[ci]
				} else {
					out_c[o] = ColorF{r = 1, g = 0, b = 1, a = 0}
				}
				if ci >= 0 && ci < 64 {
					slot_n[ci] += 1
				}
				if needs_cm && cm_img.rgba != nil {
					img_col := w - 1 - gcol
					off := (grow*w + img_col) * 4
					out_raw[o] = ColorF{
						r = f32(cm_img.rgba[off]) / 255,
						g = f32(cm_img.rgba[off+1]) / 255,
						b = f32(cm_img.rgba[off+2]) / 255,
						a = f32(cm_img.rgba[off+3]) / 255,
					}
				} else {
					out_raw[o] = out_c[o]
				}
			}
		}
		if p.times != nil {
			p.times.emit = time.duration_seconds(time.since(t2))
			p.times.write = 0
		}
	}

	if gen_cancelled(p) {
		delete(out_h)
		delete(out_c)
		delete(out_raw)
		if crop_cave_boxes != nil {
			delete(crop_cave_boxes)
		}
		res.cancelled = true
		return res
	}

	used, dom := crop_dom_counts(slot_n)
	pv := Preview{
		w = tw,
		h = th,
		heights = out_h,
		colors = out_c,
		raw = out_raw,
		est_bricks = brick_count,
		est_top = brick_count,
		est_cave = crop_cave_count,
		used_slots = used,
		dom = dom,
		cave_boxes = crop_cave_boxes,
		cave_w = tw,
		cave_h = th,
		line_bytes = sample_line_bytes(small.ui_name, p.bl_id, p.write_owner, p.print_name if is_modter else ""),
		header_bytes = header_bytes_for(brick_count),
		full_w = grid_w,
		full_h = grid_h,
		eff_w = grid_w,
		eff_h = grid_h,
		play = crop_play,
		water_plate = crop_water_plate,
		water_valid = crop_water_valid,
		pitch = pitch_x,
		precise = true,
		crop_x = x0,
		crop_y = y0,
		crop_w = tw,
		crop_h = th,
		crop_bricks = brick_count,
		crop_grid_w = grid_w,
		crop_grid_h = grid_h,
	}
	crop_fill_pv_stats(&pv, small.shape_z, is_modter)

	res.pv = pv
	res.brick_count = brick_count
	res.ok = true
	res.x, res.y, res.w, res.h = x0, y0, tw, th
	res.grid_w, res.grid_h = grid_w, grid_h
	return res
}
