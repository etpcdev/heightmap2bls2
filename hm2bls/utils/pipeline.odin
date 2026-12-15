package utils

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:time"
import a2b "../asset2bls"

MAX_PIXELS :: 1024 * 1024 // generation guard: refuse above 1M columns
MAX_BRICKS :: 1000000 // refuse above ~1M emitted bricks (~64MB file)
// Flora warning threshold: always written, but large flora counts warn
// (terrain's own MAX_BRICKS refusal above stays as is).
FLORA_WARN_BRICKS :: 150000

// Gen_Times splits a run into stage seconds (load/map/emit/write) for the
// panel breakdown. generate fills it when Generate_Params.times != nil;
// untouched fields stay 0 on early-failure returns.
Gen_Times :: struct {
	load:  f64, // heightmap + colormap + colorset loads
	mapping: f64, // colour mapping + heights + rescale/clamp/ground/setup
	emit:  f64, // gapfill + optimize + autotile + guard + emit loop
	write: f64, // .bls file write
}

// Colour_Source selects what feeds the bricks' colorIndex values.
// File is the classic path: a loaded colormap image (or an in-memory override
// grid painted in the editor). The two auto modes need no colour image: they
// synthesise the colour grid from the loaded heights (synth_colours below).
Colour_Source :: enum {
	File, // loaded colormap / painted colour grid
	Auto_Biome, // zoned biome painter (theme + fixed seed) over the heights
	Auto_Material, // theme-independent material rules over the heights
}

// colour_source_from_int clamps a persisted Settings int to a valid source:
// 1 = Auto-biome, 2 = Auto-material, anything else = File (the classic path,
// which is also what old Settings files without the field load as).
colour_source_from_int :: proc(v: int) -> Colour_Source {
	switch v {
	case 1:
		return .Auto_Biome
	case 2:
		return .Auto_Material
	}
	return .File
}

// synth_colours paints a colour grid (RGBA, alpha 255) from normalised heights
// (0..1, the same grid the editor's Auto-biome paints) for an auto source.
// Returns nil for .File (nothing to synthesise) or when cancelled; the caller
// owns the returned buffer. Deterministic: Auto_Biome uses the theme + a fixed
// seed unless colour_seed says otherwise, Auto_Material carries no RNG at all.
synth_colours :: proc(
	heights: []f32,
	w, h: int,
	src: Colour_Source,
	theme, seed: int,
	cancel: ^bool = nil,
) -> []u8 {
	if src == .File || w <= 0 || h <= 0 || len(heights) < w * h {
		return nil
	}
	out := make([]u8, w * h * 4)
	switch src {
	case .Auto_Biome:
		sd := seed
		if sd == 0 {
			sd = BIOME_PAINT_SEED // the Auto-biome button's fixed seed
		}
		biome_paint(heights, w, h, clamp(theme, 0, BIOME_COUNT - 1), sd, out, cancel)
	case .Auto_Material:
		material_paint(heights, w, h, out, cancel)
	case .File:
	// unreachable (guarded above)
	}
	if cancel != nil && sync.atomic_load(cancel) {
		delete(out)
		return nil
	}
	return out
}

Generate_Params :: struct {
	hm_path:       string,
	cm_path:       string,
	cs_path:       string,
	out_path:      string,
	target_w:      int, // 0 = native
	target_l:      int, // 0 = native
	max_z:         int, // 0 = no rescale
	step:          int, // <=1 = no clamp
	bl_id:         int,
	do_ground:     bool,
	do_gapfill:    bool,
	do_optimize:   bool,
	preset:        Brick_Preset,
	write_owner:   bool, // emit +-OWNER lines; off = public bricks like real saves
	modter_wedges: bool, // ModTer mode: wedge caps on convex layer corners
	modter_size:   int, // ModTer cell size in studs: 4/8/16/32/64 (px per cell)
	// ModTer Full granularity: base cell size in studs (4/8/16/32/64). One
	// cell covers gran/4 pixels per axis, so raising it coarsens the sampling
	// and shrinks the brick count without moving the map (1 px = 4 studs).
	modter_gran:   int,
	// ModTer Full smoothing: 3x3 box-average passes over the cell surface
	// grid before quantization (0 = off; see modter_smooth_heights). Shared by
	// generate, the preview estimate and flora, so preview == save.
	modter_smooth: int,
	print_name:    string, // ModTer bricks: print texture ("" = none, default "Letters/-space")
	// Paint-editor override: when set, heights come from this in-memory
	// grid (resampled to target dims) instead of reloading hm_path.
	hm_override:     ImageRGBA,
	use_hm_override: bool,
	// Biome-brush override: same idea for colours (resampled to WxH).
	cm_override:     ImageRGBA,
	use_cm_override: bool,
	// Flora post-process (trees & rocks, asset2bls): scattered over the
	// terrain after the emit loop; off = output unchanged.
	flora:           bool,
	flora_biome:     int, // theme index (0..37, same IDs as a2b.Biome)
	flora_seed:      u64,
	flora_density:   f32, // 0..1 thinning multiplier (callers pass [0.01, 1])
	// Stage timing sink for the panel breakdown (nil = skip timing).
	times:           ^Gen_Times,
	// Cooperative cancel for GUI runs (nil = run to completion). The GUI
	// thread sets it; the pipeline polls it at phase boundaries and inside
	// the emit loop and then returns "cancelled" with ok = false, writing
	// nothing. Appended last on purpose: earlier fields keep their order so
	// parallel edits to this struct stay merge-clean.
	cancel:          ^bool,
	// Optional colour features (roadmap P3, all default off; appended last
	// so earlier field order stays merge-clean). Off = byte-identical legacy
	// output.
	perceptual_colour: bool, // nearest colour in CIELAB instead of Euclidean RGBA
	colour_dither:     bool, // blue-noise threshold dither between two nearest slots
	// Colour source for this run. File = the loaded colormap or an in-memory
	// colour override; Auto_Biome / Auto_Material synthesise the colour grid
	// from the loaded heights (synth_colours): no colormap file is needed.
	colour_source:   Colour_Source,
	colour_theme:    int, // Auto_Biome theme index (clamped; 0 = Grasslands)
	colour_seed:     int, // Auto_Biome seed; 0 reads as the fixed BIOME_PAINT_SEED
	// Adaptive multi-size LOD for the classic presets (Default/Mini/MiniTall):
	// large bricks on uniform footprints, small bricks on detail, chosen per
	// region (see utils/lod.odin). Off = output byte-identical to optimize.
	lod:             bool,
	// Brick-budget autopilot: target brick count (0 = off). When set, the
	// pipeline lowers the effective resolution (and reports what it chose) so
	// the exact brick count lands at or under the target; see utils/budget.odin.
	budget:          int,
	// Non-collidable decor layer: flora (and other decor) bricks emit
	// collision 0 so players walk through them; terrain bricks stay solid.
	// Off = legacy output byte-identical.
	no_collide_flora: bool,
	// Print-text signs (utils/signs.odin): place brick-built signposts with
	// the chosen print texture token at terrain peaks, or at one chosen
	// source-image location. Off = no sign bricks (byte-identical output).
	signs:         bool,
	sign_print:    string, // print texture token (default "Letters/A")
	sign_count:    int, // landmark sign count (default 3; clamped 1..64)
	sign_at_set:   bool, // chosen location mode (exactly one sign)
	sign_at_x:     int, // source-image column
	sign_at_y:     int, // source-image row
	// Generation report card (utils/report.odin): optional JSON/HTML report
	// derived from the emitted brick lines, written after the save. Off =
	// no extra files, save bytes unchanged.
	report_json:   bool,
	report_html:   bool,
	report_path:   string, // explicit base path ("" = next to the save)
	// Auto thumbnail (utils/thumbnail.odin): optional deterministic PNG next
	// to the save (map.bls -> map.png). Off = no extra file, bytes unchanged.
	thumbnail:     bool,
	// Playability pass (roadmap P3, appended last; default off = byte-identical
	// output). Computes the climb limit (play_step plates per stud), carves a
	// monotone stair/ramp shore-to-peak route when needed and reports cliffs.
	// See utils/playability.odin and heightmap2bls/PLAYABILITY.md.
	playable:        bool,
	play_step:       int, // plates per stud (PLAY_STEP_DEFAULT = 3)
	// Optional result sink for the playability report (nil = skip). Used by
	// the playcheck proof and callers that want the route/cliff counts
	// without parsing the status string.
	play_out:        ^Play_Report,
	// Optional 3D cave/arch ops (ModTer Full only; utils/caves.odin).
	// Appended last so existing field order stays merge-clean. Empty = off,
	// byte-identical to the classic Full output; ignored by other presets.
	cave_ops:        []Cave_Op,
	// Water level map setting (encoded; 0 = Auto legacy 5% percentile,
	// 1..101 = explicit height-range percent + 1; see utils/water.odin).
	// Appended after all wave3 fields so earlier callers default to Auto.
	// Narrow interface for later rivers/lakes merge: one encoded int.
	water_level:     int,
	// River networks + lake flooding (P3, both default off; appended last so
	// earlier field order stays merge-clean). Off = byte-identical legacy
	// output. See utils/hydro.odin and heightmap2bls/RIVERS_LAKES.md.
	rivers:          bool, // flow-accumulation river channels + bank colours/reeds
	river_strength:  int, // plates carved at the channel centre (1..60)
	river_width:     int, // channel width in cells (1..9)
	lakes:           bool, // flatten basins below the water plane to water-coloured bricks
	lake_level:      int, // water plane in plates; -1 = auto (water_level/lake_level_pct)
	lake_level_pct:  int, // auto water plane percentile 0..100
	// Heightmap-aware auto caves (ModTer Full only; appended last so
	// earlier field order stays merge-clean). enabled=false = off.
	cave_auto:       Cave_Auto,
}

