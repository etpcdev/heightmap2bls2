package utils


// Adaptive multi-size LOD for the classic presets (Default / Mini / MiniTall).
//
// The old optimize pass merges the preset's large brick into blocks that sit
// on a FIXED kx*ky alignment and only where height AND colour are identical.
// This module does the same job per region: it scans the cell grid in row
// major order and, wherever a kx*ky footprint is still free, collapses that
// whole footprint into ONE column of large bricks when
//
//   * the covered heights fit in 2*tol plates (the caller passes the Step
//     setting as tol, so every merged cell's height error is at most Step:
//     spread <= Step is raised to the block max, spread <= 2*Step sits on
//     min+Step, the middle of the range), and
//   * the covered colours differ by at most `colour_drift` palette slots
//     (the roadmap's "<=1 slot of colour drift"), and
//   * the collapse actually removes bricks.
//
// Geometry stays exact by construction:
//   * a group's footprint is one contiguous kx*ky rectangle of cells, and
//     groups never overlap (cells are claimed once), so the footprint tiles
//     the grid without gaps or doubles;
//   * the group is emitted as a stack of `large` bricks with the SAME z
//     convention as the small towers (the top brick's bottom sits at `top`,
//     so a column's bands run bottom = top - (bricks-1)*shape_z ... top and
//     the surface is at top + shape_z). `top` stays inside
//     [hmax-tol, hmin+tol] so |top - height| <= tol for every covered cell.
//     `bricks` is the MINIMAL count whose lowest bottom
//     top-(bricks-1)*shape_z is at or below every covered cell's own lowest
//     tower bottom `height - (stacks-1)*shape_z` (cliff faces stay sealed),
//     while also staying >= 0 (no brick ever starts below plate 0). A
//     no-gap block whose spread fits in tol picks top = bottom_min with one
//     brick (no hidden extra layer). If no safe/saving count exists (it
//     would go underground or not save bricks), the cells keep their small
//     towers;
//   * both bricks of a preset share shape_z, so the stack strides match the
//     small towers exactly and the z lattice is unchanged.
//
// Uncovered cells keep their small towers and their exact heights.

// A merged block may drift in colour by at most one palette slot (the
// roadmap's "<=1 slot") OR keep every cell's colour within this RGBA Euclidean
// distance of the chosen slot. The perceptual bound matters because Blockland
// colourset slot order is NOT perceptual: on the shipped default colourset the
// adjacent slots 17/18 are white and pink (distance ~0.9), while the two
// Grasslands terrain shades actually used sit 5 slots apart at distance 0.21.
// 0.35 keeps within-theme shades (greens/greys/sands) mergeable and refuses
// cross-theme merges (e.g. dark teal vs light green = 0.49).
LOD_COLOUR_DRIFT :: 1 // palette slots a merged block may drift (roadmap: <=1)
LOD_COLOUR_TOL :: 0.35 // RGBA Euclidean distance bound for a merged block's colours

Lod_Group :: struct {
	col:    int,
	row:    int,
	kx:     int,
	ky:     int,
	top:    int, // bottom of the group's top brick, plates
	bricks: int, // stacked large bricks in this column
	color:  int, // palette slot written on every brick of the group
}

Lod_Plan :: struct {
	groups:       [dynamic]Lod_Group,
	// anchor[i] is the index of the group whose top-left cell is i, else -1.
	anchor:       []i32,
	// covered[i] is true when cell i belongs to a group (anchor or not).
	covered:      []bool,
	merged_cells: int, // cells inside groups (kx*ky summed)
	group_bricks: int, // bricks emitted for the groups
	small_bricks: int, // bricks emitted as small towers for uncovered cells
	total:        int, // group_bricks + small_bricks (== emitted brick count)
}

lod_plan_destroy :: proc(p: ^Lod_Plan) {
	if p.groups != nil {
		delete(p.groups)
	}
	if p.anchor != nil {
		delete(p.anchor)
	}
	if p.covered != nil {
		delete(p.covered)
	}
	p^ = {}
}

