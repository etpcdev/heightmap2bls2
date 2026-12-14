package utils

import "core:math"

// 3D cave / tunnel / arch authoring for ModTer Full.
//
// Everything here is pure and deterministic. Ops are authored in normalised
// map coordinates (0..1) so they survive target resizing and granularity
// changes; the pipeline rasterises them into a cell-aligned 3D void volume
// (base cell x base cell x 10-plate layers), optionally cuts portal surface
// heights, mirrors both with the terrain, and finally builds a closed ModTer
// brick shell around every carved void:
//
//   * floor slab under each void column (one ModTer class cube),
//   * solid ceiling/roof from the desired ceiling up to the terrain piece's
//     own bottom (full base-size cubes), so the roof seals against the
//     existing Full terrain shell and can never overlap it,
//   * one-cell-thick solid walls in adjacent non-void cells from the floor
//     slab's bottom up to that cell's terrain bottom,
//   * optional arch-ring columns anchored on portal-cleared ground.
//
// The acceptance proofs (walkable path, solid ceiling, no floating cave
// bricks, no overlaps/duplicates, determinism) live in cave_check below and
// are driven by `hm2bls-cli cavecheck`.

// Cave vertical quantum (plates). Matches the ModTer Full fixed quantum.
CAVE_QUANT :: MODTER_QUANTUM

// Minimum clear height (plates) considered walkable in the proof.
// 20 plates = 4 world units = 8 studs, comfortably over a Blockland avatar.
CAVE_HEADROOM :: 20

// Ring thickness in base cells for an Arch_Ring op.
CAVE_RING_THICK :: 1.0

Cave_Op_Kind :: enum {
	Tunnel, // capsule/path void [floor,ceil) with optional arched ceiling
	Portal, // lower the terrain surface to floor inside radius (open mouth)
	Arch_Ring, // annulus of solid ModTer columns on portal-cleared ground
}

// Cave_Op is one authored primitive. x0/y0/x1/y1 are normalised cell-centre
// coordinates in [0,1] (source image orientation). radius is in studs (one
// image pixel = 4 studs in Full); floor/ceil are plates.
Cave_Op :: struct {
	kind:   Cave_Op_Kind,
	x0:     f32,
	y0:     f32,
	x1:     f32,
	y1:     f32,
	radius: f32, // studs
	floor:  int, // plates (quantised down to 10 and clamped to the Full lift)
	ceil:   int, // plates (quantised up to 10)
	arch:   bool, // Tunnel: arched (stepped) cross-section
}

// Cave_Brick is one emitted cave shell brick. The footprint is always the
// base cell (span 1); the shape is a regular ModTer piece resolved through
// modter_plan_def. `bottom` is the bottom plate and `rise` the piece height.
Cave_Brick :: struct {
	col:     int,
	row:     int,
	size:    int, // studs = full granularity
	bottom:  int, // plates
	rise:    int, // plates
	class:   int, // MT_HQ1 .. MT_HFULL
	kind:    u8, // MT_CUBE (future piece kinds)
	variant: u8, // MT_CA .. MT_CD when kind == MT_CORNER
	angle:   int,
	color:   u8,
}

// Cave_Volume is the rasterised 3D occupancy for one Full cell grid.
//
// void bits: per cell, one bit per 10-plate layer (layer-major inside the
// cell's bitset word run). portal[cell] >= 0 means the terrain surface is
// cut down to that plate height (open portal/mouth or ring clearing).
// ring_lo/ring_hi >= 0 mark solid arch-ring columns [ring_lo, ring_hi).
Cave_Volume :: struct {
	w, h:    int,
	layers:  int,
	words:   int, // u64 words per cell
	bits:    []u64,
	portal:  []int,
	ring_lo: []int,
	ring_hi: []int,
}

cave_volume_destroy :: proc(v: ^Cave_Volume) {
	if v.bits != nil {
		delete(v.bits)
	}
	if v.portal != nil {
		delete(v.portal)
	}
	if v.ring_lo != nil {
		delete(v.ring_lo)
	}
	if v.ring_hi != nil {
		delete(v.ring_hi)
	}
	v^ = {}
}

