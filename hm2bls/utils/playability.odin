package utils

import "core:fmt"

// Playability pass (roadmap P3).
//
// Optional generation pass, default OFF (off = byte-identical output). It
// measures the player's climb limit on the final height grid, checks whether
// a shore-to-peak walking route exists, and when it does not, carves the
// cheapest route as a monotone stair/ramp whose adjacent cell steps stay
// inside the climb limit. Remaining faces above the limit are reported as
// cliffs (count, percent and steep-face count) so the GUI, preview and CLI
// can flag them. Scope and exact rules are documented in
// heightmap2bls/PLAYABILITY.md.
//
// Geometry rules:
//   * one grid cell's horizontal world pitch is `pitch_studs` studs (the
//     small brick footprint for classic/Layered presets, the base cell for
//     ModTer Full). The climb limit is expressed in plates per stud, so the
//     per-cell allowance is `step_limit * pitch_studs` plates. This makes
//     the same documented Blockland default (3 plates/stud, one standard
//     brick per stud) meaningful across every preset, including ModTer's
//     10-plate vertical quantum.
//   * heights are only ever modified on cells along the carved route, and
//     every new height stays on the preset's height lattice (`quantum`:
//     Step for classic presets, the cube/step height for Layered, 10 plates
//     for Full), between the original shore and peak heights. No column is
//     lowered below its original shore/ground and no z/stack invariant is
//     broken: the normal gapfill, optimize/LOD/Wedger and ModTer tiler paths
//     run afterwards on the modified grid.
//   * classic presets emit the carved route as stepped columns of the
//     preset's existing bricks; ModTer Full emits the same slopes through
//     its existing ramp/cube pieces where the 10-plate quantum allows and
//     cube steps otherwise. No new brick types or add-on packs are required.

PLAY_STEP_DEFAULT :: 3 // plates per stud: one standard Blockland brick (3 plates) per stud
PLAY_STEP_MIN     :: 1
PLAY_STEP_MAX     :: 120

play_step_valid :: proc(v: int) -> int {
	if v < PLAY_STEP_MIN || v > PLAY_STEP_MAX {
		return PLAY_STEP_DEFAULT
	}
	return v
}

// Play_Report is the deterministic result of one playability analysis/pass.
// All coordinates are grid cells (col,row) in the unmirrored source grid the
// paint editor and the 3D preview display. `cliff_*` count grid cells that
// touch at least one 4-neighbour face whose height difference exceeds
// `climb_limit`, plus the number of undirected steep faces (edges).
Play_Report :: struct {
	active:             bool,
	cells:              int,
	step_limit:         int, // plates per stud (input knob)
	pitch_studs:        int, // horizontal pitch of one grid cell, studs
	climb_limit:        int, // plates allowed between adjacent cells
	quantum:            int, // height lattice used for carved cells
	had_route_before:   bool,
	route_ok:           bool,
	route_len:          int, // edges in the reported route (0 = single cell)
	route_carved:       int, // route cells whose height was changed
	start_col:          int,
	start_row:          int,
	peak_col:           int,
	peak_row:           int,
	start_height:       int,
	peak_height:        int,
	cliff_before_cells: int,
	cliff_before_edges: int,
	cliff_after_cells:  int,
	cliff_after_edges:  int,
	cliff_before_pct:   f32,
	cliff_after_pct:    f32,
	reachable_cells:    int,
	reachable_pct:      f32,
}

Play_Cliffs :: struct {
	cells: int,
	edges: int,
	pct:   f32,
}

// play_cliffs counts cells touching a face above the climb limit and the
// number of undirected 4-neighbour steep faces (right/down edges once each).
play_cliffs :: proc(h: []int, w, gh, limit: int) -> Play_Cliffs {
	n := w * gh
	if n <= 0 || len(h) < n {
		return {}
	}
	marked := make([]bool, n)
	defer delete(marked)
	edges := 0
	for row in 0 ..< gh {
		for col in 0 ..< w {
			idx := row*w + col
			hv := h[idx]
			if col + 1 < w {
				if abs(hv - h[idx+1]) > limit {
					edges += 1
					marked[idx] = true
					marked[idx+1] = true
				}
			}
			if row + 1 < gh {
				if abs(hv - h[idx+w]) > limit {
					edges += 1
					marked[idx] = true
					marked[idx+w] = true
				}
			}
		}
	}
	cells := 0
	for m in marked {
		if m {
			cells += 1
		}
	}
	return Play_Cliffs{cells = cells, edges = edges, pct = 100 * f32(cells) / f32(n)}
}

