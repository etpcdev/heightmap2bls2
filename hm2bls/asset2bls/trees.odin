package asset2bls

import "core:math"

// Trees. Broadleaf species grow a branch skeleton (recursive splitting by
// default, optionally space colonization or an L-system) which is rasterised
// as tapered wood capsules plus noisy leaf blobs. Spruce and palm use
// dedicated builders because their structure is so regular. None of them use
// Blockland's "Pine Tree" brick.

Tree_Species :: enum u8 {
	Oak,
	Birch,
	Willow,
	Acacia,
	Spruce,
	Palm,
	Cherry,
	Maple,
	Jungle, // tall, buttressed, flat layered crown, hanging vines
	Baobab, // fat bottle trunk, short stubby crown
	Alien, // twisting L-system trunk with glowing bulbs
}

Tree_Algorithm :: enum u8 {
	Recursive,
	Colonization,
	L_System,
}

Tree_Params :: struct {
	species:       Tree_Species,
	algorithm:     Tree_Algorithm,
	recursive:     Recursive_Config,
	colonization:  Colonization_Config,
	height:        f32, // spruce / palm overall height in studs
	bark:          RGBA,
	bark_accent:   RGBA, // birch marks, palm rings, spruce trunk
	leaves:        [3]RGBA,
	leaf_style:    Pack_Style,
	leaf_noise:    f32,
	has_leaves:    bool,
	roots:         int,
	ground_sink:   i32, // plates of trunk below z = 0 (0: the host decides whether it can bury anything)
	willow_strands: int, // hanging strands per leaf blob (willow)
	fruit:         RGBA, // palm coconuts
	leaf_grain:    [3]i32, // foliage snapping grain (see snap_grain)
	vines:         RGBA, // a > 0: hanging strands use this colour (jungle)
	bulbs:         RGBA, // a > 0: glowing round bulbs at branch tips (alien)
}

