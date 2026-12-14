package utils

import "core:math"

// ModTer piece SOLIDS and the hole/seam proof.
//
// Every shipped piece is a column over its footprint: the packs' `.blb`
// `//COLLISION` quad lists describe a top surface plus side/bottom quads, and
// in every family the solid is `pbot <= z <= pbot + rise * hfrac(s,t)` with
// s,t the local footprint coordinates. Decoded from the quads (4x reference,
// identical shape at every size/class — the class only scales the height):
//
//	kind    local frame (angle 0)                        solid
//	cube    -                                            hfrac = 1
//	ramp    toe at -X, high edge at +X                    hfrac = s
//	wedge   vertical prism in the +X+Y half              s+t >= 1, hfrac = 1
//	CornerA tetra, vertical edge at +X+Y                 s+t >= 1, hfrac = s+t-1
//	CornerB box minus the top -X-Y tetra                 hfrac = min(1, s+t)
//	CornerC pyramid, apex at +X+Y                        hfrac = min(s, t)
//	CornerD valley draining to the -X-Y floor            hfrac = min(1, max(s,t))
//
// (CornerD is benched by the tiler; modelled here so the census stays valid
// if it ever comes back.)
//
// Eight of those cells are NOT closed over the whole footprint (wedge, CA,
// and the corners' tapered halves). Under a piece, the tiler stacks
// full-footprint filler cubes from `pbot` down past the lowest surface on the
// piece's ring, and an open-bottom piece gets one backing cube in the step
// directly below when no filler does the job. So a plan cell is a solid
// column `[bot, pbot] U [pbot, top(s,t)]`.
//
// The proof below samples every cell boundary and requires the union of the
// two adjacent columns to be CONTIGUOUS: a vertical gap between them is a slot
// you can look into from the side — the exposed underside / red backface the
// user saw on steep slopes. It also checks the too-steep invariant per piece:
// a piece may never be taller than the surface drop it spans in its facing
// direction (that puts its bottom below the toe it lands on).

// MT_SEAM_TOL is the smallest gap the proof reports, in plates. Real brick
// positions round at 0.05 plates, so anything under half a plate cannot show.
MT_SEAM_TOL :: 0.5

// modter_rot_ccw is the inverse of the brick angle's clockwise rotation.
modter_rot_ccw :: proc(x, y: f32) -> (f32, f32) {
	return -y, x
}

// modter_piece_local maps a footprint point (absolute cell coordinates) into
// the piece's local [0,1]^2 frame, undoing its brick angle.
modter_piece_local :: proc(pc: Modter_Piece, x, y: f32) -> (s, t: f32) {
	sp := f32(max(pc.span, 1))
	s = (x - f32(pc.col)) / sp
	t = (y - f32(pc.row)) / sp
	ox, oy := s - 0.5, t - 0.5
	for _ in 0 ..< (pc.angle % 4 + 4) % 4 {
		ox, oy = modter_rot_ccw(ox, oy)
	}
	return ox + 0.5, oy + 0.5
}

// modter_piece_top is the top plate of the piece BODY at a footprint point,
// or has = false where the piece has no body (its open region: the slope of a
// CornerA reaches zero thickness along the far diagonal, a wedge only covers
// half its footprint, ...). Fillers below `pbot` are accounted separately by
// modter_cell_bot.
modter_piece_top :: proc(pc: Modter_Piece, x, y: f32) -> (top: f32, has: bool) {
	s, t := modter_piece_local(pc, x, y)
	s = clamp(s, 0, 1)
	t = clamp(t, 0, 1)
	rise := f32(pc.rise)
	base := f32(pc.pbot)
	switch pc.kind {
	case MT_CUBE:
		return base + rise, true
	case MT_RAMP:
		// toe at local -X (the plane reaches the bottom at s = 0)
		return base + rise*s, true
	case MT_WEDGE:
		if s+t >= 1 {
			return base + rise, true
		}
		return 0, false
	case MT_CORNER:
		switch pc.variant {
		case MT_CA:
			if s+t >= 1 {
				return base + rise*(s+t-1), true
			}
			return 0, false
		case MT_CB:
			return base + rise*min(1, s+t), true
		case MT_CC:
			return base + rise*min(s, t), true
		case MT_CD:
			return base + rise*min(1, max(s, t)), true
		}
	}
	return base + rise, true
}

