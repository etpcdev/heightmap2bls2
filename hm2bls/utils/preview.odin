package utils

import "core:fmt"
import "core:math"
import "core:strings"
import "core:sync"

// Live 3D voxel preview + save-size estimate. This is deliberately NOT the
// full pipeline: it reproduces the height/colour math (resize_z, clamp,
// ground, colours) on a capped grid so shape and colours match generation,
// but skips gapfill towers, optimize merging and the ModTer autotile. Slopes
// therefore render as steps; the brick/file-size estimate is approximate
// (marked "~" at call sites) while the post-Generate size is exact.
PREVIEW_MAX_CELLS :: 128 * 128

// Preview_Box is one cave shell brick carried into the 3D voxel preview.
Preview_Box :: struct {
	col:    int,
	row:    int,
	bottom: int, // plates
	rise:   int, // plates
	size:   int, // studs
	color:  ColorF,
}

Preview :: struct {
	w:            int,
	h:            int,
	heights:      []int, // plates, grounded (+ Full lift), preview grid
	colors:       []ColorF, // resolved colours per cell
	est_bricks:   int, // scaled classic-stacks estimate at FULL res
	est_top:      int, // ...of which surface bricks (one per cell)
	est_fill:     int, // ...of which gapfill filler below the surface
	est_back:     int, // ...of which wedge/corner backing cubes (0 or Layered)
	est_cave:     int, // cave/arch shell bricks (0 = caves off; Full only)
	est_flora:    int, // extrapolated flora bricks at FULL res (0 when flora off)
	flora_line_bytes: int, // mean measured flora line length (0 when est_flora == 0)
	raw:          []ColorF, // raw colormap colours per cell (pre-mapping)
	used_slots:   int, // distinct colorset slots hit by the mapping
	dom:          [3]int, // top-3 slot indices by cell count (-1 when empty)
	hist:         [16]int, // height histogram bins over [hmin, hmax]
	hmin:         int, // min preview-grid height (plates)
	hmax:         int, // max preview-grid height (plates)
	hmean:        f32, // mean preview-grid height (plates)
	steep_pct:    f32, // % cells with a neighbour drop over steep_drop
	steep_drop:   int, // that threshold, in plates (= small brick height)
	cave_boxes:   []Preview_Box, // Full cave shell boxes (nil = no caves)
	cave_w:       int,
	cave_h:       int,
	line_bytes:   int, // measured sample brick-line length for these settings
	header_bytes: int,
	full_w:       int,
	full_h:       int,
	// Effective generation dims (budget may downscale the requested grid;
	// equal to full_w/full_h when no budget is set) and the share of cells
	// the LOD planner merged into multi-cell bricks (0 when LOD is off).
	eff_w:        int,
	eff_h:        int,
	lod_pct:      f32,
	// Playability report (zero/active=false when the pass is off). When on,
	// the preview grid has the carved route applied and the exact rebuild
	// path below makes est_bricks equal the save.
	play:         Play_Report,
	// Water level plane for the 3D pane (view-only): resolved against the
	// preview grid with the same water setting the flora pipeline uses.
	// Appended after all wave3 preview fields; narrow interface for the
	// later rivers/lakes merge (one resolved plate + validity + pitch).
	water_plate:  int, // sea level in preview-grid plates (valid when water_valid)
	water_valid:  bool,
	pitch:        f32, // world units per preview cell (water plane extents)
	// Precise crop preview (utils/crop.odin): true when this grid came from
	// the exact crop pipeline. crop_x/y/w/h are the snapped region in
	// generation-grid cells (game orientation, post-mirror), crop_bricks the
	// exact emitted brick count, crop_grid_w/h the full generation grid size.
	precise:      bool,
	crop_x:       int,
	crop_y:       int,
	crop_w:       int,
	crop_h:       int,
	crop_bricks:  int,
	crop_grid_w:  int,
	crop_grid_h:  int,
}

preview_free :: proc(p: ^Preview) {
	if p.heights != nil {
		delete(p.heights)
	}
	if p.colors != nil {
		delete(p.colors)
	}
	if p.raw != nil {
		delete(p.raw)
	}
	if p.cave_boxes != nil {
		delete(p.cave_boxes)
	}
	p^ = {}
}

// format_bytes renders a byte count as "912 B", "3.4 KiB" or "4.72 MiB"
// (1024-based). Caller owns the returned string.
format_bytes :: proc(n: int, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	if n < 1024 {
		fmt.sbprintf(&b, "%d B", n)
	} else if n < 1024 * 1024 {
		fmt.sbprintf(&b, "%.1f KiB", f32(n) / 1024)
	} else {
		fmt.sbprintf(&b, "%.2f MiB", f32(n) / (1024 * 1024))
	}
	return strings.to_string(b)
}

// sample_line_bytes measures one real brick line (+ OWNER when enabled) so
// the live estimate uses exact per-setting line lengths instead of a magic
// constant. uiName length dominates the variance between presets.
sample_line_bytes :: proc(ui_name: string, bl_id: int, write_owner: bool, print_name := "") -> int {
	b := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&b)
	brick_line(&b, ui_name, 12.5, 8.0, 28.3, 0, 0, bl_id, write_owner, print_name)
	return len(b.buf)
}