// Species presets. `r` adds natural size variation; `scale` scales all
// lengths.
tree_params :: proc(species: Tree_Species, r: ^Rng, scale: f32 = 1) -> Tree_Params {
	s := scale * (0.85 + rng_float(r) * 0.3)
	p := Tree_Params {
		species     = species,
		leaf_style  = .Bricks,
		leaf_noise  = 0.3,
		has_leaves  = true,
		roots       = 4,
		ground_sink = 0,
		bark        = {92, 52, 20, 255},
		bark_accent = {58, 38, 24, 255},
		leaves      = {{40, 120, 50, 255}, {56, 130, 46, 255}, {30, 116, 56, 255}},
		leaf_grain  = {2, 2, 3},
	}
	c := &p.recursive
	c^ = Recursive_Config {
		trunk_len       = 8 * s,
		trunk_radius    = 1.3 * s,
		child_len       = 0.75,
		child_radius    = 0.7,
		radius_lerp     = true,
		leaf_radius_min = 2.2 * s,
		leaf_radius_max = 2.8 * s,
		straightness    = 0.35,
		max_depth       = 3,
		splits_min      = 3.5,
		splits_max      = 5,
		split_min       = 0.6,
		split_max       = 1.3,
		leaf_vscale     = 0.85,
		up_pull         = 0.05,
		min_radius      = 0.35,
	}
	switch species {
	case .Oak:
	case .Maple:
		p.leaves = {{230, 90, 30, 255}, {200, 44, 30, 255}, {240, 170, 40, 255}}
		c.splits_min, c.splits_max = 3, 4
		c.straightness = 0.45
	case .Birch:
		p.bark = {226, 222, 210, 255}
		p.bark_accent = {30, 30, 30, 255}
		p.leaves = {{118, 170, 70, 255}, {156, 196, 88, 255}, {100, 150, 60, 255}}
		p.roots = 0
		c.trunk_len = 15 * s
		c.trunk_radius = 0.7 * s
		c.child_len = 0.42
		c.child_radius = 0.6
		c.leaf_radius_min, c.leaf_radius_max = 2.4 * s, 3.1 * s
		c.straightness = 0.6
		c.splits_min, c.splits_max = 2, 3
		c.split_min, c.split_max = 0.45, 1.1
		c.leaf_vscale = 0.65
		c.up_pull = 0.12
	case .Willow:
		p.leaves = {{118, 170, 70, 255}, {98, 150, 60, 255}, {130, 180, 80, 255}}
		p.willow_strands = 4
		c.trunk_len = 7 * s
		c.trunk_radius = 1.4 * s
		c.child_len = 0.8
		c.child_radius = 0.65
		c.leaf_radius_min, c.leaf_radius_max = 1.6 * s, 2.1 * s
		c.straightness = 0.2
		c.splits_min, c.splits_max = 3, 4
		c.gravity = 0.18
		c.up_pull = 0
	case .Acacia:
		p.bark = {110, 74, 44, 255}
		p.leaves = {{98, 120, 52, 255}, {84, 110, 40, 255}, {110, 130, 60, 255}}
		p.roots = 2
		c.trunk_len = 6 * s
		c.trunk_radius = 1.0 * s
		c.child_len = 0.85
		c.child_radius = 0.7
		c.leaf_radius_min, c.leaf_radius_max = 3.6 * s, 4.6 * s
		c.straightness = 0.3
		c.splits_min, c.splits_max = 2, 2.5
		c.split_min, c.split_max = 0.95, 1.1
		c.leaf_vscale = 0.22
		c.proportionality = 1
		c.up_pull = 0.08
	case .Cherry:
		p.bark = {69, 37, 17, 255}
		p.leaves = {{220, 150, 165, 255}, {240, 160, 200, 255}, {200, 120, 130, 255}}
		p.leaf_style = .Round_Plates
		c.trunk_len = 5 * s
		c.trunk_radius = 1.0 * s
		c.child_len = 0.9
		c.splits_min, c.splits_max = 2, 3
		c.split_min, c.split_max = 0.75, 1.3
		c.straightness = 0.5
		c.leaf_radius_min, c.leaf_radius_max = 2.2 * s, 2.8 * s
		c.leaf_vscale = 0.75
	case .Jungle:
		p.leaves = {{30, 138, 58, 255}, {52, 179, 74, 255}, {21, 122, 58, 255}}
		p.bark = {92, 74, 47, 255}
		p.vines = {46, 107, 52, 255}
		p.willow_strands = 2
		p.roots = 6
		c.trunk_len = 15 * s
		c.trunk_radius = 1.5 * s
		c.child_len = 0.5
		c.child_radius = 0.55
		c.max_depth = 2
		c.splits_min, c.splits_max = 4, 6
		c.split_min, c.split_max = 0.8, 1.05
		c.straightness = 0.25
		c.up_pull = 0.12
		c.leaf_radius_min, c.leaf_radius_max = 3.4 * s, 4.4 * s
		c.leaf_vscale = 0.35
	case .Baobab:
		p.leaves = {{122, 143, 63, 255}, {98, 120, 52, 255}, {110, 130, 60, 255}}
		p.bark = {154, 112, 64, 255}
		p.roots = 0
		c.trunk_len = 7 * s
		c.trunk_radius = 2.8 * s
		c.child_len = 0.55
		c.child_radius = 0.3
		c.max_depth = 2
		c.splits_min, c.splits_max = 5, 7
		c.split_min, c.split_max = 0.95, 1.05
		c.straightness = 0.1
		c.up_pull = 0.25
		c.leaf_radius_min, c.leaf_radius_max = 1.4 * s, 1.9 * s
		c.leaf_vscale = 0.6
	case .Alien:
		p.algorithm = .L_System
		p.bark = {58, 42, 90, 255}
		p.leaves = {{0, 184, 154, 255}, {0, 122, 104, 255}, {94, 242, 200, 255}}
		p.bulbs = {94, 242, 200, 255}
		p.has_leaves = false
		p.roots = 3
		c.trunk_len = 9 * s
		c.trunk_radius = 1.1 * s
	case .Spruce:
		p.height = 22 * s
		p.bark = {82, 54, 32, 255}
		p.leaves = {{30, 72, 62, 255}, {44, 92, 76, 255}, {34, 80, 66, 255}}
		p.leaf_style = .Plates
		p.leaf_grain = {1, 1, 1}
		p.roots = 0
		p.leaf_noise = 0.12
	case .Palm:
		p.height = 15 * s
		p.bark = {150, 108, 68, 255}
		p.bark_accent = {110, 74, 44, 255}
		p.leaves = {{84, 148, 58, 255}, {60, 120, 46, 255}, {98, 150, 60, 255}}
		p.leaf_style = .Plates
		p.leaf_grain = {1, 1, 1}
		p.roots = 0
		p.fruit = {100, 49, 0, 255}
	}
	// Space colonization equivalent of the recursive preset.
	p.colonization = Colonization_Config {
		trunk_height   = c.trunk_len * 0.65,
		crown_height   = c.trunk_len * 1.3,
		crown_radius   = c.trunk_len * 0.75,
		shape          = species == .Acacia ? .Inverted_Cone : species == .Birch ? .Ellipsoid : .Hemisphere,
		attractors     = 260,
		influence      = c.trunk_len * 0.9,
		kill           = 1.6,
		step           = 1.0,
		max_iterations = 80,
		tropism        = {0, 0, species == .Willow ? -0.35 : 0.08},
		tip_radius     = 0.35,
		pipe_exponent  = 2.4,
		max_radius     = c.trunk_radius,
		leaf_radius    = c.leaf_radius_min * 0.6,
		leaf_vscale    = c.leaf_vscale,
	}
	return p
}

