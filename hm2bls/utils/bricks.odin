package utils

import "core:fmt"

BrickDef :: struct {
	ui_name:      string,
	shape_x:      int, // studs
	shape_y:      int,
	shape_z:      int, // plates
	offset_x:     f32,
	offset_y:     f32,
	is_baseplate: int,
}

Brick_Preset :: enum {
	Default, // 1x1x5 / 2x2x5, no add-on needed
	Mini, // 4x4 / 8x8 5brick (Brick_4n8brickH addon)
	Mini_Tall, // 4x4 / 8x8 30brick (Brick_4n8brickT addon, fewer bricks per stack)
	ModTerLayered, // stepped modTer terrain: full cubes + corner wedges
	ModTerFull, // smooth modTer terrain: full fractional + steep piece range
}

preset_is_modter :: proc(p: Brick_Preset) -> bool {
	return p == .ModTerLayered || p == .ModTerFull
}

// Hardcoded presets matching the reference JSON files:
// default = res/default/defaultBricks.json, mini = res/terrainBricks.json,
// mini_tall = res/terrainTall.json.
preset_bricks :: proc(p: Brick_Preset) -> (small, large: BrickDef) {
	switch p {
	case .Default:
		return BrickDef{ui_name = "1x1x5", shape_x = 1, shape_y = 1, shape_z = 15},
			BrickDef{ui_name = "2x2x5", shape_x = 2, shape_y = 2, shape_z = 15, offset_x = 0.5, offset_y = 0.5}
	case .Mini:
		return BrickDef{ui_name = "4x4 5brick", shape_x = 4, shape_y = 4, shape_z = 15},
			BrickDef{ui_name = "8x8 5brick", shape_x = 8, shape_y = 8, shape_z = 15, offset_x = 1, offset_y = 1}
	case .Mini_Tall:
		return BrickDef{ui_name = "4x4 30brick", shape_x = 4, shape_y = 4, shape_z = 90},
			BrickDef{ui_name = "8x8 30brick", shape_x = 8, shape_y = 8, shape_z = 90, offset_x = 1, offset_y = 1}
	case .ModTerLayered, .ModTerFull:
		// No large brick: merging is disabled (merge_ratio 1x1). Corner
		// wedges are handled separately via modter_set's wedge def.
		// (Placeholder 4x4x10 cube; the pipeline overwrites small/large
		// per modter_size for both modTer presets.)
		cube := BrickDef{ui_name = " 4x Cube", shape_x = 4, shape_y = 4, shape_z = 10}
		return cube, cube
	}
	return {}, {}
}

// modter_wedge_angle maps the direction of the OUTSIDE diagonal of a convex
// layer corner to a wedge angle: the wedge sits in the UPPER corner cell and
// its slope face descends toward that diagonal (away from the plateau).
// Verified in game 2026-10-11: at angle 0 the face looks down the -x-y
// diagonal (from the 4cW.blb quads), and angles rotate the face clockwise
// seen from above, same convention as the old ramps.
modter_wedge_angle :: proc(dx, dy: int) -> int {
	if dx == 1 && dy == 1 {
		return 2
	}
	if dx == -1 && dy == 1 {
		return 1
	}
	if dx == 1 && dy == -1 {
		return 3
	}
	return 0
}

// Wedge open-face geometry (W/S open at angle 0, verified 4x/8x): shared
// by the chain-breaking pass below.
_wrot_cw :: proc(x, y: int) -> (int, int) {
	return y, -x
}

_wopen_sides :: proc(angle: int, s1x, s1y, s2x, s2y: ^int) {
	ax, ay := -1, 0 // W
	bx, by := 0, -1 // S
	for _ in 0 ..< angle {
		ax, ay = _wrot_cw(ax, ay)
		bx, by = _wrot_cw(bx, by)
	}
	s1x^, s1y^ = ax, ay
	s2x^, s2y^ = bx, by
}

_wfaces_open :: proc(angle, dx, dy: int) -> bool {
	s1x, s1y, s2x, s2y := 0, 0, 0, 0
	_wopen_sides(angle, &s1x, &s1y, &s2x, &s2y)
	return (dx == s1x && dy == s1y) || (dx == s2x && dy == s2y)
}

// modter_ascale_rot rotates a direction by the brick angle (the same
// clockwise-from-above convention as modter_wedge_angle / modter_ramp_angle).
modter_angle_rot :: proc(dx, dy, angle: int) -> (int, int) {
	x, y := dx, dy
	for _ in 0 ..< (angle % 4 + 4) % 4 {
		x, y = y, -x
	}
	return x, y
}

