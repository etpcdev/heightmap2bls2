package asset2bls

import "core:math"
import "core:math/noise"
import "core:mem"

// A voxel grid at Blockland's native resolution: 1 stud x 1 stud x 1 plate per
// cell. Each cell stores a material index (0 = empty). The grid grows on
// demand, so generators can rasterise primitives anywhere.
Grid :: struct {
	origin:    Cell, // world cell of cells[0]
	size:      Cell,
	cells:     []u8,
	allocator: mem.Allocator,
}

EMPTY :: u8(0)
RESERVED :: u8(255) // cell owned by an explicitly placed (non-voxel) brick

GROW_MARGIN :: i32(8)

grid_init :: proc(g: ^Grid, allocator := context.allocator) {
	g^ = Grid {
		allocator = allocator,
	}
}

grid_destroy :: proc(g: ^Grid) {
	delete(g.cells, g.allocator)
	g.cells = nil
	g.size = {}
}

grid_contains :: proc(g: ^Grid, c: Cell) -> bool {
	l := c - g.origin
	return l.x >= 0 && l.y >= 0 && l.z >= 0 && l.x < g.size.x && l.y < g.size.y && l.z < g.size.z
}

grid_index :: proc(g: ^Grid, c: Cell) -> int {
	l := c - g.origin
	return int(l.x) + int(g.size.x) * (int(l.y) + int(g.size.y) * int(l.z))
}

// Grows the grid so that every cell in [lo, hi] (inclusive) is addressable.
grid_ensure :: proc(g: ^Grid, lo, hi: Cell) {
	if g.size.x > 0 && grid_contains(g, lo) && grid_contains(g, hi) {
		return
	}
	new_lo := lo - GROW_MARGIN
	new_hi := hi + GROW_MARGIN
	if g.size.x > 0 {
		new_lo = cell_min(new_lo, g.origin)
		new_hi = cell_max(new_hi, g.origin + g.size - 1)
	}
	new_size := new_hi - new_lo + 1
	cells := make([]u8, int(new_size.x) * int(new_size.y) * int(new_size.z), g.allocator)
	if g.size.x > 0 {
		for z in 0 ..< g.size.z {
			for y in 0 ..< g.size.y {
				src := int(g.size.x) * (int(y) + int(g.size.y) * int(z))
				d := g.origin + Cell{0, y, z} - new_lo
				dst := int(d.x) + int(new_size.x) * (int(d.y) + int(new_size.y) * int(d.z))
				copy(cells[dst:dst + int(g.size.x)], g.cells[src:src + int(g.size.x)])
			}
		}
		delete(g.cells, g.allocator)
	}
	g.cells = cells
	g.origin = new_lo
	g.size = new_size
}

grid_get :: proc(g: ^Grid, c: Cell) -> u8 {
	if !grid_contains(g, c) {
		return EMPTY
	}
	return g.cells[grid_index(g, c)]
}

grid_set :: proc(g: ^Grid, c: Cell, v: u8) {
	grid_ensure(g, c, c)
	g.cells[grid_index(g, c)] = v
}

// Tight inclusive bounds of all non-empty cells.
grid_bounds :: proc(g: ^Grid) -> (lo, hi: Cell, ok: bool) {
	lo = {max(i32), max(i32), max(i32)}
	hi = {min(i32), min(i32), min(i32)}
	for v, i in g.cells {
		if v == EMPTY {
			continue
		}
		x := i32(i % int(g.size.x))
		y := i32((i / int(g.size.x)) % int(g.size.y))
		z := i32(i / (int(g.size.x) * int(g.size.y)))
		c := g.origin + Cell{x, y, z}
		lo = cell_min(lo, c)
		hi = cell_max(hi, c)
		ok = true
	}
	return
}

grid_count :: proc(g: ^Grid, material: u8) -> int {
	n := 0
	for v in g.cells {
		if v == material {
			n += 1
		}
	}
	return n
}

// ---------------------------------------------------------------------------
// Materials and the asset builder
// ---------------------------------------------------------------------------

