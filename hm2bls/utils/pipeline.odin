package utils

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"

MAX_PIXELS :: 1024 * 1024 // generation guard: refuse above 1M columns
MAX_BRICKS :: 1000000 // refuse above ~1M emitted bricks (~64MB file)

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
}

estimate_bricks :: proc(width, height: int) -> int {
	return width * height
}

generate :: proc(p: Generate_Params) -> (status: string, ok: bool) {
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
	if cm_img.width != w || cm_img.height != h {
		return "colormap size mismatch after resize", false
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

	// --- map colours (per pixel; modTer samples the cell centre later) ---
	indices_px, map_ok := map_colors(cm_img, cs)
	if !map_ok {
		return "colour mapping failed", false
	}
	// NOTE: no defer here; ownership transfers to `indices` below, and the
	// modTer branch frees the pixel arrays explicitly after resampling.

	// --- heights (per pixel) ---
	heights_px, _ := heights_from_image_rgba(hm_img)
	if p.max_z > 0 {
		resize_z(heights_px, p.max_z)
	}

	is_modter := preset_is_modter(p.preset)
	is_full := p.preset == .ModTerFull
	step := p.step
	do_ground := p.do_ground
	heights := heights_px
	indices := indices_px
	// Full-preset surface model: heights are SURFACE levels on a sub-step
	// grid (quarters for 8/16/32/64, halves for 4x); every piece hangs
	// below its surface, so after grounding the whole field is lifted one
	// full step: the lowest surface then sits exactly one full cube on the
	// ground and no piece bottom ever goes below plate 0.
	unit := 1
	full_size := 0
	if is_modter {
		// One pixel = one brick cell. The cell size only sets brick
		// dimensions (footprint, cube step) and world scale: W x H always
		// means W x H bricks on the horizontal plane, for every preset.
		s := modter_valid_size(p.modter_size)
		small_probe, _ := modter_set(s)
		step = small_probe.shape_z
		unit = modter_unit(s)
		full_size = s
		do_ground = true
	}
	defer delete(heights)
	defer delete(indices)
	if is_full {
		if unit > 1 {
			clamp_step(heights, unit)
		}
	} else if step > 1 {
		clamp_step(heights, step)
	}
	if do_ground {
		ground_heights(heights)
	}
	if is_full {
		for v, i in heights {
			heights[i] = v + step
		}
	}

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

	// --- modTer wedge caps: one pass, pure function of heights. A cell
	// whose two perpendicular cardinal neighbours plus the diagonal between
	// them are all lower, while the other two cardinals continue the plateau
	// (or touch map air), is a convex outer corner: its top band becomes a
	// wedge sloping down toward that outside diagonal. Straight edges,
	// concave notches and pillars stay plain cubes. At least one outside
	// face must be real in-bounds lower terrain (so flat ground at the map
	// corners never wedges); map-corner cells are therefore always cubes.
	// At most one diagonal can qualify per cell (any two share a cardinal
	// they demand opposite states of), so no priority rule is needed. The wedge fills its cell box
	// exactly like the cube it replaces: no mating, no cascade, and the
	// brick count is unchanged. Out-of-bounds counts as lower (air).
	wedge_angle := make([]int, w * h)
	defer delete(wedge_angle)
	for i in 0 ..< len(wedge_angle) {
		wedge_angle[i] = -1
	}
	if is_modter && !is_full && p.modter_wedges {
		lower :: proc(hs: []int, w, h, col, row, hv: int) -> bool {
			if col < 0 || col >= w || row < 0 || row >= h {
				return true
			}
			return hs[row*w+col] < hv
		}
		high :: proc(hs: []int, w, h, col, row, hv: int) -> bool {
			if col < 0 || col >= w || row < 0 || row >= h {
				return true
			}
			return hs[row*w+col] >= hv
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				hv := heights[idx]
				// Diagonals (dx, dy); the two adjacent cardinals are the
				// outside faces, the other two continue the plateau.
				// At least one outside face must be real, in-bounds, lower
				// terrain: otherwise flat ground (or a lone plateau) meeting
				// map void at the map corners would bevel into nothing.
				diags := [4][2]int{{1, 1}, {1, -1}, {-1, 1}, {-1, -1}}
				for d in diags {
					dx, dy := d[0], d[1]
					real_drop := false
					if col+dx >= 0 && col+dx < w && heights[row*w+col+dx] < hv {
						real_drop = true
					}
					if row+dy >= 0 && row+dy < h && heights[(row+dy)*w+col] < hv {
						real_drop = true
					}
					if col+dx >= 0 && col+dx < w && row+dy >= 0 && row+dy < h &&
						heights[(row+dy)*w+col+dx] < hv {
						real_drop = true
					}
					if !real_drop {
						continue
					}
					if !lower(heights, w, h, col+dx, row, hv) {
						continue
					}
					if !lower(heights, w, h, col, row+dy, hv) {
						continue
					}
					if !lower(heights, w, h, col+dx, row+dy, hv) {
						continue
					}
					if !high(heights, w, h, col-dx, row, hv) {
						continue
					}
					if !high(heights, w, h, col, row-dy, hv) {
						continue
					}
					wedge_angle[idx] = modter_wedge_angle(dx, dy)
				}
			}
		}
	}

	// --- layered wedge open-face chain breaking. Same geometry as Full
	// wedges (W/S open at angle 0, verified 4x/8x): a wedge whose open
	// side faces another wedge's open side is reset to a plain cube
	// (wedge_angle -1). Layered neighbours are cubes or wedges only, and
	// cubes terminate every entry ray, so only wedge/wedge facing pairs
	// matter. Resets only clear wedges: single pass, any order.
	if is_modter && !is_full && p.modter_wedges {
		wrot_cw :: proc(x, y: int) -> (int, int) {
			return y, -x
		}
		wopen_sides :: proc(angle: int, s1x, s1y, s2x, s2y: ^int) {
			ax, ay := -1, 0 // W
			bx, by := 0, -1 // S
			for _ in 0 ..< angle {
				ax, ay = wrot_cw(ax, ay)
				bx, by = wrot_cw(bx, by)
			}
			s1x^, s1y^ = ax, ay
			s2x^, s2y^ = bx, by
		}
		wfaces_open :: proc(angle, dx, dy: int) -> bool {
			s1x, s1y, s2x, s2y := 0, 0, 0, 0
			wopen_sides(angle, &s1x, &s1y, &s2x, &s2y)
			return (dx == s1x && dy == s1y) || (dx == s2x && dy == s2y)
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				if wedge_angle[idx] < 0 {
					continue
				}
				s1x, s1y, s2x, s2y := 0, 0, 0, 0
				wopen_sides(wedge_angle[idx], &s1x, &s1y, &s2x, &s2y)
				sides := [2][2]int{{s1x, s1y}, {s2x, s2y}}
				for s in sides {
					nc, nr := col + s[0], row + s[1]
					// Open sides face in-bounds real drops by
					// construction (real_drop gate).
					if nc < 0 || nc >= w || nr < 0 || nr >= h {
						continue
					}
					if na := wedge_angle[nr*w+nc]; na >= 0 &&
						wfaces_open(na, -s[0], -s[1]) {
						wedge_angle[idx] = -1
						break
					}
				}
			}
		}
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
		sz := full_size
		at :: proc(hs: []int, w, h, col, row: int) -> (v: int, ok: bool) {
			if col < 0 || col >= w || row < 0 || row >= h {
				return 0, false
			}
			return hs[row*w+col], true
		}
		flat_class_of :: proc(sz, step, unit, hv: int) -> int {
			rem := hv % step
			if rem == 0 {
				return MT_HFULL
			}
			if class := modter_class_for_units(sz, rem / unit); class >= 0 {
				return class
			}
			return MT_HFULL
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				hv := heights[idx]
				flat := flat_class_of(sz, step, unit, hv)
				ndirs := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
				// gather lower cardinals
				lxs := [4]int{0, 0, 0, 0}
				lys := [4]int{0, 0, 0, 0}
				lcount := 0
				for d in ndirs {
					nv, ok := at(heights, w, h, col+d[0], row+d[1])
					if !ok || nv >= hv {
						continue
					}
					lxs[lcount], lys[lcount] = d[0], d[1]
					lcount += 1
				}
				placed := false
				if lcount == 1 {
					nv, _ := at(heights, w, h, col+lxs[0], row+lys[0])
					if class := modter_class_for_units(sz, (hv-nv)/unit); class >= 0 {
						top_kind[idx] = MT_RAMP
						top_class[idx] = class
						top_angle[idx] = modter_ramp_angle(lxs[0], lys[0])
						placed = true
					}
				} else if lcount == 0 {
					// Diagonal pit: all cardinals high/level (established by
					// lcount == 0, OOB counting as high), one diagonal
					// exactly low. CB (closed concave fill, no backing)
					// bevels the pit corner. First qualifying diagonal wins
					// (deterministic loop order).
					diags0 := [4][2]int{{1, 1}, {1, -1}, {-1, 1}, {-1, -1}}
					for d in diags0 {
						dv, dok := at(heights, w, h, col+d[0], row+d[1])
						if !dok {
							continue
						}
						if class := modter_class_for_units(sz, (hv-dv)/unit); class >= 0 {
							if pieces.corners[MT_CB][class].ui_name == "" {
								continue
							}
							top_kind[idx] = MT_CORNER
							top_variant[idx] = MT_CB
							top_class[idx] = class
							top_angle[idx] = modter_wedge_angle(d[0], d[1])
							placed = true
							break
						}
					}
				} else if lcount == 2 {
					// perpendicular pair -> outside diagonal between them
					ax, ay := lxs[0], lys[0]
					bx, by := lxs[1], lys[1]
					if (ax != 0 && by != 0) || (ay != 0 && bx != 0) {
						dx := ax + bx // one addend is 0: the diagonal x sign
						dy := ay + by // one addend is 0: the diagonal y sign
						dv, dok := at(heights, w, h, col+dx, row+dy)
						// inner cardinals continue the plateau (or map air)
						iv1, iok1 := at(heights, w, h, col-dx, row)
						iv2, iok2 := at(heights, w, h, col, row-dy)
						inner_ok := (!iok1 || iv1 >= hv) && (!iok2 || iv2 >= hv)
						// strict uniform toe: both outside cardinals and the
						// diagonal sit exactly at the toe plane. The two
						// cardinals are in-bounds lower by construction, so
						// a qualifying diagonal is real lower terrain too —
						// map-corner cells (all outside out-of-bounds) can
						// never qualify and stay cubes.
						av, aok := at(heights, w, h, col+dx, row)
						bv, bok := at(heights, w, h, col, row+dy)
						if dok && aok && bok && inner_ok && av == dv && bv == dv {
							if class := modter_class_for_units(sz, (hv-dv)/unit); class >= 0 {
								// CC owns the convex trigger (closed pyramid,
								// no backing, full-width toe edges); the
								// wedge stays for depths CC doesn't ship
								// (4x sub-step). CA is benched (dominated).
								if pieces.corners[MT_CC][class].ui_name != "" {
									top_kind[idx] = MT_CORNER
									top_variant[idx] = MT_CC
									top_class[idx] = class
									top_angle[idx] = modter_wedge_angle(dx, dy)
									placed = true
								} else {
									top_kind[idx] = MT_WEDGE
									top_class[idx] = class
									top_angle[idx] = modter_wedge_angle(dx, dy)
									placed = true
								}
							}
						}
					}
				}
				if !placed {
					top_kind[idx] = MT_CUBE
					top_class[idx] = flat
					top_angle[idx] = 0
				}
			}
		}

		// --- CA pocket pass (never-candidates only): flat-bound cells whose
		// two far cardinals are level cube/CB tops and at least one
		// in-bounds near cell (cardinal or diagonal) is lower get the
		// tetra tip facing the heaviest relief. In-game testing puts CA
		// (not CD) on pockets: its slope faces the relief. CA's open faces
		// sit against the pocket; its open half-bottom needs solid below
		// (filler or a backing cube, like wedges). Runs before the ramp
		// refine; CA tops are NOT mates (open faces, like wedges), so
		// refine rejects mating with them and the single pass stays
		// cascade-free: CA cells are terminal and downgrades only produce
		// cubes.
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				if top_kind[idx] != MT_CUBE {
					continue
				}
				hv := heights[idx]
				diags := [4][2]int{{1, 1}, {1, -1}, {-1, 1}, {-1, -1}}
				best_dx, best_dy, best_class, best_score := 0, 0, -1, -1
				for d in diags {
					dx, dy := d[0], d[1]
					// far (level) pair: in-bounds, level, flat-topped
					// (cubes, or CB fills whose full faces meet our top
					// edges exactly like cube walls)
					n1, o1 := at(heights, w, h, col-dx, row)
					n2, o2 := at(heights, w, h, col, row-dy)
					if !o1 || !o2 || n1 != hv || n2 != hv {
						continue
					}
					n1k := top_kind[row*w+col-dx]
					n1v := top_variant[row*w+col-dx]
					n2k := top_kind[(row-dy)*w+col]
					n2v := top_variant[(row-dy)*w+col]
					n1ok := n1k == MT_CUBE || (n1k == MT_CORNER && n1v == MT_CB)
					n2ok := n2k == MT_CUBE || (n2k == MT_CORNER && n2v == MT_CB)
					if !n1ok || !n2ok {
						continue
					}
					// relief score: how many near-trio cells are lower
					score := 0
					du_best := -1
					trio := [3][2]int{{dx, 0}, {0, dy}, {dx, dy}}
					for t in trio {
						tv, tok := at(heights, w, h, col+t[0], row+t[1])
						if tok && tv < hv {
							score += 1
							if du := (hv - tv) / unit; du > du_best {
								du_best = du
							}
						}
					}
					if du_best < 0 {
						continue
					}
					if class := modter_class_for_units(sz, du_best); class >= 0 {
						if pieces.corners[MT_CA][class].ui_name == "" {
							continue
						}
						if score > best_score {
							best_dx, best_dy, best_class, best_score = dx, dy, class, score
						}
					}
				}
				if best_score >= 0 {
					top_kind[idx] = MT_CORNER
					top_variant[idx] = MT_CA
					top_class[idx] = best_class
					top_angle[idx] = modter_wedge_angle(best_dx, best_dy)
				}
			}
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

	// --- write file (create parent dir if needed) ---
	if dir := filepath.dir(p.out_path); dir != "" && dir != "." {
		if !os.exists(dir) {
			os.make_directory(dir)
		}
	}
	if !write_bls_file(p.out_path, cs, BLS_DESCRIPTION, strings.to_string(bb), brick_count) {
		return fmt.tprintf("cannot write output: %s", p.out_path), false
	}

	return fmt.tprintf("%d bricks -> %s (%dx%d)", brick_count, p.out_path, w, h), true
}