cave_volume_empty :: proc(v: ^Cave_Volume) -> bool {
	if v == nil || v.w <= 0 || v.h <= 0 || len(v.portal) != v.w * v.h {
		return true
	}
	for p in v.portal {
		if p >= 0 {
			return false
		}
	}
	for r in v.ring_lo {
		if r >= 0 {
			return false
		}
	}
	for b in v.bits {
		if b != 0 {
			return false
		}
	}
	return true
}

cave_volume_alloc :: proc(w, h, layers: int, allocator := context.allocator) -> Cave_Volume {
	v := Cave_Volume{w = w, h = h, layers = max(layers, 0)}
	v.words = (v.layers + 63) / 64
	if v.words < 1 {
		v.words = 1
	}
	v.bits = make([]u64, w * h * v.words, allocator)
	v.portal = make([]int, w * h, allocator)
	v.ring_lo = make([]int, w * h, allocator)
	v.ring_hi = make([]int, w * h, allocator)
	for i in 0 ..< w * h {
		v.portal[i] = -1
		v.ring_lo[i] = -1
		v.ring_hi[i] = -1
	}
	return v
}

cave_vol_set :: proc(v: ^Cave_Volume, col, row, layer: int) {
	if col < 0 || col >= v.w || row < 0 || row >= v.h || layer < 0 || layer >= v.layers {
		return
	}
	base := (row * v.w + col) * v.words
	word := layer / 64
	bit := u64(1) << u64(layer % 64)
	v.bits[base+word] |= bit
}

cave_vol_get :: proc(v: ^Cave_Volume, col, row, layer: int) -> bool {
	if col < 0 || col >= v.w || row < 0 || row >= v.h || layer < 0 || layer >= v.layers {
		return false
	}
	base := (row * v.w + col) * v.words
	word := layer / 64
	bit := u64(1) << u64(layer % 64)
	return (v.bits[base+word] & bit) != 0
}

cave_quant_floor10 :: proc(plate: int) -> int {
	if plate <= 0 {
		return 0
	}
	return (plate / CAVE_QUANT) * CAVE_QUANT
}

cave_quant_ceil10 :: proc(plate: int) -> int {
	if plate <= 0 {
		return 0
	}
	return ((plate + CAVE_QUANT - 1) / CAVE_QUANT) * CAVE_QUANT
}

cave_seg_dist :: proc(px, py, x0, y0, x1, y1: f32) -> f32 {
	dx, dy := x1 - x0, y1 - y0
	l2 := dx * dx + dy * dy
	if l2 <= 1e-9 {
		return math.sqrt((px - x0) * (px - x0) + (py - y0) * (py - y0))
	}
	t := ((px - x0) * dx + (py - y0) * dy) / l2
	t = clamp(t, 0, 1)
	cx, cy := x0 + t * dx, y0 + t * dy
	return math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy))
}