// How a material's voxels are turned into bricks.
Pack_Style :: enum u8 {
	Bricks, // largest-first box packing using bricks and plates
	Plates, // plates only: layered look (canopies, fronds)
	Round_Plates, // 2x2F / 1x1F Rounds on exposed cells, boxes inside
	Rounds, // 2x2 / 1x1 Rounds on exposed cells, boxes inside
}

Material :: struct {
	color:    RGBA, // desired colour; snapped to the colorset when packing
	style:    Pack_Style,
	priority: u8, // a higher priority material overwrites a lower one
	ramps:    bool, // cap exposed 3-plate ledges with 45° ramps
	grain:    [3]i32, // snap to blocks of (x, y studs, z plates); {} = off, {1,1,3} = brick layers
	role:     Material_Role, // what attribute effects treat this material as
	color_fx: u8,
	shape_fx: u8,
}

// Builder accumulates voxels plus explicitly placed bricks for one asset.
Builder :: struct {
	grid:      Grid,
	materials: [dynamic]Material, // index 0 is the empty material
	explicit:  [dynamic]Brick,
	colorset:  ^Colorset,
	rng:       Rng,
	allocator: mem.Allocator,
	noise_seed: i64,
	// pack() removes floating voxel fragments of at most this many cells
	// (stray twig ends, noise crumbs); 0 = keep everything.
	prune_floating: int,
	// When snow.a > 0, finish() covers upward-facing voxels with this colour.
	snow:           RGBA,
	attrs:          Attributes, // attributes in effect (see attributes.odin)
}

// Blockland colour effects (brick colorFx IDs).
FX_NONE :: u8(0)
FX_PEARL :: u8(1)
FX_CHROME :: u8(2)
FX_GLOW :: u8(3)
FX_BLINK :: u8(4)
FX_SWIRL :: u8(5)
FX_RAINBOW :: u8(6)

// Covers every upward-facing voxel (except explicit bricks) with a one-plate
// layer of `color`: snow on trees, rocks and plants. Returns cells changed.
add_snow :: proc(b: ^Builder, color: RGBA) -> int {
	if color.a == 0 {
		return 0
	}
	snow := add_material(b, Material{color = color, priority = 250})
	n := 0
	for m in 1 ..< len(b.materials) - 1 {
		n += recolor(b, u8(m), snow, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			return is_top_exposed(b, c)
		})
	}
	return n
}

builder_init :: proc(b: ^Builder, seed: u64, colorset: ^Colorset, allocator := context.allocator) {
	b.allocator = allocator
	grid_init(&b.grid, allocator)
	b.materials = make([dynamic]Material, allocator)
	b.explicit = make([dynamic]Brick, allocator)
	append(&b.materials, Material{})
	b.colorset = colorset
	b.rng = rng_make(seed)
	b.noise_seed = i64(seed & 0x7fffffffffff)
}

builder_destroy :: proc(b: ^Builder) {
	grid_destroy(&b.grid)
	delete(b.materials)
	delete(b.explicit)
}

add_material :: proc(b: ^Builder, m: Material) -> u8 {
	assert(len(b.materials) < int(RESERVED), "too many materials")
	append(&b.materials, m)
	return u8(len(b.materials) - 1)
}

// Writes material `m` into cell `c`, respecting material priority. Cells owned
// by explicit bricks are never overwritten. m == EMPTY carves the cell.
put :: proc(b: ^Builder, c: Cell, m: u8) {
	if m == EMPTY {
		if grid_contains(&b.grid, c) && b.grid.cells[grid_index(&b.grid, c)] != RESERVED {
			b.grid.cells[grid_index(&b.grid, c)] = EMPTY
		}
		return
	}
	grid_ensure(&b.grid, c, c)
	i := grid_index(&b.grid, c)
	cur := b.grid.cells[i]
	if cur == RESERVED {
		return
	}
	if cur == EMPTY || b.materials[m].priority >= b.materials[cur].priority {
		b.grid.cells[i] = m
	}
}

get :: proc(b: ^Builder, c: Cell) -> u8 {
	return grid_get(&b.grid, c)
}

