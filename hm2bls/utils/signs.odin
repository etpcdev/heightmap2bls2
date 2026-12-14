package utils

import "core:fmt"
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
// landmark picking and places exactly one sign. Output is deterministic for
// the same grid and options; default off = no bricks emitted.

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

// sign_write_brick appends one sign brick line at a world centre.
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

// sign_brick_center snaps a 1x1 brick to the valid Blockland brick grid inside
// the cell (odd cell widths centre it exactly; even widths sit one stud left
// of centre, still fully inside the cell so it never touches a neighbour).
@(private)
sign_brick_xy :: proc(c: ^Sign_Ctx, col, row: int) -> (x, y: f32) {
	px := c.shape_x * col + (c.shape_x - 1) / 2
	py := c.shape_x * row + (c.shape_x - 1) / 2
	return f32(px) * 0.5 + 0.25, f32(py) * 0.5 + 0.25
}

// signs_emit appends one post + print board per placed sign to bb and returns
// the number of brick lines written.
signs_emit :: proc(bb: ^strings.Builder, c_in: Sign_Ctx) -> (bricks: int) {
	c := c_in
	if c.w <= 0 || c.h <= 0 || len(c.heights) != c.w * c.h || len(c.indices) != c.w * c.h {
		return 0
	}
	if len(c.print_name) == 0 || !print_name_valid(c.print_name) {
		return 0
	}
	cs_count := 64
	if c.cs != nil && c.cs.count > 0 {
		cs_count = min(c.cs.count, 64)
	}

	write_sign :: proc(bb: ^strings.Builder, c: ^Sign_Ctx, idx: int, cs_count: int) -> int {
		if !sign_valid_cell(c, idx) {
			return 0
		}
		row := idx / c.w
		col := idx % c.w
		x, y := sign_brick_xy(c, col, row)
		top := sign_surface(c, idx)
		ci := clamp(int(c.indices[idx]), 0, cs_count - 1)
		sign_write_brick(bb, SIGN_POST_UI, x, y, top, SIGN_POST_Z, ci, c.bl_id, c.write_owner, "", c.no_collide)
		sign_write_brick(
			bb,
			SIGN_PRINT_UI,
			x,
			y,
			top + SIGN_POST_Z,
			SIGN_PRINT_Z,
			ci,
			c.bl_id,
			c.write_owner,
			c.print_name,
			c.no_collide,
		)
		return 2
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
		return write_sign(bb, &c, row * c.w + col, cs_count)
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
	// Flat maps have no strict local maxima (or every neighbour is equal):
	// fall back to the highest usable cells in row-major order.
	if len(chosen) < count {
		for pass in 0 ..< 2 {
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
			if best >= 0 {
				append(&chosen, best)
			}
		}
	}
	for idx in chosen {
		bricks += write_sign(bb, &c, idx, cs_count)
	}
	return bricks
}

// sign_print_desc documents the print token convention for the report/help.
sign_print_desc :: proc() -> string {
	return fmt.tprintf("print brick '%s' carries the chosen print token (default %s)", SIGN_PRINT_UI, SIGN_PRINT_DEF)
}
