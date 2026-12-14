package utils

import "core:math"
import "core:slice"
import "core:sync"

// ---------------------------------------------------------------------------
// River networks + lake flooding (roadmap P3).
//
// Both features are opt-in and default off. `hydro_apply` is the single pure
// entry point used by the classic/Layered pipeline, ModTer Full, the budget
// exact-count path and the live preview, so preview == save by construction.
//
// Order (lake -> river):
//   1. Lakes: pick a water plane (explicit plate level or a height
//      percentile), snap it to the preset's height lattice, flatten every
//      cell strictly below the plane to the plane and paint those cells with
//      the colourset slot nearest the canonical water colour. Cells at or
//      above the plane are untouched (dry land unchanged).
//   2. Rivers: priority-flood the land (boundary cells + lake cells are
//      sinks) to get an acyclic flow direction for every land cell, then
//      accumulate upstream area. Cells above the stream threshold are river
//      centre cells; all downstream parents of a river cell are river cells
//      or a sink (water / map edge), so every river reaches a sink. Channel
//      cells (nearest-centre Euclidean radius from the flow centres) are
//      lowered with a mono-non-increasing downstream profile (no uphill
//      edge) and coloured water; shoulders are carved inside the channel and
//      the untouched land ring just outside it is returned as a bank mask for
//      deterministic reed placement (no sand/soil bank colouring).
//
// Height lattice: every write stays on the preset's plate lattice
// (floor + k*quantum), keeping ModTer Full's 10-plate quantum + lift and
// Layered's cube step intact. Classic default step 1 uses quantum 1.
// ---------------------------------------------------------------------------

HYDRO_ROLE_WATER :: 0
HYDRO_ROLE_SOIL  :: 1
HYDRO_ROLE_SAND  :: 2
HYDRO_ROLE_COUNT :: 3

// Canonical role colours (sRGB 0..255), mapped to the loaded colourset by
// nearest RGBA Euclidean distance (the same metric as the classic mapper).
// Only the water role is painted now (lake surface + carved river channel);
// soil/sand slots remain defined for API/proof compatibility but rivers no
// longer recolour bank rings. On the shipped default colourset water ->
// slot 14 (27,117,196), soil -> slot 8, sand -> slot 20.
HYDRO_ROLE_RGB := [HYDRO_ROLE_COUNT][3]u8 {
	{ 27, 117, 196}, // water: river bed / lake surface
	{100,  50,   0}, // soil: outer bank
	{255, 224, 156}, // sand: inner bank
}

HYDRO_RIVER_STRENGTH_DEFAULT :: 12 // plates carved at the channel centre
HYDRO_RIVER_STRENGTH_MIN :: 1
HYDRO_RIVER_STRENGTH_MAX :: 60
HYDRO_RIVER_WIDTH_DEFAULT :: 2 // nominal channel width in cells
HYDRO_RIVER_WIDTH_MIN :: 1
HYDRO_RIVER_WIDTH_MAX :: 9
HYDRO_LAKE_PCT_DEFAULT :: 15 // default auto water-level percentile (0..100)
HYDRO_LAKE_LEVEL_AUTO :: -1 // lake_level sentinel: pick from lake_level_pct

// Hydro_Roles is the colourset slot for each water/soil/sand role.
Hydro_Roles :: struct {
	water: u8,
	soil:  u8,
	sand:  u8,
}

// hydro_role_slot finds the colourset slot nearest the canonical role colour
// (RGBA Euclidean, ties to the lowest slot index). Deterministic, no cache.
hydro_role_slot :: proc(cs: ^Colorset, role: int) -> u8 {
	if cs == nil || cs.count <= 0 {
		return 0
	}
	rgb := HYDRO_ROLE_RGB[clamp(role, 0, HYDRO_ROLE_COUNT - 1)]
	pr := f32(rgb[0]) / 255.0
	pg := f32(rgb[1]) / 255.0
	pb := f32(rgb[2]) / 255.0
	pa := f32(1)
	best := 0
	best_d := f32(1e30)
	for c, i in cs.colors {
		dr := pr - c.r
		dg := pg - c.g
		db := pb - c.b
		da := pa - c.a
		d := dr * dr + dg * dg + db * db + da * da
		if d < best_d {
			best_d = d
			best = i
		}
	}
	return u8(best)
}