// Places a specific brick (e.g. a cone or a disc) if its whole footprint is
// free. Returns false (and places nothing) when any cell is occupied.
place_brick :: proc(b: ^Builder, id: Brick_ID, pos: Cell, color: RGBA, angle: u8 = 0, color_fx: u8 = 0) -> bool {
	if !can_place(b, id, pos, angle) {
		return false
	}
	s := rotated_size(id, angle)
	grid_ensure(&b.grid, pos, pos + s - 1)
	for z in 0 ..< s.z {
		for y in 0 ..< s.y {
			for x in 0 ..< s.x {
				b.grid.cells[grid_index(&b.grid, pos + Cell{x, y, z})] = RESERVED
			}
		}
	}
	append(&b.explicit, Brick{id = id, pos = pos, angle = angle, color = colorset_nearest(b.colorset, color), color_fx = color_fx})
	return true
}

// Whether a brick's whole footprint is free. Use it to place multi-brick
// features (cap + stem, head + stem) atomically.
can_place :: proc(b: ^Builder, id: Brick_ID, pos: Cell, angle: u8 = 0) -> bool {
	s := rotated_size(id, angle)
	for z in 0 ..< s.z {
		for y in 0 ..< s.y {
			for x in 0 ..< s.x {
				if get(b, pos + Cell{x, y, z}) != EMPTY {
					return false
				}
			}
		}
	}
	return true
}

// Whether a brick at `pos` would touch existing geometry through a face, i.e.
// it would be visibly attached rather than hovering.
touches_solid :: proc(b: ^Builder, id: Brick_ID, pos: Cell, angle: u8 = 0) -> bool {
	s := rotated_size(id, angle)
	inside :: proc(c, lo: Cell, s: [3]i32) -> bool {
		l := c - lo
		return l.x >= 0 && l.y >= 0 && l.z >= 0 && l.x < s.x && l.y < s.y && l.z < s.z
	}
	for z in 0 ..< s.z {
		for y in 0 ..< s.y {
			for x in 0 ..< s.x {
				for d in NEIGHBORS_6 {
					c := pos + Cell{x, y, z} + d
					if !inside(c, pos, s) && get(b, c) != EMPTY {
						return true
					}
				}
			}
		}
	}
	return false
}

// Places `id` at the free spot nearest to `near` (searching a small cube of
// offsets, lowest first) where it touches existing geometry. Used for
// fruit, bulbs and tips that must hang off a surface. Never goes below z = 0.
place_touching :: proc(b: ^Builder, id: Brick_ID, near: Cell, color: RGBA, fx: u8 = FX_NONE, reach: i32 = 2) -> bool {
	for r in i32(0) ..= reach {
		for dz in -r ..= r {
			for dy in -r ..= r {
				for dx in -r ..= r {
					if max(abs(dx), abs(dy), abs(dz)) != r {
						continue // shell of the cube only: nearest first
					}
					c := near + Cell{dx, dy, dz}
					if c.z >= 0 && can_place(b, id, c) && touches_solid(b, id, c) {
						return place_brick(b, id, c, color, 0, fx)
					}
				}
			}
		}
	}
	return false
}

// 3D OpenSimplex noise in roughly [-1, 1], sampled in stud space.
noise3 :: proc(seed: i64, p: Vec3) -> f32 {
	return noise.noise_3d_improve_xy(seed, noise.Vec3{f64(p.x), f64(p.y), f64(p.z)})
}

// Fractal (fBm) noise with `octaves` octaves, normalised to about [-1, 1].
fbm3 :: proc(seed: i64, p: Vec3, octaves: int) -> f32 {
	sum: f32 = 0
	amp: f32 = 1
	norm: f32 = 0
	q := p
	for o in 0 ..< octaves {
		sum += noise3(seed + i64(o) * 1013, q) * amp
		norm += amp
		amp *= 0.5
		q *= 2
	}
	return norm > 0 ? sum / norm : 0
}

// ---------------------------------------------------------------------------
// Rasterisation primitives (stud space)
// ---------------------------------------------------------------------------

// Inclusive cell range covering the stud-space box [lo, hi].
cells_for_box :: proc(lo, hi: Vec3) -> (Cell, Cell) {
	return to_cell(lo), to_cell(hi)
}

Ellipsoid :: struct {
	center:     Vec3,
	radii:      Vec3,
	noise_amp:  f32, // 0 = smooth; ~0.3 = lumpy
	noise_freq: f32, // in 1/studs
	noise_seed: i64,
}

