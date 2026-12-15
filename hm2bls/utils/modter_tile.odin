package utils

import "core:math"
import "core:sync"

// ModTer "Full" tiler: ONE source of truth for the smooth modTer terrain.
//
// The design is documented in heightmap2bls/MODTER_TILING.md; this file is its
// implementation. In short:
//
//   * one heightmap pixel is always 4 studs (2 world units), at every
//     granularity, so the map's world size never depends on the brick size;
//   * the base cell is `gran` studs (4/8/16/32/64) and covers gran/4 pixels
//     per axis, so raising the granularity samples coarser and emits fewer,
//     bigger bricks — a pure LOD knob;
//   * the vertical quantum is FIXED at 10 plates (the 4x cube step), never the
//     coarse size's own step;
//   * heights are SURFACES: every piece hangs below its surface, the field is
//     grounded and lifted one base step, so no piece bottom goes below plate 0;
//   * the per-cell autotile (proven in game) picks ramp/wedge/corner kinds at
//     the base size, then aligned blocks of uniform flat area (and uniform
//     slope planes) are merged into the next brick size up, largest first.
//     Each cell is covered by exactly one top piece.
//
// The pipeline (emit), the live preview (mesh + estimate) and the flora
// estimate all consume this plan, so the three can never disagree.

// MODTER_QUANTUM is the fixed vertical quantum in plates: the 4x cube's step
// (= the smallest modter size), independent of the granularity.
MODTER_QUANTUM :: 10

// MODTER_GRAN_MIN / MAX bound the base cell size in studs.
MODTER_GRAN_MIN :: 4
MODTER_GRAN_MAX :: 64

// MODTER_MAX_SIZE is the largest brick the packs ship (64x).
MODTER_MAX_SIZE :: 64

// modter_gran_valid clamps a granularity to a shipped base cell size
// (4/8/16/32/64 studs). Unknown values fall back to 4 (finest).
modter_gran_valid :: proc(gran: int) -> int {
	for v in ModTer_Sizes {
		if gran == v {
			return gran
		}
	}
	return MODTER_GRAN_MIN
}

// modter_gran_scale is how many heightmap pixels one base cell spans per axis
// (4 studs per pixel, so 1 at gran 4 and 16 at gran 64).
modter_gran_scale :: proc(gran: int) -> int {
	return max(1, modter_gran_valid(gran) / 4)
}

// modter_gran_lift is the plate lift that keeps every piece bottom at or above
// plate 0: one base-size full cube. The lowest surface sits exactly one cube
// off the floor (the surface model inherited from the original Full build).
modter_gran_lift :: proc(gran: int) -> int {
	return modter_step(modter_gran_valid(gran))
}

// modter_step_px is the world pitch of one cell in the grid a granularity
// produces: half the base brick's stud footprint (bricks tile edge to edge).
modter_step_px :: proc(gran: int) -> f32 {
	return f32(modter_gran_valid(gran)) * 0.5
}

// ---------------------------------------------------------------------------
// plan
// ---------------------------------------------------------------------------

// Modter_Piece is one emitted top piece plus the backing bricks it needs.
// `col/row` is the cell origin (always aligned to `span`), `size/span` the
// brick footprint, `pbot` the bottom plate of the top piece itself (fillers
// stack below it).
Modter_Piece :: struct {
	col:     int,
	row:     int,
	span:    int, // cells per axis
	size:    int, // studs per axis = span * gran
	kind:    u8, // MT_CUBE / MT_RAMP / MT_WEDGE / MT_CORNER
	class:   int, // MT_HQ1 .. MT_HSTEEP
	variant: u8, // MT_CA .. MT_CD when kind == MT_CORNER
	angle:   int,
	rise:    int, // plates the piece itself is tall
	pbot:    int, // bottom plate of the piece (= surface - rise)
	fillers: int, // full-step filler cubes below the piece
	fill_last: int, // class of ONE partial filler cube under those (MT_HQ1.., -1 = none)
	backing: bool, // one cube behind an open-bottom piece (wedge / CA)
	color:   u8, // colorset index
}

// Modter_Plan is the tiler's whole output. `heights`/`colours`/`kind` are
// per-cell (w x h) and owned; `pieces` covers every cell exactly once.
Modter_Plan :: struct {
	gran:    int,
	q:       int,
	w:       int,
	h:       int,
	heights: []int, // surface plates per cell (already grounded + lifted)
	colours: []u8,
	kind:    []u8, // per-cell top kind (flora slope mask)
	pieces:  []Modter_Piece,
	bricks:  int, // exact emitted brick count (tops + fillers + backing + cave)
	// Optional cave/arch shell bricks (utils/caves.odin). Empty/nil when no
	// cave ops were supplied, so the classic Full output is byte-identical.
	cave_bricks: []Cave_Brick,
	sizes:   [5]int,
	defs:    [5]ModTer_Pieces,
	ndefs:   int,
}