hydro_roles_from_colorset :: proc(cs: ^Colorset) -> Hydro_Roles {
	return Hydro_Roles{
		water = hydro_role_slot(cs, HYDRO_ROLE_WATER),
		soil  = hydro_role_slot(cs, HYDRO_ROLE_SOIL),
		sand  = hydro_role_slot(cs, HYDRO_ROLE_SAND),
	}
}

// Hydro_Params is the pure feature configuration. `lakes` and `rivers` are
// independent toggles; both false is the legacy no-op path.
Hydro_Params :: struct {
	rivers:         bool,
	river_strength: int, // plates carved, clamped to [1, 60]
	river_width:    int, // channel width in cells, clamped to [1, 9]
	lakes:          bool,
	lake_level:     int, // explicit water plane in plates; HYDRO_LAKE_LEVEL_AUTO = percentile
	lake_level_pct: int, // auto plane percentile 0..100
	// wave3 water_level setting (encoded; 0 = Auto, 1..101 = explicit
	// height-range percent + 1). Used only when lake_level is auto and the
	// encoded value is explicit: the lake plane follows the shared Water
	// level control; Auto falls back to lake_level_pct.
	water_level:    int,
}

hydro_params_default :: proc() -> Hydro_Params {
	return Hydro_Params{
		rivers         = false,
		river_strength = HYDRO_RIVER_STRENGTH_DEFAULT,
		river_width    = HYDRO_RIVER_WIDTH_DEFAULT,
		lakes          = false,
		lake_level     = HYDRO_LAKE_LEVEL_AUTO,
		lake_level_pct = HYDRO_LAKE_PCT_DEFAULT,
		water_level    = WATER_LEVEL_AUTO,
	}
}

// Hydro_Result carries the per-cell masks downstream stages consume (reed
// placement) plus the flow parent tree for proofs. Owned arrays are freed by
// hydro_result_destroy; a nil slice means not produced (feature off).
Hydro_Result :: struct {
	water:         []bool, // flooded lake cells (lakes on)
	river_center:  []bool, // river flow cells (rivers on)
	river_channel: []bool, // carved water-coloured channel (centres + shoulders)
	river_bank:    []bool, // uncoloured land ring outside channel for reeds
	flow_parent:   []i32, // flow direction toward sink (-1 = sink); rivers on
	flow_rank:    []i32, // priority-flood pop order (parent < child); rivers on
	plane:        int, // resolved water plane (when lakes on), else 0
	flooded:      int, // number of cells flattened to the plane
	river_cells:  int, // number of river centre cells
	channel_cells: int, // number of carved water-coloured channel cells
	bank_cells:   int, // number of bank cells
}

hydro_result_destroy :: proc(r: ^Hydro_Result) {
	if r.water != nil {
		delete(r.water)
	}
	if r.river_center != nil {
		delete(r.river_center)
	}
	if r.river_channel != nil {
		delete(r.river_channel)
	}
	if r.river_bank != nil {
		delete(r.river_bank)
	}
	if r.flow_parent != nil {
		delete(r.flow_parent)
	}
	if r.flow_rank != nil {
		delete(r.flow_rank)
	}
	r^ = {}
}

// hydro_cancelled matches gen_cancelled's optional atomic poll.
@(private)
hydro_cancelled :: proc(cancel: ^bool) -> bool {
	return cancel != nil && sync.atomic_load(cancel)
}

// snap_down maps x down onto the lattice {floor + k*quantum} (never below
// floor). Quantum <= 1 is a plain floor clamp.
snap_down :: proc(x, floor, quantum: int) -> int {
	if x <= floor {
		return floor
	}
	if quantum <= 1 {
		return x
	}
	return floor + ((x - floor) / quantum) * quantum
}