// Fills an ellipsoid (optionally perturbed with noise for organic shapes).
fill_ellipsoid :: proc(b: ^Builder, e: Ellipsoid, m: u8) -> int {
	pad := e.radii * (1 + max(e.noise_amp, 0))
	lo, hi := cells_for_box(e.center - pad, e.center + pad)
	n := 0
	for z in lo.z ..= hi.z {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				c := Cell{x, y, z}
				d := (cell_center(c) - e.center) / e.radii
				r := length3(d)
				limit: f32 = 1
				if e.noise_amp > 0 {
					limit += e.noise_amp * noise3(e.noise_seed, cell_center(c) * e.noise_freq)
				}
				if r <= limit {
					put(b, c, m)
					n += 1
				}
			}
		}
	}
	return n
}

fill_sphere :: proc(b: ^Builder, center: Vec3, radius: f32, m: u8) -> int {
	return fill_ellipsoid(b, Ellipsoid{center = center, radii = {radius, radius, radius}}, m)
}

// Fills a tapered capsule ("cone frustum with round caps") from a (radius ra)
// to b (radius rb). Thin segments are still rendered as a connected line of
// cells so twigs never break apart.
fill_capsule :: proc(b: ^Builder, a, bb: Vec3, ra, rb: f32, m: u8) -> int {
	r := max(ra, rb)
	lo, hi := cells_for_box(cell_min_v(a, bb) - r, cell_max_v(a, bb) + r)
	n := 0
	for z in lo.z ..= hi.z {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				c := Cell{x, y, z}
				p := cell_center(c)
				t := segment_t(a, bb, p)
				q := lerp3(a, bb, t)
				rad := lerp(ra, rb, t)
				if length3(p - q) <= rad {
					put(b, c, m)
					n += 1
				}
			}
		}
	}
	n += fill_line(b, a, bb, m)
	return n
}

// Marks the cells along the segment as a 6-connected (face-connected) path:
// dense sampling, plus bridging cells whenever two consecutive samples only
// touch at an edge or corner. Thin twigs, fronds and blades therefore never
// break into pieces that hover next to each other in game.
fill_line :: proc(b: ^Builder, a, bb: Vec3, m: u8) -> int {
	steps := max(1, int(math.ceil(length3(bb - a) / 0.1)))
	n := 1
	last := to_cell(a)
	put(b, last, m)
	for i in 1 ..= steps {
		c := to_cell(lerp3(a, bb, f32(i) / f32(steps)))
		for last != c {
			// one axis at a time: x, then y, then z
			for k in 0 ..< 3 {
				if last[k] != c[k] {
					last[k] += c[k] > last[k] ? 1 : -1
					break
				}
			}
			put(b, last, m)
			n += 1
		}
	}
	return n
}

// Vertical cylinder standing on `base` (stud space), `height` studs tall.
fill_cylinder :: proc(b: ^Builder, base: Vec3, radius, height: f32, m: u8) -> int {
	lo, hi := cells_for_box(base - Vec3{radius, radius, 0}, base + Vec3{radius, radius, height - 0.01})
	n := 0
	for z in lo.z ..= hi.z {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				c := Cell{x, y, z}
				p := cell_center(c)
				d := p.xy - base.xy
				if d.x * d.x + d.y * d.y <= radius * radius && p.z >= base.z && p.z <= base.z + height {
					put(b, c, m)
					n += 1
				}
			}
		}
	}
	return n
}

// Fills an axis-aligned block of cells, inclusive on both ends.
fill_cells :: proc(b: ^Builder, lo, hi: Cell, m: u8) -> int {
	n := 0
	for z in lo.z ..= hi.z {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				put(b, Cell{x, y, z}, m)
				n += 1
			}
		}
	}
	return n
}

// Replaces material `from` with `to` for every cell where `pred` holds.
Recolor_Proc :: #type proc(b: ^Builder, c: Cell, data: rawptr) -> bool

recolor :: proc(b: ^Builder, from, to: u8, pred: Recolor_Proc, data: rawptr = nil) -> int {
	n := 0
	for z in 0 ..< b.grid.size.z {
		for y in 0 ..< b.grid.size.y {
			for x in 0 ..< b.grid.size.x {
				c := b.grid.origin + Cell{x, y, z}
				i := grid_index(&b.grid, c)
				if b.grid.cells[i] == from && pred(b, c, data) {
					b.grid.cells[i] = to
					n += 1
				}
			}
		}
	}
	return n
}