estimate_bricks :: proc(width, height: int) -> int {
	return width * height
}

// gen_cancelled polls the optional cancel flag (atomic load: the GUI thread
// stores it while this worker reads). nil means "never cancel", so CLI runs
// and tests are unaffected.
gen_cancelled :: proc(p: Generate_Params) -> bool {
	return p.cancel != nil && sync.atomic_load(p.cancel)
}

// mirror_columns reverses every row of a flat w*h grid in place.
mirror_columns :: proc(a: []$T, w, h: int) {
	for row in 0 ..< h {
		lo, hi := row * w, row * w + w - 1
		for lo < hi {
			a[lo], a[hi] = a[hi], a[lo]
			lo += 1
			hi -= 1
		}
	}
}

// load_hm_at loads the heightmap at (tw, th) (0 = native) or resamples the
// paint-editor override to it. Caller owns rgba/h16.
load_hm_at :: proc(p: Generate_Params, tw, th: int) -> (img: ImageRGBA, err: string, ok: bool) {
	if p.use_hm_override && p.hm_override.rgba != nil {
		w := tw if tw > 0 else p.hm_override.width
		h := th if th > 0 else p.hm_override.height
		return resize_image_rgba(p.hm_override, w, h), "", true
	}
	loaded, hm_ok := load_image_rgba(p.hm_path, i32(tw), i32(th))
	if !hm_ok {
		return {}, fmt.tprintf("cannot load heightmap: %s", p.hm_path), false
	}
	return loaded, "", true
}

// load_cm_at loads the colormap at the grid size (or resamples the biome
// override). Colour grids never carry the height truth: any h16 a 16-bit
// colour file decoded with is dropped so mapping stays on the 8-bit path.
load_cm_at :: proc(p: Generate_Params, w, h: int) -> (img: ImageRGBA, err: string, ok: bool) {
	if p.use_cm_override && p.cm_override.rgba != nil {
		img = resize_image_rgba(p.cm_override, w, h)
	} else {
		loaded, cm_ok := load_image_rgba(p.cm_path, i32(w), i32(h))
		if !cm_ok {
			return {}, fmt.tprintf("cannot load colormap: %s", p.cm_path), false
		}
		img = loaded
	}
	if img.h16 != nil {
		delete(img.h16)
		img.h16 = nil
	}
	return img, "", true
}

// classic_stacks is the gapfill pass on the classic/Layered grid: a column
// gets ceil(drop / brick_h) bricks when a neighbour is more than one brick
// lower, so cliff walls stay solid. ModTer also compares the four diagonal
// neighbours: at large cell sizes a diagonal drop leaves under-tower bands
// visible at grazing angles (diagonal point-contacts are not faces, so
// nothing else seals them). 1x1-scale presets keep cardinal-only behaviour.
classic_stacks :: proc(
	heights: []int,
	w, h, brick_h: int,
	do_gapfill, diag: bool,
	allocator := context.allocator,
) -> []int {
	stacks := make([]int, w*h, allocator)
	for i in 0 ..< len(stacks) {
		stacks[i] = 1
	}
	if !do_gapfill {
		return stacks
	}
	fill_from :: proc(hv, nh, brick_h: int) -> int {
		gap := hv - nh
		if gap > brick_h {
			return int(math.ceil(f32(gap) / f32(brick_h)))
		}
		return 1
	}
	for row in 0 ..< h {
		for col in 0 ..< w {
			idx := row * w + col
			hv := heights[idx]
			best := 1
			if row > 0 {
				n := fill_from(hv, heights[(row-1)*w+col], brick_h)
				if n > best {
					best = n
				}
			}
			if row < h - 1 {
				n := fill_from(hv, heights[(row+1)*w+col], brick_h)
				if n > best {
					best = n
				}
			}
			if col > 0 {
				n := fill_from(hv, heights[row*w+col-1], brick_h)
				if n > best {
					best = n
				}
			}
			if col < w - 1 {
				n := fill_from(hv, heights[row*w+col+1], brick_h)
				if n > best {
					best = n
				}
			}
			if diag {
				if row > 0 && col > 0 {
					n := fill_from(hv, heights[(row-1)*w+col-1], brick_h)
					if n > best {
						best = n
					}
				}
				if row > 0 && col < w - 1 {
					n := fill_from(hv, heights[(row-1)*w+col+1], brick_h)
					if n > best {
						best = n
					}
				}
				if row < h - 1 && col > 0 {
					n := fill_from(hv, heights[(row+1)*w+col-1], brick_h)
					if n > best {
						best = n
					}
				}
				if row < h - 1 && col < w - 1 {
					n := fill_from(hv, heights[(row+1)*w+col+1], brick_h)
					if n > best {
						best = n
					}
				}
			}
			stacks[idx] = best
		}
	}
	return stacks
}

