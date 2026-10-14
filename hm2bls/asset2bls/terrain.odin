package asset2bls

// Terrain fit: decides whether a generated asset can sit at a spot of the host
// terrain (heightmap2bls2) so that nothing floats, nothing is buried and steep
// spots are rejected. Spots are accepted as is (Flat), adapted with a skirt of
// bricks filling the gap between the asset and lower ground (Adapted), or
// rejected.

// Whether the terrain cell at stud column (x, y) is sloped (a ramp or corner
// brick of a ModTer map) rather than a flat top.
Slope_Proc :: #type proc(x, y: i32, user: rawptr) -> bool

// Host terrain. `sloped` is optional (nil = every column is a flat top);
// for ModTer maps it reports ramp/corner cells. `allow` is optional too
// (nil = everywhere): scatter skips anchor columns it rejects, e.g. where the
// host's per-pixel biome map holds another biome.
Terrain :: struct {
	height: Height_Proc,
	sloped: Slope_Proc,
	allow:  proc(x, y: i32, user: rawptr) -> bool,
	user:   rawptr,
}

Fit_Result :: enum u8 {
	Flat, // all contact columns at the same height
	Adapted, // uneven within tolerance: needs a skirt (conform_asset)
	Rejected_Steep, // relief > tolerance
	Rejected_Slope, // a contact column is a sloped cell and the kind is not small cover
	Rejected_Overlap, // some brick would intersect the terrain
}

Fit :: struct {
	z:      i32, // world plate z of the asset origin
	relief: i32, // hi - lo of terrain height over the contact columns
	result: Fit_Result,
}

// Max terrain relief (plates) under its ground contact that each kind
// tolerates before the spot counts as too steep.
FIT_TOLERANCE := [Asset_Kind]i32 {
	.Oak             = 6,
	.Birch           = 6,
	.Willow          = 6,
	.Acacia          = 6,
	.Spruce          = 6,
	.Palm            = 6,
	.Cherry          = 6,
	.Maple           = 6,
	.Boulder         = 9,
	.Rock_Cluster    = 9,
	.Rock_Spire      = 9,
	.Bush            = 3,
	.Berry_Bush      = 3,
	.Flowering_Bush  = 3,
	.Fern            = 1,
	.Grass_Tuft      = 1,
	.Reeds           = 1,
	.Tulip           = 0,
	.Daisy           = 0,
	.Sunflower       = 0,
	.Lupine          = 0,
	.Flower_Patch    = 0,
	.Mushrooms       = 1,
	.Giant_Mushroom  = 4,
	.Saguaro         = 4,
	.Barrel_Cactus   = 2,
	.Prickly_Pear    = 2,
	.Log             = 3,
	.Stump           = 4,
	.Jungle_Tree     = 6,
	.Baobab          = 6,
	.Alien_Tree      = 6,
	.Dead_Shrub      = 2,
	.Termite_Mound   = 9,
	.Basalt_Columns  = 9,
	.Crystal_Cluster = 9,
	.Standing_Stones = 9,
	.Grave           = 2,
	.Jungle_Plant    = 1,
	.Tentacle_Plant  = 1,
	.Lava_Rock       = 9,
	.Pebbles         = 3,
	.Ice_Spikes      = 6,
	.Snow_Drift      = 3,
	.Cairn           = 2,
	.Obsidian_Shards = 4,
	.Impact_Crater  = 3,
	.Spore_Pods     = 1,
}

// Whether the fit places the asset (Flat or Adapted).
fit_ok :: proc(f: Fit) -> bool {
	return f.result == .Flat || f.result == .Adapted
}

// Max relief (plates) a kind tolerates.
fit_tolerance :: proc(kind: Asset_Kind) -> i32 {
	return FIT_TOLERANCE[kind]
}

// Decide placement of (already rotated) asset `a` with its anchor at world
// stud column `at`. The asset rests on the highest terrain column under its
// ground contact; lower columns are left for conform_asset to fill. Small
// cover (WALK_THROUGH kinds) on sloped cells sinks to the lowest column
// instead and skips the overlap test.
fit_asset :: proc(a: ^Asset, kind: Asset_Kind, at: [2]i32, terrain: Terrain) -> Fit {
	contact := ground_contact(a, context.temp_allocator)
	if len(contact) == 0 {
		append(&contact, [2]i32{0, 0})
	}
	heights := make(map[[2]i32]i32, allocator = context.temp_allocator)
	lo, hi := max(i32), min(i32)
	sloped := false
	for c in contact {
		p := at + c
		h := terrain.height(p.x, p.y, terrain.user)
		heights[c] = h
		lo = min(lo, h)
		hi = max(hi, h)
		sloped ||= terrain.sloped != nil && terrain.sloped(p.x, p.y, terrain.user)
	}
	f := Fit {
		z      = hi,
		relief = hi - lo,
	}
	cover := sloped && kind in WALK_THROUGH
	if sloped && !cover {
		f.result = .Rejected_Slope
		return f
	}
	if cover {
		f.z = lo
	}
	if f.relief > fit_tolerance(kind) {
		f.result = .Rejected_Steep
		return f
	}
	if !cover && !fit_clear(a, at, f.z, heights, terrain) {
		f.result = .Rejected_Overlap
		return f
	}
	f.result = f.relief == 0 ? .Flat : .Adapted
	return f
}

