package utils

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:time"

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

generate :: proc(p: Generate_Params) -> (status: string, ok: bool) {
	// gen_stamp records one stage duration into the optional timing sink.
	t0 := time.now()
	// --- load heightmap (or take the paint-editor override) ---
	hm_img: ImageRGBA
	if p.use_hm_override && p.hm_override.rgba != nil {
		tw := p.target_w if p.target_w > 0 else p.hm_override.width
		th := p.target_l if p.target_l > 0 else p.hm_override.height
		hm_img = resize_image_rgba(p.hm_override, tw, th)
	} else {
		loaded, hm_ok := load_image_rgba(p.hm_path, i32(p.target_w), i32(p.target_l))
		if !hm_ok {
			return fmt.tprintf("cannot load heightmap: %s", p.hm_path), false
		}
		hm_img = loaded
	}
	defer delete(hm_img.rgba)
	defer delete(hm_img.h16)
	w, h := hm_img.width, hm_img.height
	if w <= 0 || h <= 0 {
		return "heightmap is empty", false
	}
	if w * h > MAX_PIXELS {
		return fmt.tprintf(
			"too big: %dx%d = %d columns (limit %d), set Width/Height to downscale (try 256x256)",
			w,
			h,
			w * h,
			MAX_PIXELS,
		), false
	}

	// --- load colormap at heightmap size (or take the biome override) ---
	if p.cm_path == "" && !(p.use_cm_override && p.cm_override.rgba != nil) {
		return "no colormap selected", false
	}
	cm_img: ImageRGBA
	if p.use_cm_override && p.cm_override.rgba != nil {
		cm_img = resize_image_rgba(p.cm_override, w, h)
	} else {
		loaded, cm_ok := load_image_rgba(p.cm_path, i32(w), i32(h))
		if !cm_ok {
			return fmt.tprintf("cannot load colormap: %s", p.cm_path), false
		}
		cm_img = loaded
	}
	defer delete(cm_img.rgba)
	defer delete(cm_img.h16)
	if cm_img.width != w || cm_img.height != h {
		return "colormap size mismatch after resize", false
	}
	// Colour grids never carry the height truth: drop any h16 a 16-bit
	// colour file decoded with, so mapping stays on the 8-bit path.
	if cm_img.h16 != nil {
		delete(cm_img.h16)
		cm_img.h16 = nil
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
	if p.times != nil {
		p.times.load = time.duration_seconds(time.since(t0))
	}
	if gen_cancelled(p) {
		return "cancelled", false
	}
	t1 := time.now()

	// --- map colours (per pixel; modTer samples the cell centre later) ---
	indices_px, map_ok := map_colors(cm_img, cs)
	if !map_ok {
		return "colour mapping failed", false
	}
	if gen_cancelled(p) {
		delete(indices_px)
		return "cancelled", false
	}
	// NOTE: no defer here; ownership transfers to `indices` below, and the
	// modTer branch frees the pixel arrays explicitly after resampling.

	// --- heights (per pixel, f32 plates) ---
	// THE read path: 0..1 floats (h16/65535 when present, else R/255),
	// scaled x255 to plate units so finalize mirrors the legacy int
	// math exactly (8-bit reads round to exact integers here). One
	// rounding to int plates below; everything downstream (stacks,
	// gapfill, optimize identity, emit, flora) uses those plates.
	hf, hf_ok := heights_f32_from_image(hm_img)
	if !hf_ok {
		return "height conversion failed", false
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

	is_modter := preset_is_modter(p.preset)
	is_full := p.preset == .ModTerFull
	indices := indices_px
	// Full-preset surface model: heights are SURFACE levels on a sub-step
	// grid (quarters for 8/16/32/64, halves for 4x); every piece hangs
	// below its surface, so after grounding the whole field is lifted one
	// full step: the lowest surface then sits exactly one full cube on the
	// ground and no piece bottom ever goes below plate 0.
	// One pixel = one brick cell. The cell size only sets brick
	// dimensions (footprint, cube step) and world scale: W x H always
	// means W x H bricks on the horizontal plane, for every preset.
	// (Height math itself lives in finalize_heights_f32; rounding to int
	// plates happens once, below, so merged-block identity in optimize
	// compares rounded values.)
	full_size := 0
	if is_modter {
		full_size = modter_valid_size(p.modter_size)
	}
	step, unit := finalize_heights_f32(plates, p.max_z, f32(p.step), p.do_ground, p.preset, p.modter_size)
	heights := make([]int, w*h)
	for v, i in plates {
		heights[i] = int(math.round(v))
	}
	delete(plates)
	defer delete(heights)
	defer delete(indices)

	// BLOCKLAND X-AXIS FIX: the game displays the map upright with the
	// camera looking along -Y, and in that view screen-right is -X while
	// image columns increase to the right. Emitting straight from image
	// columns therefore produced a horizontally mirrored map in game
	// (verified with a 4033x4033 photo map, 2026-12-08). Mirror the whole
	// generation grid once, here, so every later pass — gapfill, wedge and
	// ramp census, optimize, flora, emit — sees the orientation the game
	// actually shows. The paint editor and the 3D preview keep the
	// unmirrored (screen-space) grid, which is why both looked correct.
	mirror_columns(heights, w, h)
	mirror_columns(indices, w, h)

	small, large := preset_bricks(p.preset)
	wedge: BrickDef
	pieces: ModTer_Pieces
	if is_modter {
		cube, w := modter_set(modter_valid_size(p.modter_size))
		small, large = cube, cube
		wedge = w
	}
	if is_full {
		pieces = modter_pieces(full_size)
		modter_pieces_corners(full_size, &pieces)
		full_cube := pieces.cube[MT_HFULL]
		small, large = full_cube, full_cube
	}

	// World pitch of one cell (= one pixel, or one modTer cell): half the
	// small brick's stud footprint, so same-size bricks tile edge-to-edge.
	pitch_x := f32(small.shape_x) * 0.5
	pitch_y := f32(small.shape_y) * 0.5
	if p.times != nil {
		p.times.mapping = time.duration_seconds(time.since(t1))
	}
	t2 := time.now()

	if gen_cancelled(p) {
		return "cancelled", false
	}

	// --- per-column work data ---
	stacks := make([]int, w * h)
	defer delete(stacks)
	for i in 0 ..< len(stacks) {
		stacks[i] = 1
	}
	use_large := make([]bool, w * h)
	defer delete(use_large)
	skip := make([]bool, w * h)
	defer delete(skip)

	// --- gapfill: ceil(gap / small_z) towers where drop exceeds small_z.
	// modTer also compares the four diagonal neighbours: at large cell
	// sizes a diagonal drop leaves under-tower bands visible at grazing
	// angles (diagonal point-contacts are not faces, so nothing else seals
	// them). 1x1-scale presets keep cardinal-only behaviour.
	// (ModTerFull has its own shape-aware gapfill after top selection,
	// since fractional tops are shorter than a full band.)
	if p.do_gapfill && !is_full {
		diag := is_modter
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
					n := fill_from(hv, heights[(row-1)*w+col], small.shape_z)
					if n > best {
						best = n
					}
				}
				if row < h - 1 {
					n := fill_from(hv, heights[(row+1)*w+col], small.shape_z)
					if n > best {
						best = n
					}
				}
				if col > 0 {
					n := fill_from(hv, heights[row*w+col-1], small.shape_z)
					if n > best {
						best = n
					}
				}
				if col < w - 1 {
					n := fill_from(hv, heights[row*w+col+1], small.shape_z)
					if n > best {
						best = n
					}
				}
				if diag {
					if row > 0 && col > 0 {
						n := fill_from(hv, heights[(row-1)*w+col-1], small.shape_z)
						if n > best {
							best = n
						}
					}
					if row > 0 && col < w - 1 {
						n := fill_from(hv, heights[(row-1)*w+col+1], small.shape_z)
						if n > best {
							best = n
						}
					}
					if row < h - 1 && col > 0 {
						n := fill_from(hv, heights[(row+1)*w+col-1], small.shape_z)
						if n > best {
							best = n
						}
					}
					if row < h - 1 && col < w - 1 {
						n := fill_from(hv, heights[(row+1)*w+col+1], small.shape_z)
						if n > best {
							best = n
						}
					}
				}
				stacks[idx] = best
			}
		}
	}

	if gen_cancelled(p) {
		return "cancelled", false
	}

	// --- optimize: merge uniform kx x ky cell blocks into the large brick ---
	// (ModTer has no large brick: merge_ratio is 1x1, so this is skipped.)
	if p.do_optimize && !is_modter {
		kx, ky := merge_ratio(small, large)
		if kx >= 2 && ky >= 2 {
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
		}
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

	// --- ModTerFull autotile, pass 1: candidates as a pure function of the
	// surface grid. Heights are SURFACES on the unit grid; every piece hangs
	// below its surface, so exact unit drops place toes exactly on downhill
	// surfaces. Flat -> fractional/full cube; exactly one lower cardinal
	// with a piece-sized drop -> ramp/steep; no lower cardinals + one
	// exactly-low diagonal -> CB pit bevel; perpendicular lower pair +
	// lower diagonal forming a convex corner with uniform toe height -> CC
	// (closed pyramid), wedge where CC doesn't ship (4x sub-step).
	// Anything else -> flat cube (always hole-free: cube sides accept any
	// abutting height). CA stays out (dominated, see bricks.odin).
	top_kind:  []u8
	top_class: []int
	top_angle: []int
	top_variant: []u8 // corner variant (MT_CA..MT_CD), only when kind == MT_CORNER
	if is_full {
		top_kind = make([]u8, w*h)
		top_class = make([]int, w*h)
		top_angle = make([]int, w*h)
		top_variant = make([]u8, w*h)
	}
	// NOTE: this defer block must stay at function scope. An earlier
	// revision had one conditional defer per array; Odin defers run at
	// the end of the ENCLOSING BLOCK, so those freed the arrays instantly
	// (heap-use-after-free, only visible on large maps). ASan caught it.
	defer {
		if top_kind != nil {
			delete(top_kind)
		}
		if top_class != nil {
			delete(top_class)
		}
		if top_angle != nil {
			delete(top_angle)
		}
		if top_variant != nil {
			delete(top_variant)
		}
	}
	if is_full {
		// Candidate selection (pass 1 + CA pockets) is shared with the
		// flora estimate's slope mask (modter_full_topkinds, bricks.odin);
		// the landing/flank + chain-breaking refines below stay here.
		// `at`/`flat_class_of` are thin shims over the same shared
		// helpers so the refines read identically.
		top_kind, top_class, top_angle, top_variant = modter_full_topkinds(heights, w, h, full_size, &pieces)
		sz := full_size
		at :: proc(hs: []int, w, h, col, row: int) -> (v: int, ok: bool) {
			return modter_grid_at(hs, w, h, col, row)
		}
		flat_class_of :: proc(sz, step, unit, hv: int) -> int {
			return modter_flat_class_of(sz, step, unit, hv)
		}

		// --- pass 2: ramp landing + flank compatibility. Toes land exactly
		// by construction (exact unit drops), so landing only checks kinds:
		// a flat cube top or a same-direction ramp continuation. Flanks need
		// cube tops (any height) at or above the toe plane, or identical
		// siblings. Rejections downgrade to flat cubes, which satisfy every
		// check, so one pass is enough (no cascade).
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				if top_kind[idx] != MT_RAMP {
					continue
				}
				hv := heights[idx]
				angle := top_angle[idx]
				rise := pieces.ramp[top_class[idx]].shape_z
				toe := hv - rise
				ldx, ldy := modter_ramp_dir(angle)
				// landing: flat cube top, CB rim (toe meets its top or face
				// edges edge-to-edge at the same plane; CB faces are full
				// so any abutment T-junctions safely), or a same-direction
				// ramp continuation
				lv, lok := at(heights, w, h, col+ldx, row+ldy)
				_ = lv
				landing_ok := false
				if lok {
					lidx := (row+ldy)*w + (col+ldx)
					if top_kind[lidx] == MT_CUBE {
						landing_ok = true
					} else if top_kind[lidx] == MT_CORNER && top_variant[lidx] == MT_CB {
						landing_ok = true
					} else if top_kind[lidx] == MT_RAMP && top_angle[lidx] == angle {
						landing_ok = true
					}
				}
				// flanks: solid cube/CB tops at/above the toe plane (full
				// closed faces T-junction safely), or identical siblings
				// (same surface, kind, class and direction). CB cells are
				// terminal (assigned pre-refine, never changed) and
				// downgrades only produce cubes, so one pass is enough.
				flank_ok := true
				s1x, s1y, s2x, s2y: int
				if ldx != 0 {
					s1x, s1y = col, row - 1
					s2x, s2y = col, row + 1
				} else {
					s1x, s1y = col - 1, row
					s2x, s2y = col + 1, row
				}
				sxs := [2][2]int{{s1x, s1y}, {s2x, s2y}}
				for s in sxs {
					fv, fok := at(heights, w, h, s[0], s[1])
					if !fok {
						flank_ok = false
						break
					}
					if fv < toe {
						flank_ok = false
						break
					}
					fidx := s[1]*w + s[0]
					if top_kind[fidx] != MT_CUBE &&
						!(top_kind[fidx] == MT_CORNER &&
							(top_variant[fidx] == MT_CB)) {
						if !(top_kind[fidx] == MT_RAMP && top_class[fidx] == top_class[idx] &&
							top_angle[fidx] == angle && fv == hv) {
							flank_ok = false
							break
						}
					}
				}
				if !landing_ok || !flank_ok {
					top_kind[idx] = MT_CUBE
					top_class[idx] = flat_class_of(sz, step, unit, hv)
					top_angle[idx] = 0
				}
			}
		}

		// --- pass 3: open-face chain breaking (CA + wedges). Decoded .blb
		// geometry (verified 4x/8x, all classes): CA and wedge cells have NO
		// quads on two sides (W/S at angle 0) -- open rectangles from piece
		// bottom to surface. Every other side of every piece has face quads,
		// and every other piece (cube/CB/CC/ramp) has at most ONE open side
		// (ramp toe), so rays entering an opening always terminate on
		// interior far walls -- EXCEPT through a second aligned opening
		// (wedge/CA zigzag chains or facing pairs), which see through to
		// sky. Hence: a CA/wedge whose open side faces another CA/wedge's
		// open side is downgraded to a flat cube. Cubes/CB/CC/ramps never
		// trigger and never need checks. Downgrades only produce cubes
		// (opaque), so accept conditions only improve for later cells:
		// single pass, any order.
		// rot_cw maps angle-0 sides to placed sides (angles go clockwise
		// seen from above: toe W->N->E->S verified in game).
		rot_cw :: proc(x, y: int) -> (int, int) {
			return y, -x
		}
		open_sides :: proc(angle: int, s1x, s1y, s2x, s2y: ^int) {
			ax, ay := -1, 0 // W
			bx, by := 0, -1 // S
			for _ in 0 ..< angle {
				ax, ay = rot_cw(ax, ay)
				bx, by = rot_cw(bx, by)
			}
			s1x^, s1y^ = ax, ay
			s2x^, s2y^ = bx, by
		}
		faces_open :: proc(kind, variant: u8, angle, dx, dy: int) -> bool {			if (kind == MT_CORNER && variant == MT_CA) || kind == MT_WEDGE {
				s1x, s1y, s2x, s2y := 0, 0, 0, 0
				open_sides(angle, &s1x, &s1y, &s2x, &s2y)
				return (dx == s1x && dy == s1y) || (dx == s2x && dy == s2y)
			}
			return false
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				kind := top_kind[idx]
				is_ca := kind == MT_CORNER && top_variant[idx] == MT_CA
				if !is_ca && kind != MT_WEDGE {
					continue
				}
				s1x, s1y, s2x, s2y := 0, 0, 0, 0
				open_sides(top_angle[idx], &s1x, &s1y, &s2x, &s2y)
				sides := [2][2]int{{s1x, s1y}, {s2x, s2y}}
				bad := false
				for s in sides {
					nc, nr := col + s[0], row + s[1]
					// Open sides face in-bounds relief by construction
					// (all triggers require in-bounds lower cells there).
					if nc < 0 || nc >= w || nr < 0 || nr >= h {
						continue
					}
					nidx := nr*w + nc
					// A facing opening continues the chain (rays pass
					// through both interiors to sky); anything with face
					// quads terminates them. Ramps never chain (single toe
					// opening: every entry ray terminates inside).
					if faces_open(top_kind[nidx], top_variant[nidx], top_angle[nidx], -s[0], -s[1]) {
						bad = true
						break
					}
				}
				if bad {
					hv := heights[idx]
					top_kind[idx] = MT_CUBE
					top_class[idx] = flat_class_of(sz, step, unit, hv)
					top_angle[idx] = 0
				}
			}
		}
	}

	// --- ModTerFull shape-aware gapfill (after top selection, which it
	// depends on). Fractional tops are shorter than a full band, so
	// counting full bands from the surface bottoms out above low neighbours
	// (vertical wall slits). Counting from each column's actual piece
	// bottom instead seals exactly -- and reduces to the classic formula
	// for full-height tops. 8-neighbourhood, like layered modTer.
	if is_full && p.do_gapfill {
		top_pbottom := make([]int, w*h)
		defer delete(top_pbottom)
		for i in 0 ..< w*h {
			shape := pieces.cube[top_class[i]].shape_z
			if top_kind[i] == MT_RAMP {
				shape = pieces.ramp[top_class[i]].shape_z
			} else if top_kind[i] == MT_WEDGE {
				shape = pieces.wedge[top_class[i]].shape_z
			} else if top_kind[i] == MT_CORNER {
				shape = pieces.corners[top_variant[i]][top_class[i]].shape_z
			}
			top_pbottom[i] = heights[i] - shape
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				pbot := top_pbottom[idx]
				best := 1
				for dr in -1 ..< 2 {
					for dc in -1 ..< 2 {
						if dr == 0 && dc == 0 {
							continue
						}
						nc, nr := col + dc, row + dr
						if nc < 0 || nc >= w || nr < 0 || nr >= h {
							continue
						}
						nidx := nr*w + nc
						nh := heights[nidx]
						// Corner tops are partial-footprint (sloped/open
						// sides): a taller neighbour stopping at the corner
						// surface leaves a vertical slit alongside the
						// corner body. Extend high neighbours down to the
						// corner piece bottom so their full-footprint
						// filler walls overlap the filler below the corner.
						if top_kind[nidx] == MT_CORNER {
							nh = top_pbottom[nidx]
						}
						if nh < pbot {
							if n := (pbot - nh + step - 1) / step + 1; n > best {
								best = n
							}
						}
					}
				}
				stacks[idx] = best
			}
		}
	}

	// --- brick estimate guard (before the heavy emit) ---
	total_est := 0
	for s, i in stacks {
		total_est += s
		// Wedge backing cubes (one per unstacked wedge column) are not in stacks.
		if wedge_angle[i] >= 0 && s < 2 {
			total_est += 1
		}
		// Open-bottom top pieces (wedges, CA tips) on unstacked columns
		// need one backing cube each; not counted in stacks.
		if is_full && (top_kind[i] == MT_WEDGE ||
			(top_kind[i] == MT_CORNER && top_variant[i] == MT_CA)) && s < 2 {
			total_est += 1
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
			top := heights[idx]
			count := stacks[idx]
			ci := int(indices[idx])
			bx := cell_center(col, pitch_x, 1)
			by := cell_center(row, pitch_y, 1)
			if is_full {
				// Surface model: heights[] holds the SURFACE level and the
				// top piece hangs below it (bottom = S - shape). Filler
				// bands stack below the piece toward the lowest-neighbour
				// surface, exactly like the layered towers.
				surf := top
				kind := top_kind[idx]
				class := top_class[idx]
				def := pieces.cube[class]
				angle := 0
				if kind == MT_RAMP {
					def = pieces.ramp[class]
					angle = top_angle[idx]
				} else if kind == MT_WEDGE {
					def = pieces.wedge[class]
					angle = top_angle[idx]
				} else if kind == MT_CORNER {
					// Closed corners (CB/CC/CD) need no backing; CA needs
					// it (open half-bottom) and gets it below.
					def = pieces.corners[top_variant[idx]][class]
					angle = top_angle[idx]
				}
				pbottom := surf - def.shape_z
				// Open-bottom pieces (wedges, CA tips) need solid below:
				// filler (count>=2) or one backing cube. Toe surfaces are
				// grounded (min surface is one full step), so the backing
				// bottom never goes below plate 0. Ramps, cubes and closed
				// corners are sealed and need nothing.
				if (kind == MT_WEDGE ||
					(kind == MT_CORNER && top_variant[idx] == MT_CA)) && count < 2 {
					bbottom := pbottom - step
					brick_line(&bb, small.ui_name, bx, by, brick_z(bbottom, step), 0, ci, p.bl_id, p.write_owner, prt)
					brick_count += 1
				}
				for s in 0 ..< count - 1 {
					bottom := pbottom - (count - 1 - s) * step
					brick_line(&bb, small.ui_name, bx, by, brick_z(bottom, step), 0, ci, p.bl_id, p.write_owner, prt)
					brick_count += 1
				}
				brick_line(&bb, def.ui_name, bx, by, brick_z(pbottom, def.shape_z), angle, ci, p.bl_id, p.write_owner, prt)
				brick_count += 1
			} else if wedge_angle[idx] >= 0 {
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

	// --- flora post-process (trees & rocks, asset2bls) ---
	// Scattered onto the finished terrain: assets rest on the surface grid,
	// colours snap to the colorset, lines go into bb as regular bricks.
	flora_n := 0
	flora_viol := 0
	flora_note := ""
	if p.flora {
		sloped: []bool
		if is_full {
			sloped = make([]bool, w * h)
			for i in 0 ..< w * h {
				sloped[i] = top_kind[i] != MT_CUBE
			}
		} else if is_modter {
			sloped = make([]bool, w * h)
			for i in 0 ..< w * h {
				sloped[i] = wedge_angle[i] >= 0
			}
		}
		violations := 0
		fshape_x, fshape_z, fis_full := flora_shapes(p.preset, p.modter_size)
		fctx := Flora_Ctx{
			heights = heights,
			w = w,
			h = h,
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
			surface_violations = &violations,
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
		delete(sloped)
	}

	if gen_cancelled(p) {
		return "cancelled", false
	}

	// --- write file (create parent dir if needed) ---
	if p.times != nil {
		p.times.emit = time.duration_seconds(time.since(t2))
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
	if p.times != nil {
		p.times.write = time.duration_seconds(time.since(t3))
	}

	if p.flora {
		flora_note = fmt.tprintf(" (flora %d, surface violations %d)%s", flora_n, flora_viol, flora_note)
	}
	return fmt.tprintf("%d bricks -> %s (%dx%d)%s", brick_count, p.out_path, w, h, flora_note), true
}
