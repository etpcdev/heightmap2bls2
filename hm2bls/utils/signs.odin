package utils

import "core:strings"

// Print-text signs: optional brick-built signposts placed on the finished
// terrain after the emit loop (and after flora). Each sign is a 1x1x5 post
// with a 1x1 Print board on top whose print field carries the chosen print
// texture name (e.g. "Letters/A"), so Blockland renders the texture on the
// print brick. Bricks are default-catalogue bricks ("1x1x5", "1x1 Print") so
// no add-on is required.
//
// Placement is surface-clean by construction: the sign sits in the centre of
// one generation cell (1 stud footprint, snapped to the valid 1x1 brick grid
// inside that cell), skips sloped/wedge/corner cells, and its post bottom is
// exactly the cell's terrain top surface. Landmarks are local height maxima
// picked deterministically (height desc, then row/col) with a minimum cell
// separation; an explicit location (source-image pixel coords) overrides
// landmark picking and places exactly one sign. When flora is also enabled
// the sign footprint is reserved in flora's occupancy so plants do not grow
// through a signpost. Output is deterministic for the same grid and options;
// default off = no bricks emitted.

SIGN_POST_UI    :: "1x1x5"
SIGN_POST_Z     :: 15
SIGN_PRINT_UI   :: "1x1 Print"
SIGN_PRINT_Z    :: 3
SIGN_COUNT_DEF  :: 3
SIGN_COUNT_MAX  :: 64
SIGN_PRINT_DEF  :: "Letters/A"

Sign_Ctx :: struct {
	heights:    []int, // final height grid (game orientation)
	indices:    []u8, // mapped colour slot per cell (valid host colorset)
	w:          int, // grid columns (cells)
	h:          int, // grid rows (cells)
	src_w:      int, // source image dims (for --sign-at coordinates)
	src_h:      int,
	cell_scale: int, // source pixels per grid cell (Full granularity, else 1)
	shape_x:    int, // studs per cell (pitch = shape_x * 0.5 world units)
	shape_z:    int, // top brick height in plates (ignored when is_full)
	is_full:    bool, // ModTer Full: heights[] is already the surface top
	sloped:     []bool, // per cell: true = ramp/wedge/corner (unusable)
	cs:         ^Colorset,
	bl_id:      int,
	write_owner: bool,
	print_name: string,
	count:      int,
	at_set:     bool, // chosen source-image pixel location
	at_x:       int,
	at_y:       int,
	no_collide: bool,
}

Sign_Placement :: struct {
	idx: int, // grid cell index (row * w + col)
	px:  int, // post min-corner stud X
	py:  int, // post min-corner stud Y
	top: int, // terrain top surface in plates (post bottom)
}

@(private)
Sign_Cand :: struct {
	idx:  int,
	row:  int,
	col:  int,
	surf: int,
}

@(private)
sign_surface :: proc(c: ^Sign_Ctx, idx: int) -> int {
	if c.is_full {
		return c.heights[idx]
	}
	return c.heights[idx] + c.shape_z
}

@(private)
sign_valid_cell :: proc(c: ^Sign_Ctx, idx: int) -> bool {
	if idx < 0 || idx >= c.w * c.h {
		return false
	}
	if c.sloped != nil && c.sloped[idx] {
		return false
	}
	return true
}

// sign_brick_xy snaps a 1x1 brick to the valid Blockland brick grid inside
// the cell (odd cell widths centre it exactly; even widths sit one stud left
// of centre, still fully inside the cell so it never touches a neighbour).
@(private)
sign_brick_pos :: proc(c: ^Sign_Ctx, col, row: int) -> (px, py: int) {
	px = c.shape_x * col + (c.shape_x - 1) / 2
	py = c.shape_x * row + (c.shape_x - 1) / 2
	return
}

@(private)
sign_write_brick :: proc(
	bb: ^strings.Builder,
	ui_name: string,
	x, y: f32,
	bottom_plates, shape_z: int,
	color_index: int,
	bl_id: int,
	write_owner: bool,
	print_name: string,
	no_collide: bool,
) {
	brick_line_ex(
		bb,
		ui_name,
		x,
		y,
		brick_z(bottom_plates, shape_z),
		0,
		color_index,
		bl_id,
		write_owner,
		print_name,
		0,
		0,
		true,
		!no_collide,
		true,
	)
}

