package asset2bls

// Voxel -> brick conversion.
//
// Packing runs per 1..3 plate slab (only bricks and plates are candidates,
// largest footprint first); afterwards identical bricks stacked in a column
// are merged into the tall default bricks (2x2x3, 1x1x5, ...). Allowing tall
// bricks during the greedy pass lets boundary cells "pierce" a volume with
// thin columns and fragments everything above, roughly doubling brick counts.
//
// This is a 3D generalisation of "greedy meshing" (Lysenko, 0fps.net 2012):
// cells are visited in z, y, x order and, at each unclaimed cell, the largest
// default brick whose box fits entirely inside unclaimed cells of the same
// colour/style is placed with its minimum corner on that cell. Because every
// earlier cell in scan order is already claimed, anchoring at the minimum
// corner loses nothing, and the 1x1F plate guarantees termination.
//
// Before that, two decorative passes run:
//   * ramp capping: exposed 3-plate ledges of `ramps` materials get 45° ramps
//     (merged into 2x / 4x ramps where possible), the classic Blockland rock
//     and cliff look;
//   * round styles: exposed cells get 2x2F / 1x1F (or 2x2 / 1x1) Rounds, in
//     the style of the hand-built cherry trees in the shipped "Gazebo Garden".

@(private = "file")
Pack_Ctx :: struct {
	b:       ^Builder,
	g:       ^Grid,
	claimed: []bool,
	run_x:   []i32, // upper bound of same-key run length along +X
	canon:   [256]u8, // material -> canonical material with identical output
	color:   [256]u8, // material -> colorset index
	out:     ^[dynamic]Brick,
}

// Packs the builder's voxels into bricks and appends its explicit bricks.
pack :: proc(b: ^Builder, allocator := context.allocator) -> [dynamic]Brick {
	out := make([dynamic]Brick, allocator)
	snap_all(b)
	remove_floating(b, b.prune_floating)
	g := &b.grid
	// Guarantee a one-cell empty border so neighbour lookups (ramps,
	// exposure) never leave the grid.
	if lo, hi, ok := grid_bounds(g); ok {
		grid_ensure(g, lo - 1, hi + 1)
	}
	n := len(g.cells)
	ctx := Pack_Ctx {
		b   = b,
		g   = g,
		out = &out,
	}
	ctx.claimed = make([]bool, n, context.temp_allocator)
	ctx.run_x = make([]i32, n, context.temp_allocator)
	resolve_materials(&ctx)

	for v, i in g.cells {
		ctx.claimed[i] = v == EMPTY || v == RESERVED
	}
	compute_runs(&ctx)

	if n > 0 {
		ramp_pass(&ctx)
		round_pass(&ctx)
		first_solid := len(out)
		solid_pass(&ctx)
		merge_columns(&out, first_solid)
	}
	for e in b.explicit {
		append(&out, e)
	}
	return out
}

// Packs and wraps the result as an Asset.
builder_to_asset :: proc(b: ^Builder, name: string, seed: u64, allocator := context.allocator) -> Asset {
	a := Asset {
		name   = name,
		seed   = seed,
		bricks = pack(b, allocator),
	}
	asset_compute_bounds(&a)
	return a
}

@(private = "file")
resolve_materials :: proc(ctx: ^Pack_Ctx) {
	mats := ctx.b.materials[:]
	for m, i in mats {
		ctx.color[i] = colorset_nearest(ctx.b.colorset, m.color)
		ctx.canon[i] = u8(i)
		for j in 1 ..< i {
			o := mats[j]
			if ctx.color[j] == ctx.color[i] && o.style == m.style && o.ramps == m.ramps && o.color_fx == m.color_fx && o.shape_fx == m.shape_fx {
				ctx.canon[i] = u8(j)
				break
			}
		}
	}
}

@(private = "file")
key_at :: #force_inline proc(ctx: ^Pack_Ctx, i: int) -> u8 {
	return ctx.canon[ctx.g.cells[i]]
}

@(private = "file")
compute_runs :: proc(ctx: ^Pack_Ctx) {
	g := ctx.g
	sx := int(g.size.x)
	for row := 0; row < len(g.cells); row += sx {
		run: i32 = 0
		for x := sx - 1; x >= 0; x -= 1 {
			i := row + x
			if ctx.claimed[i] {
				run = 0
			} else if x + 1 < sx && !ctx.claimed[i + 1] && key_at(ctx, i + 1) == key_at(ctx, i) {
				run += 1
			} else {
				run = 1
			}
			ctx.run_x[i] = run
		}
	}
}