// Structural effect of attributes on a tree preset: age scales size,
// trunk girth (thicker with age), branching depth and roots; exposure
// stunts and flattens the crown (krummholz); wind leans the trunk and
// pulls branches downwind. Leaf cover (vigor, burn, flagging) is applied
// while building; colours (drought, char, dead bark) by finish().
apply_tree_attributes :: proc(p: ^Tree_Params, at: Attributes) {
	k := age_size(at.age) * exposure_stunt(at.exposure)
	girth := math.pow(age_size(at.age), 1.3) * lerp(1, 1.2, saturate((at.age - 0.85) / 0.15))
	leaf_k := math.pow(k, 0.7)
	c := &p.recursive
	c.trunk_len *= k
	c.trunk_radius *= girth
	c.leaf_radius_min *= leaf_k
	c.leaf_radius_max *= leaf_k
	c.leaf_vscale *= lerp(1, 0.55, saturate((at.exposure - 0.5) / 0.5))
	if at.age < 0.15 {
		// sapling: a stem with a couple of twigs
		c.max_depth = min(c.max_depth, 1)
		c.splits_min, c.splits_max = 2, 3
	} else if at.age < 0.35 {
		c.max_depth = max(1, c.max_depth - 1)
	}
	if at.age < 0.3 {
		p.roots = 0
	} else if at.age > 0.85 {
		p.roots += 2
	}
	p.height *= k
	col := &p.colonization
	col.trunk_height *= k
	col.crown_height *= k
	col.crown_radius *= k
	col.influence *= k
	col.max_radius *= girth
	col.leaf_radius *= leaf_k
	if ws := wind_strength(at); ws > 0.01 {
		d := normalize3({at.wind.x, at.wind.y, 0})
		c.wind = d * ws * 0.35
		col.tropism += d * ws * 0.3
		col.offset = d * ws * col.crown_radius * 0.5
	}
}

// Whether a leaf blob survives vigor/burn and, on the windward side of an
// exposed tree, wind-flagging (branches survive only in the lee).
@(private = "file")
keep_leaf :: proc(at: Attributes, l: Leaf_Blob, r: ^Rng) -> bool {
	if !rng_chance(r, foliage_keep(at)) {
		return false
	}
	if at.age > 0.85 && rng_chance(r, 0.15) {
		return false // ancient: dead limbs
	}
	ws := wind_strength(at)
	if ws > 0.05 {
		windward := -dot3(normalize3({l.center.x, l.center.y, 0}, {}), normalize3({at.wind.x, at.wind.y, 0}))
		if windward > 0.2 && rng_chance(r, ws * at.exposure * 1.5) {
			return false
		}
	}
	return true
}