// cave_rasterize turns authored ops into a cell-aligned volume. Source
// orientation (the pipeline mirrors it together with the height grid).
cave_rasterize :: proc(
	ops: []Cave_Op,
	w, h, gran: int,
	allocator := context.allocator,
) -> Cave_Volume {
	max_plate := 0
	for op in ops {
		switch op.kind {
		case .Tunnel:
			max_plate = max(max_plate, cave_quant_ceil10(op.ceil))
		case .Arch_Ring:
			max_plate = max(max_plate, cave_quant_ceil10(op.ceil))
		case .Portal:
		}
	}
	layers := max((max_plate + CAVE_QUANT - 1) / CAVE_QUANT, 1)
	vol := cave_volume_alloc(w, h, layers, allocator)
	if w <= 0 || h <= 0 || len(ops) == 0 {
		return vol
	}
	g := modter_gran_valid(gran)
	lift := modter_gran_lift(g)
	for op in ops {
		switch op.kind {
		case .Tunnel:
			lo := max(cave_quant_floor10(op.floor), lift)
			hi := cave_quant_ceil10(op.ceil)
			if hi <= lo {
				hi = lo + CAVE_QUANT
			}
			x0 := op.x0 * f32(w)
			y0 := op.y0 * f32(h)
			x1 := op.x1 * f32(w)
			y1 := op.y1 * f32(h)
			rc := max(op.radius / f32(g), 0.5)
			pad := int(math.ceil(f64(rc))) + 1
			c0 := clamp(int(math.floor(f64(min(x0, x1)))) - pad, 0, w - 1)
			c1 := clamp(int(math.ceil(f64(max(x0, x1)))) + pad, 0, w - 1)
			r0 := clamp(int(math.floor(f64(min(y0, y1)))) - pad, 0, h - 1)
			r1 := clamp(int(math.ceil(f64(max(y0, y1)))) + pad, 0, h - 1)
			for row in r0 ..= r1 {
				for col in c0 ..= c1 {
					cx := f32(col) + 0.5
					cy := f32(row) + 0.5
					d := cave_seg_dist(cx, cy, x0, y0, x1, y1)
					if d > rc + 0.0001 {
						continue
					}
					local_hi := hi
					if op.arch {
						t := clamp(d / rc, 0, 1)
						frac := f32(math.sqrt(f64(max(f32(0), 1 - t * t))))
						q := int(math.round(f64(f32(hi - lo) * frac) / f64(CAVE_QUANT))) * CAVE_QUANT
						if q < CAVE_QUANT {
							q = CAVE_QUANT
						}
						local_hi = min(hi, lo + q)
					}
					l0 := lo / CAVE_QUANT
					l1 := local_hi / CAVE_QUANT
					for l in l0 ..< l1 {
						cave_vol_set(&vol, col, row, l)
					}
				}
			}
		case .Portal:
			target := max(cave_quant_floor10(op.floor), lift)
			cx0 := op.x0 * f32(w)
			cy0 := op.y0 * f32(h)
			rc := max(op.radius / f32(g), 0.5)
			pad := int(math.ceil(f64(rc))) + 1
			c0 := clamp(int(math.floor(f64(cx0))) - pad, 0, w - 1)
			c1 := clamp(int(math.ceil(f64(cx0))) + pad, 0, w - 1)
			r0 := clamp(int(math.floor(f64(cy0))) - pad, 0, h - 1)
			r1 := clamp(int(math.ceil(f64(cy0))) + pad, 0, h - 1)
			for row in r0 ..= r1 {
				for col in c0 ..= c1 {
					cx := f32(col) + 0.5
					cy := f32(row) + 0.5
					if math.sqrt((cx - cx0) * (cx - cx0) + (cy - cy0) * (cy - cy0)) > rc + 0.0001 {
						continue
					}
					i := row * w + col
					if vol.portal[i] < 0 || target < vol.portal[i] {
						vol.portal[i] = target
					}
				}
			}
		case .Arch_Ring:
			lo := max(cave_quant_floor10(op.floor), lift)
			hi := cave_quant_ceil10(op.ceil)
			if hi <= lo {
				hi = lo + CAVE_QUANT
			}
			cx0 := op.x0 * f32(w)
			cy0 := op.y0 * f32(h)
			rc := max(op.radius / f32(g), 0.5)
			outer := rc + CAVE_RING_THICK
			pad := int(math.ceil(f64(outer))) + 1
			c0 := clamp(int(math.floor(f64(cx0))) - pad, 0, w - 1)
			c1 := clamp(int(math.ceil(f64(cx0))) + pad, 0, w - 1)
			r0 := clamp(int(math.floor(f64(cy0))) - pad, 0, h - 1)
			r1 := clamp(int(math.ceil(f64(cy0))) + pad, 0, h - 1)
			for row in r0 ..= r1 {
				for col in c0 ..= c1 {
					cx := f32(col) + 0.5
					cy := f32(row) + 0.5
					d := math.sqrt((cx - cx0) * (cx - cx0) + (cy - cy0) * (cy - cy0))
					if d > outer + 0.0001 {
						continue
					}
					i := row * w + col
					// Clear the ground under the opening and the ring.
					if vol.portal[i] < 0 || lo < vol.portal[i] {
						vol.portal[i] = lo
					}
					if d > rc + 0.0001 {
						if vol.ring_lo[i] < 0 || lo < vol.ring_lo[i] {
							vol.ring_lo[i] = lo
						}
						if hi > vol.ring_hi[i] {
							vol.ring_hi[i] = hi
						}
					}
				}
			}
		}
	}
	return vol
}