// hydro_resolve_plane picks the lake water plane: explicit lake_level >= 0,
// else the lake_level_pct height percentile; then clamps to floor and snaps
// down to the height lattice.
hydro_resolve_plane :: proc(
	heights: []int,
	w, h: int,
	p: Hydro_Params,
	floor, quantum: int,
) -> int {
	n := w * h
	if n <= 0 || len(heights) < n {
		return floor
	}
	lvl := p.lake_level
	auto := lvl < 0
	if auto {
		// Shared wave3 Water level setting: when explicit, resolve the
		// same height-range percent the flora gates/preview plane use.
		wl := water_level_decode(p.water_level)
		if !wl.auto {
			if plate, ok := water_pct_plate(heights[:n], wl.pct); ok {
				lvl = plate
			}
		}
		if lvl < 0 {
			sorted := make([]int, n, context.temp_allocator)
			copy(sorted, heights[:n])
			slice.sort(sorted)
			pct := clamp(p.lake_level_pct, 0, 100)
			idx := (n - 1) * pct / 100
			lvl = sorted[clamp(idx, 0, n - 1)]
			// Percentile landed on a flat floor (many cells already at the map
			// minimum): bump one lattice step above it so a basin actually
			// floods. A perfectly flat map (span 0), or a map whose minimum is a
			// broad sea floor covering half the map or more, stays dry (raising
			// the whole sea floor is not basin flooding; use an explicit
			// lake_level to flood a sea/coast deliberately).
			if pct > 0 && lvl <= sorted[0] && sorted[n-1] > sorted[0] {
				min_n := 0
				for v in sorted {
					if v == sorted[0] {
						min_n += 1
					}
				}
				if min_n * 2 < n {
					lvl = sorted[0] + max(quantum, 1)
				}
			}
		}
	}
	if lvl < floor {
		lvl = floor
	}
	lvl = snap_down(lvl, floor, quantum)
	if lvl < floor {
		lvl = floor
	}
	return lvl
}

// ---------------------------------------------------------------------------
// binary min-heap keyed by (height, index) — deterministic tie-break
// ---------------------------------------------------------------------------

@(private)
Hydro_Heap_Node :: struct {
	key: int,
	idx: int,
}

@(private)
hydro_heap_less :: proc(a, b: Hydro_Heap_Node) -> bool {
	if a.key != b.key {
		return a.key < b.key
	}
	return a.idx < b.idx
}

@(private)
hydro_heap_push :: proc(h: ^[dynamic]Hydro_Heap_Node, node: Hydro_Heap_Node) {
	append(h, node)
	i := len(h^) - 1
	for i > 0 {
		parent := (i - 1) / 2
		if !hydro_heap_less(h^[i], h^[parent]) {
			break
		}
		h^[i], h^[parent] = h^[parent], h^[i]
		i = parent
	}
}

@(private)
hydro_heap_pop :: proc(h: ^[dynamic]Hydro_Heap_Node) -> Hydro_Heap_Node {
	top := h^[0]
	last := pop(h)
	if len(h^) > 0 {
		h^[0] = last
		i := 0
		n := len(h^)
		for {
			l := 2 * i + 1
			if l >= n {
				break
			}
			small := l
			r := l + 1
			if r < n && hydro_heap_less(h^[r], h^[l]) {
				small = r
			}
			if !hydro_heap_less(h^[small], h^[i]) {
				break
			}
			h^[i], h^[small] = h^[small], h^[i]
			i = small
		}
	}
	return top
}

// ---------------------------------------------------------------------------
// rivers
// ---------------------------------------------------------------------------

// Flow routing over the land grid. Water cells (lake mask) and map-boundary
// land cells are sinks (parent = -1). Every other cell gets a parent that
// points one step toward a sink on the depressed-filled routing surface.
// Returns number of popped cells (should equal w*h).
@(private)
hydro_route_flow :: proc(
	heights: []int,
	water: []bool,
	w, h: int,
	parent, rank: []i32,
	out_order: ^[dynamic]int,
	cancel: ^bool,
) -> bool {
	n := w * h
	visited := make([]bool, n, context.temp_allocator)
	defer delete(visited, context.temp_allocator)
	for i in 0 ..< n {
		parent[i] = -1
		rank[i] = -1
	}
	heap: [dynamic]Hydro_Heap_Node
	heap = make([dynamic]Hydro_Heap_Node, 0, 256)
	defer delete(heap)
	// Seeds: every water cell and every boundary land cell.
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			is_water := water != nil && water[i]
			is_bnd := row == 0 || row == h - 1 || col == 0 || col == w - 1
			if is_water || is_bnd {
				visited[i] = true
				hydro_heap_push(&heap, Hydro_Heap_Node{key = heights[i], idx = i})
			}
		}
	}
	// 8-neighbour directions, fixed order for determinism.
	dirs := [8][2]int{{-1, -1}, {-1, 0}, {-1, 1}, {0, -1}, {0, 1}, {1, -1}, {1, 0}, {1, 1}}
	order := 0
	for len(heap) > 0 {
		if order % 4096 == 0 && hydro_cancelled(cancel) {
			return false
		}
		node := hydro_heap_pop(&heap)
		c := node.idx
		rank[c] = i32(order)
		append(out_order, c)
		order += 1
		cr := c / w
		cc := c % w
		for d in dirs {
			nr := cr + d[0]
			nc := cc + d[1]
			if nr < 0 || nr >= h || nc < 0 || nc >= w {
				continue
			}
			ni := nr * w + nc
			if visited[ni] {
				continue
			}
			visited[ni] = true
			parent[ni] = i32(c)
			filled := max(heights[ni], node.key)
			hydro_heap_push(&heap, Hydro_Heap_Node{key = filled, idx = ni})
		}
	}
	return order == n
}