// Cp_Grid is the classic/Layered generation grid: one cell per pixel, heights
// in plates (finalised + game-orientation X mirror), mapped colour slots,
// gapfill tower counts and the world pitch of one cell.
Cp_Grid :: struct {
	w:       int,
	h:       int,
	heights: []int,
	indices: []u8,
	stacks:  []int,
	pitch_x: f32,
	pitch_y: f32,
	play:    Play_Report,
	// River network output (nil when rivers off): bank mask in final
	// (post-mirror) grid orientation, for deterministic reed placement.
	river_bank:    []bool,
	hydro_rivers:  int,
	hydro_flooded: int,
}

cp_grid_destroy :: proc(g: ^Cp_Grid) {
	if g.heights != nil {
		delete(g.heights)
	}
	if g.indices != nil {
		delete(g.indices)
	}
	if g.stacks != nil {
		delete(g.stacks)
	}
	if g.river_bank != nil {
		delete(g.river_bank)
	}
	g^ = {}
}

// classic_prepare builds the classic/Layered generation grid from loaded
// images: colour mapping (File grid or auto-synthesised from the source
// heights, through the shared colour options), height finalisation
// (resize_z/clamp/ground), the game X-axis mirror and the gapfill tower
// counts.
classic_prepare :: proc(
	p: Generate_Params,
	cs: Colorset,
	hm_img, cm_img: ImageRGBA,
) -> (g: Cp_Grid, err: string, ok: bool) {
	w, h := hm_img.width, hm_img.height
	needs_cm := p.colour_source == .File
	cm_opts := Color_Map_Opts{perceptual = p.perceptual_colour, dither = p.colour_dither}
	hf, hf_ok := heights_f32_from_image(hm_img)
	if !hf_ok {
		return {}, "height conversion failed", false
	}
	// THE height read path: 0..1 floats (h16/65535 when present, else
	// R/255), scaled x255 to plate units so finalize mirrors the legacy int
	// math exactly (8-bit reads round to exact integers here). One rounding
	// to int plates below; everything downstream (stacks, optimize identity,
	// emit, flora) uses those plates.
	//
	// Colours: File maps the loaded/override grid; auto sources paint a grid
	// from the 0..1 source heights (the same grid the editor's Auto-biome sees)
	// and map it through the same colour options. No colormap for auto.
	indices: []u8
	map_ok := false
	if needs_cm {
		indices, map_ok = map_colors_opts(cm_img, cs, cm_opts)
		if !map_ok {
			delete(hf)
			return {}, "colour mapping failed", false
		}
	} else {
		synth := synth_colours(hf, w, h, p.colour_source, p.colour_theme, p.colour_seed, p.cancel)
		if synth == nil {
			delete(hf)
			return {}, "cancelled", false
		}
		img := ImageRGBA {
			width       = w,
			height      = h,
			pixel_bytes = 4,
			rgba        = synth,
		}
		indices, map_ok = map_colors_opts(img, cs, cm_opts)
		delete(synth)
		if !map_ok {
			delete(hf)
			return {}, "colour mapping failed", false
		}
	}
	if gen_cancelled(p) {
		delete(hf)
		delete(indices)
		return {}, "cancelled", false
	}
	plates := make([]f32, w*h)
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
	delete(hf)
	estep, _ := finalize_heights_f32(plates, p.max_z, f32(p.step), p.do_ground, p.preset, p.modter_size)
	heights := make([]int, w*h)
	for v, i in plates {
		heights[i] = int(math.round(v))
	}
	delete(plates)
	small, _ := preset_bricks(p.preset)
	if preset_is_modter(p.preset) {
		cube, _ := modter_set(modter_valid_size(p.modter_size))
		small = cube
	}
	// River networks + lake flooding first (default off = untouched bytes).
	// Runs on the final plate grid + mapped colour grid before playability
	// and the X mirror, so the playable route is carved on the final terrain
	// (hydro -> playability preserves the route) and preview/save agree.
	hydro_rivers := 0
	hydro_flooded := 0
	river_bank: []bool
	hyd_prot: []bool
	if p.rivers || p.lakes {
		csl := cs
		roles := hydro_roles_from_colorset(&csl)
		hp := hydro_params_from_generate(p)
		hres, hok_h := hydro_apply(heights, indices, w, h, hp, roles, 0, max(estep, 1), p.cancel)
		if !hok_h {
			delete(heights)
			delete(indices)
			return {}, "cancelled", false
		}
		hydro_rivers = hres.river_cells
		hydro_flooded = hres.flooded
		river_bank = hres.river_bank
		if p.playable {
			hyd_prot = hydro_protected_mask(&hres, w * h)
		}
		hres.river_bank = nil
		hydro_result_destroy(&hres)
	}
	play_rep: Play_Report
	if p.playable {
		// One cell's horizontal world pitch is the small brick's stud
		// footprint; the carried height lattice is Step for classic presets
		// and the cube/step height for ModTer Layered. Runs BEFORE colour
		// post-processing and the X mirror so preview and save agree per
		// source cell and the route is graded on source heights.
		pitch_studs := small.shape_x
		quantum := max(p.step, 1)
		if preset_is_modter(p.preset) {
			quantum = small.shape_z
		}
		play_rep = playability_apply(heights, w, h, pitch_studs, p.play_step, quantum, hyd_prot)
	}
	if hyd_prot != nil {
		delete(hyd_prot)
	}
	// BLOCKLAND X-AXIS FIX: the game displays the map upright with the
	// camera looking along -Y, and in that view screen-right is -X while
	// image columns increase to the right. Mirror the grid once here so
	// every later pass — stacks, LOD/optimize, wedge census, flora, emit —
	// sees the orientation the game actually shows. The paint editor and
	// the 3D preview keep the unmirrored (screen-space) grid.
	mirror_columns(heights, w, h)
	mirror_columns(indices, w, h)
	if river_bank != nil {
		mirror_columns(river_bank, w, h)
	}
	stacks := classic_stacks(heights, w, h, small.shape_z, p.do_gapfill, preset_is_modter(p.preset))
	return Cp_Grid{
		w = w,
		h = h,
		heights = heights,
		indices = indices,
		stacks = stacks,
		pitch_x = f32(small.shape_x) * 0.5,
		pitch_y = f32(small.shape_y) * 0.5,
		play = play_rep,
		river_bank = river_bank,
		hydro_rivers = hydro_rivers,
		hydro_flooded = hydro_flooded,
	}, "", true
}