// cave_mirror_columns mirrors a volume left-to-right in place (matching the
// pipeline's X fix on the height/colour grids).
cave_mirror_columns :: proc(v: ^Cave_Volume) {
	if v.w <= 1 || v.h <= 0 {
		return
	}
	nb := make([]u64, len(v.bits))
	np := make([]int, len(v.portal))
	nrlo := make([]int, len(v.ring_lo))
	nrhi := make([]int, len(v.ring_hi))
	for row in 0 ..< v.h {
		for col in 0 ..< v.w {
			dst := row * v.w + col
			src := row * v.w + (v.w - 1 - col)
			if v.words > 0 {
				doff := dst * v.words
				soff := src * v.words
				for k in 0 ..< v.words {
					nb[doff+k] = v.bits[soff+k]
				}
			}
			np[dst] = v.portal[src]
			nrlo[dst] = v.ring_lo[src]
			nrhi[dst] = v.ring_hi[src]
		}
	}
	delete(v.bits)
	delete(v.portal)
	delete(v.ring_lo)
	delete(v.ring_hi)
	v.bits = nb
	v.portal = np
	v.ring_lo = nrlo
	v.ring_hi = nrhi
}

// cave_apply_portals cuts the terrain surface grid down to the portal floor
// where a portal / arch-ring op cleared the ground. Runs in source
// orientation before the mirror + tiler.
cave_apply_portals :: proc(
	surf: []int,
	w, h: int,
	vol: ^Cave_Volume,
) -> int {
	if vol == nil || len(vol.portal) != w * h {
		return 0
	}
	n := 0
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			p := vol.portal[i]
			if p >= 0 && p < surf[i] {
				surf[i] = p
				n += 1
			}
		}
	}
	return n
}

cave_class_for_rise :: proc(size, rise: int) -> (cls: int, ok: bool) {
	if rise <= 0 {
		return -1, false
	}
	tbl := modter_pieces(size)
	for c in 0 ..< 5 {
		if tbl.cube[c].ui_name != "" && modter_corner_rise(size, c) == rise {
			return c, true
		}
	}
	return -1, false
}

// cave_interval_fillable reports how a solid interval [bottom, top) is built
// from base-cell cubes: `full` full-step cubes plus (when rem != 0) one class
// cube of height `rem` at the top. Fails when no shipped class matches rem.
cave_interval_fillable :: proc(
	size, bottom, top: int,
) -> (
	full: int,
	rem_cls: int,
	rem: int,
	ok: bool,
) {
	if top <= bottom {
		return 0, -1, 0, false
	}
	step := modter_step(size)
	total := top - bottom
	full = total / step
	rem = total % step
	if rem == 0 {
		return full, -1, 0, true
	}
	c, cok := cave_class_for_rise(size, rem)
	if !cok {
		return full, -1, rem, false
	}
	return full, c, rem, true
}

cave_emit_interval :: proc(
	bricks: ^[dynamic]Cave_Brick,
	col, row, size, bottom, top: int,
	color: u8,
) -> bool {
	full, rem_cls, rem, ok := cave_interval_fillable(size, bottom, top)
	if !ok {
		return false
	}
	step := modter_step(size)
	b := bottom
	for _ in 0 ..< full {
		append(bricks, Cave_Brick{
			col = col,
			row = row,
			size = size,
			bottom = b,
			rise = step,
			class = MT_HFULL,
			kind = MT_CUBE,
			color = color,
		})
		b += step
	}
	if rem > 0 {
		append(bricks, Cave_Brick{
			col = col,
			row = row,
			size = size,
			bottom = b,
			rise = rem,
			class = rem_cls,
			kind = MT_CUBE,
			color = color,
		})
	}
	return true
}

// cave_brick_def resolves the ModTer brick definition for one cave brick.
cave_brick_def :: proc(plan: ^Modter_Plan, b: Cave_Brick) -> BrickDef {
	return modter_plan_def(plan, Modter_Piece{
		col = b.col,
		row = b.row,
		span = 1,
		size = b.size,
		kind = b.kind,
		class = b.class,
		variant = b.variant,
		angle = b.angle,
		rise = b.rise,
		pbot = b.bottom,
		color = b.color,
	})
}