// modter_edge_reach is how high a piece's BODY stands at its edge facing the
// direction (dx, dy), taken as the MINIMUM along that edge. It is the height
// a neighbour's column must reach for the two to stay contiguous: a cube
// fills its whole edge up to its top, a ramp only reaches its top on the high
// side (it tapers to its toe everywhere else), a wedge/CornerB are full on
// their two closed sides only, and CornerA/CornerC taper to their bottom on
// every edge.
//
// This is the quantity the filler census and every seal test must use instead
// of the neighbour's nominal surface height: on a steep slope the neighbour is
// usually a ramp or a corner whose body at the shared edge sits a whole rise
// below its surface, and a slot between the two is exactly the exposed
// underside the in-game report showed.
modter_edge_reach :: proc(pc: Modter_Piece, dx, dy: int) -> int {
	top := pc.pbot + pc.rise
	switch pc.kind {
	case MT_CUBE:
		return top
	case MT_RAMP:
		// local +X is the high edge; the fall direction is -localX
		lx, ly := modter_angle_rot(1, 0, pc.angle)
		if dx == lx && dy == ly {
			return top
		}
		return pc.pbot
	case MT_WEDGE:
		lx, ly := modter_angle_rot(1, 0, pc.angle)
		mx, my := modter_angle_rot(0, 1, pc.angle)
		if (dx == lx && dy == ly) || (dx == mx && dy == my) {
			return top
		}
		return pc.pbot
	case MT_CORNER:
		if pc.variant == MT_CB {
			// box minus the top -X-Y tetra: the +localX and +localY faces are
			// the full quads, the other two taper to the bottom
			lx, ly := modter_angle_rot(1, 0, pc.angle)
			mx, my := modter_angle_rot(0, 1, pc.angle)
			if (dx == lx && dy == ly) || (dx == mx && dy == my) {
				return top
			}
		}
		return pc.pbot
	}
	return pc.pbot
}

// modter_fill_pick returns the tallest FLAT class of `size` whose rise fits in
// `room` plates and is no taller than one full step: the rung a filler ladder
// uses when the band under a piece is not a whole step. -1 when nothing fits
// (the size's quantum is coarser than the room, e.g. a 10-plate band at 64x).
modter_fill_pick :: proc(size, room: int) -> (cls: int, rise: int) {
	step := modter_step(size)
	tbl := modter_pieces(size)
	cls = -1 // nothing fits unless a class below the room is found
	for c in 0 ..< 5 {
		if c == MT_HSTEEP {
			continue // a steep cube is TALLER than the piece's own band
		}
		if tbl.cube[c].ui_name == "" {
			continue
		}
		r := modter_corner_rise(size, c)
		if r <= 0 || r > room || r > step {
			continue
		}
		if r > rise {
			cls, rise = c, r
		}
	}
	return cls, rise
}

// modter_fill_pick_min returns the SMALLEST flat class of `size` — the last
// resort rung when nothing fits above plate 0.
modter_fill_pick_min :: proc(size: int) -> (cls: int, rise: int) {
	tbl := modter_pieces(size)
	cls, rise = -1, 0
	for c in 0 ..< 5 {
		if c == MT_HSTEEP || tbl.cube[c].ui_name == "" {
			continue
		}
		r := modter_corner_rise(size, c)
		if r <= 0 {
			continue
		}
		if cls < 0 || r < rise {
			cls, rise = c, r
		}
	}
	return cls, rise
}

// modter_fill_ladder builds the filler stack under a piece: full-step cubes for
// as many rungs as the ring needs, then ONE partial class cube closing the last
// band. `reach` is the LOWEST body height on the piece's ring
// (modter_edge_reach of the neighbours) — how deep the stack must go.
//
// The old rule stacked full-size cubes until the running bottom passed `reach`
// and clamped a negative bottom to plate 0. That clamp put a full-size cube (up
// to 160 plates tall at 64x) into the piece's OWN band: two bricks with the same
// centre, which Blockland silently drops on load. The ladder therefore never
// rises above the piece's bottom. Full rungs stay at or above plate 0; the last
// rung is a class cube whose top is contiguous with them, and only when no class
// fits above the floor does the smallest one sit a little BELOW plate 0 (buried
// under the map, sealed and non-overlapping — the alternative was the overlap).
modter_fill_ladder :: proc(size, pbot, reach: int) -> (fillers: int, last: int, ok: bool) {
	last = -1
	ok = true
	step := modter_step(size)
	if reach == max(int) || reach >= pbot || pbot <= 0 {
		return 0, -1, true
	}
	b := pbot
	for b - step >= reach && b - step >= 0 {
		b -= step
		fillers += 1
	}
	if b > reach {
		cls, rise := modter_fill_pick(size, min(b, step))
		if cls < 0 {
			cls, rise = modter_fill_pick_min(size)
		}
		if cls >= 0 {
			last = cls
			b -= rise
		}
	}
	return fillers, last, b <= reach
}