modter_plan_destroy :: proc(p: ^Modter_Plan) {
	if p.heights != nil {
		delete(p.heights)
	}
	if p.colours != nil {
		delete(p.colours)
	}
	if p.kind != nil {
		delete(p.kind)
	}
	if p.pieces != nil {
		delete(p.pieces)
	}
	if p.cave_bricks != nil {
		delete(p.cave_bricks)
	}
	p^ = {}
}

// modter_plan_def resolves the BrickDef (uiName + shape) of one piece, caching
// the per-size piece tables in the plan (at most five sizes exist).
modter_plan_def :: proc(p: ^Modter_Plan, piece: Modter_Piece) -> BrickDef {
	slot := -1
	for i in 0 ..< p.ndefs {
		if p.sizes[i] == piece.size {
			slot = i
			break
		}
	}
	if slot < 0 {
		if p.ndefs >= 5 {
			return {}
		}
		slot = p.ndefs
		p.sizes[slot] = piece.size
		p.defs[slot] = modter_pieces(piece.size)
		modter_pieces_corners(piece.size, &p.defs[slot])
		p.ndefs += 1
	}
	pieces := &p.defs[slot]
	switch piece.kind {
	case MT_RAMP:
		return pieces.ramp[piece.class]
	case MT_WEDGE:
		return pieces.wedge[piece.class]
	case MT_CORNER:
		return pieces.corners[piece.variant][piece.class]
	}
	return pieces.cube[piece.class]
}

// ---------------------------------------------------------------------------
// source-grid reduction (pixels -> cells)
// ---------------------------------------------------------------------------

// modter_reduce_heights box-averages a pixel height field (plates, f32) into a
// cw x ch cell grid. The exact mean (not a resampling kernel) keeps the
// terrain's volume and makes coarse LODs a true downsample of the fine one.
// Cell edges beyond the image are clipped, so no pixel is dropped when the
// image is not a multiple of `scale`.
modter_reduce_heights :: proc(
	px: []f32,
	w, h, cw, ch, scale: int,
	allocator := context.allocator,
) -> []f32 {
	out := make([]f32, cw * ch, allocator)
	sc := max(scale, 1)
	for row in 0 ..< ch {
		y0 := row * sc
		y1 := min(y0 + sc, h)
		if y0 >= h {
			break
		}
		for col in 0 ..< cw {
			x0 := col * sc
			x1 := min(x0 + sc, w)
			if x0 >= w {
				break
			}
			sum := 0.0
			n := 0
			for yy in y0 ..< y1 {
				base := yy * w
				for xx in x0 ..< x1 {
					sum += f64(px[base+xx])
					n += 1
				}
			}
			out[row*cw+col] = f32(sum / f64(max(n, 1)))
		}
	}
	return out
}

// modter_reduce_colours picks one colorset index per cell: the mode of the
// cell's pixels, with the centre pixel winning ties (deterministic, and it
// degrades to plain centre sampling at gran 4 where a cell is one pixel).
modter_reduce_colours :: proc(
	px: []u8,
	w, h, cw, ch, scale: int,
	allocator := context.allocator,
) -> []u8 {
	out := make([]u8, cw * ch, allocator)
	sc := max(scale, 1)
	counts: [64]int
	for row in 0 ..< ch {
		y0 := row * sc
		y1 := min(y0 + sc, h)
		if y0 >= h {
			break
		}
		for col in 0 ..< cw {
			x0 := col * sc
			x1 := min(x0 + sc, w)
			if x0 >= w {
				break
			}
			for i in 0 ..< 64 {
				counts[i] = 0
			}
			cx := min(x0 + sc / 2, w - 1)
			cy := min(y0 + sc / 2, h - 1)
			best := int(px[cy*w+cx])
			for yy in y0 ..< y1 {
				base := yy * w
				for xx in x0 ..< x1 {
					v := int(px[base+xx])
					if v < 64 {
						counts[v] += 1
					}
				}
			}
			bestn := counts[best]
			for i in 0 ..< 64 {
				if counts[i] > bestn {
					bestn = counts[i]
					best = i
				}
			}
			out[row*cw+col] = u8(best)
		}
	}
	return out
}

// ---------------------------------------------------------------------------
// height preparation
// ---------------------------------------------------------------------------

// MODTER_SMOOTH_MAX bounds the Full smoothing control (GUI slider / CLI
// --smooth / Settings). Each pass is one full 3x3 box average over the cell
// grid, so a handful of passes already softens a coarse LOD noticeably.
MODTER_SMOOTH_MAX :: 20