// river_stream_threshold picks the flow-accumulation cutoff for a w x h map.
// Scale-aware: ~one stream per 128 cells of map (a visible dendritic network
// without turning most of the map into channel), with a floor of 12 cells so
// a tiny map still needs a real tributary before carving.
hydro_stream_threshold :: proc(w, h: int) -> int {
	return max(12, (w * h) / 128)
}

// hydro_apply_rivers carves and colours the river network in place. Returns
// false only when cancelled.
@(private)
hydro_apply_rivers :: proc(
	heights: []int,
	indices: []u8,
	water: []bool,
	w, h: int,
	p: Hydro_Params,
	roles: Hydro_Roles,
	floor, quantum, lake_plane: int,
	res: ^Hydro_Result,
	cancel: ^bool,
) -> bool {
	n := w * h
	strength := clamp(p.river_strength, HYDRO_RIVER_STRENGTH_MIN, HYDRO_RIVER_STRENGTH_MAX)
	width := clamp(p.river_width, HYDRO_RIVER_WIDTH_MIN, HYDRO_RIVER_WIDTH_MAX)
	// Nearest-centre Euclidean channel radius: width 2 -> 1.0 (~3-cell
	// channel), width 1 -> 0.5 (centre cells only, minimum 1 cell wide).
	radius_f := max(f32(width) / 2.0, 0.5)

	// River water floor: don't carve a river below the lake surface.
	river_floor := floor
	if p.lakes && lake_plane > river_floor {
		river_floor = lake_plane
	}

	parent := make([]i32, n)
	rank := make([]i32, n)
	defer delete(parent)
	defer delete(rank)
	order: [dynamic]int
	order = make([dynamic]int, 0, n)
	defer delete(order)
	if !hydro_route_flow(heights, water, w, h, parent, rank, &order, cancel) {
		return false
	}

	// Flow accumulation: reverse pop order visits every child before its
	// parent (parent popped earlier = lower rank).
	acc := make([]int, n, context.temp_allocator)
	defer delete(acc, context.temp_allocator)
	for i in 0 ..< n {
		acc[i] = 1 if (water == nil || !water[i]) else 0
	}
	for k := len(order) - 1; k >= 0; k -= 1 {
		c := order[k]
		if water != nil && water[c] {
			continue
		}
		pi := parent[c]
		if pi >= 0 && (water == nil || !water[pi]) {
			acc[pi] += acc[c]
		}
	}
	if hydro_cancelled(cancel) {
		return false
	}

	thr := hydro_stream_threshold(w, h)
	center := make([]bool, n)
	center_n := 0
	for i in 0 ..< n {
		if (water == nil || !water[i]) && acc[i] >= thr {
			center[i] = true
			center_n += 1
		}
	}
	// A river centre cell's parent is either another centre cell (acc is
	// monotonic downstream) or a sink (water/boundary). Drop any orphan if
	// the accumulation somehow ended on an unselected land parent.
	for i in 0 ..< n {
		if !center[i] {
			continue
		}
		pi := parent[i]
		if pi >= 0 && (water == nil || !water[pi]) && !center[pi] {
			center[i] = false
			center_n -= 1
		}
	}

	if center_n == 0 {
		// Nothing to carve: leave terrain untouched but still report masks
		// and flow tree (proofs can inspect the routing).
		channel := make([]bool, n)
		bank := make([]bool, n)
		res.river_center = center
		res.river_channel = channel
		res.river_bank = bank
		res.flow_parent = parent
		res.flow_rank = rank
		parent = nil
		rank = nil
		res.river_cells = 0
		res.channel_cells = 0
		res.bank_cells = 0
		return true
	}

	// First pass: carve centre cells in source->sink order with a
	// non-increasing downstream ceiling. `max_allowed[c]` is the lowest
	// (numerically smallest) final height any upstream river child permits.
	big := int(1 << 60)
	max_allowed := make([]int, n, context.temp_allocator)
	for &v in max_allowed {
		v = big
	}
	for k := len(order) - 1; k >= 0; k -= 1 {
		c := order[k]
		if !center[c] {
			continue
		}
		desired := heights[c] - strength
		if desired < river_floor {
			desired = river_floor
		}
		desired = snap_down(desired, floor, quantum)
		if desired < river_floor {
			desired = river_floor
		}
		val := min(heights[c], desired, max_allowed[c])
		if val < river_floor {
			val = river_floor
		}
		heights[c] = val
		pi := parent[c]
		if pi >= 0 && center[pi] && val < max_allowed[pi] {
			max_allowed[pi] = val
		}
	}
	if hydro_cancelled(cancel) {
		return false
	}

	// Exact nearest-centre Euclidean distance for the channel footprint.
	// Each centre stamps its bounded neighbourhood with its squared distance;
	// ties keep the lower centre index (deterministic).
	max_d := int(math.ceil(f64(radius_f)))
	radius_sq_limit := radius_f * radius_f
	dist_sq := make([]i32, n, context.temp_allocator)
	nearest := make([]i32, n, context.temp_allocator)
	defer delete(dist_sq, context.temp_allocator)
	defer delete(nearest, context.temp_allocator)
	for i in 0 ..< n {
		dist_sq[i] = i32(1 << 30)
		nearest[i] = -1
	}
	for i in 0 ..< n {
		if !center[i] {
			continue
		}
		cr := i / w
		cc := i % w
		for dr in -max_d ..= max_d {
			nr := cr + dr
			if nr < 0 || nr >= h {
				continue
			}
			for dc in -max_d ..= max_d {
				nc := cc + dc
				if nc < 0 || nc >= w {
					continue
				}
				dsq := dr * dr + dc * dc
				if f32(dsq) > radius_sq_limit {
					continue
				}
				ni := nr * w + nc
				if i32(dsq) < dist_sq[ni] {
					dist_sq[ni] = i32(dsq)
					nearest[ni] = i32(i)
				}
			}
		}
	}
	if hydro_cancelled(cancel) {
		return false
	}

	channel := make([]bool, n)
	channel_n := 0
	// Centre cells are always channel (minimum 1 cell wide) and water-coloured.
	if indices != nil {
		for i in 0 ..< n {
			if center[i] {
				indices[i] = roles.water
			}
		}
	}
	for i in 0 ..< n {
		if center[i] {
			channel[i] = true
			channel_n += 1
			continue
		}
		if water != nil && water[i] {
			continue
		}
		cn := int(nearest[i])
		if cn < 0 {
			continue
		}
		dsq := dist_sq[i]
		if f32(dsq) <= radius_sq_limit {
			// Shoulder inside the carved channel: lower toward the bed but
			// stay above (or equal to) the nearest centre's carved height.
			d := math.sqrt(f32(dsq))
			denom := radius_f + 1.0
			shore_f := f32(strength) * (radius_f + 1.0 - d) / denom
			shore := int(shore_f)
			if shore < 1 {
				shore = 1
			}
			target := heights[i] - shore
			min_bank := heights[cn] + int(math.ceil(f64(d)))
			if target < min_bank {
				target = min_bank
			}
			if target > heights[i] {
				target = heights[i]
			}
			if target < river_floor {
				target = river_floor
			}
			val := snap_down(target, floor, quantum)
			if val < heights[cn] {
				// Never undercut the channel floor; leave the original when
				// the lattice cannot hold a valid bank height.
				val = heights[i]
			}
			heights[i] = val
			channel[i] = true
			channel_n += 1
			if indices != nil {
				indices[i] = roles.water
			}
		}
	}

	// Uncoloured bank mask: two 8-neighbour rings around the carved channel
	// (Chebyshev distance 1..2), stopping at water. Reeds may seed here, but
	// bank colours are never painted — terrain colours stay untouched.
	bank := make([]bool, n)
	bank_n := 0
	{
		bd := make([]int, n, context.temp_allocator)
		defer delete(bd, context.temp_allocator)
		for i in 0 ..< n {
			bd[i] = -1
		}
		queue: [dynamic]int
		queue = make([dynamic]int, 0, n)
		defer delete(queue)
		for i in 0 ..< n {
			if channel[i] {
				bd[i] = 0
				append(&queue, i)
			}
		}
		qhead := 0
		for qhead < len(queue) {
			c := queue[qhead]
			qhead += 1
			d := bd[c]
			if d >= 2 {
				continue
			}
			cr := c / w
			cc := c % w
			for dr in -1 ..= 1 {
				for dc in -1 ..= 1 {
					if dr == 0 && dc == 0 {
						continue
					}
					nr := cr + dr
					nc := cc + dc
					if nr < 0 || nr >= h || nc < 0 || nc >= w {
						continue
					}
					ni := nr * w + nc
					if bd[ni] >= 0 {
						continue
					}
					if water != nil && water[ni] {
						continue
					}
					bd[ni] = d + 1
					if !channel[ni] {
						bank[ni] = true
						bank_n += 1
					}
					append(&queue, ni)
				}
			}
		}
	}

	res.river_center = center
	res.river_channel = channel
	res.river_bank = bank
	res.flow_parent = parent
	res.flow_rank = rank
	parent = nil
	rank = nil
	res.river_cells = center_n
	res.channel_cells = channel_n
	res.bank_cells = bank_n
	return true
}