// lod_plan_build tiles the grid with large-brick groups and returns the plan.
// `stacks` are the per-column tower counts from gapfill (1 when gapfill is
// off). A plan built on a preset without a larger second brick (ModTer) comes
// back empty with small_bricks = the plain tower count, so callers can use
// `total` unconditionally.
lod_plan_build :: proc(
	heights: []int,
	indices: []u8,
	stacks: []int,
	w, h: int,
	small, large: BrickDef,
	cs: ^Colorset,
	tol_in, drift_in: int,
	allocator := context.allocator,
) -> (plan: Lod_Plan) {
	if w <= 0 || h <= 0 || len(heights) < w * h || len(indices) < w * h || len(stacks) < w * h {
		return {}
	}
	plan.anchor = make([]i32, w * h, allocator)
	plan.covered = make([]bool, w * h, allocator)
	for i in 0 ..< w * h {
		plan.anchor[i] = -1
	}
	small_total := 0
	for s in stacks[:w * h] {
		small_total += s
	}

	kx, ky := merge_ratio(small, large)
	if kx < 2 || ky < 2 || large.shape_z <= 0 {
		// No larger brick to merge into: everything stays a small tower.
		plan.small_bricks = small_total
		plan.total = small_total
		return plan
	}
	tol := tol_in if tol_in > 0 else 0
	drift := drift_in if drift_in > 0 else 0
	spread_max := tol * 2
	shape_z := large.shape_z
	group_bricks := 0
	merged := 0
	for row in 0 ..< h {
		col := 0
		for col < w {
			idx := row * w + col
			if plan.covered[idx] || row + ky > h || col + kx > w {
				col += 1
				continue
			}
			hmin, hmax := heights[idx], heights[idx]
			cmin, cmax := int(indices[idx]), int(indices[idx])
			stack_sum := 0
			bottom_min := 0
			free := true
			for dr in 0 ..< ky {
				for dc in 0 ..< kx {
					i := (row + dr) * w + (col + dc)
					if plan.covered[i] {
						free = false
						break
					}
					hv := heights[i]
					stack_sum += stacks[i]
					// Lowest bottom of this cell's small tower (the existing
					// emit convention: top brick bottom at height, bands step
					// down by shape_z). stacks >= 1 always.
					b := hv - (stacks[i] - 1) * shape_z
					if dr == 0 && dc == 0 || b < bottom_min {
						bottom_min = b
					}
					if hv < hmin {
						hmin = hv
					}
					if hv > hmax {
						hmax = hv
					}
					ci := int(indices[i])
					if ci < cmin {
						cmin = ci
					}
					if ci > cmax {
						cmax = ci
					}
				}
				if !free {
					break
				}
			}
			if !free || hmax - hmin > spread_max {
				col += 1
				continue
			}
			// --- colour eligibility + chosen slot ---
			// Slot-adjacent blocks use their dominant colour (ties break to
			// the lowest slot so the choice is deterministic). Otherwise the
			// best slot among the block's cells is the one whose worst RGBA
			// distance to the covered cells is smallest; it is accepted only
			// if that worst distance fits LOD_COLOUR_TOL.
			color := int(indices[idx])
			colour_ok := false
			if cmax - cmin <= drift {
				colour_ok = true
				best_n := 0
				for dr in 0 ..< ky {
					for dc in 0 ..< kx {
						ci := int(indices[(row+dr)*w+(col+dc)])
						cnt := 0
						for er in 0 ..< ky {
							for ec in 0 ..< kx {
								if int(indices[(row+er)*w+(col+ec)]) == ci {
									cnt += 1
								}
							}
						}
						if cnt > best_n || (cnt == best_n && ci < color) {
							best_n = cnt
							color = ci
						}
					}
				}
			} else if cs != nil && cs.count > 0 {
				tol2 := f32(LOD_COLOUR_TOL * LOD_COLOUR_TOL)
				best_score := f32(1e30)
				for dr in 0 ..< ky {
					for dc in 0 ..< kx {
						cand := int(indices[(row+dr)*w+(col+dc)])
						mx := f32(0)
						for er in 0 ..< ky {
							for ec in 0 ..< kx {
								ci := int(indices[(row+er)*w+(col+ec)])
								d2 := lod_colour_dist2(cs, cand, ci)
								if d2 > mx {
									mx = d2
								}
							}
						}
						if mx < best_score || (mx == best_score && cand < color) {
							best_score = mx
							color = cand
						}
					}
				}
				if best_score <= tol2 {
					colour_ok = true
				}
			}
			if !colour_ok {
				col += 1
				continue
			}
			// Choose a valid top (bottom of the top large brick) and the
			// minimal brick count that still seals the block's own lowest
			// tower bottom `bottom_min`, with every brick bottom >= 0.
			//
			// Height error bound: |top - height| <= tol for every covered
			// cell, so top must sit in [hmax-tol, hmin+tol] (clamped to >=0).
			// Sealing needs the lowest large-brick bottom
			//   bottom = top - (n-1)*shape_z
			// to be <= bottom_min (covering every covered cell's own tower
			// bottom) AND >= 0 (never underground). For a no-gap block
			// (bottom_min == hmin, stacks all 1) and spread <= tol this
			// picks top = bottom_min with n = 1: no hidden extra layer.
			// When the block cannot be sealed above plate 0 within tol, or
			// the minimal stack does not save bricks, keep the small towers.
			top_lo := max(hmax - tol, 0)
			top_hi := hmin + tol
			top := 0
			n := 0
			if top_lo <= bottom_min {
				// One brick: bottom = top = bottom_min. Valid because
				// bottom_min <= hmin <= top_hi and hmax-bottom_min <= tol.
				top = bottom_min
				n = 1
			} else {
				// n >= 2: need (n-2)*shape_z < top-bottom_min <= (n-1)*shape_z
				// and top >= (n-1)*shape_z (lowest bottom >= 0), with
				// top_lo <= top <= top_hi. Minimal feasible n:
				lb := 1 + (top_lo - bottom_min + shape_z - 1) / shape_z
				if lb < 2 {
					lb = 2
				}
				ub1 := 1 + top_hi / shape_z
				ub2 := 2 + (top_hi - bottom_min - 1) / shape_z
				ub := min(ub1, ub2)
				low := max(top_lo, (lb-1)*shape_z, bottom_min + (lb-2)*shape_z + 1)
				high := min(top_hi, bottom_min + (lb-1)*shape_z)
				if lb <= ub && low <= high {
					n = lb
					// Pick the highest feasible top: keeps the lowest bottom
					// as close to bottom_min as the stride allows.
					top = high
				}
			}
			if n < 1 || top - (n-1)*shape_z < 0 || n >= stack_sum {
				// No safe/saving merge: keep the small towers. (An
				// impossible seal above plate 0 lands here too.)
				col += 1
				continue
			}
			append(
				&plan.groups,
				Lod_Group{col = col, row = row, kx = kx, ky = ky, top = top, bricks = n, color = color},
			)
			plan.anchor[idx] = i32(len(plan.groups) - 1)
			for dr in 0 ..< ky {
				for dc in 0 ..< kx {
					i := (row + dr) * w + (col + dc)
					plan.covered[i] = true
				}
			}
			group_bricks += n
			merged += kx * ky
			// Jump past the claimed block instead of testing its interior.
			col += kx
		}
	}
	plan.merged_cells = merged
	plan.group_bricks = group_bricks
	// small_bricks is the tower count of the cells the groups did NOT cover:
	// sum the stacks of every uncovered cell.
	small_left := 0
	for i in 0 ..< w * h {
		if !plan.covered[i] {
			small_left += stacks[i]
		}
	}
	plan.small_bricks = small_left
	plan.total = plan.group_bricks + plan.small_bricks
	return plan
}

// lod_colour_dist2 is the squared RGBA Euclidean distance between two palette
// slots (the same metric map_colors uses to pick slots).
lod_colour_dist2 :: proc(cs: ^Colorset, a, b: int) -> f32 {
	if a == b {
		return 0
	}
	if cs == nil || a < 0 || b < 0 || a >= cs.count || b >= cs.count {
		return 1e30
	}
	ca, cb := cs.colors[a], cs.colors[b]
	dr := ca.r - cb.r
	dg := ca.g - cb.g
	db := ca.b - cb.b
	da := ca.a - cb.a
	return dr * dr + dg * dg + db * db + da * da
}

// lod_plan_pct reports the share of cells covered by multi-cell groups (0..100).
lod_plan_pct :: proc(p: Lod_Plan, cells: int) -> f32 {
	if cells <= 0 {
		return 0
	}
	return 100 * f32(p.merged_cells) / f32(cells)
}