// modter_smooth_valid clamps a smoothing pass count into the supported range.
modter_smooth_valid :: proc(passes: int) -> int {
	return clamp(passes, 0, MODTER_SMOOTH_MAX)
}

// modter_smooth_heights runs `passes` 3x3 box-average passes over a cell
// height field in place. Deterministic (fixed traversal, tmp buffer) and
// edge-safe: out-of-bounds neighbours are skipped, so the map border keeps
// its own height instead of being dragged toward an imaginary void. One pass
// maps each cell to the mean of up to nine cells (3x3, 2x3 at an edge, 2x2 in
// a corner). The scratch buffer is heap-owned regardless of what allocator
// the field came from: `delete` always frees through the default allocator,
// so pairing it with a temp-allocated field crashed (preview parity harness,
// first non-zero pass).
modter_smooth_heights :: proc(hf: []f32, w, h, passes: int, cancel: ^bool = nil) {
	if passes <= 0 || w <= 0 || h <= 0 || len(hf) != w * h {
		return
	}
	tmp := make([]f32, w * h)
	defer delete(tmp)
	for _ in 0 ..< passes {
		for row in 0 ..< h {
			if cancel != nil && row % 64 == 0 && sync.atomic_load(cancel) {
				return
			}
			y0 := max(0, row - 1)
			y1 := min(h - 1, row + 1)
			for col in 0 ..< w {
				x0 := max(0, col - 1)
				x1 := min(w - 1, col + 1)
				sum := 0.0
				for yy in y0 ..= y1 {
					base := yy * w
					for xx in x0 ..= x1 {
						sum += f64(hf[base+xx])
					}
				}
				n := (y1 - y0 + 1) * (x1 - x0 + 1)
				tmp[row*w+col] = f32(sum / f64(n))
			}
		}
		copy(hf, tmp)
	}
}

// modter_prepare_heights turns a reduced cell grid (plates, f32) into the
// tiler's integer surface grid: optional max_z rescale, optional smoothing,
// quantize to the fixed MODTER_QUANTUM, ground to 0, then lift one base full
// cube so every piece bottom stays at or above plate 0.
//
// Smoothing runs on the CONTINUOUS field: after the rescale, before the
// quantization. That is the only order where the plate-0 invariant survives
// any pass count — an average can lower the minimum, and `ground` below
// re-establishes plate 0 from whatever the smoothed field's minimum is,
// before the one-cube lift is added. Smoothing after quantization would also
// let the average fight the 10-plate grid (each pass re-rounds to a step, so
// the result depends on the rounding direction rather than the terrain).
modter_prepare_heights :: proc(
	hf: []f32,
	w, h: int,
	max_z: int,
	gran: int,
	smooth: int = 0,
	allocator := context.allocator,
	cancel: ^bool = nil,
) -> []int {
	if max_z > 0 {
		resize_z_f32(hf, max_z)
	}
	modter_smooth_heights(hf, w, h, modter_smooth_valid(smooth), cancel)
	if cancel != nil && sync.atomic_load(cancel) {
		return nil
	}
	clamp_step_f32(hf, f32(MODTER_QUANTUM))
	ground_heights_f32(hf)
	lift := f32(modter_gran_lift(gran))
	out := make([]int, len(hf), allocator)
	for v, i in hf {
		out[i] = int(math.round(f64(v + lift)))
	}
	return out
}

// ---------------------------------------------------------------------------
// base-size piece selection (moved here from pipeline.odin so preview and
// flora see the exact same answer)
// ---------------------------------------------------------------------------