// Floating foliage chunks up to this many cells are removed from trees.
TREE_PRUNE_CELLS :: 400

generate_tree :: proc(p: Tree_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	b.prune_floating = TREE_PRUNE_CELLS
	p := p
	apply_tree_attributes(&p, b.attrs)
	switch p.species {
	case .Spruce:
		build_spruce(&b, p)
	case .Palm:
		build_palm(&b, p)
	case .Oak, .Birch, .Willow, .Acacia, .Cherry, .Maple, .Jungle, .Baobab, .Alien:
		build_broadleaf(&b, p)
	}
	clear_below(&b, -p.ground_sink)
	return finish(&b, ASSET_NAMES[TREE_KIND[p.species]], seed, allocator)
}

@(private)
TREE_KIND := [Tree_Species]Asset_Kind {
	.Oak    = .Oak,
	.Birch  = .Birch,
	.Willow = .Willow,
	.Acacia = .Acacia,
	.Spruce = .Spruce,
	.Palm   = .Palm,
	.Cherry = .Cherry,
	.Maple  = .Maple,
	.Jungle = .Jungle_Tree,
	.Baobab = .Baobab,
	.Alien  = .Alien_Tree,
}

@(private = "file")
leaf_materials :: proc(b: ^Builder, p: Tree_Params) -> [3]u8 {
	ms: [3]u8
	for c, i in p.leaves {
		ms[i] = add_material(b, Material{color = c, style = p.leaf_style, priority = 2, grain = p.leaf_grain, role = .Foliage})
	}
	return ms
}

@(private = "file")
build_broadleaf :: proc(b: ^Builder, p: Tree_Params) {
	wood := mat(b, p.bark, .Bricks, 1, role = .Wood)
	leaves := leaf_materials(b, p)
	r := rng_fork(&b.rng)
	base := Vec3{0, 0, -f32(p.ground_sink) * PLATE}

	sk: Skeleton
	skeleton_init(&sk, context.temp_allocator)
	switch p.algorithm {
	case .Recursive:
		grow_recursive(&sk, p.recursive, base, &r)
	case .Colonization:
		grow_colonization(&sk, p.colonization, base, &r)
	case .L_System:
		grow_tree_lsystem(&sk, p, base, &r)
	}

	// Root flares: short buttresses that also anchor the trunk on slopes.
	for i in 0 ..< p.roots {
		a := f32(i) * math.TAU / f32(p.roots) + rng_signed(&r) * 0.4
		rr := p.recursive.trunk_radius
		start := Vec3{0, 0, 1.2}
		end := ring_point(Vec3{0, 0, -0.3}, rr * 2.2, a)
		append(&sk.segments, Segment{start, end, rr * 0.75, 0.4, 0})
	}

	// vigor, burn, age and wind decide which leaf blobs exist at all
	kept := 0
	for l in sk.leaves {
		if keep_leaf(b.attrs, l, &r) {
			sk.leaves[kept] = l
			kept += 1
		}
	}
	resize(&sk.leaves, kept)

	mats := Skeleton_Materials {
		wood       = wood,
		leaf_noise = p.leaf_noise,
	}
	if p.has_leaves {
		mats.leaves = leaves[:]
	}
	if p.species == .Baobab {
		// bottle-shaped trunk: a fat bulge around the lower trunk
		tr := p.recursive.trunk_radius
		fill_ellipsoid(b, Ellipsoid{center = {0, 0, p.recursive.trunk_len * 0.35}, radii = {tr * 1.25, tr * 1.25, p.recursive.trunk_len * 0.4}}, wood)
	}
	rasterize_skeleton(b, &sk, mats)
	if p.bulbs.a > 0 && blooms_alive(b.attrs) {
		// glowing bulbs hanging from each branch tip
		for l in sk.leaves {
			id := rng_chance(&r, 0.4) ? Brick_ID.Round_2x2F : Brick_ID.Round_1x1
			place_touching(b, id, to_cell(l.center) - Cell{0, 0, 2}, p.bulbs, FX_GLOW)
		}
	}

	if p.willow_strands > 0 && len(sk.leaves) > 0 {
		add_willow_strands(b, &sk, p, leaves[:], &r)
	}
	if p.species == .Birch {
		accent := mat(b, p.bark_accent, .Bricks, 1, role = .Wood)
		Marks :: struct {
			seed: i64,
		}
		marks := Marks{b.noise_seed}
		recolor(b, wood, accent, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			m := (^Marks)(data)
			p := cell_center(c)
			// short horizontal dashes: stretched noise, only on the surface
			return is_exposed(b, c) && noise3(m.seed, Vec3{p.x * 0.9, p.y * 0.9, p.z * 3}) > 0.45
		}, &marks)
	}
}