// classic_optimize is the fixed-alignment optimize pass: uniform kx*ky blocks
// (identical heights AND colours) collapse into the large brick. It bumps
// every cell of a merged block to the block's max stack (safe: equal tops, the
// extra bricks extend downward into the ground) and returns the per-cell
// use_large / skip masks. ModTer has no large brick, so merge_ratio is 1x1 and
// nothing merges.
classic_optimize :: proc(
	heights: []int,
	indices: []u8,
	stacks: []int,
	w, h: int,
	small, large: BrickDef,
	allocator := context.allocator,
) -> (use_large: []bool, skip: []bool) {
	use_large = make([]bool, w * h, allocator)
	skip = make([]bool, w * h, allocator)
	kx, ky := merge_ratio(small, large)
	if kx < 2 || ky < 2 {
		return
	}
	for row := 0; row + ky <= h; row += ky {
		for col := 0; col + kx <= w; col += kx {
			base := row * w + col
			bh0, bc0 := heights[base], indices[base]
			uniform := true
			max_stack := stacks[base]
			for dr in 0 ..< ky {
				for dc in 0 ..< kx {
					i := (row+dr) * w + (col+dc)
					if heights[i] != bh0 || indices[i] != bc0 {
						uniform = false
						break
					}
					if stacks[i] > max_stack {
						max_stack = stacks[i]
					}
				}
				if !uniform {
					break
				}
			}
			if !uniform {
				continue
			}
			for dr in 0 ..< ky {
				for dc in 0 ..< kx {
					i := (row+dr) * w + (col+dc)
					stacks[i] = max_stack
					if dr == 0 && dc == 0 {
						use_large[i] = true
					} else {
						skip[i] = true
					}
				}
			}
		}
	}
	return
}

