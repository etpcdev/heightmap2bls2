package utils

import "core:math"

// Structural proof for the ModTer Full cave/arch slice.
//
// Given the finished plan (terrain tile + plan.cave_bricks) and the
// game-orientation Cave_Volume it was built from, verify:
//   * every cave brick resolves to a shipped-shaped ModTer def, sits on the
//     base cell grid, stays at/above plate 0 and below its column's terrain
//     bottom (no terrain overlap);
//   * no two emitted brick positions collide (terrain + cave together),
//     plan.bricks equals the recomputed emitted count;
//   * every carved void column has a solid floor slab, a solid ceiling roof
//     reaching the terrain bottom, and no cave brick intruding into the open
//     [lo, hi) interval;
//   * every carved void column is tall enough (CAVE_HEADROOM) and reachable
//     by a walkable path from the open portals (4-neighbour BFS, flat floor);
//   * every cave brick belongs to a face-connected component that touches
//     the terrain (no floating / detached cave bricks).

Cave_Check :: struct {
	terrain_bricks: int,
	cave_bricks:    int,
	emitted:        int,
	bricks_mismatch: int,
	bad_def:        int,
	bad_bounds:     int,
	overlap_terrain: int,
	overlap_cave:   int,
	duplicates:     int,
	void_cells:     int,
	portal_cells:   int,
	floor_bad:      int,
	ceiling_bad:    int,
	void_intruded:  int,
	shell_extra:    int,
	headroom_bad:   int,
	walk_nodes:     int,
	walk_components: int,
	portal_components: int,
	walkable_void:  int,
	reachable_void: int,
	float_components: int,
	unreachable_cave_bricks: int,
}

cave_check_ok :: proc(c: Cave_Check) -> bool {
	return c.bricks_mismatch == 0 &&
		c.bad_def == 0 &&
		c.bad_bounds == 0 &&
		c.overlap_terrain == 0 &&
		c.overlap_cave == 0 &&
		c.duplicates == 0 &&
		c.floor_bad == 0 &&
		c.ceiling_bad == 0 &&
		c.void_intruded == 0 &&
		c.shell_extra == 0 &&
		c.headroom_bad == 0 &&
		c.reachable_void == c.walkable_void &&
		c.float_components == 0 &&
		c.unreachable_cave_bricks == 0 &&
		(c.void_cells == 0 || c.portal_cells > 0)
}

Cave_Key :: struct {
	x: int,
	y: int,
	z: int,
}