// modter_cell_bot is the bottom plate of a piece's solid column: its own
// `pbot` minus the filler ladder (full rungs, then the optional partial class
// cube) or the single backing cube.
modter_cell_bot :: proc(pc: Modter_Piece) -> f32 {
	step := modter_step(pc.size)
	bot := pc.pbot - pc.fillers*step
	if pc.fill_last >= 0 {
		bot -= modter_corner_rise(pc.size, pc.fill_last)
	}
	if pc.backing {
		bot = min(bot, pc.pbot - step)
	}
	return f32(bot)
}

// Modter_Gap is one sampled seam failure.
Modter_Gap :: struct {
	col:   int,
	row:   int,
	ncol:  int,
	nrow:  int,
	along: f32, // 0..1 along the shared edge
	lo:    f32, // gap bottom plate
	hi:    f32, // gap top plate
	piece: int, // index of the piece on this side
	kind:  u8,
}

// Modter_Seam_Report is the hole/seam proof's tally for one plan.
Modter_Seam_Report :: struct {
	boundaries: int, // sampled cell boundaries
	gaps:       int, // samples with a vertical slot between the two columns
	too_steep:  int, // pieces taller than the drop they face
	diag_gaps:  int, // diagonal (corner-line) slots between diagonal pairs
	filler_bad: int, // pc.fillers/backing disagree with the census rule
	examples:   [8]Modter_Gap,
	nex:        int,
	max_gap:    f32, // tallest gap found, plates
}

modter_seam_report_destroy :: proc(r: ^Modter_Seam_Report) {
	r^ = {}
}

// modter_seam_sample checks one boundary sample between two columns.
modter_seam_sample :: proc(a, b: Modter_Piece, ax, ay, bx, by: f32) -> (gap: bool, lo, hi: f32) {
	ab, at := modter_cell_bot(a), f32(0)
	ah := false
	if top, has := modter_piece_top(a, ax, ay); has {
		at, ah = top, true
	} else {
		at = f32(a.pbot)
	}
	bt: f32
	bh := false
	bb := modter_cell_bot(b)
	if top, has := modter_piece_top(b, bx, by); has {
		bt, bh = top, true
	} else {
		bt = f32(b.pbot)
	}
	// Each side is the interval [bot, top]; `has` false means the body is
	// absent and only the filler column [bot, pbot] exists (already covered
	// by `top = pbot`).
	_ = ah
	_ = bh
	if at < bb - MT_SEAM_TOL {
		return true, at, bb
	}
	if bt < ab - MT_SEAM_TOL {
		return true, bt, ab
	}
	return false, 0, 0
}

// modter_dir_kind returns the pieces' facing direction for the too-steep
// invariant: a ramp faces its fall direction, a corner faces the diagonal its
// surface drains toward (the direction the tiler oriented it with).
modter_facing :: proc(pc: Modter_Piece) -> (dx, dy: int) {
	if pc.kind == MT_RAMP {
		return modter_ramp_dir(pc.angle)
	}
	// corners/wedges: the angle-0 piece drains toward the -X-Y diagonal, and
	// the trigger maps the faced direction straight through the wedge angle.
	switch (pc.angle % 4 + 4) % 4 {
	case 1:
		return -1, 1
	case 2:
		return 1, 1
	case 3:
		return 1, -1
	}
	return -1, -1
}