// cave_build_plan appends the closed shell bricks around the volume's void to
// `plan` (and adds their count to plan.bricks). The plan must already hold
// the game-orientation terrain tile. Returns built brick count, clipped void
// cell count and accepted void cell count.
cave_build_plan :: proc(
	plan: ^Modter_Plan,
	vol: ^Cave_Volume,
) -> (
	built: int,
	clipped: int,
	accepted: int,
) {
	if plan == nil || vol == nil || plan.w <= 0 || plan.h <= 0 {
		return 0, 0, 0
	}
	w, h, gran := plan.w, plan.h, modter_gran_valid(plan.gran)
	if vol.w != w || vol.h != h {
		return 0, 0, 0
	}
	step := modter_step(gran)
	ncell := w * h
	terrain_bottom := make([]int, ncell)
	defer delete(terrain_bottom)
	for pc in plan.pieces {
		bot := int(math.round(f64(modter_cell_bot(pc))))
		for dr in 0 ..< pc.span {
			for dc in 0 ..< pc.span {
				nc, nr := pc.col + dc, pc.row + dr
				if nc >= 0 && nc < w && nr >= 0 && nr < h {
					terrain_bottom[nr*w+nc] = bot
				}
			}
		}
	}
	accepted_map := make([]u8, ncell)
	defer delete(accepted_map)
	floor_bot := make([]int, ncell)
	defer delete(floor_bot)
	floor_lo := make([]int, ncell)
	defer delete(floor_lo)
	ceil_bot := make([]int, ncell)
	defer delete(ceil_bot)
	wall_bottom := make([]int, ncell)
	defer delete(wall_bottom)
	for i in 0 ..< ncell {
		wall_bottom[i] = -1
	}

	// --- classify void columns (portal cells stay open) ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if vol.portal[i] >= 0 {
				continue
			}
			first, last := -1, -1
			for l in 0 ..< vol.layers {
				if cave_vol_get(vol, col, row, l) {
					if first < 0 {
						first = l
					}
					last = l
				}
			}
			if first < 0 {
				continue
			}
			lo := first * CAVE_QUANT
			hi := (last + 1) * CAVE_QUANT
			lift := modter_gran_lift(gran)
			if lo < lift {
				clipped += 1
				continue
			}
			fcls, frise := modter_fill_pick(gran, lo)
			if frise <= 0 || frise > lo {
				clipped += 1
				continue
			}
			tb := terrain_bottom[i]
			// Roof: solid from the desired ceiling up to the terrain piece
			// bottom. Pick the lowest ceiling bottom >= hi whose interval
			// [cb, tb) is representable by shipped cubes (full steps plus
			// one class cube); at gran 4/8/16 this is exactly hi whenever
			// the requested height is on the 10-plate grid.
			cb := -1
			for cand := hi; cand < tb; cand += CAVE_QUANT {
				_, _, _, ok := cave_interval_fillable(gran, cand, tb)
				if ok {
					cb = cand
					break
				}
			}
			if cb < 0 || cb <= lo {
				clipped += 1
				continue
			}
			accepted_map[i] = 1
			accepted += 1
			floor_bot[i] = lo - frise
			floor_lo[i] = lo
			ceil_bot[i] = cb
		}
	}

	bricks := make([dynamic]Cave_Brick, 0)
	defer delete(bricks)

	// --- floors + ceilings/roofs, row-major ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if accepted_map[i] == 0 {
				continue
			}
			ci := plan.colours[i]
			lo := floor_lo[i]
			fcls, frise := modter_fill_pick(gran, lo)
			_, _, _, roof_ok := cave_interval_fillable(gran, ceil_bot[i], terrain_bottom[i])
			if frise <= 0 || !roof_ok {
				clipped += 1
				accepted_map[i] = 0
				accepted -= 1
				continue
			}
			if !cave_emit_interval(&bricks, col, row, gran, ceil_bot[i], terrain_bottom[i], ci) {
				clipped += 1
				accepted_map[i] = 0
				accepted -= 1
				continue
			}
			append(&bricks, Cave_Brick{
				col = col,
				row = row,
				size = gran,
				bottom = floor_bot[i],
				rise = frise,
				class = fcls,
				kind = MT_CUBE,
				color = ci,
			})
		}
	}

	// --- collect wall columns adjacent to accepted void ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if accepted_map[i] == 0 {
				continue
			}
			fb := floor_bot[i]
			for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
				nc, nr := col + d[0], row + d[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				ni := nr * w + nc
				if accepted_map[ni] != 0 {
					continue
				}
				// Open portals/mouths and ring columns are not walled.
				if vol.portal[ni] >= 0 || vol.ring_lo[ni] >= 0 {
					continue
				}
				if wall_bottom[ni] < 0 || fb < wall_bottom[ni] {
					wall_bottom[ni] = fb
				}
			}
		}
	}

	// --- emit walls ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			wb := wall_bottom[i]
			if wb < 0 || accepted_map[i] != 0 {
				continue
			}
			wt := terrain_bottom[i]
			if wt <= wb {
				clipped += 1
				continue
			}
			b := wb
			found := false
			for ; b >= 0; b -= CAVE_QUANT {
				_, _, _, ok := cave_interval_fillable(gran, b, wt)
				if ok {
					found = true
					break
				}
			}
			if !found {
				clipped += 1
				continue
			}
			ci := plan.colours[i]
			if !cave_emit_interval(&bricks, col, row, gran, b, wt, ci) {
				clipped += 1
			}
		}
	}

	// --- arch ring columns ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			lo := vol.ring_lo[i]
			if lo < 0 || accepted_map[i] != 0 {
				continue
			}
			hi := vol.ring_hi[i]
			// Ring bottom sits on portal-cleared terrain (top at lo).
			target_lo := vol.portal[i]
			if target_lo >= 0 {
				lo = target_lo
			}
			if hi <= lo {
				continue
			}
			top := hi
			found := false
			for ; top > lo; top -= CAVE_QUANT {
				_, _, _, ok := cave_interval_fillable(gran, lo, top)
				if ok {
					found = true
					break
				}
			}
			if !found {
				clipped += 1
				continue
			}
			ci := plan.colours[i]
			if !cave_emit_interval(&bricks, col, row, gran, lo, top, ci) {
				clipped += 1
			}
		}
	}

	built = len(bricks)
	if built > 0 {
		plan.cave_bricks = make([]Cave_Brick, built)
		copy(plan.cave_bricks, bricks[:])
		plan.bricks += built
	}
	return built, clipped, accepted
}