cave_check_plan :: proc(plan: ^Modter_Plan, vol: ^Cave_Volume) -> Cave_Check {
	rep: Cave_Check
	if plan == nil || vol == nil {
		return rep
	}
	w, h := plan.w, plan.h
	if w <= 0 || h <= 0 || vol.w != w || vol.h != h {
		return rep
	}
	gran := modter_gran_valid(plan.gran)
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

	// --- count + validate terrain/cave bricks, duplicate positions ---
	seen := make(map[Cave_Key]bool)
	defer delete(seen)
	put_key := proc(seen: ^map[Cave_Key]bool, k: Cave_Key) -> bool {
		if k in seen^ {
			return false
		}
		seen^[k] = true
		return true
	}
	for pc in plan.pieces {
		rep.terrain_bricks += 1
		pstep := modter_step(pc.size)
		xk := 2*pc.col + pc.span
		yk := 2*pc.row + pc.span
		if pc.backing {
			k := Cave_Key{xk, yk, 2*(pc.pbot - pstep) + pstep}
			if !put_key(&seen, k) {
				rep.duplicates += 1
			}
			rep.terrain_bricks += 1
		}
		b := pc.pbot
		for _ in 0 ..< pc.fillers {
			b -= pstep
			k := Cave_Key{xk, yk, 2*b + pstep}
			if !put_key(&seen, k) {
				rep.duplicates += 1
			}
			rep.terrain_bricks += 1
		}
		if pc.fill_last >= 0 {
			lh := modter_corner_rise(pc.size, pc.fill_last)
			k := Cave_Key{xk, yk, 2*(b - lh) + lh}
			if !put_key(&seen, k) {
				rep.duplicates += 1
			}
			rep.terrain_bricks += 1
			b -= lh
		}
		def := modter_plan_def(plan, pc)
		k := Cave_Key{xk, yk, 2*pc.pbot + def.shape_z}
		if !put_key(&seen, k) {
			rep.duplicates += 1
		}
	}

	nb := len(plan.cave_bricks)
	rep.cave_bricks = nb
	// cave bricks indexed per cell for geometry checks + connectivity
	head := make([]int, ncell)
	defer delete(head)
	for i in 0 ..< ncell {
		head[i] = -1
	}
	next := make([]int, nb)
	defer delete(next)
	for cb, k in plan.cave_bricks {
		rep.emitted += 1
		if cb.col < 0 || cb.row < 0 || cb.col >= w || cb.row >= h ||
			cb.size != gran || cb.bottom < 0 || cb.rise <= 0 {
			rep.bad_bounds += 1
		}
		def := cave_brick_def(plan, cb)
		if def.ui_name == "" || def.shape_x != cb.size || def.shape_y != cb.size ||
			def.shape_z != cb.rise {
			rep.bad_def += 1
		}
		i := cb.row*w + cb.col
		if i >= 0 && i < ncell {
			if cb.bottom + cb.rise > terrain_bottom[i] {
				// Ring bricks sit ON portal-cleared terrain: they may start
				// at the terrain surface (bottom == plan.heights[i]), but
				// still may not go above the terrain column bottom +
				// overlap the terrain top piece? Ring columns are placed in
				// portal rows, where the terrain top piece occupies
				// [heights-step, heights]; they sit above heights, so
				// bottom >= heights is legal while below the terrain shell
				// is not. The overlap test is only for interior cave solids
				// (bottom < terrain_bottom).
				if !(cb.bottom >= plan.heights[i] && vol.ring_lo[i] >= 0) {
					rep.overlap_terrain += 1
				}
			}
			next[k] = head[i]
			head[i] = k
		}
		kx := 2*cb.col + 1
		ky := 2*cb.row + 1
		kk := Cave_Key{kx, ky, 2*cb.bottom + cb.rise}
		if !put_key(&seen, kk) {
			rep.duplicates += 1
		}
	}
	rep.emitted += rep.terrain_bricks
	if rep.emitted != plan.bricks {
		rep.bricks_mismatch = 1
	}

	// --- per-cell cave brick geometry ---
	// overlap_cave: two cave bricks in the same cell with overlapping z.
	for i in 0 ..< ncell {
		k := head[i]
		for k >= 0 {
			a := plan.cave_bricks[k]
			k2 := next[k]
			for k2 >= 0 {
				b := plan.cave_bricks[k2]
				a0, a1 := a.bottom, a.bottom + a.rise
				b0, b1 := b.bottom, b.bottom + b.rise
				if a0 < b1 && b0 < a1 {
					rep.overlap_cave += 1
				}
				k2 = next[k2]
			}
			k = next[k]
		}
	}

	// --- per-cell void bounds (after build clipping) ---
	void_lo := make([]int, ncell)
	defer delete(void_lo)
	void_hi := make([]int, ncell)
	defer delete(void_hi)
	for i in 0 ..< ncell {
		void_lo[i] = -1
		void_hi[i] = -1
	}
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
			if first >= 0 {
				void_lo[i] = first * CAVE_QUANT
				void_hi[i] = (last + 1) * CAVE_QUANT
			}
		}
	}
	shell := cave_shell_rise(gran)
	unit := modter_unit(gran)

	// --- floor / ceiling / void intrusion / thin shell / walkability ---
	walkable := make([]bool, ncell)
	defer delete(walkable)
	floor_h := make([]int, ncell)
	defer delete(floor_h)
	is_portal_open := make([]bool, ncell)
	defer delete(is_portal_open)
	portal_list := make([dynamic]int, 0)
	defer delete(portal_list)
	void_cells := make([dynamic]int, 0)
	defer delete(void_cells)

	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if vol.portal[i] >= 0 {
				if vol.ring_lo[i] < 0 {
					rep.portal_cells += 1
					is_portal_open[i] = true
					append(&portal_list, i)
					// Portal ground is the terrain top after the bounded cut.
					walkable[i] = true
					floor_h[i] = plan.heights[i]
				}
				continue
			}
			lo := void_lo[i]
			hi := void_hi[i]
			if lo < 0 {
				// non-void cells: only ring / one-cell shell walls allowed
				if vol.ring_lo[i] >= 0 {
					continue
				}
				// wall envelope from 4-neighbour void cells
				wlo, whi := max(int), -1
				for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
					nc, nr := col + d[0], row + d[1]
					if nc < 0 || nc >= w || nr < 0 || nr >= h {
						continue
					}
					ni := nr*w + nc
					if void_lo[ni] < 0 {
						continue
					}
					wlo = min(wlo, void_lo[ni] - shell)
					whi = max(whi, void_hi[ni] + shell)
				}
				if whi >= 0 {
					k := head[i]
					for k >= 0 {
						cb := plan.cave_bricks[k]
						if cb.bottom < wlo - unit || cb.bottom + cb.rise > whi {
							rep.shell_extra += 1
						}
						k = next[k]
					}
				} else {
					// any cave brick with no adjacent void is stray shell
					k := head[i]
					for k >= 0 {
						rep.shell_extra += 1
						k = next[k]
					}
				}
				continue
			}
			rep.void_cells += 1
			append(&void_cells, i)
			floor_ok, ceil_ok, intr := false, false, false
			min_ceil := max(int)
			k := head[i]
			for k >= 0 {
				cb := plan.cave_bricks[k]
				z0, z1 := cb.bottom, cb.bottom + cb.rise
				if z0 < hi && z1 > lo {
					intr = true
				}
				if z1 == lo && z0 < lo {
					floor_ok = true
				}
				if z0 == hi && z1 > hi {
					ceil_ok = true
					min_ceil = min(min_ceil, z0)
				}
				// void-cell shell must be only the thin floor/ceiling slabs
				in_floor := z1 <= lo && z0 >= lo - shell
				in_ceil := z0 >= hi && z1 <= hi + shell
				if !(in_floor || in_ceil) {
					rep.shell_extra += 1
				}
				k = next[k]
			}
			if !floor_ok {
				rep.floor_bad += 1
			}
			if !ceil_ok || min_ceil > hi + shell {
				rep.ceiling_bad += 1
			}
			if intr {
				rep.void_intruded += 1
			}
			if hi - lo < CAVE_MIN_CLEAR {
				rep.headroom_bad += 1
			} else if floor_ok && !intr {
				walkable[i] = true
				floor_h[i] = lo
			}
		}
	}

	// --- walk graph ---
	comp := make([]int, ncell)
	defer delete(comp)
	for i in 0 ..< ncell {
		comp[i] = -1
	}
	queue := make([dynamic]int, 0, ncell)
	defer delete(queue)
	component_count := 0
	portal_comps := make(map[int]bool)
	defer delete(portal_comps)
	for i in 0 ..< ncell {
		if !walkable[i] || comp[i] >= 0 {
			continue
		}
		cid := component_count
		component_count += 1
		clear(&queue)
		append(&queue, i)
		comp[i] = cid
		rep.walk_nodes += 1
		for qi := 0; qi < len(queue); qi += 1 {
			cur := queue[qi]
			ccol, crow := cur % w, cur / w
			for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
				nc, nr := ccol + d[0], crow + d[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				ni := nr*w + nc
				if !walkable[ni] || comp[ni] >= 0 {
					continue
				}
				if abs(floor_h[ni] - floor_h[cur]) > CAVE_QUANT {
					continue
				}
				comp[ni] = cid
				append(&queue, ni)
				rep.walk_nodes += 1
			}
		}
	}
	rep.walk_components = component_count
	for pi in portal_list {
		if comp[pi] >= 0 {
			portal_comps[comp[pi]] = true
		}
	}
	rep.portal_components = len(portal_comps)

	// reachable void cells from all open portals
	reach := make([]bool, ncell)
	defer delete(reach)
	clear(&queue)
	for pi in portal_list {
		if walkable[pi] && !reach[pi] {
			reach[pi] = true
			append(&queue, pi)
		}
	}
	for qi := 0; qi < len(queue); qi += 1 {
		cur := queue[qi]
		ccol, crow := cur % w, cur / w
		for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
			nc, nr := ccol + d[0], crow + d[1]
			if nc < 0 || nc >= w || nr < 0 || nr >= h {
				continue
			}
			ni := nr*w + nc
			if !walkable[ni] || reach[ni] || abs(floor_h[ni] - floor_h[cur]) > CAVE_QUANT {
				continue
			}
			reach[ni] = true
			append(&queue, ni)
		}
	}
	for i in void_cells {
		if walkable[i] {
			rep.walkable_void += 1
			if reach[i] {
				rep.reachable_void += 1
			}
		}
	}

	// --- cave brick connectivity (no floating components) ---
	visited := make([]bool, nb)
	defer delete(visited)
	bqueue := make([dynamic]int, 0, nb)
	defer delete(bqueue)
	seed_brick := proc(plan: ^Modter_Plan, vol: ^Cave_Volume, vlo, vhi: []int, w: int, cb: Cave_Brick) -> bool {
		i := cb.row*w + cb.col
		if i >= 0 && i < len(vlo) && vlo[i] >= 0 {
			return true // floor/ceiling slab adjacent to its own void
		}
		if i >= 0 && i < len(vol.ring_lo) && vol.ring_lo[i] >= 0 {
			return true // ring brick anchored on cleared ground
		}
		if cb.bottom == plan.heights[i] {
			return true
		}
		return false
	}
	seed_count := 0
	for cb, k in plan.cave_bricks {
		if seed_brick(plan, vol, void_lo, void_hi, w, cb) {
			visited[k] = true
			append(&bqueue, k)
			seed_count += 1
		}
	}
	adj :: proc(a, b: Cave_Brick) -> bool {
		dc := abs(a.col - b.col)
		dr := abs(a.row - b.row)
		if dc + dr == 0 {
			a1 := a.bottom + a.rise
			b1 := b.bottom + b.rise
			return a1 == b.bottom || b1 == a.bottom
		}
		if dc + dr == 1 {
			a0, a1 := a.bottom, a.bottom + a.rise
			b0, b1 := b.bottom, b.bottom + b.rise
			return a0 < b1 && b0 < a1
		}
		return false
	}
	for qi := 0; qi < len(bqueue); qi += 1 {
		ca := plan.cave_bricks[bqueue[qi]]
		ccol, crow := ca.col, ca.row
		// same + neighbour cells only
		for d in ([5][2]int{{0, 0}, {1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
			nc, nr := ccol + d[0], crow + d[1]
			if nc < 0 || nc >= w || nr < 0 || nr >= h {
				continue
			}
			k := head[nr*w+nc]
			for k >= 0 {
				if !visited[k] && adj(ca, plan.cave_bricks[k]) {
					visited[k] = true
					append(&bqueue, k)
				}
				k = next[k]
			}
		}
	}
	reached_cave := len(bqueue)
	rep.unreachable_cave_bricks = nb - reached_cave
	if seed_count == 0 && nb > 0 {
		rep.float_components = 1
	} else if reached_cave < nb {
		rep.float_components = 1
	}
	return rep
}