// modter_check_seams runs the hole/seam + too-steep proof over a finished
// plan. It is pure (no allocation beyond the owner grid) and deterministic.
// `do_gapfill` is the plan's own gapfill setting: without the filler ladder a
// piece's underside is exposed by design (that is exactly the toggle's
// meaning), so the seam and filler-census assertions only apply when it is on.
modter_check_seams :: proc(plan: ^Modter_Plan, do_gapfill: bool = true) -> Modter_Seam_Report {
	rep: Modter_Seam_Report
	w, h := plan.w, plan.h
	if w <= 0 || h <= 0 || len(plan.pieces) == 0 {
		return rep
	}
	owner := make([]int, w * h)
	defer delete(owner)
	for i in 0 ..< len(owner) {
		owner[i] = -1
	}
	for pc, pi in plan.pieces {
		for dr in 0 ..< pc.span {
			for dc in 0 ..< pc.span {
				nc, nr := pc.col + dc, pc.row + dr
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				owner[nr*w+nc] = pi
			}
		}
	}
	// The filler/backing census is a property of the plan; recompute it here
	// so the report also proves the two agree (a ladder that does not match the
	// rule would leave an unsupported underside). The rule is the tiler's:
	// reach down past every ring neighbour's BODY at the shared edge
	// (modter_edge_reach), whole steps plus one partial class cube.
	for pi in 0 ..< len(plan.pieces) {
		pc := plan.pieces[pi]
		nh := max(int)
		for dr in -1 ..< pc.span + 1 {
			for dc in -1 ..< pc.span + 1 {
				if dr >= 0 && dr < pc.span && dc >= 0 && dc < pc.span {
					continue
				}
				nc, nr := pc.col + dc, pc.row + dr
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				qi := owner[nr*w+nc]
				if qi < 0 || qi == pi {
					continue
				}
				q := plan.pieces[qi]
				ddx, ddy := 0, 0
				if dc < 0 {
					ddx = 1
				} else if dc >= pc.span {
					ddx = -1
				}
				if dr < 0 {
					ddy = 1
				} else if dr >= pc.span {
					ddy = -1
				}
				v := 0
				if ddx != 0 && ddy != 0 {
					v = min(modter_edge_reach(q, ddx, 0), modter_edge_reach(q, 0, ddy))
				} else {
					v = modter_edge_reach(q, ddx, ddy)
				}
				nh = min(nh, v)
			}
		}
		want, want_last, ok := modter_fill_ladder(pc.size, pc.pbot, nh)
		if !do_gapfill {
			want, want_last = 0, -1
		}
		if !ok || want != pc.fillers || want_last != pc.fill_last {
			rep.filler_bad += 1
			if rep.nex < len(rep.examples) {
				rep.examples[rep.nex] = Modter_Gap{
					col = pc.col,
					row = pc.row,
					ncol = want,
					nrow = want_last,
					lo = f32(nh),
					piece = pi,
					kind = pc.kind,
				}
				rep.nex += 1
			}
		}
	}

	// too-steep invariant: a piece may never be taller than the surface drop it
	// spans in its facing direction. A ramp is measured along its fall
	// direction (its landing ring); a corner/wedge is measured over the three
	// cells it opens onto (the faced diagonal and its two cardinals, i.e. the
	// ring cells on the faced side). A piece that violates this bottoms out
	// below the surface it faces: the reported "base too low, top lines up"
	// steep brick, whose underside then shows.
	for pc, pi in plan.pieces {
		if pc.kind == MT_CUBE {
			if pc.rise > modter_step(pc.size) {
				rep.too_steep += 1
			}
			continue
		}
		// A merged corner's bottom IS the block's own lowest cell (rise =
		// k*drop, pbot = h_hi - k*drop = the low cell's surface), so it cannot
		// dip below the terrain it covers; the base-size corners are the ones
		// that can over-reach into their neighbours.
		if pc.span > 1 && pc.kind != MT_RAMP {
			continue
		}
		dx, dy := modter_facing(pc)
		k := pc.span
		// the high side is opposite the facing direction
		hbx, hby := pc.col, pc.row
		if dx < 0 {
			hbx = pc.col + k - 1
		}
		if dy < 0 {
			hby = pc.row + k - 1
		}
		hv, ok_hi := modter_grid_at(plan.heights, w, h, hbx, hby)
		if !ok_hi {
			continue
		}
		lo := max(int)
		if pc.kind == MT_RAMP {
			for t in 0 ..< k {
				nc, nr: int
				if dx != 0 {
					nc = pc.col + (k if dx > 0 else -1)
					nr = pc.row + t
				} else {
					nr = pc.row + (k if dy > 0 else -1)
					nc = pc.col + t
				}
				if v, ok := modter_grid_at(plan.heights, w, h, nc, nr); ok {
					lo = min(lo, v)
				}
			}
		} else {
			// every ring cell on the faced half: the cells this piece's slope
			// and shelf open onto
			for dr in -1 ..< k + 1 {
				for dc in -1 ..< k + 1 {
					if dr >= 0 && dr < k && dc >= 0 && dc < k {
						continue
					}
					sx, sy := 0, 0
					if dc < 0 {
						sx = -1
					} else if dc >= k {
						sx = 1
					}
					if dr < 0 {
						sy = -1
					} else if dr >= k {
						sy = 1
					}
					if sx*dx+sy*dy <= 0 {
						continue
					}
					if v, ok := modter_grid_at(plan.heights, w, h, pc.col + dc, pc.row + dr); ok {
						lo = min(lo, v)
					}
				}
			}
		}
		if lo == max(int) {
			continue
		}
		if pc.rise > hv - lo {
			rep.too_steep += 1
			if rep.nex < len(rep.examples) {
				rep.examples[rep.nex] = Modter_Gap{col = pc.col, row = pc.row, ncol = hbx, nrow = hby, lo = f32(lo), hi = f32(hv), piece = pi, kind = pc.kind}
				rep.nex += 1
			}
		}
	}

	// boundary sampling: every internal cell edge, NS points along it.
	NS :: 8
	e := f32(0.0002)
	if !do_gapfill {
		return rep
	}
	for row in 0 ..< h {
		for col in 0 ..< w {
			pi := owner[row*w+col]
			if pi < 0 {
				continue
			}
			a := plan.pieces[pi]
			for d in 0 ..< 2 {
				dc := 1 if d == 0 else 0
				dr := 0 if d == 0 else 1
				nc, nr := col + dc, row + dr
				if nc >= w || nr >= h {
					continue
				}
				qi := owner[nr*w+nc]
				if qi < 0 || qi == pi {
					continue
				}
				b := plan.pieces[qi]
				rep.boundaries += 1
				for s in 0 ..< NS {
					u := (f32(s) + 0.5) / f32(NS)
					// sample on both sides of the shared edge
					ax := f32(col) + (u if dc == 1 else 0.5)
					ay := f32(row) + (u if dr == 1 else 0.5)
					bx := f32(nc) + (u if dc == 1 else 0.5)
					by := f32(nr) + (u if dr == 1 else 0.5)
					if dc == 1 {
						ax = f32(col) + 1 - e
						bx = f32(nc) + e
					} else {
						ay = f32(row) + 1 - e
						by = f32(nr) + e
					}
					if gap, lo, hi := modter_seam_sample(a, b, ax, ay, bx, by); gap {
						rep.gaps += 1
						rep.max_gap = max(rep.max_gap, hi - lo)
						if rep.nex < len(rep.examples) {
							rep.examples[rep.nex] = Modter_Gap{
								col = col,
								row = row,
								ncol = nc,
								nrow = nr,
								along = u,
								lo = lo,
								hi = hi,
								piece = pi,
								kind = a.kind,
							}
							rep.nex += 1
						}
					}
				}
			}
		}
	}
	// diagonal (corner-line) proof: the four cells meeting at a corner touch
	// along a vertical line only, so a gap between a diagonal pair is a slot
	// seen from the diagonal. Sealed iff the other two cells (or one of them)
	// span it, or the pair's own columns meet — the filler census reaches the
	// min over all eight ring cells, so this should never fire; it is here so
	// a change to that rule cannot silently open one.
	if !do_gapfill {
		return rep
	}
	for row in 0 ..< h - 1 {
		for col in 0 ..< w - 1 {
			pi := owner[row*w+col]
			if pi < 0 {
				continue
			}
			idxs := [4]int{
				row * w + col,
				row * w + col + 1,
				(row + 1) * w + col,
				(row + 1) * w + col + 1,
			}
			cols := [4]f32{f32(col) + 1 - e, f32(col + 1) + e, f32(col) + 1 - e, f32(col + 1) + e}
			rows := [4]f32{f32(row) + 1 - e, f32(row) + 1 - e, f32(row + 1) + e, f32(row + 1) + e}
			iv: [4][2]f32
			for k in 0 ..< 4 {
				qi := owner[idxs[k]]
				if qi < 0 {
					iv[k] = {0, 0}
					continue
				}
				q := plan.pieces[qi]
				top := f32(q.pbot)
				if t, has := modter_piece_top(q, cols[k], rows[k]); has {
					top = t
				}
				iv[k] = {modter_cell_bot(q), top}
			}
			// diagonal pairs: (col,row)&(col+1,row+1) and (col+1,row)&(col,row+1)
			for pair in 0 ..< 2 {
				a := pair * 3
				b := 3 - a
				if a == b {
					continue
				}
				lo, hi := iv[a][1], iv[b][0]
				if iv[b][1] < iv[a][0] {
					lo, hi = iv[b][1], iv[a][0]
				} else if lo >= hi - MT_SEAM_TOL {
					continue
				}
				if hi - lo <= MT_SEAM_TOL {
					continue
				}
				sealed := false
				for o in 0 ..< 4 {
					if o == a || o == b {
						continue
					}
					if iv[o][0] <= lo+MT_SEAM_TOL && iv[o][1] >= hi-MT_SEAM_TOL {
						sealed = true
					}
				}
				if !sealed {
					rep.diag_gaps += 1
				}
			}
		}
	}
	return rep
}