// modter_base_kinds runs the per-cell autotile at the base size: candidate
// selection (modter_full_topkinds: flat cubes, ramps, CB pits, CC/wedge convex
// corners, CA pockets) followed by the two refines that were verified in game
// — ramp landing/flank compatibility and open-face chain breaking.
modter_base_kinds :: proc(
	heights: []int, w, h, size: int,
	kind: []u8, cls: []int, angle: []int, variant: []u8,
	pieces: ^ModTer_Pieces,
	cancel: ^bool = nil,
) {
	step := modter_step(size)
	unit := modter_unit(size)
	at :: proc(hs: []int, w, h, col, row: int) -> (v: int, ok: bool) {
		return modter_grid_at(hs, w, h, col, row)
	}
	flat_class_of :: proc(sz, step, unit, hv: int) -> int {
		return modter_flat_class_of(sz, step, unit, hv)
	}

	// --- pass 2: ramp landing + flank toe seal. A ramp's toe edge has zero
	// area, so what matters at the landing is that the neighbour's SOLID
	// reaches the toe plane there — not what kind of piece it is. The test is
	// therefore the neighbour's boundary reach (modter_edge_reach: a cube
	// reaches its surface, a ramp only its toe, corners their bottom); the
	// older kind test (cube / CornerB / identical ramp) turned every ramp that
	// lands on a perpendicular ramp or a corner into a cube, which is a large
	// part of the "cube steps on slopes" read. A landing that does not reach
	// the toe is not a hole in itself — the filler ladder below the ramp
	// reaches the neighbour's body (same reach rule) — but it costs fillers and
	// reads as a step, so the cell becomes a flat cube instead.
	for row in 0 ..< h {
		if modter_tile_cancelled(cancel, row) {
			return
		}
		for col in 0 ..< w {
			idx := row * w + col
			if kind[idx] != MT_RAMP {
				continue
			}
			hv := heights[idx]
			a := angle[idx]
			rise := pieces.ramp[cls[idx]].shape_z
			toe := hv - rise
			ldx, ldy := modter_ramp_dir(a)
			landing_ok := false
			if nv, lok := at(heights, w, h, col+ldx, row+ldy); lok {
				lidx := (row+ldy)*w + (col+ldx)
				nrise := modter_corner_rise(size, cls[lidx])
				np := Modter_Piece{
					col   = col + ldx,
					row   = row + ldy,
					span  = 1,
					size  = size,
					kind  = kind[lidx],
					class = cls[lidx],
					variant = variant[lidx],
					angle = angle[lidx],
					rise  = nrise,
					pbot  = nv - nrise,
				}
				landing_ok = modter_edge_reach(np, -ldx, -ldy) >= toe
			}
			flank_ok := true
			s1x, s1y, s2x, s2y: int
			if ldx != 0 {
				s1x, s1y = col, row - 1
				s2x, s2y = col, row + 1
			} else {
				s1x, s1y = col - 1, row
				s2x, s2y = col + 1, row
			}
			// A ramp is a CLOSED solid over its whole footprint: its bottom
			// is a full quad at `toe`, its flank faces are triangles from
			// toe..top, and its W (toe) edge has zero area. So the only
			// condition the flank ring must satisfy is that the neighbour's
			// own top is at or above our toe — then no slit can open under
			// the flank (the neighbour's body reaches the ramp's bottom
			// plane), and a flank face that is left visible is a normal
			// slope side, not a hole. The previous revision ALSO demanded
			// the flank neighbour be a flat top (cube/CB) or an identical
			// ramp, which turned ~1000 slope cells into full cubes on a
			// smoothed map: a ramp beside a perpendicular ramp or a corner
			// is sealed and reads as slope, so only the height test stays.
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
			}
			if !landing_ok || !flank_ok {
				kind[idx] = MT_CUBE
				cls[idx] = flat_class_of(size, step, unit, hv)
				angle[idx] = 0
			}
		}
	}

	// --- pass 3: open-face chain breaking (CA + wedges). Open sides are W/S
	// at angle 0, rotated clockwise; a facing opening continues the chain, so
	// facing CA/wedge pairs downgrade to cubes. Single pass, any order.
	rot_cw :: proc(x, y: int) -> (int, int) {
		return y, -x
	}
	open_sides :: proc(a: int, s1x, s1y, s2x, s2y: ^int) {
		ax, ay := -1, 0
		bx, by := 0, -1
		for _ in 0 ..< a {
			ax, ay = rot_cw(ax, ay)
			bx, by = rot_cw(bx, by)
		}
		s1x^, s1y^ = ax, ay
		s2x^, s2y^ = bx, by
	}
	faces_open :: proc(k: u8, var: u8, a, dx, dy: int) -> bool {
		if (k == MT_CORNER && var == MT_CA) || k == MT_WEDGE {
			s1x, s1y, s2x, s2y := 0, 0, 0, 0
			open_sides(a, &s1x, &s1y, &s2x, &s2y)
			return (dx == s1x && dy == s1y) || (dx == s2x && dy == s2y)
		}
		return false
	}
	for row in 0 ..< h {
		if modter_tile_cancelled(cancel, row) {
			return
		}
		for col in 0 ..< w {
			idx := row * w + col
			k := kind[idx]
			is_ca := k == MT_CORNER && variant[idx] == MT_CA
			if !is_ca && k != MT_WEDGE {
				continue
			}
			s1x, s1y, s2x, s2y := 0, 0, 0, 0
			open_sides(angle[idx], &s1x, &s1y, &s2x, &s2y)
			sides := [2][2]int{{s1x, s1y}, {s2x, s2y}}
			bad := false
			for s in sides {
				nc, nr := col + s[0], row + s[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				nidx := nr*w + nc
				if faces_open(kind[nidx], variant[nidx], angle[nidx], -s[0], -s[1]) {
					bad = true
					break
				}
			}
			if bad {
				hv := heights[idx]
				kind[idx] = MT_CUBE
				cls[idx] = flat_class_of(size, step, unit, hv)
				angle[idx] = 0
			}
		}
	}
}