// True when the cell directly above is empty (an upward-facing surface).
is_top_exposed :: proc(b: ^Builder, c: Cell) -> bool {
	return get(b, c + Cell{0, 0, 1}) == EMPTY
}

// True when any of the 6 face neighbours is empty.
is_exposed :: proc(b: ^Builder, c: Cell) -> bool {
	for d in NEIGHBORS_6 {
		if get(b, c + d) == EMPTY {
			return true
		}
	}
	return false
}

NEIGHBORS_6 := [6]Cell{{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}}

// Removes every cell below plate z (exclusive), e.g. to cut assets at ground.
clear_below :: proc(b: ^Builder, z: i32) -> int {
	n := 0
	for i in 0 ..< len(b.grid.cells) {
		cz := b.grid.origin.z + i32(i / (int(b.grid.size.x) * int(b.grid.size.y)))
		if cz < z && b.grid.cells[i] != EMPTY && b.grid.cells[i] != RESERVED {
			b.grid.cells[i] = EMPTY
			n += 1
		}
	}
	return n
}

@(private)
cell_min_v :: proc(a, b: Vec3) -> Vec3 {
	return Vec3{min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)}
}

@(private)
cell_max_v :: proc(a, b: Vec3) -> Vec3 {
	return Vec3{max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)}
}

// Ellipsoid with arbitrary orthonormal axes (e.g. tilted cactus paddles).
fill_oriented_ellipsoid :: proc(b: ^Builder, center: Vec3, axes: [3]Vec3, radii: Vec3, m: u8) -> int {
	r := max(radii.x, radii.y, radii.z)
	lo, hi := cells_for_box(center - r, center + r)
	n := 0
	for z in lo.z ..= hi.z {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				c := Cell{x, y, z}
				d := cell_center(c) - center
				q := Vec3{dot3(d, axes[0]) / radii.x, dot3(d, axes[1]) / radii.y, dot3(d, axes[2]) / radii.z}
				if dot3(q, q) <= 1 {
					put(b, c, m)
					n += 1
				}
			}
		}
	}
	return n
}

// Cylinder between a and b with flat ends (logs). Returns the cells filled.
fill_cylinder_between :: proc(b: ^Builder, a, bb: Vec3, radius: f32, m: u8) -> int {
	lo, hi := cells_for_box(cell_min_v(a, bb) - radius, cell_max_v(a, bb) + radius)
	axis := bb - a
	l2 := dot3(axis, axis)
	n := 0
	for z in lo.z ..= hi.z {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				c := Cell{x, y, z}
				p := cell_center(c)
				t := dot3(p - a, axis) / l2
				if t < 0 || t > 1 {
					continue
				}
				if length3(p - (a + axis * t)) <= radius {
					put(b, c, m)
					n += 1
				}
			}
		}
	}
	return n
}