// hydro_apply runs lakes then rivers on a height/colour grid in place.
// `heights` are plates on the preset lattice {floor + k*quantum}; `indices`
// are mapped colourset slots (may be nil for a height-only proof).
// Returns ok = false only when cancelled (heights/indices may be partially
// modified then and the caller must discard them).
hydro_apply :: proc(
	heights: []int,
	indices: []u8,
	w, h: int,
	p: Hydro_Params,
	roles: Hydro_Roles,
	floor: int,
	quantum: int,
	cancel: ^bool = nil,
	allocator := context.allocator,
) -> (res: Hydro_Result, ok: bool) {
	if !p.lakes && !p.rivers {
		return res, true
	}
	n := w * h
	if w <= 0 || h <= 0 || len(heights) < n {
		return res, true
	}
	q := quantum if quantum >= 1 else 1
	if p.lakes {
		plane := hydro_resolve_plane(heights, w, h, p, floor, q)
		water := make([]bool, n, allocator)
		flooded := 0
		for i in 0 ..< n {
			if heights[i] < plane {
				heights[i] = plane
				water[i] = true
				if indices != nil {
					indices[i] = roles.water
				}
				flooded += 1
			}
		}
		res.water = water
		res.plane = plane
		res.flooded = flooded
	}
	if hydro_cancelled(cancel) {
		hydro_result_destroy(&res)
		return {}, false
	}
	if p.rivers {
		if !hydro_apply_rivers(heights, indices, res.water, w, h, p, roles, floor, q, res.plane if p.lakes else floor, &res, cancel) {
			hydro_result_destroy(&res)
			return {}, false
		}
	}
	return res, true
}