// Hanging curtains of foliage below each leaf blob (weeping willow).
@(private = "file")
add_willow_strands :: proc(b: ^Builder, sk: ^Skeleton, p: Tree_Params, leaves: []u8, r: ^Rng) {
	// Strands use grain-free twins of the leaf colours so snapping can't
	// erase them, and start from the first empty cell under the canopy in
	// their column so they're always attached.
	strand: [3]u8
	for c, i in p.leaves {
		strand[i] = add_material(b, Material{color = p.vines.a > 0 ? p.vines : c, style = p.leaf_style, priority = 2, role = .Foliage})
	}
	for l in sk.leaves {
		for _ in 0 ..< p.willow_strands {
			a := rng_float(r) * math.TAU
			c := to_cell(ring_point(l.center, l.radius * rng_range(r, 0.2, 0.9), a))
			if get(b, c) == EMPTY {
				continue
			}
			for get(b, c) != EMPTY {
				c.z -= 1
			}
			top := cell_center(c)
			len_ := (top.z - 1.2) * rng_range(r, 0.35, 0.8)
			if len_ <= 0.4 {
				continue
			}
			fill_line(b, top, top - Vec3{0, 0, len_}, strand[rng_int(r, 0, 3)])
		}
	}
	_ = leaves
}

// Broadleaf L-system after ABOP fig. 1.24: each apex splits into three
// lateral branches with a 137.5° divergence-like roll between them.
@(private = "file")
grow_tree_lsystem :: proc(sk: ^Skeleton, p: Tree_Params, base: Vec3, r: ^Rng) {
	rules := [?]L_Rule {
		{'A', "!F[&FL!A]/////[&FL!A]///////[&FL!A]", 1},
		{'A', "!F[&FL!A]//////[&FL!A]", 0.5},
		{'F', "F", 1},
	}
	iterations := max(2, p.recursive.max_depth + 1)
	str := lsystem_expand("FFA", rules[:], iterations, r, context.temp_allocator)
	cfg := Turtle_Config {
		step         = p.recursive.trunk_len * 0.35,
		angle        = 24,
		angle_jitter = 8,
		radius       = p.recursive.trunk_radius,
		radius_decay = 0.7,
		step_decay   = 0.85,
		tropism      = {0, 0, p.species == .Willow ? -1 : 0.3},
		tropism_k    = 0.12,
		leaf_radius  = p.recursive.leaf_radius_max * 0.8,
		leaf_vscale  = p.recursive.leaf_vscale,
	}
	lsystem_interpret(sk, str, cfg, base, UP, r)
}