// Re-quantises every material with the given `grain` (x studs, y studs, z
// plates) and `priority` onto a coarser grid aligned to the origin. Materials
// sharing grain and priority form one group (e.g. the 3 leaf colours of a
// canopy): a block becomes completely filled with the group's majority
// material when at least half of it belongs to the group, otherwise the
// group is removed from it. Filling only replaces empty cells, the group's own
// cells and lower-priority materials (e.g. branches inside a canopy). A
// (2, 2, 3) grain turns noisy canopies into chunky 2x2-brick foliage that needs
// far fewer bricks and reads like classic hand-built Blockland trees.
snap_grain :: proc(b: ^Builder, grain: [3]i32, priority: u8) {
	gr := [3]i32{max(grain.x, 1), max(grain.y, 1), max(grain.z, 1)}
	if gr == {1, 1, 1} || len(b.grid.cells) == 0 {
		return
	}
	in_group: [256]bool
	for m, i in b.materials {
		mg := [3]i32{max(m.grain.x, 1), max(m.grain.y, 1), max(m.grain.z, 1)}
		in_group[i] = i > 0 && mg == gr && m.priority == priority
	}
	g := &b.grid
	// Make every aligned block touching the grid addressable first, so the
	// grid never reallocates while we iterate.
	lo, hi: Cell
	for k in 0 ..< 3 {
		lo[k] = floor_div_i32(g.origin[k], gr[k]) * gr[k]
		hi[k] = (floor_div_i32(g.origin[k] + g.size[k] - 1, gr[k]) + 1) * gr[k] - 1
	}
	grid_ensure(g, lo, hi)
	vol := gr.x * gr.y * gr.z
	counts: [256]i32
	for bz := lo.z; bz <= hi.z; bz += gr.z {
		for by := lo.y; by <= hi.y; by += gr.y {
			for bx := lo.x; bx <= hi.x; bx += gr.x {
				total: i32 = 0
				best := u8(0)
				for z in bz ..< bz + gr.z {
					for y in by ..< by + gr.y {
						for x in bx ..< bx + gr.x {
							v := g.cells[grid_index(g, Cell{x, y, z})]
							if in_group[v] {
								counts[v] += 1
								total += 1
								if counts[v] > counts[best] {
									best = v
								}
							}
						}
					}
				}
				if total == 0 {
					continue
				}
				fill := total * 2 >= vol
				for z in bz ..< bz + gr.z {
					for y in by ..< by + gr.y {
						for x in bx ..< bx + gr.x {
							i := grid_index(g, Cell{x, y, z})
							v := g.cells[i]
							counts[v] = 0
							if in_group[v] {
								g.cells[i] = fill ? best : EMPTY
							} else if fill && (v == EMPTY || v != RESERVED && b.materials[v].priority < priority) {
								g.cells[i] = best
							}
						}
					}
				}
			}
		}
	}
}

floor_div_i32 :: proc(a, b: i32) -> i32 {
	q := a / b
	if a % b != 0 && (a < 0) != (b < 0) {
		q -= 1
	}
	return q
}

// Snaps every (grain, priority) material group once (see snap_grain).
// Idempotent; pack() calls it, and generators call it early when later
// geometry (e.g. branches) must fill the gaps snapping leaves behind.
snap_all :: proc(b: ^Builder) {
	for m, i in b.materials {
		done := false
		for o in b.materials[:i] {
			done ||= o.grain == m.grain && o.priority == m.priority
		}
		if !done {
			snap_grain(b, m.grain, m.priority)
		}
	}
}

// Removes voxel components that are not connected (through faces) to the
// ground plane z <= 0 and have at most `max_cells` cells. Explicit bricks
// (RESERVED cells) count as solid for connectivity but are never removed.
// Returns the number of cells removed.
remove_floating :: proc(b: ^Builder, max_cells: int) -> int {
	g := &b.grid
	n := len(g.cells)
	if n == 0 || max_cells <= 0 {
		return 0
	}
	sx, sy := int(g.size.x), int(g.size.y)
	comp := make([]i32, n, context.temp_allocator) // 0 unvisited, -1 grounded, k>0 component
	stack := make([dynamic]int, context.temp_allocator)
	members := make([dynamic]int, context.temp_allocator)
	removed := 0
	next_id: i32 = 1
	for start in 0 ..< n {
		if g.cells[start] == EMPTY || comp[start] != 0 {
			continue
		}
		clear(&stack)
		clear(&members)
		grounded := false
		id := next_id
		next_id += 1
		comp[start] = id
		append(&stack, start)
		for len(stack) > 0 {
			i := pop(&stack)
			append(&members, i)
			x, y, z := i % sx, (i / sx) % sy, i / (sx * sy)
			grounded ||= g.origin.z + i32(z) <= 0
			for d in NEIGHBORS_6 {
				c := g.origin + Cell{i32(x), i32(y), i32(z)} + d
				if !grid_contains(g, c) {
					continue
				}
				j := grid_index(g, c)
				if g.cells[j] != EMPTY && comp[j] == 0 {
					comp[j] = id
					append(&stack, j)
				}
			}
		}
		if grounded || len(members) > max_cells {
			continue
		}
		for i in members {
			if g.cells[i] != RESERVED {
				g.cells[i] = EMPTY
				removed += 1
			}
		}
	}
	return removed
}