// play_neighbours is the fixed 4-neighbour order used everywhere in this
// module (up, down, left, right) so BFS/Dijkstra/path tie-breaks are stable.
@(private)
play_nbrs := [4][2]int{{0, -1}, {0, 1}, {-1, 0}, {1, 0}}

// play_shore_cell is the deterministic shore start: the lowest cell on the
// outer border ring (ties resolved row-major). On island/coastal maps the
// border is the water rim; on landlocked maps it is the lowest entry point
// at the map edge.
play_shore_cell :: proc(h: []int, w, gh: int, blocked: []bool = nil, goal: int = -1) -> int {
	if blocked != nil && goal >= 0 && goal < w * gh {
		n := w * gh
		comp := make([]bool, n, context.temp_allocator)
		defer delete(comp, context.temp_allocator)
		queue: [dynamic]int
		queue = make([dynamic]int, 0, n)
		defer delete(queue)
		comp[goal] = true
		append(&queue, goal)
		qh := 0
		for qh < len(queue) {
			idx := queue[qh]
			qh += 1
			row, col := idx / w, idx % w
			for d in play_nbrs {
				nc, nr := col + d[0], row + d[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= gh {
					continue
				}
				nn := nr * w + nc
				if comp[nn] {
					continue
				}
				if nn < len(blocked) && blocked[nn] {
					continue
				}
				comp[nn] = true
				append(&queue, nn)
			}
		}
		for pass in 0 ..< 4 {
			best := -1
			best_h := max(int)
			for row in 0 ..< gh {
				for col in 0 ..< w {
					idx := row * w + col
					if !comp[idx] {
						continue
					}
					if idx < len(blocked) && blocked[idx] {
						continue
					}
					is_bnd := row == 0 || row == gh-1 || col == 0 || col == w-1
					ok := false
					switch pass {
					case 0:
						ok = is_bnd
					case 1:
						for d in play_nbrs {
							nc, nr := col + d[0], row + d[1]
							if nc < 0 || nc >= w || nr < 0 || nr >= gh {
								continue
							}
							nn := nr * w + nc
							if nn < len(blocked) && blocked[nn] {
								ok = true
								break
							}
						}
					case 2:
						ok = true
					case 3:
						ok = is_bnd
					}
					if ok && h[idx] < best_h {
						best_h = h[idx]
						best = idx
					}
				}
			}
			if best >= 0 {
				return best
			}
		}
	}
	best := 0
	best_h := max(int)
	for row in 0 ..< gh {
		for col in 0 ..< w {
			if row != 0 && row != gh-1 && col != 0 && col != w-1 {
				continue
			}
			idx := row*w + col
			if h[idx] < best_h {
				best_h = h[idx]
				best = idx
			}
		}
	}
	return best
}

// play_peak_cell picks the highest cell (first in row-major order on ties).
play_peak_cell :: proc(h: []int, w, gh: int) -> int {
	best := 0
	best_h := h[0]
	for i in 1 ..< w * gh {
		if h[i] > best_h {
			best_h = h[i]
			best = i
		}
	}
	return best
}

// play_bfs_path finds the shortest traversable path (4-neighbour, absolute
// height difference <= limit) between start and goal. Caller owns the
// returned slice; nil when unreachable.
play_bfs_path :: proc(
	h: []int,
	w, gh, limit, start, goal: int,
	blocked: []bool = nil,
) -> []int {
	n := w * gh
	if start < 0 || start >= n || goal < 0 || goal >= n {
		return nil
	}
	parent := make([]int, n)
	defer delete(parent)
	for i in 0 ..< n {
		parent[i] = -1
	}
	queue := make([]int, n)
	defer delete(queue)
	qh, qt := 0, 0
	queue[qt] = start
	qt += 1
	parent[start] = start
	found := start == goal
	for qh < qt && !found {
		idx := queue[qh]
		qh += 1
		row := idx / w
		col := idx % w
		hv := h[idx]
		for d in play_nbrs {
			nc, nr := col + d[0], row + d[1]
			if nc < 0 || nc >= w || nr < 0 || nr >= gh {
				continue
			}
			nn := nr*w + nc
			if parent[nn] != -1 {
				continue
			}
			if blocked != nil && nn < len(blocked) && blocked[nn] && nn != goal {
				continue
			}
			if abs(hv - h[nn]) > limit {
				continue
			}
			parent[nn] = idx
			if nn == goal {
				found = true
				break
			}
			queue[qt] = nn
			qt += 1
		}
	}
	if !found {
		return nil
	}
	rev := make([dynamic]int, 0, 64)
	cur := goal
	for {
		append(&rev, cur)
		if cur == start {
			break
		}
		cur = parent[cur]
	}
	path := make([]int, len(rev))
	for i in 0 ..< len(rev) {
		path[i] = rev[len(rev)-1-i]
	}
	delete(rev)
	return path
}

// play_reachable_count counts cells reachable from start under the climb
// limit (4-connected).
play_reachable_count :: proc(h: []int, w, gh, limit, start: int) -> int {
	n := w * gh
	if start < 0 || start >= n {
		return 0
	}
	vis := make([]bool, n)
	defer delete(vis)
	queue := make([]int, n)
	defer delete(queue)
	qh, qt := 0, 0
	queue[qt] = start
	qt += 1
	vis[start] = true
	for qh < qt {
		idx := queue[qh]
		qh += 1
		row := idx / w
		col := idx % w
		hv := h[idx]
		for d in play_nbrs {
			nc, nr := col + d[0], row + d[1]
			if nc < 0 || nc >= w || nr < 0 || nr >= gh {
				continue
			}
			nn := nr*w + nc
			if vis[nn] {
				continue
			}
			if abs(hv - h[nn]) > limit {
				continue
			}
			vis[nn] = true
			queue[qt] = nn
			qt += 1
		}
	}
	return qt
}

@(private)
Play_Heap_Item :: struct {
	d:   i64,
	idx: int,
}

@(private)
play_heap_less :: proc(a, b: Play_Heap_Item) -> bool {
	if a.d != b.d {
		return a.d < b.d
	}
	return a.idx < b.idx
}

@(private)
play_heap_push :: proc(heap: ^[dynamic]Play_Heap_Item, it: Play_Heap_Item) {
	append(heap, it)
	i := len(heap) - 1
	for i > 0 {
		p := (i - 1) / 2
		if !play_heap_less(heap[i], heap[p]) {
			break
		}
		heap[i], heap[p] = heap[p], heap[i]
		i = p
	}
}

@(private)
play_heap_pop :: proc(heap: ^[dynamic]Play_Heap_Item) -> Play_Heap_Item {
	top := heap[0]
	last := heap[len(heap)-1]
	pop(heap)
	if len(heap) > 0 {
		heap[0] = last
		i := 0
		for {
			l := 2 * i + 1
			if l >= len(heap) {
				break
			}
			best := l
			r := l + 1
			if r < len(heap) && play_heap_less(heap[r], heap[l]) {
				best = r
			}
			if !play_heap_less(heap[best], heap[i]) {
				break
			}
			heap[i], heap[best] = heap[best], heap[i]
			i = best
		}
	}
	return top
}

// play_dijkstra_path finds a deterministic path from start to goal that
// prefers gentle original slopes: each traversable edge costs
// 1 + abs(height difference) plates. It ignores the climb limit (the route
// will be graded afterwards), but follows natural contours where possible so
// the carved stair stays close to the original terrain.
play_dijkstra_path :: proc(
	h: []int,
	w, gh, start, goal: int,
	blocked: []bool = nil,
) -> []int {
	n := w * gh
	if start < 0 || start >= n || goal < 0 || goal >= n {
		return nil
	}
	INF :: i64(1) << 62
	dist := make([]i64, n)
	defer delete(dist)
	parent := make([]int, n)
	defer delete(parent)
	for i in 0 ..< n {
		dist[i] = INF
		parent[i] = -1
	}
	heap := make([dynamic]Play_Heap_Item, 0, 256)
	defer delete(heap)
	dist[start] = 0
	play_heap_push(&heap, Play_Heap_Item{d = 0, idx = start})
	found := false
	for len(heap) > 0 {
		it := play_heap_pop(&heap)
		if it.d != dist[it.idx] {
			continue
		}
		if it.idx == goal {
			found = true
			break
		}
		row := it.idx / w
		col := it.idx % w
		hv := h[it.idx]
		for d in play_nbrs {
			nc, nr := col + d[0], row + d[1]
			if nc < 0 || nc >= w || nr < 0 || nr >= gh {
				continue
			}
			nn := nr*w + nc
			if blocked != nil && nn < len(blocked) && blocked[nn] && nn != goal {
				continue
			}
			step_cost := i64(1) + i64(abs(hv - h[nn]))
			nd := it.d + step_cost
			if nd < dist[nn] {
				dist[nn] = nd
				parent[nn] = it.idx
				play_heap_push(&heap, Play_Heap_Item{d = nd, idx = nn})
			}
		}
	}
	if !found {
		return nil
	}
	rev := make([dynamic]int, 0, 64)
	cur := goal
	for {
		append(&rev, cur)
		if cur == start {
			break
		}
		cur = parent[cur]
	}
	path := make([]int, len(rev))
	for i in 0 ..< len(rev) {
		path[i] = rev[len(rev)-1-i]
	}
	delete(rev)
	return path
}

@(private)
play_cell_adj :: proc(a, b, w, gh: int) -> bool {
	if a < 0 || b < 0 || a >= w*gh || b >= w*gh {
		return false
	}
	ac, ar := a % w, a / w
	bc, br := b % w, b / w
	return abs(ac - bc) + abs(ar - br) == 1
}

// play_insert_detour lengthens a simple path by splicing one free cell next
// to an edge (or a 3-step square detour, then a general BFS detour). It keeps
// the path simple and deterministic. Returns true when the path grew.
play_insert_detour :: proc(
	path: ^[dynamic]int,
	in_path: []bool,
	w, gh: int,
	blocked: []bool = nil,
) -> bool {
	n := len(path)
	if n < 2 {
		return false
	}
	// 1) chevron: a -> c -> b around one edge (adds 1 edge).
	for i in 0 ..< n - 1 {
		a := path^[i]
		b := path^[i+1]
		ar, ac := a / w, a % w
		for d in play_nbrs {
			nr, nc := ar + d[1], ac + d[0]
			if nc < 0 || nc >= w || nr < 0 || nr >= gh {
				continue
			}
			c := nr*w + nc
			if c == b || in_path[c] {
				continue
			}
			if blocked != nil && c < len(blocked) && blocked[c] {
				continue
			}
			if !play_cell_adj(c, b, w, gh) {
				continue
			}
			append(path, 0)
			old_last := len(path^) - 1
			for j := old_last; j > i + 1; j -= 1 {
				path^[j] = path^[j-1]
			}
			path^[i+1] = c
			in_path[c] = true
			return true
		}
	}
	// 2) square detour: a -> c -> d -> b (adds 2 edges).
	for i in 0 ..< n - 1 {
		a := path^[i]
		b := path^[i+1]
		ar, ac := a / w, a % w
		br, bc := b / w, b % w
		for da in play_nbrs {
			acr, acc := ar + da[1], ac + da[0]
			if acc < 0 || acc >= w || acr < 0 || acr >= gh {
				continue
			}
			c := acr*w + acc
			if c == b || in_path[c] {
				continue
			}
			if blocked != nil && c < len(blocked) && blocked[c] {
				continue
			}
			for db in play_nbrs {
				bdr, bdc := br + db[1], bc + db[0]
				if bdc < 0 || bdc >= w || bdr < 0 || bdr >= gh {
					continue
				}
				d := bdr*w + bdc
				if d == a || d == c || in_path[d] {
					continue
				}
				if blocked != nil && d < len(blocked) && blocked[d] {
					continue
				}
				if !play_cell_adj(c, d, w, gh) {
					continue
				}
				append(path, 0)
				append(path, 0)
				old_last := len(path^) - 1
				for j := old_last; j > i + 2; j -= 1 {
					path^[j] = path^[j-2]
				}
				path^[i+1] = c
				path^[i+2] = d
				in_path[c] = true
				in_path[d] = true
				return true
			}
		}
	}
	// 3) general BFS detour between the endpoints of one edge, avoiding all
	// other path cells.
	total := w * gh
	parent := make([]int, total)
	queue := make([]int, total)
	defer delete(parent)
	defer delete(queue)
	for i in 0 ..< n - 1 {
		a := path^[i]
		b := path^[i+1]
		for k in 0 ..< total {
			parent[k] = -1
		}
		qh, qt := 0, 0
		queue[qt] = a
		qt += 1
		parent[a] = a
		found := false
		for qh < qt && !found {
			idx := queue[qh]
			qh += 1
			row, col := idx / w, idx % w
			for d in play_nbrs {
				nc, nr := col + d[0], row + d[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= gh {
					continue
				}
				nn := nr*w + nc
				if parent[nn] != -1 {
					continue
				}
				if nn != b && in_path[nn] {
					continue
				}
				if blocked != nil && nn < len(blocked) && blocked[nn] && nn != b {
					continue
				}
				parent[nn] = idx
				if nn == b {
					found = true
					break
				}
				queue[qt] = nn
				qt += 1
			}
		}
		if !found {
			continue
		}
		// Reconstruct alternate a..b; edge count >= 2 by construction (a != b
		// and all direct non-path cells blocked).
		alt := make([dynamic]int, 0, 16)
		cur := b
		for {
			append(&alt, cur)
			if cur == a {
				break
			}
			cur = parent[cur]
		}
		if len(alt) <= 2 {
			delete(alt)
			continue
		}
		// alt is b..a; splice interior cells in reverse (a->...->b order).
		mid_n := len(alt) - 2
		for _ in 0 ..< mid_n {
			append(path, 0)
		}
		old_len := n
		// copy existing path tail right
		for j := old_len - 1; j > i; j -= 1 {
			path^[j+mid_n] = path^[j]
		}
		for k in 0 ..< mid_n {
			c := alt[mid_n-k]
			path^[i+1+k] = c
			in_path[c] = true
		}
		delete(alt)
		return true
	}
	return false
}

// playability_apply runs the optional playability pass in place on a final
// height grid. When the flag is off callers must not call this at all (the
// off path is byte-identical). Deterministic: fixed traversal order, Dijkstra
// tie-break by cell index, fixed neighbour order; identical inputs always
// produce identical heights and report.
playability_apply :: proc(
	heights: []int,
	w, gh: int,
	pitch_studs: int,
	step_limit: int,
	quantum: int,
	protected: []bool = nil,
) -> Play_Report {
	rep := Play_Report{}
	n := w * gh
	if n <= 0 || len(heights) < n {
		return rep
	}
	pitch := max(pitch_studs, 1)
	step := play_step_valid(step_limit)
	q := max(quantum, 1)
	limit := max(1, step * pitch) // plates allowed between adjacent cells
	rep = Play_Report{
		active      = true,
		cells       = n,
		step_limit  = step,
		pitch_studs = pitch,
		climb_limit = limit,
		quantum     = q,
	}

	peak := play_peak_cell(heights, w, gh)
	start := play_shore_cell(heights, w, gh, protected, peak)
	rep.start_col = start % w
	rep.start_row = start / w
	rep.peak_col = peak % w
	rep.peak_row = peak / w
	rep.start_height = heights[start]
	rep.peak_height = heights[peak]

	cb := play_cliffs(heights, w, gh, limit)
	rep.cliff_before_cells = cb.cells
	rep.cliff_before_edges = cb.edges
	rep.cliff_before_pct = cb.pct

	// 1) Existing walkable route? No terrain edits needed.
	existing := play_bfs_path(heights, w, gh, limit, start, peak, protected)
	if existing != nil {
		rep.had_route_before = true
		rep.route_ok = true
		rep.route_len = len(existing) - 1
		rep.route_carved = 0
		delete(existing)
	} else {
		// 2) Find a gentle natural corridor, then lengthen it if the climb
		// needs more cells than its current length (switchbacks).
		path := play_dijkstra_path(heights, w, gh, start, peak, protected)
		if path != nil {
			delta := rep.peak_height - rep.start_height
			max_q := limit / q
			if delta == 0 {
				// Flat target (peak == start height): make the path flat at
				// the shared height.
				edges := len(path) - 1
				for pcell in path {
					if protected != nil && pcell < len(protected) && protected[pcell] {
						continue
					}
					if heights[pcell] != rep.start_height {
						heights[pcell] = rep.start_height
						rep.route_carved += 1
					}
				}
				rep.route_len = edges
				delete(path)
				verify := play_bfs_path(heights, w, gh, limit, start, peak, protected)
				if verify != nil {
					rep.route_ok = true
					delete(verify)
				}
			} else if max_q < 1 || rep.peak_height % q != 0 || rep.start_height % q != 0 {
				// Positive climb impossible on this preset's height lattice.
				delete(path)
			} else {
				delta_q := delta / q
				need_edges := (delta_q + max_q - 1) / max_q
				if need_edges > n - 1 {
					delete(path)
				} else {
					dyn := make([dynamic]int, 0, len(path) + 8)
					for pcell in path {
						append(&dyn, pcell)
					}
					delete(path)
					in_path := make([]bool, n)
					for pcell in dyn {
						in_path[pcell] = true
					}
					guard := 0
					for len(dyn) - 1 < need_edges && guard < need_edges * 4 + 64 {
						guard += 1
						if !play_insert_detour(&dyn, in_path, w, gh, protected) {
							break
						}
					}
					delete(in_path)
					if len(dyn) - 1 < need_edges {
						delete(dyn)
					} else {
						// Monotone stair/ramp: floor(i*D/n) q-units per edge,
						// so every adjacent step is floor/ceil(D/n) <= max_q.
						edges := len(dyn) - 1
						for i in 0 ..= edges {
							qi := 0
							if edges > 0 {
								qi = int((i64(i) * i64(delta_q)) / i64(edges))
							}
							nh := rep.start_height + qi*q
							idx := dyn[i]
							if protected != nil && idx < len(protected) && protected[idx] {
								continue
							}
							if heights[idx] != nh {
								heights[idx] = nh
								rep.route_carved += 1
							}
						}
						rep.route_len = edges
						delete(dyn)
						// Verify the carved route actually walks.
						verify := play_bfs_path(heights, w, gh, limit, start, peak, protected)
						if verify != nil {
							rep.route_ok = true
							delete(verify)
						}
					}
				}
			}
		}
	}

	ca := play_cliffs(heights, w, gh, limit)
	rep.cliff_after_cells = ca.cells
	rep.cliff_after_edges = ca.edges
	rep.cliff_after_pct = ca.pct

	rep.reachable_cells = play_reachable_count(heights, w, gh, limit, start)
	rep.reachable_pct = 100 * f32(rep.reachable_cells) / f32(n)
	return rep
}

// playability_status_note renders the compact result line appended to the
// generate status string when the pass is on (the full report is printed by
// `playcheck` and shown in the preview stats line).
playability_status_note :: proc(r: Play_Report, allocator := context.temp_allocator) -> string {
	if !r.active {
		return ""
	}
	state := "NO route"
	if r.route_ok {
		if r.had_route_before {
			state = "route ok (existing)"
		} else {
			state = "route ok (carved)"
		}
	}
	return fmt.tprintf(
		", playable: %s, %d steps, %d cells carved, cliffs %.1f%% (%d/%d cells, %d faces; was %.1f%%), climb %d pl/cell",
		state,
		r.route_len,
		r.route_carved,
		r.cliff_after_pct,
		r.cliff_after_cells,
		r.cells,
		r.cliff_after_edges,
		r.cliff_before_pct,
		r.climb_limit,
	)
}