// Whether every brick of `a`, placed with its origin at (at, z), is at or
// above the terrain in each column of its footprint. `heights` caches the
// terrain height of columns already queried (local column -> height).
@(private = "file")
fit_clear :: proc(a: ^Asset, at: [2]i32, z: i32, heights: map[[2]i32]i32, terrain: Terrain) -> bool {
	bottom := make(map[[2]i32]i32, allocator = context.temp_allocator)
	for b in a.bricks {
		s := brick_size(b)
		for y in b.pos.y ..< b.pos.y + s.y {
			for x in b.pos.x ..< b.pos.x + s.x {
				col := [2]i32{x, y}
				if v, seen := bottom[col]; !seen || b.pos.z < v {
					bottom[col] = b.pos.z
				}
			}
		}
	}
	for col, zb in bottom {
		h, known := heights[col]
		if !known {
			p := at + col
			h = terrain.height(p.x, p.y, terrain.user)
		}
		if h > z + zb {
			return false
		}
	}
	return true
}

// Style shared by skirt cells that may merge into one brick.
@(private = "file")
Skirt_Key :: struct {
	color:      u8,
	no_collide: bool,
}

// For an Adapted fit: append skirt bricks (local coords, z < 0) that fill,
// for every contact column, the gap from the terrain top up to the asset.
// Skirt bricks copy colour and collision from the brick above them (with no
// colour fx). Returns bricks added. No-op (0) for Flat or rejected fits.
conform_asset :: proc(a: ^Asset, at: [2]i32, fit: Fit, terrain: Terrain) -> int {
	if fit.result != .Adapted {
		return 0
	}
	// brick covering each contact column at local z = 0
	top := make(map[[2]i32]Brick, allocator = context.temp_allocator)
	for b in a.bricks {
		s := brick_size(b)
		if b.pos.z > 0 || b.pos.z + s.z <= 0 {
			continue
		}
		for y in b.pos.y ..< b.pos.y + s.y {
			for x in b.pos.x ..< b.pos.x + s.x {
				top[{x, y}] = b
			}
		}
	}
	// unclaimed gap cells
	cells := make(map[Cell]Skirt_Key, allocator = context.temp_allocator)
	lo := Cell{max(i32), max(i32), 0}
	hi := Cell{min(i32), min(i32), 0}
	for c, b in top {
		p := at + c
		g := terrain.height(p.x, p.y, terrain.user) - fit.z
		for z in g ..< 0 {
			cells[{c.x, c.y, z}] = Skirt_Key{b.color, b.no_collide}
		}
		lo = cell_min(lo, Cell{c.x, c.y, g})
		hi = cell_max(hi, Cell{c.x, c.y, 0})
	}
	// Greedy meshing (as in pack.odin): scan in z, y, x order and anchor the
	// largest fitting brick at each unclaimed cell.
	first := len(a.bricks)
	for z in lo.z ..< 0 {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				c := Cell{x, y, z}
				if key, ok := cells[c]; ok {
					place_skirt_brick(a, &cells, c, key)
				}
			}
		}
	}
	merge_columns(&a.bricks, first)
	asset_compute_bounds(a)
	return len(a.bricks) - first
}

// Places the largest box brick anchored at `c` that covers only unclaimed
// cells of `key`, and claims them. The 1x1F plate (last in the list) always
// fits, so the search always ends with a match.
@(private = "file")
place_skirt_brick :: proc(a: ^Asset, cells: ^map[Cell]Skirt_Key, c: Cell, key: Skirt_Key) {
	id, angle := Brick_ID.P1x1, u8(0)
	search: for candidate in solid_bricks() {
		for turn in u8(0) ..= 1 {
			s := rotated_size(candidate, turn)
			if turn == 1 && s.x == s.y {
				break
			}
			if skirt_fits(cells, c, s, key) {
				id, angle = candidate, turn
				break search
			}
		}
	}
	s := rotated_size(id, angle)
	for z in 0 ..< s.z {
		for y in 0 ..< s.y {
			for x in 0 ..< s.x {
				delete_key(cells, c + Cell{x, y, z})
			}
		}
	}
	append(&a.bricks, Brick{id = id, pos = c, angle = angle, color = key.color, no_collide = key.no_collide})
}

@(private = "file")
skirt_fits :: proc(cells: ^map[Cell]Skirt_Key, c: Cell, size: [3]i32, key: Skirt_Key) -> bool {
	for z in 0 ..< size.z {
		for y in 0 ..< size.y {
			for x in 0 ..< size.x {
				if k, ok := cells[c + Cell{x, y, z}]; !ok || k != key {
					return false
				}
			}
		}
	}
	return true
}