// signs_plan chooses the sign cells deterministically (or the one explicit
// chosen cell) and returns post positions/cells; callers can reserve them in
// flora occupancy before writing the brick lines.
signs_plan :: proc(c_in: Sign_Ctx) -> (placements: [dynamic]Sign_Placement) {
	c := c_in
	if c.w <= 0 || c.h <= 0 || len(c.heights) != c.w * c.h || len(c.indices) != c.w * c.h {
		return
	}
	if len(c.print_name) == 0 || !print_name_valid(c.print_name) {
		return
	}
	append_placement :: proc(placements: ^[dynamic]Sign_Placement, c: ^Sign_Ctx, idx: int) {
		if !sign_valid_cell(c, idx) {
			return
		}
		row := idx / c.w
		col := idx % c.w
		px, py := sign_brick_pos(c, col, row)
		append(placements, Sign_Placement{idx = idx, px = px, py = py, top = sign_surface(c, idx)})
	}
	if c.at_set {
		// Chosen location is in source-image pixel coordinates; map to the
		// generation cell and mirror the column like the height grid.
		scale := max(c.cell_scale, 1)
		sc := clamp(c.at_x, 0, max(c.src_w - 1, 0))
		sr := clamp(c.at_y, 0, max(c.src_h - 1, 0))
		col := min(sc / scale, c.w - 1)
		row := min(sr / scale, c.h - 1)
		col = c.w - 1 - col // game X mirror
		append_placement(&placements, &c, row * c.w + col)
		return
	}

	count := clamp(c.count, 1, SIGN_COUNT_MAX)
	cands: [dynamic]Sign_Cand
	defer delete(cands)
	for row in 0 ..< c.h {
		for col in 0 ..< c.w {
			idx := row * c.w + col
			if !sign_valid_cell(&c, idx) {
				continue
			}
			hv := sign_surface(&c, idx)
			peak := true
			strict := false
			for dr in -1 ..= 1 {
				for dc in -1 ..= 1 {
					if dr == 0 && dc == 0 {
						continue
					}
					nr, nc := row + dr, col + dc
					if nr < 0 || nr >= c.h || nc < 0 || nc >= c.w {
						strict = true // map edge counts as lower (sky)
						continue
					}
					nh := sign_surface(&c, nr * c.w + nc)
					if nh > hv {
						peak = false
					} else if nh < hv {
						strict = true
					}
				}
				if !peak {
					break
				}
			}
			if peak && strict {
				append(&cands, Sign_Cand{idx = idx, row = row, col = col, surf = hv})
			}
		}
	}
	// Deterministic order: height descending, then row, then column.
	for i in 1 ..< len(cands) {
		cur := cands[i]
		j := i - 1
		for j >= 0 && (cands[j].surf < cur.surf ||
			(cands[j].surf == cur.surf &&
				(cands[j].row > cur.row ||
					(cands[j].row == cur.row && cands[j].col > cur.col)))) {
			cands[j + 1] = cands[j]
			j -= 1
		}
		cands[j + 1] = cur
	}
	sep := max(1, min(c.w, c.h) / 8)
	chosen: [dynamic]int
	defer delete(chosen)
	for cand in cands {
		if len(chosen) >= count {
			break
		}
		ok := true
		for pi in chosen {
			pr, pc := pi / c.w, pi % c.w
			dr := abs(pr - cand.row)
			dc := abs(pc - cand.col)
			if dr < sep && dc < sep {
				ok = false
				break
			}
		}
		if ok {
			append(&chosen, cand.idx)
		}
	}
	// Relax the spacing if the map is too small to hit the requested count.
	if len(chosen) < count {
		for cand in cands {
			if len(chosen) >= count {
				break
			}
			dup := false
			for pi in chosen {
				if pi == cand.idx {
					dup = true
					break
				}
			}
			if !dup {
				append(&chosen, cand.idx)
			}
		}
	}
	// Flat maps have no strict local maxima: fall back to the highest usable
	// cell in row-major order until the requested count is met.
	if len(chosen) < count {
		for pass in 0 ..< count {
			if len(chosen) >= count {
				break
			}
			best := -1
			for idx in 0 ..< c.w * c.h {
				if !sign_valid_cell(&c, idx) {
					continue
				}
				dup := false
				for pi in chosen {
					if pi == idx {
						dup = true
						break
					}
				}
				if dup {
					continue
				}
				if best < 0 || sign_surface(&c, idx) > sign_surface(&c, best) ||
					(sign_surface(&c, idx) == sign_surface(&c, best) && idx < best) {
					best = idx
				}
			}
			if best < 0 {
				break
			}
			append(&chosen, best)
		}
	}
	for idx in chosen {
		append_placement(&placements, &c, idx)
	}
	return
}

// signs_emit_placed writes the post + print board lines for a plan returned
// by signs_plan; returns the number of brick lines written.
signs_emit_placed :: proc(
	bb: ^strings.Builder,
	c_in: Sign_Ctx,
	placements: []Sign_Placement,
) -> (bricks: int) {
	c := c_in
	if len(c.print_name) == 0 || !print_name_valid(c.print_name) {
		return 0
	}
	cs_count := 64
	if c.cs != nil && c.cs.count > 0 {
		cs_count = min(c.cs.count, 64)
	}
	for pl in placements {
		if pl.idx < 0 || pl.idx >= c.w * c.h {
			continue
		}
		ci := clamp(int(c.indices[pl.idx]), 0, cs_count - 1)
		x := f32(pl.px) * 0.5 + 0.25
		y := f32(pl.py) * 0.5 + 0.25
		sign_write_brick(bb, SIGN_POST_UI, x, y, pl.top, SIGN_POST_Z, ci, c.bl_id, c.write_owner, "", c.no_collide)
		sign_write_brick(
			bb,
			SIGN_PRINT_UI,
			x,
			y,
			pl.top + SIGN_POST_Z,
			SIGN_PRINT_Z,
			ci,
			c.bl_id,
			c.write_owner,
			c.print_name,
			c.no_collide,
		)
		bricks += 2
	}
	return bricks
}

// signs_emit plans and writes in one call (convenience path).
signs_emit :: proc(bb: ^strings.Builder, c_in: Sign_Ctx) -> (bricks: int) {
	placements := signs_plan(c_in)
	defer delete(placements)
	return signs_emit_placed(bb, c_in, placements[:])
}