// modter_layered_wedges runs the Layered wedge census: caps on convex outer
// corners (single-pass trigger + open-face chain breaking), returned as a
// caller-owned array parallel to heights (-1 = cube, else wedge angle).
// Shared by the pipeline (emit + estimate guard) and the preview (backing
// estimate) so both agree on which columns are wedges. The trigger is
// scale-free (strict inequalities only), so it transfers exactly between
// full-res and capped preview grids. Out-of-bounds counts as lower (air).
modter_layered_wedges :: proc(heights: []int, w, h: int, allocator := context.allocator) -> []int {
	wedge_angle := make([]int, w*h, allocator)
	for i in 0 ..< len(wedge_angle) {
		wedge_angle[i] = -1
	}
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
	// Open-face chain breaking: a wedge whose open side faces another
	// wedge's open side resets to a plain cube. Neighbours are cubes or
	// wedges only, and cubes terminate every entry ray, so only
	// wedge/wedge facing pairs matter. Single pass, any order.
	for row in 0 ..< h {
		for col in 0 ..< w {
			idx := row * w + col
			if wedge_angle[idx] < 0 {
				continue
			}
			s1x, s1y, s2x, s2y := 0, 0, 0, 0
			_wopen_sides(wedge_angle[idx], &s1x, &s1y, &s2x, &s2y)
			sides := [2][2]int{{s1x, s1y}, {s2x, s2y}}
			for s in sides {
				nc, nr := col + s[0], row + s[1]
				// Open sides face in-bounds real drops by
				// construction (real_drop gate).
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				if na := wedge_angle[nr*w+nc]; na >= 0 &&
					_wfaces_open(na, -s[0], -s[1]) {
					wedge_angle[idx] = -1
					break
				}
			}
		}
	}
	return wedge_angle
}

// modter_grid_at reads one height cell (ok = false outside the map).
modter_grid_at :: proc(hs: []int, w, h, col, row: int) -> (v: int, ok: bool) {
	if col < 0 || col >= w || row < 0 || row >= h {
		return 0, false
	}
	return hs[row*w+col], true
}

// modter_flat_class_of maps a surface height to its flat-top height class
// (full step when level, else the fractional piece matching the remainder).
modter_flat_class_of :: proc(sz, step, unit, hv: int) -> int {
	rem := hv % step
	if rem == 0 {
		return MT_HFULL
	}
	if class := modter_class_for_units(sz, rem / unit); class >= 0 {
		return class
	}
	return MT_HFULL
}