// Whether a box of `size` anchored at `c` lies entirely on unclaimed cells
// whose canonical material is `key`.
@(private = "file")
fits :: proc(ctx: ^Pack_Ctx, c: Cell, size: [3]i32, key: u8) -> bool {
	g := ctx.g
	far := c + size - 1
	if !grid_contains(g, far) {
		return false
	}
	for z in 0 ..< size.z {
		for y in 0 ..< size.y {
			i := grid_index(g, c + Cell{0, y, z})
			if ctx.run_x[i] < size.x {
				return false
			}
			for x in 0 ..< int(size.x) {
				if ctx.claimed[i + x] || key_at(ctx, i + x) != key {
					return false
				}
			}
		}
	}
	return true
}

@(private = "file")
claim :: proc(ctx: ^Pack_Ctx, c: Cell, size: [3]i32) {
	for z in 0 ..< size.z {
		for y in 0 ..< size.y {
			i := grid_index(ctx.g, c + Cell{0, y, z})
			for x in 0 ..< int(size.x) {
				ctx.claimed[i + x] = true
			}
		}
	}
}

@(private = "file")
emit :: proc(ctx: ^Pack_Ctx, id: Brick_ID, c: Cell, angle: u8, key: u8) {
	m := ctx.b.materials[key]
	append(ctx.out, Brick{id = id, pos = c, angle = angle, color = ctx.color[key], color_fx = m.color_fx, shape_fx = m.shape_fx})
}

// Tries `id` at both orientations; places and claims it on success.
@(private = "file")
try_brick :: proc(ctx: ^Pack_Ctx, id: Brick_ID, c: Cell, key: u8) -> bool {
	for angle in u8(0) ..= 1 {
		s := rotated_size(id, angle)
		if angle == 1 && s.x == s.y {
			break
		}
		if fits(ctx, c, s, key) {
			claim(ctx, c, s)
			emit(ctx, id, c, angle, key)
			return true
		}
	}
	return false
}

@(private = "file")
cell_of :: proc(g: ^Grid, i: int) -> Cell {
	sx, sy := int(g.size.x), int(g.size.y)
	return g.origin + Cell{i32(i % sx), i32((i / sx) % sy), i32(i / (sx * sy))}
}

@(private = "file")
solid_pass :: proc(ctx: ^Pack_Ctx) {
	solids := solid_bricks()
	plates := plate_bricks()
	for i in 0 ..< len(ctx.g.cells) {
		if ctx.claimed[i] {
			continue
		}
		key := key_at(ctx, i)
		c := cell_of(ctx.g, i)
		list := ctx.b.materials[key].style == .Plates ? plates : solids
		for id in list {
			if try_brick(ctx, id, c, key) {
				break
			}
		}
	}
}

@(private = "file")
round_pass :: proc(ctx: ^Pack_Ctx) {
	ROUND_PLATES := [?]Brick_ID{.Round_2x2F, .Round_1x1F}
	ROUNDS := [?]Brick_ID{.Round_2x2, .Round_1x1, .Round_2x2F, .Round_1x1F}
	for i in 0 ..< len(ctx.g.cells) {
		if ctx.claimed[i] {
			continue
		}
		key := key_at(ctx, i)
		style := ctx.b.materials[key].style
		if style != .Round_Plates && style != .Rounds {
			continue
		}
		c := cell_of(ctx.g, i)
		if !is_exposed(ctx.b, c) {
			continue
		}
		list := style == .Rounds ? ROUNDS[:] : ROUND_PLATES[:]
		for id in list {
			if try_brick(ctx, id, c, key) {
				break
			}
		}
	}
}

@(private = "file")
DIRS_4 := [4][2]i32{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}

// A column top at `c` (cells c..c+2 of `key`, empty above) that can slope
// down towards `d`: the three cells beside it are empty, not taken by another
// ramp and supported from below, and the column behind it is solid so the
// ramp continues a mass instead of sprouting from a lone pillar.
@(private = "file")
ramp_ok :: proc(ctx: ^Pack_Ctx, c: Cell, d: [2]i32, key: u8) -> bool {
	g := ctx.g
	if !fits(ctx, c, {1, 1, 3}, key) || get(ctx.b, c + Cell{0, 0, 3}) != EMPTY {
		return false
	}
	n := c + Cell{d.x, d.y, 0}
	for z in i32(0) ..< 3 {
		i := grid_index(g, n + Cell{0, 0, z}) // inside: pack() keeps an empty border
		// run_x == -1 marks empty cells already covered by a ramp's slope.
		if g.cells[i] != EMPTY || ctx.run_x[i] == -1 {
			return false
		}
	}
	behind := c + Cell{-d.x, -d.y, 2}
	return get(ctx.b, n - Cell{0, 0, 1}) != EMPTY && get(ctx.b, behind) != EMPTY
}