// Stylised conifer: stacked skirts of foliage that shrink towards the top,
// capped with a cone brick. (Deliberately *not* the Pine Tree brick.)
@(private = "file")
build_spruce :: proc(b: ^Builder, p: Tree_Params) {
	wood := mat(b, p.bark, .Bricks, 1, role = .Wood)
	leaves := leaf_materials(b, p)
	r := rng_fork(&b.rng)
	h := p.height
	trunk_r := max(0.5, h * 0.035)
	tiers := 3 + int(h / 8)
	bare := h * 0.12
	base_r := h * 0.3
	tier_h := (h - bare) / f32(tiers) * 1.1
	thick := max(1.0, h * 0.05)
	// The trunk (plus green leader) runs up to the apex of the highest tier,
	// so every hollow tier hangs off it and the top cone has something to
	// sit on.
	top_z0 := bare + (h * 0.9 - bare) * f32(tiers - 1) / f32(tiers)
	top := top_z0 + tier_h
	// wind leans the whole tree; tiers follow the trunk's offset
	lean := Vec3{}
	if ws := wind_strength(b.attrs); ws > 0.01 {
		lean = normalize3({b.attrs.wind.x, b.attrs.wind.y, 0}) * ws * h * 0.15
	}
	keep := foliage_keep(b.attrs)
	ground := Vec3{0, 0, -f32(p.ground_sink) * PLATE}
	if keep == 0 {
		fill_capsule(b, ground, Vec3{0, 0, top} + lean, trunk_r, trunk_r * 0.5, wood)
	} else {
		// Living spruces: wood stops at the highest tier's base and a green
		// leader carries on to the apex, so no bare trunk shows through the
		// thin top tier under the cone.
		leader := Vec3{0, 0, top_z0} + lean * (top_z0 / top)
		fill_capsule(b, ground, leader, trunk_r, trunk_r * 0.6, wood)
		fill_capsule(b, leader, Vec3{0, 0, top} + lean, trunk_r * 0.6, trunk_r * 0.4, leaves[(tiers - 1) % len(leaves)])
	}
	// Stressed conifers shed their lower (shaded) tiers first and keep a
	// green crown; only dead trees lose the top.
	bare_tiers := keep == 0 ? tiers : tiers - max(1, int(math.round(f32(tiers) * keep)))

	for i in 0 ..< tiers {
		t := f32(i) / f32(tiers)
		z0 := bare + (h * 0.9 - bare) * t
		rad := max(1.2, base_r * (1 - t * 0.85))
		m := leaves[i % len(leaves)]
		off := lean * (z0 / top)
		if i < bare_tiers {
			// dead or shed: bare branch stubs where the tier was
			for k in 0 ..< 7 {
				a := f32(k) * math.TAU / 7 + f32(i)
				from := Vec3{0, 0, z0 + tier_h * 0.8} + off
				fill_line(b, from, ring_point(from - Vec3{0, 0, rad * 0.25}, rad * 0.5, a), wood)
			}
			continue
		}
		lo, hi := cells_for_box(Vec3{-rad - 1, -rad - 1, z0 - 1} + off, Vec3{rad + 1, rad + 1, z0 + tier_h} + off)
		for z in lo.z ..= hi.z {
			for y in lo.y ..= hi.y {
				for x in lo.x ..= hi.x {
					c := Cell{x, y, z}
					q := cell_center(c) - off
					// umbrella shell: surface falls from the trunk to the rim,
					// hollow underneath so each tier reads as a separate layer
					d := length3(Vec3{q.x, q.y, 0})
					edge := rad * (1 + p.leaf_noise * noise3(b.noise_seed + i64(i), q * 0.6))
					surf := z0 + tier_h * (1 - d / edge)
					if d <= edge && q.z <= surf && q.z >= surf - thick {
						put(b, c, m)
					}
				}
			}
		}
	}
	if keep == 0 {
		return // dead spruces have no green tip
	}
	// Tip: a cone resting on the highest occupied cell under its footprint
	// (always free, since nothing is above that height).
	id := rng_chance(&r, 0.5) ? Brick_ID.Cone_2x2x2 : Brick_ID.Cone_1x1
	pos := id == .Cone_1x1 ? Cell{0, 0, 0} : Cell{-1, -1, 0}
	s := rotated_size(id, 0)
	pos.z = b.grid.origin.z
	for y in pos.y ..< pos.y + s.y {
		for x in pos.x ..< pos.x + s.x {
			for z := b.grid.origin.z + b.grid.size.z; z > pos.z; z -= 1 {
				if get(b, Cell{x, y, z - 1}) != EMPTY {
					pos.z = z
					break
				}
			}
		}
	}
	place_brick(b, id, pos, p.leaves[0])
}