// ---------------------------------------------------------------------------
// the tiler
// ---------------------------------------------------------------------------

// modter_tile_cancelled polls an optional cooperative cancel flag from inside
// the tiler's row loops (every MODTER_CANCEL_ROWS rows, so the branch costs
// nothing per brick and an abort lands within milliseconds). Nil never
// cancels, so CLI runs, tests and the census are unaffected.
MODTER_CANCEL_ROWS :: 16

modter_tile_cancelled :: proc(cancel: ^bool, row: int) -> bool {
	if cancel == nil || row % MODTER_CANCEL_ROWS != 0 {
		return false
	}
	return sync.atomic_load(cancel)
}

// modter_tile builds the whole plan from a prepared surface grid (see
// modter_prepare_heights) and a per-cell colorset index. `do_gapfill` enables
// the filler bricks that seal steep drops; without it every piece is a single
// brick (matching the classic presets' gapfill toggle).
//
// `cancel` is the GUI's cooperative abort (nil = run to completion): the
// tiler polls it every MODTER_CANCEL_ROWS rows in its heavy loops and returns
// `cancelled = true` with a partial plan, which the caller destroys. Without
// it, one long tiling call made Cancel look dead on big maps.
//
// Determinism: every pass walks the grid in row-major order and the merge sizes
// descend, so the same inputs always give the same bricks in the same order.
// The plan (and everything it owns) lives on the heap allocator: callers hand
// the plan's arrays around and free them with `delete`, which must match the
// allocator they were made with.
modter_tile :: proc(
	heights_in: []int,
	colours_in: []u8,
	w, h, gran: int,
	do_gapfill: bool,
	cancel: ^bool = nil,
	no_fill_mask: []u8 = nil,
) -> (
	plan: Modter_Plan,
	cancelled: bool,
) {
	g := modter_gran_valid(gran)
	plan = Modter_Plan{gran = g, q = MODTER_QUANTUM, w = w, h = h}
	if w <= 0 || h <= 0 || len(heights_in) != w * h || len(colours_in) != w * h {
		return plan, false
	}
	plan.heights = make([]int, w * h)
	copy(plan.heights, heights_in)
	plan.colours = make([]u8, w * h)
	copy(plan.colours, colours_in)
	plan.kind = make([]u8, w * h)
	heights := plan.heights
	colours := plan.colours
	kind := plan.kind

	// Internal scratch lives on the context allocator so its defers match.
	cls := make([]int, w * h)
	defer delete(cls)
	angle := make([]int, w * h)
	defer delete(angle)
	variant := make([]u8, w * h)
	defer delete(variant)

	// --- pass 1-3: base-size per-cell autotile.
	base := modter_pieces(g)
	modter_pieces_corners(g, &base)
	k1, c1, a1, v1 := modter_full_topkinds(heights, w, h, g, &base, cancel = cancel)
	copy(cls, c1)
	copy(angle, a1)
	copy(variant, v1)
	copy(kind, k1)
	delete(k1)
	delete(c1)
	delete(a1)
	delete(v1)
	// The candidate pass stops early on cancel; the shared flag (not a
	// result field) is what both sides read, so one poll covers it.
	if modter_tile_cancelled(cancel, 0) {
		return plan, true
	}
	modter_base_kinds(heights, w, h, g, kind, cls, angle, variant, &base, cancel)
	if modter_tile_cancelled(cancel, 0) {
		return plan, true
	}

	// --- merge setup: sizes above the base (2x, 4x, 8x, 16x the base cell),
	// capped at 64 studs. k is the span in cells.
	owner := make([]int, w * h) // piece index + 1, 0 = unclaimed
	defer delete(owner)
	for i in 0 ..< len(owner) {
		owner[i] = 0
	}
	// Growable: one piece per cell at worst, but reserve only a modest
	// amount so a 1M-cell map does not allocate a 70 MB scratch buffer.
	pieces := make([dynamic]Modter_Piece, 0, min(w*h, 4096))
	defer delete(pieces) // also covers the cancel returns below

	base_flat_class :: proc(size, hv: int) -> (cls: int, rise: int) {
		c := modter_flat_class_of(size, modter_step(size), modter_unit(size), hv)
		return c, modter_corner_rise(size, c)
	}

	// claim_piece records a piece and marks its footprint.
	claim :: proc(
		pieces: ^[dynamic]Modter_Piece,
		owner: []int,
		w: int,
		pc_in: Modter_Piece,
	) {
		pc := pc_in
		pc.fill_last = -1 // no partial filler until the census says otherwise
		idx := len(pieces)
		for dr in 0 ..< pc.span {
			for dc in 0 ..< pc.span {
				owner[(pc.row+dr)*w+(pc.col+dc)] = idx + 1
			}
		}
		append(pieces, pc)
	}

	// --- pass 4: merge uniform FLAT blocks, largest size first. A block of
	// k x k cells with one surface level and one colour becomes one cube of
	// size k*gran with the block-size remainder class (so its bottom stays on
	// that size's step grid and no filler can step below plate 0).
	for k := 16; k >= 2; k >>= 1 {
		size := k * g
		if size > MODTER_MAX_SIZE {
			continue
		}
		for row := 0; row + k <= h; row += k {
			if modter_tile_cancelled(cancel, row) {
				return plan, true
			}
			for col := 0; col + k <= w; col += k {
				hv := heights[row*w+col]
				ci := colours[row*w+col]
				uniform := true
				for dr in 0 ..< k {
					if !uniform {
						break
					}
					for dc in 0 ..< k {
						i := (row+dr)*w + (col+dc)
						if owner[i] != 0 || kind[i] != MT_CUBE ||
							heights[i] != hv || colours[i] != ci ||
							(no_fill_mask != nil && no_fill_mask[i] != 0) {
							uniform = false
							break
						}
					}
				}
				if !uniform {
					continue
				}
				c, rise := base_flat_class(size, hv)
				if rise > hv {
					continue // piece bottom would go below plate 0
				}
				claim(&pieces, owner, w, Modter_Piece{
					col = col,
					row = row,
					span = k,
					size = size,
					kind = MT_CUBE,
					class = c,
					angle = 0,
					rise = rise,
					pbot = hv - rise,
					color = ci,
				})
			}
		}
	}

	// --- pass 5: merge uniform SLOPE planes. A k x k block of unclaimed cells
	// whose surface is one axis-aligned plane (heights[i] == heights[first] -
	// drop*u, a constant `drop` per cell) becomes one ramp of size k*gran,
	// when that size ships a class whose rise equals the block's total drop
	// k*drop. The fit is by HEIGHTS, so it merges both cells the base pass
	// already turned into ramps and cube cells whose base-size drop has no
	// class at the base size: at gran 4 a 20-plate drop is a 4x "no class"
	// cube, while a 2-cell block of it is an 8x Ramp Steep (rise 40) — the
	// steep hillside read that used to be cube stair-steps. A mixed block
	// (cube and ramp cells on one plane) merges too; a block with any corner
	// or wedge cell keeps the base pieces.
	// The landing ring must sit at or above the toe plane: a lower landing
	// would open a slit under the toe edge; the flank ring must reach the toe
	// as well (the ramp's flank faces span toe..top).
	//
	// fit_plane derives the fall direction and the per-cell drop from the k x k
	// block itself, accepting a direction only when every cell is exactly on
	// that plane with a strictly positive drop. A non-planar block (a real
	// corner, a ridge, lateral noise) is rejected, so the emitted ramp's
	// surface is the block's surface by construction.
	fit_plane :: proc(heights: []int, w, k, col, row: int) -> (a, drop: int, ok: bool) {
		h0 := heights[row*w+col]
		for dir in 0 ..< 4 {
			dx, dy := modter_ramp_dir(dir)
			d, found, valid := 0, false, true
			for dr in 0 ..< k {
				if !valid {
					break
				}
				for dc in 0 ..< k {
					u := dr*dy + dc*dx
					if u == 0 {
						continue
					}
					diff := h0 - heights[(row+dr)*w+(col+dc)]
					if diff % u != 0 {
						valid = false
						break
					}
					di := diff / u
					if found {
						if di != d {
							valid = false
							break
						}
					} else {
						d, found = di, true
					}
				}
			}
			if valid && found && d > 0 {
				return dir, d, true
			}
		}
		return 0, 0, false
	}
	for k := 16; k >= 2; k >>= 1 {
		size := k * g
		if size > MODTER_MAX_SIZE {
			continue
		}
		for row := 0; row + k <= h; row += k {
			if modter_tile_cancelled(cancel, row) {
				return plan, true
			}
			for col := 0; col + k <= w; col += k {
				first := row*w + col
				if owner[first] != 0 {
					continue
				}
				if kind[first] != MT_RAMP && kind[first] != MT_CUBE {
					continue
				}
				a, drop, plane_ok := fit_plane(heights, w, k, col, row)
				if !plane_ok {
					continue
				}
				dx, dy := modter_ramp_dir(a)
				// Every cell must be unclaimed, a cube or ramp, the same
				// colour, and on the plane. The height test is the fit's,
				// restated here so a later pass cannot desync it.
				ok := true
				for dr in 0 ..< k {
					if !ok {
						break
					}
					for dc in 0 ..< k {
						i := (row+dr)*w + (col+dc)
						if owner[i] != 0 || colours[i] != colours[first] ||
							(kind[i] != MT_RAMP && kind[i] != MT_CUBE) ||
							(no_fill_mask != nil && no_fill_mask[i] != 0) {
							ok = false
							break
						}
						u := dr*dy + dc*dx // progress downhill
						if heights[i] != heights[first] - drop*u {
							ok = false
							break
						}
					}
				}
				if !ok {
					continue
				}
				// The block's high edge is its highest surface (the piece's
				// top). With the fall direction pointing negative the first
				// (u == 0) cell is the LOWEST, so derive hmax from the range.
				rise_k := k * drop
				min_u := 0 if (dx > 0 || dy > 0) else -(k - 1)
				hmax := heights[first] - drop*min_u
				c := modter_class_for_units(size, rise_k / modter_unit(size))
				if c < 0 || modter_corner_rise(size, c) != rise_k {
					continue
				}
				toe := hmax - rise_k
				if toe < 0 {
					continue // piece bottom would go below plate 0
				}
				// Landing ring (the k cells just downhill) must sit exactly on
				// the toe plane. `heights[]` holds a cell's surface at its
				// uphill edge, so a merged block of k cells only fixes the
				// plane at its own k reference points; the toe is the plane's
				// k-th step, one cell further. If the terrain does not continue
				// that step (the landing is higher), the piece would bottom out
				// BELOW the neighbouring surface — a groove with the brick's
				// underside showing (the reported "base too low, top lines up"
				// steep ramp). Reject the merge there; the base pieces, whose
				// rise is the exact one-cell drop, handle it. A landing lower
				// than the toe is a second over-dip in the other direction and
				// is rejected by the same test.
				land_ok := true
				for t in 0 ..< k {
					nc := col + t
					nr := row + t
					if dx != 0 {
						nc = col + (k if dx > 0 else -1)
						nr = row + t
					} else {
						nr = row + (k if dy > 0 else -1)
						nc = col + t
					}
					if nc < 0 || nc >= w || nr < 0 || nr >= h ||
						heights[nr*w+nc] != toe {
						land_ok = false
						break
					}
				}
				// Flank rings (both perpendicular sides) must reach the toe
				// as well: the ramp's flank faces span toe..top.
				if land_ok {
					for t in 0 ..< k {
						for s in 0 ..< 2 {
							nc, nr: int
							if dx != 0 {
								nc = col + t
								nr = row + (-1 if s == 0 else k)
							} else {
								nr = row + t
								nc = col + (-1 if s == 0 else k)
							}
							if nc < 0 || nc >= w || nr < 0 || nr >= h ||
								heights[nr*w+nc] < toe {
								land_ok = false
								break
							}
						}
						if !land_ok {
							break
						}
					}
				}
				if !land_ok {
					continue
				}
				claim(&pieces, owner, w, Modter_Piece{
					col = col,
					row = row,
					span = k,
					size = size,
					kind = MT_RAMP,
					class = c,
					angle = a,
					rise = rise_k,
					pbot = toe,
					color = colours[first],
				})
				// The whole block is sloped now: keep the per-cell kind (the
				// flora slope mask) truthful for cells that came in as cubes.
				for dr in 0 ..< k {
					for dc in 0 ..< k {
						kind[(row+dr)*w+(col+dc)] = MT_RAMP
					}
				}
			}
		}
	}

	// --- pass 5b (removed): the 2x2 diagonal plane used to merge into one
	// size-2*gran corner. It read as a lump: on a gran-4 map a 10-plate/cell
	// diagonal became an 8x brick one full size above the terrain's own cell,
	// three of them sitting next to 4x chamfers (the "oversized CornerB"
	// report). The per-cell CornerB trigger (modter_full_topkinds) now covers
	// every diagonal pattern at the base size, so the plane is expressed by
	// 1x1 pieces: same surface, four bricks instead of one, and the piece size
	// matches the map's granularity. Nothing else depended on the merge: the
	// cells stay unclaimed and pass 6 emits them at the base size.

	// --- pass 6: every still-unclaimed cell keeps its base-size piece.
	for row in 0 ..< h {
		if modter_tile_cancelled(cancel, row) {
			return plan, true
		}
		for col in 0 ..< w {
			idx := row*w + col
			if owner[idx] != 0 {
				continue
			}
			rise := modter_corner_rise(g, cls[idx])
			claim(&pieces, owner, w, Modter_Piece{
				col = col,
				row = row,
				span = 1,
				size = g,
				kind = kind[idx],
				class = cls[idx],
				variant = variant[idx],
				angle = angle[idx],
				rise = rise,
				pbot = heights[idx] - rise,
				color = colours[idx],
			})
		}
	}

	// --- pass 6.5: open-bottom support check. A wedge or a CornerA has only
	// half a bottom (and nothing at all under its slope), so it needs one
	// solid step directly UNDER the piece: pass 7 emits a backing cube in
	// [pbot-step, pbot). That is only legal while pbot >= step (nothing may
	// sit below plate 0), so an open-bottom piece that sits lower is
	// downgraded to a closed flat cube instead — a cube needs no backing and
	// can never overlap anything. Base pieces take their rise from a
	// neighbour's drop, so pbot IS that neighbour's surface and the one-cube
	// lift keeps it >= step: the guard is not reachable today, but it makes
	// the invariant local instead of a property of the trigger set, and it
	// runs before the filler census so neighbours see the final kinds.
	for &pc in pieces {
		open_bottom := pc.kind == MT_WEDGE ||
			(pc.kind == MT_CORNER && pc.variant == MT_CA)
		if !open_bottom || pc.pbot >= modter_step(pc.size) {
			continue
		}
		top := pc.pbot + pc.rise // the surface the piece tops out at
		c, rise := base_flat_class(pc.size, top)
		pc.kind = MT_CUBE
		pc.variant = 0
		pc.angle = 0
		pc.class = c
		pc.rise = rise
		pc.pbot = top - rise
	}

	// --- the ring reach a piece has to seal against: the LOWEST body height
	// around its footprint (modter_edge_reach of each ring neighbour, the
	// shallower of the two axes on a corner contact). Only that height matters:
	// the neighbour's nominal surface says nothing about what its body covers at
	// the shared edge, which is where a slot would show.
	ring_reach :: proc(
		pieces: []Modter_Piece,
		owner: []int,
		w, h, pi: int,
	) -> int {
		pc := pieces[pi]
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
				if qi == 0 || qi - 1 == pi {
					continue
				}
				q := pieces[qi-1]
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
		return nh
	}

	// --- pass 7: filler + backing census. Each piece's ladder must reach below
	// every neighbour it shares an edge with, or the two columns leave a slot at
	// the boundary that you can see into — the exposed underside / red backface
	// reported on steep slopes. The height that matters is the neighbour's BODY
	// at the shared edge (modter_edge_reach), never its nominal surface: on a
	// slope the neighbour is a ramp or a corner whose body at that edge sits a
	// whole rise below its surface, so sealing to the surface alone stopped the
	// fillers short (the round-2 relaxation made ramps common enough for this to
	// show). The rule from the original Full gapfill — corners count as their
	// bottom — is subsumed: every corner's reach IS its bottom except CornerB's
	// two full sides.
	bricks := 0
	for pi in 0 ..< len(pieces) {
		if pi % 4096 == 0 && modter_tile_cancelled(cancel, 0) {
			return plan, true
		}
		pc := &pieces[pi]
		step := modter_step(pc.size)
		masked := no_fill_mask != nil && pc.span == 1 &&
			pc.col >= 0 && pc.col < w && pc.row >= 0 && pc.row < h &&
			no_fill_mask[pc.row*w+pc.col] != 0
		if do_gapfill && !masked {
			nh := ring_reach(pieces[:], owner, w, h, pi)
			if f, last, ok := modter_fill_ladder(pc.size, pc.pbot, nh); ok {
				pc.fillers = f
				pc.fill_last = last
			}
		}
		// Open-bottom pieces (wedges, CA tips) need solid behind them. A
		// filler above already provides it; otherwise emit one cube in the
		// step directly below the piece, covering the open half of its
		// bottom. Pass 6.5 guarantees pbot >= step for every such piece, so
		// the backing never steps below plate 0; the guard restates the rule
		// (and would drop the backing rather than break it).
		if pc.fillers == 0 && pc.fill_last < 0 && (pc.kind == MT_WEDGE ||
			(pc.kind == MT_CORNER && pc.variant == MT_CA)) {
			if pc.pbot >= step {
				pc.backing = true
			}
		}
		bricks += 1 + pc.fillers
		if pc.fill_last >= 0 {
			bricks += 1
		}
		if pc.backing {
			bricks += 1
		}
	}

	plan.pieces = make([]Modter_Piece, len(pieces))
	copy(plan.pieces, pieces[:])
	plan.bricks = bricks
	return plan, false
}

// modter_plan_sloped fills `dst` (len w*h) with true where the cell is not a
// flat cube — the flora scatter's slope mask.
modter_plan_sloped :: proc(plan: ^Modter_Plan, dst: []bool) {
	n := min(len(dst), len(plan.kind))
	for i in 0 ..< n {
		dst[i] = plan.kind[i] != MT_CUBE
	}
}