@(private = "file")
ramp_pass :: proc(ctx: ^Pack_Ctx) {
	g := ctx.g
	for i in 0 ..< len(g.cells) {
		if ctx.claimed[i] {
			continue
		}
		key := key_at(ctx, i)
		if !ctx.b.materials[key].ramps {
			continue
		}
		c := cell_of(g, i)
		// Collect valid directions; pick one at random for variety.
		valid: [4][2]i32
		nvalid := 0
		for d in DIRS_4 {
			if ramp_ok(ctx, c, d, key) {
				valid[nvalid] = d
				nvalid += 1
			}
		}
		if nvalid == 0 {
			continue
		}
		d := valid[rng_int(&ctx.b.rng, 0, nvalid)]
		p := Cell{abs(d.y), abs(d.x), 0} // width direction (+X or +Y)
		w: i32 = 1
		if ramp_ok(ctx, c + p, d, key) {
			w = 2
			if ramp_ok(ctx, c + 2 * p, d, key) && ramp_ok(ctx, c + 3 * p, d, key) {
				w = 4
			}
		}
		id := w == 4 ? Brick_ID.Ramp45_4x : w == 2 ? Brick_ID.Ramp45_2x : Brick_ID.Ramp45_1x
		n := Cell{d.x, d.y, 0}
		lo := cell_min(c, c + n)
		for z in i32(0) ..< 3 {
			for k in i32(0) ..< w {
				hi_cell := c + p * k + Cell{0, 0, z}
				lo_cell := hi_cell + n
				ctx.claimed[grid_index(g, hi_cell)] = true
				ctx.claimed[grid_index(g, lo_cell)] = true
				ctx.run_x[grid_index(g, lo_cell)] = -1
			}
		}
		emit(ctx, id, lo, ramp_angle_for_direction(d), key)
	}
}

// Tall variants of 3-plate bricks: [0] = 3x height (9 plates), [1] = 5x height
// (15 plates). Brick_ID(0) (.B1x1) is used as "none" since it's never tall.
@(private = "file")
tall_variants :: proc(id: Brick_ID) -> (x3, x5: Brick_ID, ok: bool) {
	#partial switch id {
	case .B1x1:
		return .B1x1, .B1x1x5, true
	case .B1x2:
		return .B1x1, .B1x2x5, true
	case .B1x3:
		return .B1x1, .B1x3x5, true
	case .B1x4:
		return .B1x1, .B1x4x5, true
	case .B1x6:
		return .B1x1, .B1x6x5, true
	case .B1x12:
		return .B1x1, .B1x12x5, true
	case .B2x2:
		return .B2x2x3, .B2x2x5, true
	case .B2x3:
		return .B1x1, .B2x3x5, true
	case .B2x4:
		return .B2x4x3, .B2x4x5, true
	case .B2x6:
		return .B2x6x3, .B2x6x5, true
	}
	return .B1x1, .B1x1, false
}

@(private = "file")
Column_Key :: struct {
	pos:   Cell,
	id:    Brick_ID,
	angle: u8,
	color: u8,
	fx:    [2]u8,
}

// Merges vertical runs of identical 3-plate bricks (bricks[from:]) into 9- and
// 15-plate tall bricks.
@(private)
merge_columns :: proc(bricks: ^[dynamic]Brick, from: int) {
	index := make(map[Column_Key]int, allocator = context.temp_allocator)
	for b, i in bricks[from:] {
		if _, _, ok := tall_variants(b.id); ok {
			index[Column_Key{b.pos, b.id, b.angle, b.color, {b.color_fx, b.shape_fx}}] = from + i
		}
	}
	consumed := make([]bool, len(bricks), context.temp_allocator)
	merged := make([dynamic]Brick, context.temp_allocator)
	chain := make([dynamic]int, context.temp_allocator)
	for i in from ..< len(bricks) {
		b := bricks[i]
		x3, x5, ok := tall_variants(b.id)
		if !ok || consumed[i] {
			continue
		}
		key := Column_Key{b.pos, b.id, b.angle, b.color, {b.color_fx, b.shape_fx}}
		// only start chains at their bottom brick
		below := key
		below.pos.z -= 3
		if j, found := index[below]; found && !consumed[j] {
			continue
		}
		clear(&chain)
		for {
			j, found := index[key]
			if !found || consumed[j] {
				break
			}
			append(&chain, j)
			key.pos.z += 3
		}
		k := 0
		for k < len(chain) {
			left := len(chain) - k
			tall := Brick_ID.B1x1
			take := 1
			if left >= 5 {
				tall, take = x5, 5
			} else if left >= 3 && x3 != .B1x1 {
				tall, take = x3, 3
			}
			if take > 1 {
				nb := bricks[chain[k]]
				nb.id = tall
				append(&merged, nb)
				for t in 0 ..< take {
					consumed[chain[k + t]] = true
				}
			}
			k += take
		}
	}
	// compact: drop consumed bricks, append merged ones
	w := from
	for i in from ..< len(bricks) {
		if !consumed[i] {
			bricks[w] = bricks[i]
			w += 1
		}
	}
	resize(bricks, w)
	append(bricks, ..merged[:])
}