// Palm: a curved, ringed trunk with arching pinnate fronds and coconuts.
@(private = "file")
build_palm :: proc(b: ^Builder, p: Tree_Params) {
	wood := mat(b, p.bark, .Bricks, 1, role = .Wood)
	ring := mat(b, p.bark_accent, .Bricks, 1, role = .Wood)
	leaves := leaf_materials(b, p)
	r := rng_fork(&b.rng)
	h := p.height
	lean_a := rng_float(&r) * math.TAU
	if ws := wind_strength(b.attrs); ws > 0.1 {
		lean_a = math.atan2(b.attrs.wind.y, b.attrs.wind.x) // palms lean downwind
	}
	lean := Vec3{math.cos(lean_a), math.sin(lean_a), 0} * h * rng_range(&r, 0.15, 0.3)
	p0 := Vec3{0, 0, -f32(p.ground_sink) * PLATE}
	p1 := Vec3{0, 0, h * 0.5} + lean * 0.2
	p2 := Vec3{0, 0, h} + lean
	bezier :: proc(a, b, c: Vec3, t: f32) -> Vec3 {
		return lerp3(lerp3(a, b, t), lerp3(b, c, t), t)
	}
	SEGS :: 10
	for i in 0 ..< SEGS {
		t0 := f32(i) / SEGS
		t1 := f32(i + 1) / SEGS
		fill_capsule(b, bezier(p0, p1, p2, t0), bezier(p0, p1, p2, t1), lerp(0.95, 0.6, t0), lerp(0.95, 0.6, t1), wood)
	}
	// Rings: every 4th plate of trunk is the darker accent.
	recolor(b, wood, ring, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
		return ((c.z % 4) + 4) % 4 == 0
	})

	top := p2
	fronds := rng_int(&r, 7, 10)
	keep := foliage_keep(b.attrs)
	if keep == 0 && b.attrs.burn < 0.6 {
		fronds = 3 // dead palm: a few dry fronds hang on
	} else {
		fronds = int(math.round(f32(fronds) * keep))
	}
	start_a := rng_float(&r) * math.TAU
	for i in 0 ..< fronds {
		a := start_a + f32(i) * GOLDEN_ANGLE
		dir := Vec3{math.cos(a), math.sin(a), 0}
		side := Vec3{-dir.y, dir.x, 0}
		length := h * rng_range(&r, 0.4, 0.55)
		elev := keep == 0 ? rng_range(&r, -0.3, 0) : rng_range(&r, 0.3, 0.8) // dead fronds hang
		m := leaves[i % len(leaves)]
		prev := top
		STEPS :: 14
		for s in 1 ..= STEPS {
			t := f32(s) / STEPS
			// parabolic arch: rises, then droops below the crown
			pt := top + dir * (length * t) + Vec3{0, 0, length * (elev * t - 0.9 * t * t)}
			fill_line(b, prev, pt, m)
			w := 1.9 * math.sin(t * math.PI) * (1 - 0.3 * t)
			if w > 0.6 {
				droop := Vec3{0, 0, -w * 0.45}
				fill_line(b, pt, pt + side * w + droop, m)
				fill_line(b, pt, pt - side * w + droop, m)
			}
			prev = pt
		}
	}
	// Coconuts tucked under the crown.
	nuts := blooms_alive(b.attrs) ? rng_int(&r, 2, 5) : 0
	for i in 0 ..< nuts {
		a := f32(i) * math.TAU / f32(nuts) + start_a
		place_touching(b, .Round_1x1, to_cell(ring_point(top - Vec3{0, 0, 1.4}, 1.3, a)), p.fruit)
	}
}