generate :: proc(p: Generate_Params) -> (status: string, ok: bool) {
	// gen_stamp records one stage duration into the optional timing sink.
	t0 := time.now()
	if p.play_out != nil {
		p.play_out^ = {}
	}
	reporting := p.report_json || p.report_html
	report_local_times: Gen_Times
	times_sink := p.times
	if reporting && times_sink == nil {
		times_sink = &report_local_times
	}
	// Reject nonsensical target dims before touching the resampler: a mixed
	// negative target size used to reach the image `make` as a negative
	// slice length and panic (fuzz harness, 2026-12-14). Oversized targets
	// are refused here too so the guard below never has to allocate first.
	if p.target_w < 0 || p.target_l < 0 {
		return fmt.tprintf("invalid target size %dx%d (0 = native)", p.target_w, p.target_l), false
	}
	if p.target_w > 0 && p.target_l > 0 &&
		i64(p.target_w) * i64(p.target_l) > i64(MAX_PIXELS) {
		return fmt.tprintf(
			"too big: target %dx%d exceeds the %d column limit",
			p.target_w,
			p.target_l,
			MAX_PIXELS,
		), false
	}
	is_modter := preset_is_modter(p.preset)
	is_full := p.preset == .ModTerFull
	full_gran := modter_gran_valid(p.modter_gran)
	small, large := preset_bricks(p.preset)
	wedge: BrickDef
	needs_cm := p.colour_source == .File
	cm_opts := Color_Map_Opts{perceptual = p.perceptual_colour, dither = p.colour_dither}

	// --- load heightmap (or take the paint-editor override) ---
	hm_img, hm_err, hm_ok := load_hm_at(p, p.target_w, p.target_l)
	if !hm_ok {
		return hm_err, false
	}
	defer delete(hm_img.rgba)
	defer delete(hm_img.h16)
	w, h := hm_img.width, hm_img.height
	if w <= 0 || h <= 0 {
		return "heightmap is empty", false
	}
	// The pixel guard: a brick-budget run may start above it and downscale
	// itself below; everything else (and ModTer Full, which cannot resample)
	// is refused as before.
	if w * h > MAX_PIXELS && (p.budget <= 0 || is_full) {
		return fmt.tprintf(
			"too big: %dx%d = %d columns (limit %d), set Width/Height to downscale (try 256x256)",
			w,
			h,
			w * h,
			MAX_PIXELS,
		), false
	}

	// --- colours: a loaded/override grid (File), or synthesised from the
	// heights (the auto modes). Only File needs a colormap input; the auto
	// modes paint their grid inside classic_prepare / the Full branch.
	if needs_cm && p.cm_path == "" && !(p.use_cm_override && p.cm_override.rgba != nil) {
		return "no colormap selected", false
	}
	cm_img: ImageRGBA
	// Function-scope cleanup: reassigned on a budget reload, so the current
	// variables are read when the deferred statement runs at scope exit.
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
		cm_img = ci
		if !cok {
			return cerr, false
		}
		if cm_img.width != w || cm_img.height != h {
			return "colormap size mismatch after resize", false
		}
	}

	// --- load colorset ---
	if p.cs_path == "" {
		return "no colorset selected", false
	}
	cs, cs_ok := load_colorset(p.cs_path)
	if !cs_ok {
		return fmt.tprintf("cannot load colorset: %s", p.cs_path), false
	}
	defer colorset_destroy(&cs)
	if times_sink != nil {
		times_sink.load = time.duration_seconds(time.since(t0))
	}
	if gen_cancelled(p) {
		return "cancelled", false
	}
	t1 := time.now()

	// --- brick-budget autopilot: pick the effective resolution -----------
	// Runs before the grid is built: the candidate resolutions are evaluated
	// with the same prepare + tile/merge count the real generation uses, so
	// the reported estimate is the exact brick count of the chosen grid.
	budget_note := ""
	if !is_full && p.budget > 0 {
		choice, cerr := budget_choose(p, &cs, w, h)
		if cerr != "" {
			return cerr, false
		}
		if choice.w != w || choice.h != h {
			// Reload the grids at the chosen size (the same stb resize path a
			// Width/Height change takes). Free the probe images first; the
			// function-scope defers free whatever hm_img/cm_img hold at exit.
			delete(hm_img.rgba)
			delete(hm_img.h16)
			hm_img = {}
			hi, herr, hok := load_hm_at(p, choice.w, choice.h)
			hm_img = hi
			if !hok {
				return herr, false
			}
			w, h = hm_img.width, hm_img.height
			if w * h > MAX_PIXELS {
				return fmt.tprintf(
					"too big: %dx%d = %d columns (limit %d), set Width/Height to downscale (try 256x256)",
					w,
					h,
					w * h,
					MAX_PIXELS,
				), false
			}
			// Auto colour needs no colormap: it is synthesised at the chosen
			// size from the reloaded heights inside classic_prepare.
			if needs_cm {
				delete(cm_img.rgba)
				delete(cm_img.h16)
				cm_img = {}
				ci, cerr2, cok := load_cm_at(p, w, h)
				cm_img = ci
				if !cok {
					return cerr2, false
				}
				if cm_img.width != w || cm_img.height != h {
					return "colormap size mismatch after resize", false
				}
			}
		}
		budget_note = choice.note
	}

	// The print name is emitted as a bare token in the brick line; whitespace
	// or a quote would split/corrupt the line on load. Reject it cleanly.
	if is_modter && !print_name_valid(p.print_name) {
		return fmt.tprintf(
			"invalid print name '%s': must be one word without quotes or control characters",
			p.print_name,
		), false
	}
	if p.signs {
		if len(p.sign_print) == 0 || !print_name_valid(p.sign_print) {
			return fmt.tprintf(
				"invalid sign print name '%s': must be one word without quotes or control characters",
				p.sign_print,
			), false
		}
		if p.sign_at_set && (p.sign_at_x < 0 || p.sign_at_y < 0 || p.sign_at_x >= w || p.sign_at_y >= h) {
			return fmt.tprintf(
				"invalid sign location (%d,%d): outside the %dx%d grid",
				p.sign_at_x,
				p.sign_at_y,
				w,
				h,
			), false
		}
	}
	// --- generation grid ---
	// Ownership: `indices`/`heights`/`stacks` are always the generation grid
	// and are freed by the function-scope defer below. The Full tiler
	// transfers its own arrays into them, so nothing is freed twice.
	indices: []u8
	heights: []int
	stacks: []int
	river_bank: []bool
	hydro_rivers := 0
	hydro_flooded := 0
	pitch_x, pitch_y: f32
	plan: Modter_Plan
	defer modter_plan_destroy(&plan)
	play_report: Play_Report
	cave_vol: Cave_Volume
	defer cave_volume_destroy(&cave_vol)
	gw, gh := w, h
	if is_full {
		// --- map colours (per pixel; Full samples the cell centre later) ---
		// File: the loaded/override colour grid. Auto: painted from the
		// source heights read below (the same 0..1 grid the editor uses).
		px: []u8
		px_ok := false
		hf, hf_ok := heights_f32_from_image(hm_img)
		if !hf_ok {
			return "height conversion failed", false
		}
		if needs_cm {
			px, px_ok = map_colors_opts(cm_img, cs, cm_opts)
			if !px_ok {
				delete(hf)
				return "colour mapping failed", false
			}
			if gen_cancelled(p) {
				delete(hf)
				delete(px)
				return "cancelled", false
			}
		} else {
			synth := synth_colours(hf, w, h, p.colour_source, p.colour_theme, p.colour_seed, p.cancel)
			if synth == nil {
				delete(hf)
				return "cancelled", false
			}
			img := ImageRGBA {
				width       = w,
				height      = h,
				pixel_bytes = 4,
				rgba        = synth,
			}
			px, px_ok = map_colors_opts(img, cs, cm_opts)
			delete(synth)
			if !px_ok {
				delete(hf)
				return "colour mapping failed", false
			}
			if gen_cancelled(p) {
				delete(hf)
				delete(px)
				return "cancelled", false
			}
		}
		defer delete(px)
		// --- heights (per pixel, f32 plates) ---
		plates := make([]f32, w*h)
		defer delete(plates)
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
		delete(hf)
		scale := modter_gran_scale(full_gran)
		cw := (w + scale - 1) / scale
		ch := (h + scale - 1) / scale
		hf_cell := modter_reduce_heights(plates, w, h, cw, ch, scale, context.temp_allocator)
		cc := modter_reduce_colours(px, w, h, cw, ch, scale, context.temp_allocator)
		surf := modter_prepare_heights(hf_cell, cw, ch, p.max_z, full_gran, p.modter_smooth, context.temp_allocator)
		full_prot: []bool
		if p.rivers || p.lakes {
			csl := cs
			roles := hydro_roles_from_colorset(&csl)
			hp := hydro_params_from_generate(p)
			hres, hok_h := hydro_apply(
				surf,
				cc,
				cw,
				ch,
				hp,
				roles,
				modter_gran_lift(full_gran),
				MODTER_QUANTUM,
				p.cancel,
			)
			if !hok_h {
				return "cancelled", false
			}
			hydro_rivers = hres.river_cells
			hydro_flooded = hres.flooded
			river_bank = hres.river_bank
			if p.playable {
				full_prot = hydro_protected_mask(&hres, cw * ch)
			}
			hres.river_bank = nil
			hydro_result_destroy(&hres)
		}
		if p.playable {
			// Full: cell pitch is the granularity base cell (studs), and the
			// tiler's fixed 10-plate quantum is the height lattice. Runs
			// after hydro and before caves/mirror, matching preview.
			play_report = playability_apply(surf, cw, ch, full_gran, p.play_step, MODTER_QUANTUM, full_prot)
		}
		if full_prot != nil {
			delete(full_prot)
		}
		// Optional cave/arch ops: rasterise in source orientation, cut
		// portal surface heights before tiling, then mirror the volume with
		// the terrain so every op lands in game orientation too.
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
		// Same X-axis fix as the classic path, applied to the cell grid before
		// the tiler so every piece angle/census sees game orientation.
		mirror_columns(surf, cw, ch)
		mirror_columns(cc, cw, ch)
		if river_bank != nil {
			mirror_columns(river_bank, cw, ch)
		}
		if have_caves {
			cave_mirror_columns(&cave_vol)
		}
		cave_mask: []u8 = nil
		if have_caves {
			cave_mask = cave_shell_mask(&cave_vol)
		}
		tiled, tiled_cancelled := modter_tile(surf, cc, cw, ch, full_gran, p.do_gapfill, p.cancel, cave_mask)
		if cave_mask != nil {
			delete(cave_mask)
		}
		plan = tiled
		if tiled_cancelled {
			// The tiler polled the same flag: drop its partial plan (the
			// function-scope defer destroys it) and write nothing.
			return "cancelled", false
		}
		if have_caves && !cave_volume_empty(&cave_vol) {
			_, _, _ = cave_build_plan(&plan, &cave_vol)
		}
		heights = plan.heights
		plan.heights = nil
		indices = plan.colours
		plan.colours = nil
		gw, gh = plan.w, plan.h
		pitch_x = modter_step_px(full_gran)
		pitch_y = pitch_x
	} else {
		g, gerr, gok := classic_prepare(p, cs, hm_img, cm_img)
		if !gok {
			return gerr, false
		}
		heights = g.heights
		indices = g.indices
		stacks = g.stacks
		river_bank = g.river_bank
		g.river_bank = nil
		hydro_rivers = g.hydro_rivers
		hydro_flooded = g.hydro_flooded
		pitch_x, pitch_y = g.pitch_x, g.pitch_y
		play_report = g.play
		if is_modter {
			cube, wdef := modter_set(modter_valid_size(p.modter_size))
			small, large = cube, cube
			wedge = wdef
		}
	}
	defer {
		if heights != nil {
			delete(heights)
		}
		if indices != nil {
			delete(indices)
		}
		if stacks != nil {
			delete(stacks)
		}
		if river_bank != nil {
			delete(river_bank)
		}
	}
	if gen_cancelled(p) {
		return "cancelled", false
	}
	if times_sink != nil {
		times_sink.mapping = time.duration_seconds(time.since(t1))
	}
	t2 := time.now()

	if gen_cancelled(p) {
		return "cancelled", false
	}

	// --- per-column work data ---
	// `stacks` came from the gapfill pass in classic_prepare (Full has its
	// own shape-aware gapfill inside the tiler; its stacks stay nil and are
	// never read).
	// --- adaptive multi-size LOD (classic presets only) ---
	// When on, the LOD planner replaces the fixed-alignment optimize pass:
	// it collapses any kx*ky footprint whose heights fit in Step plates (and
	// whose colours drift by at most LOD_COLOUR_DRIFT slots) into one column
	// of large bricks, per region. Height error stays in [0, Step] plates.
	lod_plan: Lod_Plan
	defer lod_plan_destroy(&lod_plan)
	lod_on := p.lod && !is_modter && !is_full
	if lod_on {
		lod_plan = lod_plan_build(
			heights,
			indices,
			stacks,
			w,
			h,
			small,
			large,
			&cs,
			max(p.step, 1),
			LOD_COLOUR_DRIFT,
		)
	}

	// --- optimize: merge uniform kx x ky cell blocks into the large brick ---
	// (ModTer has no large brick: merge_ratio is 1x1, so this is skipped.
	// LOD supersedes it: the planner already merges every uniform footprint
	// optimize would, at any alignment, plus the Step-tolerant ones.)
	use_large: []bool
	skip: []bool
	if p.do_optimize && !is_modter && !lod_on {
		use_large, skip = classic_optimize(heights, indices, stacks, w, h, small, large)
	} else {
		use_large = make([]bool, w * h)
		skip = make([]bool, w * h)
	}
	defer {
		delete(use_large)
		delete(skip)
	}

	// --- modTer wedge caps (shared census in bricks.odin: convex outer
	// corners yield wedge angles, open-face chain breaking included).
	// The wedge fills its cell box exactly like the cube it replaces: no
	// mating, no cascade, and the brick count is unchanged.
	wedge_angle := make([]int, w * h)
	defer delete(wedge_angle)
	for i in 0 ..< len(wedge_angle) {
		wedge_angle[i] = -1
	}
	if is_modter && !is_full && p.modter_wedges {
		wa := modter_layered_wedges(heights, w, h)
		copy(wedge_angle, wa)
		delete(wa)
	}

	// --- brick estimate guard (before the heavy emit) ---
	// Full takes its exact count from the tiler (tops + fillers + backings);
	// the classic/Layered path sums the per-column stacks.
	total_est := 0
	if is_full {
		total_est = plan.bricks
	} else if lod_on {
		total_est = lod_plan.total
	} else {
		for s, i in stacks {
			total_est += s
			// Wedge backing cubes (one per unstacked wedge column) are not in
			// stacks.
			if wedge_angle[i] >= 0 && s < 2 {
				total_est += 1
			}
		}
	}
	if total_est > MAX_BRICKS {
		return fmt.tprintf(
			"too many bricks (est. %d, limit %d): shrink Width/Height or Max height",
			total_est,
			MAX_BRICKS,
		), false
	}

	if gen_cancelled(p) {
		return "cancelled", false
	}

	// --- emit bricks ---
	bb := strings.builder_make(context.temp_allocator)
	brick_count := 0
	kx, ky := merge_ratio(small, large)
	// Prints live on ModTer bricks only (hasPrint = 1 in the packs):
	// classic bricks keep the empty print, byte-identical to before.
	prt := ""
	if is_modter {
		prt = p.print_name
	}
	if is_full {
		// Full: emit the tiler's pieces. One brick per piece at its own
		// footprint (not one per covered cell), then a ladder of same-size
		// cubes that seals the drop down to the lowest surface around the
		// footprint, plus one backing cube behind an open-bottom piece.
		// Every cell is covered by exactly one piece (see modter_tile).
		for pi in 0 ..< len(plan.pieces) {
			// Cancel poll inside the dominant loop (every 4096 bricks keeps
			// the abort responsive without a branch per brick).
			if pi % 4096 == 0 && gen_cancelled(p) {
				return "cancelled", false
			}
			pc := plan.pieces[pi]
			bx := cell_center(pc.col, pitch_x, pc.span)
			by := cell_center(pc.row, pitch_y, pc.span)
			ci := int(pc.color)
			pstep := modter_step(pc.size)
			cube := modter_plan_def(&plan, Modter_Piece{size = pc.size, kind = MT_CUBE, class = MT_HFULL})
			if pc.backing {
				// One solid step directly BELOW the open-bottom piece:
				// [pbot-step, pbot). The old band was [h-step, h) — the
				// piece's own band at the same x/y, i.e. an exact duplicate
				// position that Blockland drops on load (78 of them, each a
				// " 4x Cube"/"4x CornerA" pair, on a 250x250 gran-4 map).
				// The tiler only sets `backing` when pbot >= step, so this
				// bottom is never below plate 0.
				bottom := pc.pbot - pstep
				brick_line(&bb, cube.ui_name, bx, by, brick_z(bottom, pstep), 0, ci, p.bl_id, p.write_owner, prt)
				brick_count += 1
			}
			b := pc.pbot
			for _ in 0 ..< pc.fillers {
				// the ladder never puts a full rung below plate 0 (its own rule),
				// and the piece's band is above every rung, so no clamp is needed
				// — a clamp here is what used to push a cube into the piece
				b -= pstep
				brick_line(&bb, cube.ui_name, bx, by, brick_z(b, pstep), 0, ci, p.bl_id, p.write_owner, prt)
				brick_count += 1
			}
			if pc.fill_last >= 0 {
				// one partial class cube closing the last (sub-step) band, so the
				// ladder never overshoots into the piece's own band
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
		// Optional cave/arch shell bricks (empty when caves are off).
		for cbi in 0 ..< len(plan.cave_bricks) {
			if cbi % 4096 == 0 && gen_cancelled(p) {
				return "cancelled", false
			}
			cb := plan.cave_bricks[cbi]
			bx := cell_center(cb.col, pitch_x, 1)
			by := cell_center(cb.row, pitch_y, 1)
			def := cave_brick_def(&plan, cb)
			brick_line(&bb, def.ui_name, bx, by, brick_z(cb.bottom, def.shape_z), cb.angle, int(cb.color), p.bl_id, p.write_owner, prt)
			brick_count += 1
		}
	} else {
	for row in 0 ..< h {
		// Cancel poll inside the dominant loop: every 16 rows keeps the
		// abort responsive without a branch per brick.
		if row % 16 == 0 && gen_cancelled(p) {
			return "cancelled", false
		}
		for col in 0 ..< w {
			idx := row * w + col
			if skip[idx] {
				continue
			}
			if lod_on {
				// LOD group anchored here: one column of large bricks for
				// the whole kx*ky footprint, top quantised inside Step of
				// every covered cell and minimal stack sealed above plate 0.
				if ai := lod_plan.anchor[idx]; ai >= 0 {
					gr := lod_plan.groups[ai]
					gx := cell_center(gr.col, pitch_x, gr.kx)
					gy := cell_center(gr.row, pitch_y, gr.ky)
					for s in 0 ..< gr.bricks {
						bottom := gr.top - (gr.bricks - 1 - s) * large.shape_z
						brick_line(&bb, large.ui_name, gx, gy, brick_z(bottom, large.shape_z), 0, gr.color, p.bl_id, p.write_owner, prt)
						brick_count += 1
					}
					continue
				}
				if lod_plan.covered[idx] {
					continue
				}
			}
			top := heights[idx]
			count := stacks[idx]
			ci := int(indices[idx])
			bx := cell_center(col, pitch_x, 1)
			by := cell_center(row, pitch_y, 1)
			if wedge_angle[idx] >= 0 {
				// Wedge replaces the top band. Its open half-bottom (and the
				// hollow under its slope face) must sit on a solid cube top:
				// count >= 2 guarantees filler cubes below, otherwise emit
				// one backing cube in the band directly under the wedge
				// (its bottom is top-step >= 0, so for a bottom-layer wedge
				// it sits exactly on the ground — never below it).
				if count < 2 {
					bbottom := top - small.shape_z
					brick_line(&bb, small.ui_name, bx, by, brick_z(bbottom, small.shape_z), 0, ci, p.bl_id, p.write_owner, prt)
					brick_count += 1
				}
				for s in 0 ..< count - 1 {
					bottom := top - (count - 1 - s) * small.shape_z
					brick_line(&bb, small.ui_name, bx, by, brick_z(bottom, small.shape_z), 0, ci, p.bl_id, p.write_owner, prt)
					brick_count += 1
				}
				brick_line(&bb, wedge.ui_name, bx, by, brick_z(top, wedge.shape_z), wedge_angle[idx], ci, p.bl_id, p.write_owner, prt)
				brick_count += 1
			} else {
				// Plain tower (merged large brick for optimized blocks).
				def := small
				if use_large[idx] {
					def = large
					bx = cell_center(col, pitch_x, kx)
					by = cell_center(row, pitch_y, ky)
				}
				for s in 0 ..< count {
					bottom := top - (count - 1 - s) * small.shape_z
					brick_line(&bb, def.ui_name, bx, by, brick_z(bottom, def.shape_z), 0, ci, p.bl_id, p.write_owner, prt)
					brick_count += 1
				}
			}
		}
	}

	}

	// --- flora post-process (trees & rocks, asset2bls) + river reeds ---
	// Scattered onto the finished terrain: assets rest on the surface grid,
	// colours snap to the colorset, lines go into bb as regular bricks.
	// Full scatters over the tiler's CELL grid (shape_x = granularity), so the
	// world rectangle stays pixel-count * 4 studs at every granularity; the
	// slope mask is the plan's per-cell kind (non-cube = sloped).
	// Shared by flora, river reeds and print signs (signs skip sloped cells).
	reeds_n := 0
	reeds_viol := 0
	need_reeds := p.rivers && river_bank != nil && hydro_rivers > 0
	sloped: []bool
	if p.flora || p.signs || need_reeds {
		if is_full {
			sloped = make([]bool, gw * gh)
			modter_plan_sloped(&plan, sloped)
		} else if is_modter {
			sloped = make([]bool, w * h)
			for i in 0 ..< w * h {
				sloped[i] = wedge_angle[i] >= 0
			}
		}
	}
	defer if sloped != nil {
		delete(sloped)
	}
	// Sign placements are planned before flora/reeds so their brick footprints
	// can be reserved in the shared occupancy (no plant or reed grows through
	// a signpost).
	sign_ctx: Sign_Ctx
	sign_placements: [dynamic]Sign_Placement
	defer delete(sign_placements)
	if p.signs {
		scale := 1
		if is_full {
			scale = modter_gran_scale(full_gran)
		}
		scell := p.modter_size
		if is_full {
			scell = full_gran
		}
		sshape_x, sshape_z, sis_full := flora_shapes(p.preset, scell)
		sign_ctx = Sign_Ctx{
			heights = heights,
			indices = indices,
			w = gw,
			h = gh,
			src_w = w,
			src_h = h,
			cell_scale = scale,
			shape_x = sshape_x,
			shape_z = sshape_z,
			is_full = sis_full,
			sloped = sloped,
			cs = &cs,
			bl_id = p.bl_id,
			write_owner = p.write_owner,
			print_name = p.sign_print,
			count = p.sign_count,
			at_set = p.sign_at_set,
			at_x = p.sign_at_x,
			at_y = p.sign_at_y,
			no_collide = p.no_collide_flora,
		}
		sign_placements = signs_plan(sign_ctx)
	}
	sign_blocks: [dynamic]Flora_Block
	defer delete(sign_blocks)
	if (p.flora || need_reeds) && len(sign_placements) > 0 {
		for pl in sign_placements {
			append(&sign_blocks, Flora_Block{x = i32(pl.px), y = i32(pl.py), z = i32(pl.top), sx = 1, sy = 1, sz = SIGN_POST_Z})
			append(
				&sign_blocks,
				Flora_Block{
					x = i32(pl.px),
					y = i32(pl.py),
					z = i32(pl.top + SIGN_POST_Z),
					sx = 1,
					sy = 1,
					sz = SIGN_PRINT_Z,
				},
			)
		}
	}
	flora_n := 0
	flora_viol := 0
	flora_note := ""
	if p.flora || need_reeds {
		// Shared occupancy: sign footprints first, then river reeds, then the
		// biome scatter reads the same occupancy so none of them overlap.
		occ: a2b.Occupancy
		a2b.occupancy_init(&occ)
		defer a2b.occupancy_destroy(&occ)
		for bl in sign_blocks {
			for z in 0 ..< bl.sz {
				for y in 0 ..< bl.sy {
					for x in 0 ..< bl.sx {
						occ.cells[a2b.Cell{bl.x + x, bl.y + y, bl.z + z}] = {}
					}
				}
			}
		}
		fcell := p.modter_size
		if is_full {
			fcell = full_gran
		}
		fshape_x, fshape_z, fis_full := flora_shapes(p.preset, fcell)
		if need_reeds {
			rv := 0
			rctx := Riparian_Ctx{
				heights     = heights,
				w           = gw,
				h           = gh,
				shape_x     = fshape_x,
				shape_z     = fshape_z,
				is_full     = fis_full,
				sloped      = sloped,
				bank        = river_bank,
				cs          = &cs,
				bl_id       = p.bl_id,
				write_owner = p.write_owner,
				no_collide  = p.no_collide_flora,
				seed        = p.flora_seed ~ 0x5249564552534544,
				occupied    = &occ,
				surface_violations = &rv,
			}
			reeds_n = river_reeds_emit(&bb, rctx)
			reeds_viol = rv
			brick_count += reeds_n
		}
		if p.flora {
			violations := 0
			fctx := Flora_Ctx{
				heights = heights,
				w = gw,
				h = gh,
				shape_x = fshape_x,
				shape_z = fshape_z,
				is_full = fis_full,
				sloped = sloped,
				cs = &cs,
				bl_id = p.bl_id,
				write_owner = p.write_owner,
				biome = p.flora_biome,
				seed = p.flora_seed,
				density = clamp(p.flora_density, 0.01, 1),
				no_collide = p.no_collide_flora,
				blocked = sign_blocks[:],
				water_level = p.water_level,
				surface_violations = &violations,
				occupied = &occ,
			}
			fb := strings.builder_make(context.temp_allocator)
			flora_n = flora_emit(&fb, fctx)
			flora_viol = violations
			strings.write_string(&bb, strings.to_string(fb))
			brick_count += flora_n
			if flora_n > FLORA_WARN_BRICKS || brick_count > MAX_BRICKS {
				flora_note = fmt.tprintf(
					" WARNING: %d flora bricks (total %d); large saves may lag or fail to load in Blockland; lower Flora density",
					flora_n,
					brick_count,
				)
			}
		}
	}

	// --- print-text signs (optional; after flora so the save order is stable) ---
	sign_n := 0
	if p.signs {
		sign_n = signs_emit_placed(&bb, sign_ctx, sign_placements[:])
		brick_count += sign_n
	}

	if gen_cancelled(p) {
		return "cancelled", false
	}

	// --- write file (create parent dir if needed) ---
	if times_sink != nil {
		times_sink.emit = time.duration_seconds(time.since(t2))
	}
	t3 := time.now()
	if dir := filepath.dir(p.out_path); dir != "" && dir != "." {
		if !os.exists(dir) {
			os.make_directory(dir)
		}
	}
	if !write_bls_file(p.out_path, cs, BLS_DESCRIPTION, strings.to_string(bb), brick_count) {
		return fmt.tprintf("cannot write output: %s", p.out_path), false
	}
	if times_sink != nil {
		times_sink.write = time.duration_seconds(time.since(t3))
	}

	// --- optional generation report card (JSON and/or HTML) ---
	report_note := ""
	if reporting {
		size := i64(0)
		if fi, serr := os.stat(p.out_path, context.temp_allocator); serr == nil {
			size = i64(fi.size)
		}
		base_theme := p.colour_theme
		if p.colour_source == .File && p.flora {
			base_theme = p.flora_biome
		}
		biomes := report_make_biomes(heights, gw, gh, base_theme)
		times := times_sink^ if times_sink != nil else Gen_Times{}
		stats := report_analyze(
			strings.to_string(bb),
			p.out_path,
			size,
			heights,
			gw,
			gh,
			base_theme,
			biomes,
			pitch_x,
			pitch_y,
			brick_count - flora_n - reeds_n - sign_n,
			flora_n + reeds_n,
			sign_n,
			times,
			context.temp_allocator,
		)
		stats.reeds_bricks = reeds_n
		stats.river_cells = hydro_rivers
		stats.flooded_cells = hydro_flooded
		delete(biomes)
		jp, hp := report_resolve_paths(
			p.out_path,
			p.report_path,
			p.report_json,
			p.report_html,
			context.temp_allocator,
		)
		if p.report_json && len(jp) > 0 {
			if dir := filepath.dir(jp); dir != "" && dir != "." && !os.exists(dir) {
				os.make_directory(dir)
			}
			if !report_write_json(jp, &stats) {
				return fmt.tprintf("cannot write report: %s", jp), false
			}
			report_note = fmt.tprintf(" (report %s)", jp)
		}
		if p.report_html && len(hp) > 0 {
			if dir := filepath.dir(hp); dir != "" && dir != "." && !os.exists(dir) {
				os.make_directory(dir)
			}
			if !report_write_html(hp, &stats) {
				return fmt.tprintf("cannot write report: %s", hp), false
			}
			if len(report_note) == 0 {
				report_note = fmt.tprintf(" (report %s)", hp)
			}
		}
	}

	// --- optional auto thumbnail next to the save ---
	thumb_note := ""
	if p.thumbnail {
		tp := thumbnail_path(p.out_path, context.temp_allocator)
		if !thumbnail_write(tp, &cs, heights, indices, gw, gh) {
			return fmt.tprintf("cannot write thumbnail: %s", tp), false
		}
		thumb_note = fmt.tprintf(" (thumbnail %s)", tp)
	}

	if p.flora {
		flora_note = fmt.tprintf(" (flora %d, surface violations %d)%s", flora_n, flora_viol, flora_note)
	}
	if p.rivers || p.lakes {
		flora_note = fmt.tprintf(
			"%s (rivers %d cells, lakes %d cells, reeds %d, surface violations %d)",
			flora_note,
			hydro_rivers,
			hydro_flooded,
			reeds_n,
			reeds_viol,
		)
	}
	sign_note := ""
	if p.signs {
		sign_note = fmt.tprintf(" (signs %d)", sign_n)
	}
	lod_note := ""
	if lod_on && p.budget <= 0 {
		lod_note = fmt.tprintf(", LOD %.0f%% cells", lod_plan_pct(lod_plan, w * h))
	}
	play_note := ""
	if p.playable {
		play_note = playability_status_note(play_report)
	}
	if p.play_out != nil {
		p.play_out^ = play_report
	}
	return fmt.tprintf(
		"%d bricks -> %s (%dx%d)%s%s%s%s%s%s%s",
		brick_count,
		p.out_path,
		w,
		h,
		budget_note,
		lod_note,
		flora_note,
		sign_note,
		report_note,
		thumb_note,
		play_note,
	), true
}