// header_bytes_for predicts the non-brick part of a save: header line,
// description, the 64 palette lines (each "%.6f %.6f %.6f %.6f\r\n" = 43
// bytes) and the Linecount line.
header_bytes_for :: proc(brick_count: int) -> int {
	digits := 1
	for n := brick_count; n >= 10; n /= 10 {
		digits += 1
	}
	return len(BLS_HEADER) + 2 + 3 + len(BLS_DESCRIPTION) + 2 + 64 * 43 + len("Linecount ") + digits + 2
}

// preview_cancelled reports a worker cancel flag (atomic: the GUI thread
// sets it while preview_compute runs on the worker). Nil = never cancel.
preview_cancelled :: proc(cancel: ^bool) -> bool {
	if cancel == nil {
		return false
	}
	return sync.atomic_load(cancel)
}

// preview_compute builds the capped preview grid plus a full-resolution
// brick/file estimate. full_w/full_h are the real generation dims (target
// or native); the estimate scales preview-grid stacks up to them.
preview_compute :: proc(
	hm_path, cm_path, cs_path: string,
	target_w, target_l, max_z, step: int,
	preset: Brick_Preset,
	modter_size: int,
	modter_gran: int,
	modter_smooth: int,
	bl_id: int,
	do_ground, do_gapfill, do_optimize, write_owner: bool,
	modter_wedges: bool,
	print_name: string,
	flora: bool,
	flora_biome: int,
	flora_seed: u64,
	flora_density: f32,
	full_w, full_h: int,
	hm_override := ImageRGBA{},
	use_hm_override := false,
	cm_override := ImageRGBA{},
	use_cm_override := false,
	cancel: ^bool = nil,
	perceptual_colour := false,
	colour_dither := false,
	// Auto colour sources (see Generate_Params.colour_source): the preview
	// synthesises its colour grid through the same synth_colours path as
	// generate, so the estimate never needs a colormap file when an auto mode
	// is armed. File keeps the loaded/override colour grid.
	colour_source: Colour_Source = .File,
	colour_theme: int = 0,
	allocator := context.allocator,
	// Adaptive multi-size LOD + brick-budget autopilot (both off by default:
	// the estimate math below is then untouched). When either is on, the
	// classic/Layered path gets an exact rebuild like ModTer Full: same
	// budget search, same prepare, same merge count as generate.
	lod := false,
	budget := 0,
	// Playability pass (utils/playability.odin): off by default so the
	// estimate math below is untouched. On applies the same carve to the
	// preview grid and triggers the exact classic rebuild so preview == save.
	playable := false,
	play_step := 0,
	cave_ops: []Cave_Op = nil,
	// Water level setting (encoded; 0 = legacy Auto). Drives the preview
	// water plane and the flora estimate so preview == save. Appended after
	// all wave3 parameters; narrow interface for the rivers/lakes merge.
	water_level := 0,
	// River networks + lake flooding (P3, appended last after wave3's
	// water_level; defaults off). Same hydro_apply -> playability order as
	// generate on the preview grid and the Full exact full-res rebuild.
	rivers := false,
	river_strength := 0,
	river_width := 0,
	lakes := false,
	lake_level := -1,
	lake_level_pct := 0,
	cave_auto: Cave_Auto = {},
) -> (
	pv: Preview,
	ok: bool,
) {
	cm_opts := Color_Map_Opts{perceptual = perceptual_colour, dither = colour_dither}
	hydro_on := rivers || lakes
	hp := Hydro_Params{
		rivers         = rivers,
		river_strength = river_strength,
		river_width    = river_width,
		lakes          = lakes,
		lake_level     = lake_level,
		lake_level_pct = lake_level_pct,
		water_level    = water_level,
	}
	hydro_plane := 0
	hydro_water_valid := false
	is_modter := preset_is_modter(preset)
	is_full := preset == .ModTerFull
	full_gran := modter_gran_valid(modter_gran)
	hydro_floor := 0
	hydro_quantum := 1
	if is_full {
		hydro_floor = modter_gran_lift(full_gran)
		hydro_quantum = MODTER_QUANTUM
	} else if is_modter {
		hydro_quantum = modter_step(modter_valid_size(modter_size))
	} else if step > 1 {
		hydro_quantum = step
	}
	scale := 1 // pixels per cell per axis
	small, _ := preset_bricks(preset)
	brick_h := small.shape_z
	full_size := 0
	unit := 1
	if is_modter {
		full_size = modter_valid_size(modter_size)
		cube, _ := modter_set(full_size)
		small = cube
		brick_h = cube.shape_z
		unit = modter_unit(full_size)
	}
	if is_full {
		// Full: the generation grid is the base-cell grid (gran/4 px per
		// axis) with the fixed 10-plate quantum, so the preview samples and
		// tiles exactly like generate.
		scale = modter_gran_scale(full_gran)
		pieces := modter_pieces(full_gran)
		small = pieces.cube[MT_HFULL]
		brick_h = small.shape_z
	}
	// World pitch of one preview cell, matching the pipeline and the 3D
	// pane's voxel_pitch (used for the water plane footprint).
	pitch_world := f32(small.shape_x) * 0.5
	if is_full {
		pitch_world = modter_step_px(full_gran)
	}
	// Preview dims: follow the generation aspect, capped by cell budget.
	fw, fh := full_w, full_h
	if target_w > 0 {
		fw = target_w
	}
	if target_l > 0 {
		fh = target_l
	}
	if fw <= 0 || fh <= 0 {
		fw, fh = 128, 128
	}
	pw, ph := fw, fh
	// Pixel budget: the cell grid is capped at PREVIEW_MAX_CELLS, and a cell
	// covers `scale` pixels per axis, so the load budget grows with
	// scale^2 — still bounded so a coarse granularity never loads a huge
	// image just to average it.
	cell_budget := min(PREVIEW_MAX_CELLS * scale * scale, 1024 * 1024)
	if pw * ph > cell_budget {
		s := math.sqrt(f64(cell_budget) / f64(pw * ph))
		pw = max(1, int(f64(pw) * s))
		ph = max(1, int(f64(ph) * s))
	}

	hm_img: ImageRGBA
	if use_hm_override && hm_override.rgba != nil {
		// resize_image_rgba carries h16 (copied exact-size, bilinear on
		// resample), so hm_img.h16 is owned and correctly sized here.
		hm_img = resize_image_rgba(hm_override, pw, ph)
	} else {
		loaded, hm_ok := load_image_rgba(hm_path, i32(pw), i32(ph))
		if !hm_ok {
			return {}, false
		}
		hm_img = loaded
	}
	defer delete(hm_img.rgba)
	defer delete(hm_img.h16)
	pw, ph = hm_img.width, hm_img.height
	if pw <= 0 || ph <= 0 {
		return {}, false
	}
	hf, hf_ok := heights_f32_from_image(hm_img, context.temp_allocator)
	if !hf_ok || len(hf) != pw * ph {
		return {}, false
	}
	heights: []int
	// Auto colour grid painted from the SOURCE heights (see below); nil for
	// the File source, which keeps using the loaded/override colour grid.
	auto_rgba: []u8
	defer {
		if auto_rgba != nil {
			delete(auto_rgba)
		}
	}
	// Plate units (bytes are plates here): the float twin of the legacy
	// resize_z / clamp_step / ground_heights sequence in the same order,
	// computed in f64 exactly like the int formulas. 8-bit inputs round
	// back to the legacy plates at the store below; h16 inputs keep
	// sub-plate precision until that same rounding point.
	//
	// Auto colour modes paint BESIDE the finalize step (generate does the
	// same: it paints the image heights, then finalizes for bricks), so the
	// preview's colour rules match the save's. Full paints its reduced cell
	// grid further down instead (its colours live on cells, not pixels).
	if colour_source != .File && !is_full {
		auto_rgba = synth_colours(hf, pw, ph, colour_source, colour_theme, 0, cancel)
		if auto_rgba == nil {
			return {}, false
		}
	}
	for v, i in hf {
		hf[i] = v * 255.0
	}
	if is_full {
		// Full: reduce the pixel heights to the base-cell grid (exact box
		// mean), then the shared surface model (quantize 10, ground, lift).
		cw := (pw + scale - 1) / scale
		ch := (ph + scale - 1) / scale
		hf_cell := modter_reduce_heights(hf, pw, ph, cw, ch, scale, context.temp_allocator)
		heights = modter_prepare_heights(hf_cell, cw, ch, max_z, full_gran, modter_smooth, context.temp_allocator)
		pw, ph = cw, ch
		if colour_source != .File {
			// Full's colour grid lives on the base-cell grid: paint the cell
			// plates as 0..1 relative heights (the material rules normalise
			// relief anyway; the biome painter reads image units, so this is
			// the documented estimate approximation for that preset).
			cellf := make([]f32, pw * ph, context.temp_allocator)
			for v, i in heights {
				cellf[i] = clamp(f32(v) / 255.0, 0, 1)
			}
			auto_rgba = synth_colours(cellf, pw, ph, colour_source, colour_theme, 0, cancel)
			if auto_rgba == nil {
				return {}, false
			}
		}
	} else {
		if max_z > 0 {
			mn, mx := hf[0], hf[0]
			for v in hf {
				mn = min(mn, v)
				mx = max(mx, v)
			}
			if mx > mn {
				span := f64(mx - mn)
				base := f64(mn)
				for v, i in hf {
					hf[i] = f32(base + (f64(v) - base) / span * f64(max_z))
				}
			}
		}
		if step > 1 {
			for v, i in hf {
				hf[i] = f32(math.round(f64(v) / f64(step)) * f64(step))
			}
		}
		if do_ground || is_modter {
			mn := hf[0]
			for v in hf {
				mn = min(mn, v)
			}
			if mn != 0 {
				for v, i in hf {
					hf[i] = v - mn
				}
			}
		}
		heights = make([]int, pw*ph, context.temp_allocator)
		for v, i in hf {
			heights[i] = int(math.round(f64(v)))
		}
	}
	if preview_cancelled(cancel) {
		return {}, false
	}

	cs, cs_ok := load_colorset(cs_path, context.temp_allocator)
	if !cs_ok {
		return {}, false
	}
	cm_img: ImageRGBA
	// Function-scope cleanup (out_raw reads the grid later, so a defer inside
	// the branch below would free it too early).
	defer {
		if cm_img.rgba != nil {
			delete(cm_img.rgba)
		}
	}
	indices: []u8
	map_ok := false
	if colour_source != .File {
		img := ImageRGBA {
			width       = pw,
			height      = ph,
			pixel_bytes = 4,
			rgba        = auto_rgba,
		}
		indices, map_ok = map_colors_opts(img, cs, cm_opts, context.temp_allocator)
	} else {
		if use_cm_override && cm_override.rgba != nil {
			cm_img = resize_image_rgba(cm_override, pw, ph)
		} else {
			loaded, cm_ok := load_image_rgba(cm_path, i32(pw), i32(ph))
			if !cm_ok {
				return {}, false
			}
			cm_img = loaded
		}
		indices, map_ok = map_colors_opts(cm_img, cs, cm_opts, context.temp_allocator)
	}
	if !map_ok || len(indices) != pw * ph {
		return {}, false
	}
	// Hydro -> playability (same order as generate), then terrain stats.
	hyd_prot: []bool
	if hydro_on {
		csl := cs
		roles := hydro_roles_from_colorset(&csl)
		hres, hok_h := hydro_apply(
			heights,
			indices,
			pw,
			ph,
			hp,
			roles,
			hydro_floor,
			hydro_quantum,
			cancel,
			context.allocator,
		)
		if !hok_h {
			return {}, false
		}
		if lakes {
			hydro_plane = hres.plane
			hydro_water_valid = hres.flooded > 0
		}
		if playable {
			hyd_prot = hydro_protected_mask(&hres, pw * ph)
		}
		hydro_result_destroy(&hres)
	}
	play_rep: Play_Report
	if playable {
		// Same pitch/quantum rules as generate (see pipeline.odin):
		// classic = small brick footprint / Step lattice; Layered = cube
		// footprint / cube step; Full = base cell gran / fixed 10-plate quantum.
		pitch_studs := small.shape_x
		quantum := max(step, 1)
		if is_modter {
			if is_full {
				pitch_studs = full_gran
				quantum = MODTER_QUANTUM
			} else {
				quantum = small.shape_z
			}
		}
		play_rep = playability_apply(heights, pw, ph, pitch_studs, play_step, quantum, hyd_prot)
	}
	if hyd_prot != nil {
		delete(hyd_prot)
	}
	// Terrain stats on the final preview-grid heights (single pass +
	// histogram). Steep = any neighbour drop over one small-brick height
	// (diagonals included for modTer, exactly mirroring the gapfill
	// census above): the same condition that stacks filler below the
	// column, so steep% == the share of gapfilled columns.
	hmin, hmax := heights[0], heights[0]
	hsum := 0
	for v in heights {
		hmin = min(hmin, v)
		hmax = max(hmax, v)
		hsum += v
	}
	steep := 0
	for row in 0 ..< ph {
		for col in 0 ..< pw {
			hv := heights[row*pw+col]
			drop := false
			if row > 0 && hv - heights[(row-1)*pw+col] > brick_h {
				drop = true
			}
			if row < ph - 1 && hv - heights[(row+1)*pw+col] > brick_h {
				drop = true
			}
			if col > 0 && hv - heights[row*pw+col-1] > brick_h {
				drop = true
			}
			if col < pw - 1 && hv - heights[row*pw+col+1] > brick_h {
				drop = true
			}
			if is_modter {
				if row > 0 && col > 0 && hv - heights[(row-1)*pw+col-1] > brick_h {
					drop = true
				}
				if row > 0 && col < pw - 1 && hv - heights[(row-1)*pw+col+1] > brick_h {
					drop = true
				}
				if row < ph - 1 && col > 0 && hv - heights[(row+1)*pw+col-1] > brick_h {
					drop = true
				}
				if row < ph - 1 && col < pw - 1 && hv - heights[(row+1)*pw+col+1] > brick_h {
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
	for v in heights {
		b := 0
		if span > 0 {
			b = 15 * (v - hmin) / span
		}
		hist[b] += 1
	}
	if preview_cancelled(cancel) {
		return {}, false
	}
	// Full runs the REAL tiler on the preview cell grid (the same procedure
	// generate calls), so the brick estimate and the parts breakdown are the
	// tiler's own counts scaled by area. The destroy must stay at function
	// scope: a defer inside a block runs at the end of that block in Odin.
	plan: Modter_Plan
	defer modter_plan_destroy(&plan)
	plan_cancelled := false
	if is_full {
		plan, plan_cancelled = modter_tile(heights, indices, pw, ph, full_gran, do_gapfill, cancel)
	}
	if plan_cancelled {
		return {}, false
	}
	if preview_cancelled(cancel) {
		return {}, false
	}

	// Classic gapfill stack count on the preview grid (same rule as the
	// pipeline; Full's shape-aware variant is skipped — estimate only).
	// Kept per-column (not just summed) so the backing census below can
	// test the unstacked condition, mirroring the pipeline guard.
	stacks := make([]int, pw*ph, context.temp_allocator)
	if do_gapfill {
		diag := is_modter
		for row in 0 ..< ph {
			for col in 0 ..< pw {
				hv := heights[row*pw+col]
				best := 1
				if row > 0 {
					if g := hv - heights[(row-1)*pw+col]; g > brick_h {
						best = max(best, int(math.ceil(f32(g) / f32(brick_h))))
					}
				}
				if row < ph - 1 {
					if g := hv - heights[(row+1)*pw+col]; g > brick_h {
						best = max(best, int(math.ceil(f32(g) / f32(brick_h))))
					}
				}
				if col > 0 {
					if g := hv - heights[row*pw+col-1]; g > brick_h {
						best = max(best, int(math.ceil(f32(g) / f32(brick_h))))
					}
				}
				if col < pw - 1 {
					if g := hv - heights[row*pw+col+1]; g > brick_h {
						best = max(best, int(math.ceil(f32(g) / f32(brick_h))))
					}
				}
				if diag {
					if row > 0 && col > 0 {
						if g := hv - heights[(row-1)*pw+col-1]; g > brick_h {
							best = max(best, int(math.ceil(f32(g) / f32(brick_h))))
						}
					}
					if row > 0 && col < pw - 1 {
						if g := hv - heights[(row-1)*pw+col+1]; g > brick_h {
							best = max(best, int(math.ceil(f32(g) / f32(brick_h))))
						}
					}
					if row < ph - 1 && col > 0 {
						if g := hv - heights[(row+1)*pw+col-1]; g > brick_h {
							best = max(best, int(math.ceil(f32(g) / f32(brick_h))))
						}
					}
					if row < ph - 1 && col < pw - 1 {
						if g := hv - heights[(row+1)*pw+col+1]; g > brick_h {
							best = max(best, int(math.ceil(f32(g) / f32(brick_h))))
						}
					}
				}
				stacks[row*pw+col] = best
			}
		}
	} else {
		for i in 0 ..< len(stacks) {
			stacks[i] = 1
		}
	}
	total := 0
	for s in stacks {
		total += s
	}

	out_h := make([]int, pw*ph, allocator)
	copy(out_h, heights)
	out_c := make([]ColorF, pw*ph, allocator)
	out_raw := make([]ColorF, pw*ph, allocator)
	// Raw = pre-mapping colours: the loaded colour grid for File, the
	// synthesised grid for the auto sources (same grid the save is built from).
	raw_src := cm_img.rgba
	if colour_source != .File {
		raw_src = auto_rgba
	}
	for i in 0 ..< pw*ph {
		ci := int(indices[i])
		if ci < cs.count {
			out_c[i] = cs.colors[ci]
		} else {
			out_c[i] = ColorF{r = 1, g = 0, b = 1, a = 0}
		}
		o := i * 4
		if raw_src != nil && o + 3 < len(raw_src) {
			out_raw[i] = ColorF{
				r = f32(raw_src[o]) / 255,
				g = f32(raw_src[o+1]) / 255,
				b = f32(raw_src[o+2]) / 255,
				a = f32(raw_src[o+3]) / 255,
			}
		}
	}
	// Slot coverage: distinct mapped indices + top-3 by cell count.
	// (Dominant borders in the palette overlay read from these.)
	slot_n := [64]int{}
	for i in 0 ..< len(indices) {
		ci := int(indices[i])
		if ci >= 0 && ci < 64 {
			slot_n[ci] += 1
		}
	}
	used := 0
	dom := [3]int{-1, -1, -1}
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

	// --- Full: exact full-resolution rebuild -------------------------------
	// Merging is not scale-invariant (a capped preview grid has fewer aligned
	// flat/slope blocks than the real grid), so area-scaling the capped plan
	// over-estimates badly. For Full we therefore rebuild the FULL-RES cell
	// grid (same reduction + surface model + tiler as generate, X flip
	// included) and take the tiler's own counts. The same grid feeds the flora
	// scatter below, so nothing is loaded twice. Bounded by the generation
	// guard: maps generate would refuse get the area-scaled approximation.
	full_heights: []int
	full_w, full_h := 0, 0
	full_plan: Modter_Plan
	full_play_rep: Play_Report
	full_cancelled := false
	if is_full && fw * fh <= MAX_PIXELS {
		fw_img: ImageRGBA
		fw_ok := false
		if use_hm_override && hm_override.rgba != nil {
			fw_img = resize_image_rgba(hm_override, fw, fh)
			fw_ok = fw_img.rgba != nil
		} else {
			fw_img, fw_ok = load_image_rgba(hm_path, i32(fw), i32(fh))
		}
		if fw_ok && fw_img.width == fw && fw_img.height == fh {
			cwf := (fw + scale - 1) / scale
			chf := (fh + scale - 1) / scale
			hf32, _ := heights_f32_from_image(fw_img, context.temp_allocator)
			// Auto sources paint the FULL-RES source heights before the
			// pipeline's in-place finalize, exactly like generate.
			full_auto: []u8
			if colour_source != .File {
				full_auto = synth_colours(hf32, fw, fh, colour_source, colour_theme, 0, cancel)
			}
			for v, i in hf32 {
				hf32[i] = v * 255.0
			}
			hf_cell := modter_reduce_heights(hf32, fw, fh, cwf, chf, scale, context.temp_allocator)
			full_heights = modter_prepare_heights(hf_cell, cwf, chf, max_z, full_gran, modter_smooth, context.temp_allocator)
			// NOTE: no X mirror yet — generate post-processes colours on the
			// unmirrored grid and mirrors once just before the tiler; the one
			// mirror below (with cols) matches it. Mirroring here as well
			// cancelled the later flip out and made the exact Full estimate
			// disagree with the save.
			// Colours exactly like generate: map the FULL-RES pixels (File
			// loads the colour grid; auto sources map their painted grid),
			// then take each cell's mode (a colour difference changes which
			// blocks merge, so this has to match or the estimate drifts).
			px_cols: []u8
			if colour_source != .File {
				if full_auto != nil {
					fimg := ImageRGBA {
						width       = fw,
						height      = fh,
						pixel_bytes = 4,
						rgba        = full_auto,
					}
					pc, cok := map_colors_opts(fimg, cs, cm_opts, context.temp_allocator)
					if cok && len(pc) == fw * fh {
						px_cols = pc
					}
				}
			} else {
				cmf: ImageRGBA
				cmf_ok := false
				if use_cm_override && cm_override.rgba != nil {
					cmf = resize_image_rgba(cm_override, fw, fh)
					cmf_ok = cmf.rgba != nil
				} else {
					cmf, cmf_ok = load_image_rgba(cm_path, i32(fw), i32(fh))
				}
				if cmf_ok && cmf.width == fw && cmf.height == fh {
					pc, cok := map_colors_opts(cmf, cs, cm_opts, context.temp_allocator)
					if cok && len(pc) == fw * fh {
						px_cols = pc
					}
				}
				if cmf.rgba != nil {
					delete(cmf.rgba)
				}
				if cmf.h16 != nil {
					delete(cmf.h16)
				}
			}
			if px_cols != nil {
				cols := modter_reduce_colours(px_cols, fw, fh, cwf, chf, scale, context.temp_allocator)
				full_prot: []bool
				if hydro_on {
					csl := cs
					roles := hydro_roles_from_colorset(&csl)
					hres, hok_h := hydro_apply(
						full_heights,
						cols,
						cwf,
						chf,
						hp,
						roles,
						hydro_floor,
						hydro_quantum,
						cancel,
						context.allocator,
					)
					if !hok_h {
						return {}, false
					}
					if playable {
						full_prot = hydro_protected_mask(&hres, cwf * chf)
					}
					hydro_result_destroy(&hres)
				}
				if playable {
					full_play_rep = playability_apply(full_heights, cwf, chf, full_gran, play_step, MODTER_QUANTUM, full_prot)
				}
				if full_prot != nil {
					delete(full_prot)
				}
				cave_vol := Cave_Volume{}
				defer cave_volume_destroy(&cave_vol)
				have_caves := len(cave_ops) > 0 || cave_auto.enabled
				if have_caves {
					if len(cave_ops) > 0 {
						cave_vol = cave_rasterize(cave_ops, cwf, chf, full_gran)
						_ = cave_apply_tunnel_mouths(full_heights, cwf, chf, full_gran, cave_ops, &cave_vol)
					}
					if cave_auto.enabled {
						auto_vol := cave_auto_build(full_heights, cwf, chf, full_gran, cave_auto)
						cave_volume_merge(&cave_vol, &auto_vol)
						cave_volume_destroy(&auto_vol)
					}
					_ = cave_apply_portals(full_heights, cwf, chf, &cave_vol, full_gran)
					cave_clamp_volume(&cave_vol, full_heights, cwf, chf, full_gran)
				}
				mirror_columns(full_heights, cwf, chf)
				mirror_columns(cols, cwf, chf)
				if have_caves {
					cave_mirror_columns(&cave_vol)
				}
				mask: []u8 = nil
				if have_caves {
					mask = cave_shell_mask(&cave_vol)
				}
				fp, fp_cancelled := modter_tile(full_heights, cols, cwf, chf, full_gran, do_gapfill, cancel, mask)
				if mask != nil {
					delete(mask)
				}
				if have_caves && !fp_cancelled && !cave_volume_empty(&cave_vol) {
					_, _, _ = cave_build_plan(&fp, &cave_vol)
				}
				full_plan = fp
				full_w, full_h = cwf, chf
				full_cancelled = fp_cancelled
			}
			if full_auto != nil {
				delete(full_auto)
			}
		}
		if fw_img.rgba != nil {
			delete(fw_img.rgba)
		}
		if fw_img.h16 != nil {
			delete(fw_img.h16)
		}
	}
	defer modter_plan_destroy(&full_plan)
	if full_cancelled || preview_cancelled(cancel) {
		return {}, false
	}

	// Brick estimate. Breakdown: one brick per top piece (top), one per
	// filler (fill), one per open-piece backing cube (back). Parts sum to the
	// total by construction. Full uses the exact full-res plan when it was
	// built, else the area-scaled capped plan; classic/Layered scale the
	// per-column stacks by area (optimize merging is not modelled there, so
	// that estimate reads slightly high by design).
	full_cells := fw * fh
	if is_full {
		// Full's generation grid is the cell grid: scale by CELL area.
		full_cells = ((fw + scale - 1) / scale) * ((fh + scale - 1) / scale)
	}
	cells := pw * ph
	area :: proc(n, cells, full_cells: int) -> int {
		if cells <= 0 || full_cells <= 0 {
			return 0
		}
		return n * full_cells / cells
	}
	top, fill, back, est, est_cave: int
	if is_full {
		src := len(full_plan.pieces) > 0 ? &full_plan : &plan
		exact := len(full_plan.pieces) > 0
		pieces_n, fillers_n, backing_n := 0, 0, 0
		for pc in src.pieces {
			pieces_n += 1
			fillers_n += pc.fillers
			if pc.fill_last >= 0 {
				fillers_n += 1 // the partial class cube closing the bottom band
			}
			if pc.backing {
				backing_n += 1
			}
		}
		if exact {
			top = pieces_n
			fill = fillers_n
			back = backing_n
			est_cave = len(src.cave_bricks)
			est = src.bricks
		} else {
			top = area(pieces_n, cells, full_cells)
			fill = area(fillers_n, cells, full_cells)
			back = area(backing_n, cells, full_cells)
			est = area(src.bricks, cells, full_cells)
		}
	} else {
		est_classic := total
		if cells > 0 && full_cells > 0 {
			est_classic = total * full_cells / cells
		}
		back_p := 0
		if is_modter && modter_wedges {
			wa := modter_layered_wedges(heights, pw, ph, context.temp_allocator)
			for a, i in wa {
				if a >= 0 && stacks[i] < 2 {
					back_p += 1
				}
			}
		}
		back = area(back_p, cells, full_cells)
		top = full_cells
		fill = max(0, est_classic - top)
		est = top + fill + back
	}
	// --- classic LOD / brick-budget: exact mirror of generate --------------
	// Same idea as Full's exact rebuild above: run the real prepare + merge
	// count at the effective grid so the estimate equals the save exactly.
	// Budget picks the effective dims with the same search generate uses;
	// LOD then counts with the real planner. Off = nothing below changes.
	eff_w, eff_h := fw, fh
	lod_pct := f32(0)
	exact_play_rep: Play_Report
	if !is_full && (lod || budget > 0 || playable || hydro_on) && (fw * fh <= MAX_PIXELS || budget > 0) {
		bp := Generate_Params{
			hm_path       = hm_path,
			cm_path       = cm_path,
			cs_path       = cs_path,
			target_w      = target_w,
			target_l      = target_l,
			max_z         = max_z,
			step          = step,
			bl_id         = bl_id,
			do_ground     = do_ground,
			do_gapfill    = do_gapfill,
			do_optimize   = do_optimize,
			preset        = preset,
			write_owner   = write_owner,
			modter_wedges = modter_wedges,
			modter_size   = modter_size,
			modter_gran   = modter_gran,
			modter_smooth = modter_smooth,
			print_name    = print_name,
			hm_override   = hm_override,
			use_hm_override = use_hm_override,
			cm_override   = cm_override,
			use_cm_override = use_cm_override,
			perceptual_colour = perceptual_colour,
			colour_dither = colour_dither,
			colour_source = colour_source,
			colour_theme  = colour_theme,
			lod           = lod,
			budget        = budget,
			playable      = playable,
			play_step     = play_step,
			water_level   = water_level,
			cancel        = cancel,
			rivers         = rivers,
			river_strength = river_strength,
			river_width    = river_width,
			lakes          = lakes,
			lake_level     = lake_level,
			lake_level_pct = lake_level_pct,
		}
		if budget > 0 {
			if choice, berr := budget_choose(bp, &cs, fw, fh); berr == "" {
				eff_w, eff_h = choice.w, choice.h
			}
		}
		if preview_cancelled(cancel) {
			return {}, false
		}
		ec, ep, cerr, eok := classic_exact_count(bp, &cs, eff_w, eff_h, cancel, &exact_play_rep)
		if !eok && cerr == "cancelled" {
			return {}, false
		}
		if eok {
			est = ec.total
			top = ec.columns
			back = ec.back
			fill = max(0, est - top - back)
			lod_pct = ep
		}
	}

	// Flora estimate (live preview): real biome_scatter over exact
	// full-res heights, whole map when small else sampled windows
	// extrapolated by area. Skipped entirely when flora is off (est_flora
	// stays 0, so the terrain estimate reads exactly as before), and when
	// the map exceeds the generation pixel guard (generate refuses those;
	// nothing to predict, and the full-res rebuild would be huge).
	// Full reuses the cell grid rebuilt above; other presets rebuild the
	// pixel grid with the shared height math, exactly as before.
	est_flora, flora_lb := 0, 0
	if flora && fw * fh <= MAX_PIXELS {
		if preview_cancelled(cancel) {
			return {}, false
		}
		if is_full {
			if full_heights != nil && full_w > 0 {
				fe := flora_estimate(
					full_heights,
					full_w,
					full_h,
					preset,
					full_gran,
					&cs,
					bl_id,
					write_owner,
					flora_biome,
					flora_seed,
					flora_density,
					cancel,
					water_level,
				)
				est_flora, flora_lb = fe.bricks, fe.line_bytes
			}
		} else {
			// Exact full-res heights for the estimate: same source, dims and
			// math as generate (shared finalize_heights), so the scatter sees
			// the terrain it predicts. Load failures skip the flora part only.
			fw_img: ImageRGBA
			fw_ok := false
			if (use_hm_override && hm_override.rgba != nil) {
				// resize carries h16 (owned, full-res dims) — no aliasing.
				fw_img = resize_image_rgba(hm_override, fw, fh)
				fw_ok = fw_img.rgba != nil
			} else {
				fw_img, fw_ok = load_image_rgba(hm_path, i32(fw), i32(fh))
			}
			if fw_ok && fw_img.width == fw && fw_img.height == fh {
				fh_f32, _ := heights_f32_from_image(fw_img, context.temp_allocator)
				// Same source -> plates conversion as generate's
				// classic_prepare (h16 keeps 0..255 precision; 8-bit rounds
				// to integer plates), then finalize + the game-orientation
				// X mirror that classic_prepare applies before flora. With
				// these the estimate sees exactly the save's terrain grid.
				have_h16 := fw_img.h16 != nil && len(fw_img.h16) == fw * fh
				if have_h16 {
					for v, i in fh_f32 {
						fh_f32[i] = v * 255.0
					}
				} else {
					for v, i in fh_f32 {
						fh_f32[i] = f32(math.round(f64(v) * 255.0))
					}
				}
				finalize_heights_f32(fh_f32, max_z, f32(step), do_ground, preset, modter_size)
				fh_heights := make([]int, len(fh_f32), context.temp_allocator)
				for v, i in fh_f32 {
					fh_heights[i] = int(math.round(f64(v)))
				}
				fh_prot: []bool
				if hydro_on {
					csl := cs
					roles := hydro_roles_from_colorset(&csl)
					hres, hok_h := hydro_apply(
						fh_heights,
						nil,
						fw,
						fh,
						hp,
						roles,
						hydro_floor,
						hydro_quantum,
						cancel,
						context.allocator,
					)
					if !hok_h {
						return {}, false
					}
					if playable {
						fh_prot = hydro_protected_mask(&hres, fw * fh)
					}
					hydro_result_destroy(&hres)
				}
				if playable {
					pitch_studs := small.shape_x
					quantum := max(step, 1)
					if is_modter {
						if is_full {
							pitch_studs = full_gran
							quantum = MODTER_QUANTUM
						} else {
							quantum = small.shape_z
						}
					}
					_ = playability_apply(fh_heights, fw, fh, pitch_studs, play_step, quantum, fh_prot)
				}
				if fh_prot != nil {
					delete(fh_prot)
				}
				mirror_columns(fh_heights, fw, fh)
				fe := flora_estimate(
					fh_heights,
					fw,
					fh,
					preset,
					modter_size,
					&cs,
					bl_id,
					write_owner,
					flora_biome,
					flora_seed,
					flora_density,
					cancel,
					water_level,
				)
				est_flora, flora_lb = fe.bricks, fe.line_bytes
			}
			if fw_img.rgba != nil {
				delete(fw_img.rgba)
			}
			if fw_img.h16 != nil {
				delete(fw_img.h16)
			}
		}
	}
	cave_boxes: []Preview_Box
	if is_full && len(full_plan.cave_bricks) > 0 {
		cave_boxes = make([]Preview_Box, len(full_plan.cave_bricks))
		for cb, i in full_plan.cave_bricks {
			ci := clamp(int(cb.color), 0, max(cs.count - 1, 0))
			col := cs.colors[ci] if cs.count > 0 else ColorF{1, 1, 1, 1}
			cave_boxes[i] = Preview_Box{
				col = cb.col,
				row = cb.row,
				bottom = cb.bottom,
				rise = cb.rise,
				size = cb.size,
				color = col,
			}
		}
	}
	lb := sample_line_bytes(small.ui_name, bl_id, write_owner, print_name if is_modter else "")
	hb := header_bytes_for(est)
	fwtr := flora_water_for(heights, pw, ph, water_level)
	water_plate := fwtr.sea if fwtr.valid else 0
	water_valid := fwtr.valid
	if lakes && hydro_water_valid {
		water_plate = hydro_plane
		water_valid = true
	}
	return Preview{
		w = pw, h = ph,
		heights = out_h, colors = out_c, raw = out_raw,
		est_bricks = est, est_top = top, est_fill = fill, est_back = back,
		est_cave = est_cave,
		est_flora = est_flora, flora_line_bytes = flora_lb,
		used_slots = used, dom = dom,
		hist = hist, hmin = hmin, hmax = hmax,
		hmean = f32(hsum) / f32(len(heights)),
		steep_pct = 100 * f32(steep) / f32(pw * ph),
		steep_drop = brick_h,
		line_bytes = lb, header_bytes = hb,
		cave_boxes = cave_boxes, cave_w = full_w, cave_h = full_h,
		full_w = fw, full_h = fh,
		eff_w = eff_w, eff_h = eff_h, lod_pct = lod_pct,
		play = full_play_rep if full_play_rep.active else exact_play_rep if exact_play_rep.active else play_rep,
		water_plate = water_plate,
		water_valid = water_valid,
		pitch = pitch_world,
	}, true
}