// hydro_protected_mask returns the union of lake water cells and river
// centre cells (cells whose heights must not be edited by a subsequent
// pass such as playability carving). Nil when neither mask exists.
hydro_protected_mask :: proc(
	res: ^Hydro_Result,
	n: int,
	allocator := context.allocator,
) -> []bool {
	if n <= 0 || (res.water == nil && res.river_center == nil) {
		return nil
	}
	out := make([]bool, n, allocator)
	if res.water != nil {
		for i in 0 ..< min(n, len(res.water)) {
			if res.water[i] {
				out[i] = true
			}
		}
	}
	if res.river_center != nil {
		for i in 0 ..< min(n, len(res.river_center)) {
			if res.river_center[i] {
				out[i] = true
			}
		}
	}
	return out
}

// hydro_params_from_generate maps the appended Generate_Params fields to the
// pure hydro configuration (append-only contract: old params leave both
// toggles false, so the pipeline skips hydro entirely).
hydro_params_from_generate :: proc(p: Generate_Params) -> Hydro_Params {
	return Hydro_Params{
		rivers         = p.rivers,
		river_strength = p.river_strength,
		river_width    = p.river_width,
		lakes          = p.lakes,
		lake_level     = p.lake_level,
		lake_level_pct = p.lake_level_pct,
		water_level    = p.water_level,
	}
}