// cave_shell_mask marks every cell whose terrain filler ladder must be
// suppressed so the cave shell can occupy the space cleanly: all void,
// portal and ring cells plus the 4-neighbour wall cells around void. The
// tiler keeps the top terrain piece (and any open-bottom backing) at these
// cells but emits no fillers; the cave builder then fills roof/walls from
// the cave up to the terrain piece bottom, connecting the two shells without
// overlap. Returns nil when the volume has no cave content.
cave_shell_mask :: proc(vol: ^Cave_Volume) -> []u8 {
	if vol == nil || vol.w <= 0 || vol.h <= 0 {
		return nil
	}
	w, h := vol.w, vol.h
	mask := make([]u8, w * h)
	any := false
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			has_void := false
			if vol.portal[i] < 0 {
				for l in 0 ..< vol.layers {
					if cave_vol_get(vol, col, row, l) {
						has_void = true
						break
					}
				}
			}
			if has_void || vol.portal[i] >= 0 || vol.ring_lo[i] >= 0 {
				mask[i] = 1
				any = true
			}
		}
	}
	// wall neighbours of void cells
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if vol.portal[i] >= 0 || !cave_vol_has_any(vol, col, row) {
				continue
			}
			for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
				nc, nr := col + d[0], row + d[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				mask[nr*w+nc] = 1
			}
		}
	}
	if !any {
		delete(mask)
		return nil
	}
	return mask
}

cave_vol_has_any :: proc(vol: ^Cave_Volume, col, row: int) -> bool {
	for l in 0 ..< vol.layers {
		if cave_vol_get(vol, col, row, l) {
			return true
		}
	}
	return false
}