// modter_full_topkinds runs the ModTerFull autotile candidate selection
// (pass 1 + the CA pocket pass) as a pure function of the surface grid:
// flat -> fractional/full cube; exactly one lower cardinal with a
// piece-sized drop -> ramp; no lower cardinals + one exactly-low diagonal
// -> CB pit bevel, and where that drop has no class, one exactly-low
// diagonal -> CC bevel; perpendicular lower pair + lower diagonal forming a
// convex corner with uniform toe height -> CA (diagonal chamfer), wedge
// where CA doesn't ship; CA owns level-pair pockets (facing the heaviest
// relief); anything else -> flat cube. Shared by the pipeline (which then
// runs the landing/flank + chain-breaking refines) and the flora estimate
// (sloped-cell mask), so both agree on the candidates. The refines only
// downgrade to cubes, so the mask over-covers exactly the downgraded set
// (small; measured per case).
// Caller owns the four returned arrays (parallel to heights).
modter_full_topkinds :: proc(
	heights: []int, w, h: int,
	full_size: int,
	pieces: ^ModTer_Pieces,
	allocator := context.allocator,
	cancel: ^bool = nil,
) -> (
	kind: []u8,
	cls: []int,
	angle: []int,
	variant: []u8,
) {
	sz := full_size
	step := modter_step(sz)
	unit := modter_unit(sz)
	kind = make([]u8, w*h, allocator)
	cls = make([]int, w*h, allocator)
	angle = make([]int, w*h, allocator)
	variant = make([]u8, w*h, allocator)
	for row in 0 ..< h {
		if modter_tile_cancelled(cancel, row) {
			return
		}
		for col in 0 ..< w {
			idx := row * w + col
			hv := heights[idx]
			flat := modter_flat_class_of(sz, step, unit, hv)
			ndirs := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
			// gather lower cardinals
			lxs := [4]int{0, 0, 0, 0}
			lys := [4]int{0, 0, 0, 0}
			lcount := 0
			for d in ndirs {
				nv, ok := modter_grid_at(heights, w, h, col+d[0], row+d[1])
				if !ok || nv >= hv {
					continue
				}
				lxs[lcount], lys[lcount] = d[0], d[1]
				lcount += 1
			}
			placed := false
			if lcount == 1 {
				nv, _ := modter_grid_at(heights, w, h, col+lxs[0], row+lys[0])
				if class := modter_class_for_units(sz, (hv-nv)/unit); class >= 0 {
					kind[idx] = MT_RAMP
					cls[idx] = class
					angle[idx] = modter_ramp_angle(lxs[0], lys[0])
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
					dv, dok := modter_grid_at(heights, w, h, col+d[0], row+d[1])
					if !dok {
						continue
					}
					if class := modter_class_for_units(sz, (hv-dv)/unit); class >= 0 {
						if pieces.corners[MT_CB][class].ui_name == "" {
							continue
						}
						kind[idx] = MT_CORNER
						variant[idx] = MT_CB
						cls[idx] = class
						angle[idx] = modter_wedge_angle(d[0], d[1])
						placed = true
						break
					}
				}
				if !placed {
					// One lower diagonal, no class matching the drop: the
					// cell kept a plain cube, which reads in game as a hard
					// square corner. Bevel it with CC (closed pyramid, full
					// bottom) at the tallest class that fits under the drop;
					// the vertical face left below the toe is sealed by the
					// filler ladder. Cells where nothing ships stay cubes.
					ndiag := 0
					ddx, ddy, ddrop := 0, 0, 0
					for d in diags0 {
						dv, dok := modter_grid_at(heights, w, h, col+d[0], row+d[1])
						if !dok || dv >= hv {
							continue
						}
						ndiag += 1
						ddx, ddy, ddrop = d[0], d[1], hv - dv
					}
					if ndiag == 1 {
						if class := modter_bevel_class(sz, MT_CC, ddrop); class >= 0 {
							kind[idx] = MT_CORNER
							variant[idx] = MT_CC
							cls[idx] = class
							angle[idx] = modter_wedge_angle(ddx, ddy)
							placed = true
						}
					}
				}
			} else if lcount == 2 {
				// perpendicular lower pair -> the diagonal chamfer: CornerA.
				ax, ay := lxs[0], lys[0]
				bx, by := lxs[1], lys[1]
				if (ax != 0 && by != 0) || (ay != 0 && bx != 0) {
					dx := ax + bx // one addend is 0: the diagonal x sign
					dy := ay + by // one addend is 0: the diagonal y sign
					dv, dok := modter_grid_at(heights, w, h, col+dx, row+dy)
					// inner cardinals continue the plateau (or map air)
					iv1, iok1 := modter_grid_at(heights, w, h, col-dx, row)
					iv2, iok2 := modter_grid_at(heights, w, h, col, row-dy)
					inner_ok := (!iok1 || iv1 >= hv) && (!iok2 || iv2 >= hv)
					av, aok := modter_grid_at(heights, w, h, col+dx, row)
					bv, bok := modter_grid_at(heights, w, h, col, row+dy)
					// CornerA is the ONE corner this family places, and only
					// when its geometry is exact:
					//
					//   * the two outside cardinals are LEVEL with each other —
					//     that shared level is A's bottom plane, so both of its
					//     zero-thickness open sides taper exactly onto their
					//     tops and no slit can open along either one;
					//   * the diagonal sits AT OR BELOW that plane: equality is
					//     the plateau / convex corner, below it is the descending
					//     diagonal plane (cardinals one step down, the cell's
					//     diagonal one below them), which is the common smoothed
					//     hillside;
					//   * the rise is an EXACT class: shorter would leave A's
					//     shelf above the cardinals (its open side over air),
					//     taller would bury it. No class -> plain cube.
					//
					// A's open half-bottom gets its backing cube one step below
					// (pass 7), and the ring-reach filler ladder (§4.2) seals
					// what is left. Everything else in this family — a skewed
					// pair, a drop with no class — stays a cube: a corner placed
					// on those reads as a lump and cannot be sealed flush (the
					// in-game "CornerB everywhere, showing up on flat sloped
					// areas" round).
					if dok && aok && bok && inner_ok && av == bv && dv <= av {
						if class := modter_class_for_units(sz, (hv-av)/unit); class >= 0 {
							if pieces.corners[MT_CA][class].ui_name != "" {
								kind[idx] = MT_CORNER
								variant[idx] = MT_CA
								cls[idx] = class
								angle[idx] = modter_wedge_angle(dx, dy)
								placed = true
							}
						}
					}
				}
			}
			if !placed {
				kind[idx] = MT_CUBE
				cls[idx] = flat
				angle[idx] = 0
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
		if modter_tile_cancelled(cancel, row) {
			return
		}
		for col in 0 ..< w {
			idx := row * w + col
			if kind[idx] != MT_CUBE {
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
				n1, o1 := modter_grid_at(heights, w, h, col-dx, row)
				n2, o2 := modter_grid_at(heights, w, h, col, row-dy)
				if !o1 || !o2 || n1 != hv || n2 != hv {
					continue
				}
				n1k := kind[row*w+col-dx]
				n1v := variant[row*w+col-dx]
				n2k := kind[(row-dy)*w+col]
				n2v := variant[(row-dy)*w+col]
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
					tv, tok := modter_grid_at(heights, w, h, col+t[0], row+t[1])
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
				kind[idx] = MT_CORNER
				variant[idx] = MT_CA
				cls[idx] = best_class
				angle[idx] = modter_wedge_angle(best_dx, best_dy)
			}
		}
	}
	return kind, cls, angle, variant
}
// merge_ratio is how many small bricks fit across one large brick per axis.
// The large brick merges ratio x ratio cells (pixels). All shipped presets
// use 2x2; anything else (or a non-divisible pair) disables merging.
merge_ratio :: proc(small, large: BrickDef) -> (kx, ky: int) {
	if large.shape_x < small.shape_x || large.shape_y < small.shape_y {
		return 0, 0
	}
	if large.shape_x % small.shape_x != 0 || large.shape_y % small.shape_y != 0 {
		return 0, 0
	}
	return large.shape_x / small.shape_x, large.shape_y / small.shape_y
}

// ModTer cell sizes (studs per side). Cube height is always 2.5x the
// footprint (4->10, 8->20, 16->40, 32->80, 64->160 plates).
ModTer_Sizes :: [5]int{4, 8, 16, 32, 64}

modter_valid_size :: proc(s: int) -> int {
	for v in ModTer_Sizes {
		if s == v {
			return s
		}
	}
	return 8
}

modter_step :: proc(size: int) -> int {
	return 5 * size / 2
}

// modter_set returns the cube and the corner wedge for a cell size.
// Wedge uiNames are byte-exact from the packs' Server.cs files ("Nx Wedge"
// has no padding spaces, unlike the cubes). Corners A-D exist in the packs
// too but are not used: they join perpendicular ramp runs, and this
// generator emits no ramps.
modter_set :: proc(size: int) -> (cube, wedge: BrickDef) {
	switch size {
	case 4:
		return BrickDef{ui_name = " 4x Cube", shape_x = 4, shape_y = 4, shape_z = 10},
			BrickDef{ui_name = "4x Wedge", shape_x = 4, shape_y = 4, shape_z = 10}
	case 8:
		return BrickDef{ui_name = "8x Cube ", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Wedge", shape_x = 8, shape_y = 8, shape_z = 20}
	case 16:
		return BrickDef{ui_name = "16x Cube ", shape_x = 16, shape_y = 16, shape_z = 40},
			BrickDef{ui_name = "16x Wedge", shape_x = 16, shape_y = 16, shape_z = 40}
	case 32:
		return BrickDef{ui_name = "32x Cube ", shape_x = 32, shape_y = 32, shape_z = 80},
			BrickDef{ui_name = "32x Wedge", shape_x = 32, shape_y = 32, shape_z = 80}
	case 64:
		return BrickDef{ui_name = "64x Cube ", shape_x = 64, shape_y = 64, shape_z = 160},
			BrickDef{ui_name = "64x Wedge", shape_x = 64, shape_y = 64, shape_z = 160}
	}
	return modter_set(8)
}

// modter_ramp_angle maps the fall direction of a straight slope to a brick
// angle: the ramp sits in the UPPER cell and descends toward its single
// lower cardinal neighbour. Clockwise seen from above, verified in game
// during the ramp era (and re-verified for the Full preset's calibration).
modter_ramp_angle :: proc(dx, dy: int) -> int {
	if dx == 1 {
		return 2
	}
	if dx == -1 {
		return 0
	}
	if dy == 1 {
		return 1
	}
	return 3
}

// modter_ramp_dir inverts modter_ramp_angle: the fall (downhill) direction
// of a placed ramp of the given angle.
modter_ramp_dir :: proc(angle: int) -> (dx, dy: int) {
	switch angle {
	case 0:
		return -1, 0
	case 1:
		return 0, 1
	case 2:
		return 1, 0
	}
	return 0, -1
}

// modter_unit is the ModTerFull height quantum in plates: quarter steps for
// 8/16/32/64, half steps for 4x (the packs only ship 1/2h pieces at 4x).
modter_unit :: proc(size: int) -> int {
	switch size {
	case 4:
		return 5
	case 16:
		return 10
	case 32:
		return 20
	case 64:
		return 40
	}
	return 5
}

// ModTerFull height classes: quarter-step fractions of the cube step, plus
// the double-height steep piece. Index selects the uiName/shape_z row.
MT_HQ1    :: 0 // 1 quarter (1 half at 4x)
MT_HQ2    :: 1 // 2 quarters (full step at 4x)
MT_HQ3    :: 2 // 3 quarters
MT_HFULL  :: 3 // full step
MT_HSTEEP :: 4 // double step (8/16/32 only; 4x and 64x have no steep piece)

// Top-piece kinds for the Full autotiler.
MT_CUBE   :: 0 // closed flat top (all heights)
MT_RAMP   :: 1 // closed slope, straight drop (all heights incl. steep)
MT_WEDGE  :: 2 // open half-bottom corner cap: always needs solid below
MT_CORNER :: 3 // corner piece (variant in top_variant)

// ModTer_Pieces is the full non-inverted piece range for one cell size
// (roads excluded: separate road-tiling system, not heightfield smoothing).
// Missing combinations stay zero-valued (empty ui_name): 4x has half+full
// only, 64x has no steep. uiNames are byte-exact from the packs' Server.cs
// files: full cubes carry padding (" 4x Cube" leading, "Nx Cube "
// trailing); every fractional/ramp/wedge/steep/corner name has no padding.
// Corner solids decoded from .blb quads + filed normals (8x full ref):
// CA = NE tetra tip, open half-bottom (backing needed); CB = box-minus-SW
// concave fill, closed; CC = full pyramid apex NE, closed; CD = corner bowl
// draining to SW-bottom, closed. In-game testing (2026-12-14) assigns the
// convex-corner trigger to CA (its single diagonal chamfer reads right on
// most corners; CC's pyramid read as the wrong cap) and the pocket trigger
// to CA as well; CB stays on pits; CC now bevels the corner cells that used
// to stay plain cubes (one lower diagonal, no exact class). CD is benched
// (no distinct safe trigger remains: pockets=CA, pits=CB, convex=CA,
// cube-corners=CC); reinstate on demand.
ModTer_Pieces :: struct {
	cube:    [5]BrickDef,
	ramp:    [5]BrickDef,
	wedge:   [5]BrickDef,
	corners: [4][5]BrickDef, // variant A,B,C,D x height class
}

// ModTer corner variants.
MT_CA :: 0
MT_CB :: 1
MT_CC :: 2
MT_CD :: 3

modter_has_steep :: proc(size: int) -> bool {
	return size == 8 || size == 16 || size == 32
}

// modter_class_for_units maps a drop (or height remainder) measured in the
// size's quantization units to a height class, or -1 when no piece spans
// it: quarter sizes take 1..4 quarters and 8 (steep, 8/16/32 only); 4x
// halves take 1 (half) and 2 (full). Drops of 5..7 quarters, 8+ without a
// steep piece, and 3+ halves at 4x have no piece: callers fall back to
// cubes (pack limitation, documented per call site).
modter_class_for_units :: proc(size: int, n: int) -> int {
	if size == 4 {
		if n == 1 {
			return MT_HQ2
		}
		if n == 2 {
			return MT_HFULL
		}
		return -1
	}
	if n >= 1 && n <= 4 {
		return n - 1
	}
	if n == 8 && modter_has_steep(size) {
		return MT_HSTEEP
	}
	return -1
}

// modter_bevel_class picks the tallest height class of `size` that ships the
// given corner variant and whose rise is at most `drop` plates. It is the
// fallback for a corner whose drop has no exact class (the piece then tops
// out at its own class rise and the filler ladder seals the face below the
// toe). -1 when no shipped class is short enough.
modter_bevel_class :: proc(size, variant, drop: int) -> int {
	best, best_rise := -1, 0
	for c in 0 ..< 5 {
		if !modter_corner_avail(size, variant, c) {
			continue
		}
		if r := modter_corner_rise(size, c); r <= drop && r > best_rise {
			best, best_rise = c, r
		}
	}
	return best
}

// modter_corner_name builds the byte-exact uiName for a corner piece:
// "<size>x Corner<V>[ 1/4h| 1/2h| 3/4h|| Steep]" with no padding (verified
// against every pack Server.cs). Corner letters: 0=A, 1=B, 2=C, 3=D.
modter_corner_name :: proc(size, variant, class: int, allocator := context.temp_allocator) -> string {
	letters := [4]string{"A", "B", "C", "D"}
	suffixes := [5]string{" 1/4h", " 1/2h", " 3/4h", "", " Steep"}
	return fmt.tprintf("%dx Corner%s%s", size, letters[variant], suffixes[class])
}

// modter_corner_rise returns the plate height of a corner class: quarter
// fractions of the step, except 4x halves (Q2 = half step 5, Full = 10).
modter_corner_rise :: proc(size, class: int) -> int {
	u := modter_unit(size)
	s := modter_step(size)
	switch class {
	case MT_HQ1:
		return u
	case MT_HQ2:
		if size == 4 {
			return 5
		}
		return 2 * u
	case MT_HQ3:
		return 3 * u
	case MT_HFULL:
		return s
	}
	return 2 * s
}

// modter_corner_avail reports whether a corner variant+class ships in the
// packs, verified against every pack Server.cs: 4x ships full-height
// corners A-D (4xPack) plus 1/2h A/B only (RampsPack has no CC/CD 1/2h);
// 64x ships everything but steep; 8/16/32 ship everything.
modter_corner_avail :: proc(size, variant, class: int) -> bool {
	if size == 4 {
		if class == MT_HFULL {
			return true
		}
		// RampsPack 1/2h stops at CornerB; there is no 4x CornerC/D 1/2h.
		return class == MT_HQ2 && (variant == MT_CA || variant == MT_CB)
	}
	if class == MT_HSTEEP {
		return modter_has_steep(size)
	}
	return true
}

// modter_pieces_corners fills the corner table for a size. Corner angles
// share the wedge diagonal mapping (all variants orient by their outside
// diagonal at angle 0 — hypothesis; per-variant calibration decides).
modter_pieces_corners :: proc(size: int, p: ^ModTer_Pieces) {
	s := modter_valid_size(size)
	for v in 0 ..< 4 {
		for c in 0 ..< 5 {
			if !modter_corner_avail(s, v, c) {
				continue
			}
			p.corners[v][c] = BrickDef{
				ui_name = modter_corner_name(s, v, c),
				shape_x = s,
				shape_y = s,
				shape_z = modter_corner_rise(s, c),
			}
		}
	}
}

modter_pieces :: proc(size: int) -> ModTer_Pieces {
	switch size {
	case 4:
		return ModTer_Pieces{
			cube = {
				{},
				BrickDef{ui_name = "4x Cube 1/2h", shape_x = 4, shape_y = 4, shape_z = 5},
				{},
				BrickDef{ui_name = " 4x Cube", shape_x = 4, shape_y = 4, shape_z = 10},
				{},
			},
			ramp = {
				{},
				BrickDef{ui_name = "4x Ramp 1/2h", shape_x = 4, shape_y = 4, shape_z = 5},
				{},
				BrickDef{ui_name = "4x Ramp", shape_x = 4, shape_y = 4, shape_z = 10},
				{},
			},
			wedge = {
				{},
				BrickDef{ui_name = "4x Wedge 1/2h", shape_x = 4, shape_y = 4, shape_z = 5},
				{},
				BrickDef{ui_name = "4x Wedge", shape_x = 4, shape_y = 4, shape_z = 10},
				{},
			},
		}
	case 16:
		return ModTer_Pieces{
			cube = {
				BrickDef{ui_name = "16x Cube 1/4h", shape_x = 16, shape_y = 16, shape_z = 10},
				BrickDef{ui_name = "16x Cube 1/2h", shape_x = 16, shape_y = 16, shape_z = 20},
				BrickDef{ui_name = "16x Cube 3/4h", shape_x = 16, shape_y = 16, shape_z = 30},
				BrickDef{ui_name = "16x Cube ", shape_x = 16, shape_y = 16, shape_z = 40},
				BrickDef{ui_name = "16x Cube Steep", shape_x = 16, shape_y = 16, shape_z = 80},
			},
			ramp = {
				BrickDef{ui_name = "16x Ramp 1/4h", shape_x = 16, shape_y = 16, shape_z = 10},
				BrickDef{ui_name = "16x Ramp 1/2h", shape_x = 16, shape_y = 16, shape_z = 20},
				BrickDef{ui_name = "16x Ramp 3/4h", shape_x = 16, shape_y = 16, shape_z = 30},
				BrickDef{ui_name = "16x Ramp", shape_x = 16, shape_y = 16, shape_z = 40},
				BrickDef{ui_name = "16x Ramp Steep", shape_x = 16, shape_y = 16, shape_z = 80},
			},
			wedge = {
				BrickDef{ui_name = "16x Wedge 1/4h", shape_x = 16, shape_y = 16, shape_z = 10},
				BrickDef{ui_name = "16x Wedge 1/2h", shape_x = 16, shape_y = 16, shape_z = 20},
				BrickDef{ui_name = "16x Wedge 3/4h", shape_x = 16, shape_y = 16, shape_z = 30},
				BrickDef{ui_name = "16x Wedge", shape_x = 16, shape_y = 16, shape_z = 40},
				BrickDef{ui_name = "16x Wedge Steep", shape_x = 16, shape_y = 16, shape_z = 80},
			},
		}
	case 32:
		return ModTer_Pieces{
			cube = {
				BrickDef{ui_name = "32x Cube 1/4h", shape_x = 32, shape_y = 32, shape_z = 20},
				BrickDef{ui_name = "32x Cube 1/2h", shape_x = 32, shape_y = 32, shape_z = 40},
				BrickDef{ui_name = "32x Cube 3/4h", shape_x = 32, shape_y = 32, shape_z = 60},
				BrickDef{ui_name = "32x Cube ", shape_x = 32, shape_y = 32, shape_z = 80},
				BrickDef{ui_name = "32x Cube Steep", shape_x = 32, shape_y = 32, shape_z = 160},
			},
			ramp = {
				BrickDef{ui_name = "32x Ramp 1/4h", shape_x = 32, shape_y = 32, shape_z = 20},
				BrickDef{ui_name = "32x Ramp 1/2h", shape_x = 32, shape_y = 32, shape_z = 40},
				BrickDef{ui_name = "32x Ramp 3/4h", shape_x = 32, shape_y = 32, shape_z = 60},
				BrickDef{ui_name = "32x Ramp", shape_x = 32, shape_y = 32, shape_z = 80},
				BrickDef{ui_name = "32x Ramp Steep", shape_x = 32, shape_y = 32, shape_z = 160},
			},
			wedge = {
				BrickDef{ui_name = "32x Wedge 1/4h", shape_x = 32, shape_y = 32, shape_z = 20},
				BrickDef{ui_name = "32x Wedge 1/2h", shape_x = 32, shape_y = 32, shape_z = 40},
				BrickDef{ui_name = "32x Wedge 3/4h", shape_x = 32, shape_y = 32, shape_z = 60},
				BrickDef{ui_name = "32x Wedge", shape_x = 32, shape_y = 32, shape_z = 80},
				BrickDef{ui_name = "32x Wedge Steep", shape_x = 32, shape_y = 32, shape_z = 160},
			},
		}
	case 64:
		return ModTer_Pieces{
			cube = {
				BrickDef{ui_name = "64x Cube 1/4h", shape_x = 64, shape_y = 64, shape_z = 40},
				BrickDef{ui_name = "64x Cube 1/2h", shape_x = 64, shape_y = 64, shape_z = 80},
				BrickDef{ui_name = "64x Cube 3/4h", shape_x = 64, shape_y = 64, shape_z = 120},
				BrickDef{ui_name = "64x Cube ", shape_x = 64, shape_y = 64, shape_z = 160},
				{},
			},
			ramp = {
				BrickDef{ui_name = "64x Ramp 1/4h", shape_x = 64, shape_y = 64, shape_z = 40},
				BrickDef{ui_name = "64x Ramp 1/2h", shape_x = 64, shape_y = 64, shape_z = 80},
				BrickDef{ui_name = "64x Ramp 3/4h", shape_x = 64, shape_y = 64, shape_z = 120},
				BrickDef{ui_name = "64x Ramp", shape_x = 64, shape_y = 64, shape_z = 160},
				{},
			},
			wedge = {
				BrickDef{ui_name = "64x Wedge 1/4h", shape_x = 64, shape_y = 64, shape_z = 40},
				BrickDef{ui_name = "64x Wedge 1/2h", shape_x = 64, shape_y = 64, shape_z = 80},
				BrickDef{ui_name = "64x Wedge 3/4h", shape_x = 64, shape_y = 64, shape_z = 120},
				BrickDef{ui_name = "64x Wedge", shape_x = 64, shape_y = 64, shape_z = 160},
				{},
			},
		}
	}
	// size 8 (and fallback)
	return ModTer_Pieces{
		cube = {
			BrickDef{ui_name = "8x Cube 1/4h", shape_x = 8, shape_y = 8, shape_z = 5},
			BrickDef{ui_name = "8x Cube 1/2h", shape_x = 8, shape_y = 8, shape_z = 10},
			BrickDef{ui_name = "8x Cube 3/4h", shape_x = 8, shape_y = 8, shape_z = 15},
			BrickDef{ui_name = "8x Cube ", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Cube Steep", shape_x = 8, shape_y = 8, shape_z = 40},
		},
		ramp = {
			BrickDef{ui_name = "8x Ramp 1/4h", shape_x = 8, shape_y = 8, shape_z = 5},
			BrickDef{ui_name = "8x Ramp 1/2h", shape_x = 8, shape_y = 8, shape_z = 10},
			BrickDef{ui_name = "8x Ramp 3/4h", shape_x = 8, shape_y = 8, shape_z = 15},
			BrickDef{ui_name = "8x Ramp", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Ramp Steep", shape_x = 8, shape_y = 8, shape_z = 40},
		},
		wedge = {
			BrickDef{ui_name = "8x Wedge 1/4h", shape_x = 8, shape_y = 8, shape_z = 5},
			BrickDef{ui_name = "8x Wedge 1/2h", shape_x = 8, shape_y = 8, shape_z = 10},
			BrickDef{ui_name = "8x Wedge 3/4h", shape_x = 8, shape_y = 8, shape_z = 15},
			BrickDef{ui_name = "8x Wedge", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Wedge Steep", shape_x = 8, shape_y = 8, shape_z = 40},
		},
	}
}


