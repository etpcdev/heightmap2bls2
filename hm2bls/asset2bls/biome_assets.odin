package asset2bls

import "core:math"

// Extra generators for the host program's biomes: dry brush, termite mounds,
// basalt columns, crystals, standing stones, graves, jungle undergrowth and
// alien tentacle plants. (Jungle/baobab/alien/charred trees live in
// trees.odin, lava rocks and pebbles in rocks.odin.)

// ---------------------------------------------------------------------------
// Dead shrub / tumbleweed: a tangle of short dry twigs (savanna, dunes,
// canyons, ash wastes).

Dead_Shrub_Params :: struct {
	twigs:  int, // sticks
	radius: f32, // studs
	height: f32,
	colors: [2]RGBA,
}

dead_shrub_params :: proc(scale: f32 = 1) -> Dead_Shrub_Params {
	return Dead_Shrub_Params{twigs = 5, radius = 2.2 * scale, height = 3.6 * scale, colors = {{154, 112, 64, 255}, {107, 78, 46, 255}}}
}

generate_dead_shrub :: proc(p: Dead_Shrub_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	ms := [2]u8{mat(&b, p.colors[0], role = .Wood), mat(&b, p.colors[1], role = .Wood)}
	// Separate bare sticks (1-stud columns, kept apart so they don't merge
	// into a blob), each ending in one or two short side twigs.
	placed := 0
	for _ in 0 ..< p.twigs * 4 {
		if placed >= p.twigs {
			break
		}
		c := to_cell(ring_point({}, p.radius * math.sqrt(rng_float(&r)), rng_float(&r) * math.TAU))
		c.z = 0
		crowded := get(&b, c) != EMPTY
		for d in DIRS_8 {
			crowded ||= get(&b, c + Cell{d.x, d.y, 0}) != EMPTY
		}
		if crowded {
			continue
		}
		h := i32(rng_range(&r, p.height * 0.4, p.height) / PLATE)
		m := ms[placed % 2]
		fill_cells(&b, c, c + Cell{0, 0, h - 1}, m)
		for _ in 0 ..< rng_int(&r, 1, 3) {
			d := rotate_xy({1, 0}, u8(rng_int(&r, 0, 4)))
			z := h - 1 - i32(rng_int(&r, 0, int(h / 2)))
			put(&b, c + Cell{d.x, d.y, z}, m)
			put(&b, c + Cell{d.x, d.y, z + 1}, m)
		}
		placed += 1
	}
	return finish(&b, ASSET_NAMES[.Dead_Shrub], seed, allocator)
}

// ---------------------------------------------------------------------------
// Termite mound: a lumpy, tapering earth spire with side chimneys (savanna).

Termite_Mound_Params :: struct {
	height:   f32, // studs
	radius:   f32,
	chimneys: int,
	colors:   [2]RGBA,
}

termite_mound_params :: proc(scale: f32 = 1) -> Termite_Mound_Params {
	return Termite_Mound_Params{height = 7 * scale, radius = 2.4 * scale, chimneys = 2, colors = {{154, 112, 64, 255}, {184, 147, 63, 255}}}
}

generate_termite_mound :: proc(p: Termite_Mound_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	earth := add_material(&b, Material{color = p.colors[0], grain = {1, 1, 3}, role = .Stone})
	light := add_material(&b, Material{color = p.colors[1], grain = {1, 1, 3}, role = .Stone})
	add_lumpy_cone(&b, {0, 0, 0}, p.radius, p.height, earth)
	for i in 0 ..< p.chimneys {
		a := rng_float(&r) * math.TAU
		at := ring_point({}, p.radius * 0.55, a)
		add_lumpy_cone(&b, at, p.radius * 0.45, p.height * rng_range(&r, 0.45, 0.7), i % 2 == 0 ? light : earth)
	}
	return finish(&b, ASSET_NAMES[.Termite_Mound], seed, allocator)
}

// Cone whose radius wobbles with noise; base on z = 0.
@(private)
add_lumpy_cone :: proc(b: ^Builder, at: Vec3, radius, height: f32, m: u8) {
	lo, hi := cells_for_box(at - Vec3{radius * 1.3, radius * 1.3, 0}, at + Vec3{radius * 1.3, radius * 1.3, height})
	for z in max(lo.z, 0) ..= hi.z {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				c := Cell{x, y, z}
				q := cell_center(c) - at
				t := q.z / height
				rad := radius * math.pow(max(0, 1 - t), 0.7) * (1 + 0.22 * noise3(b.noise_seed, cell_center(c) * 0.5))
				if t <= 1 && q.x * q.x + q.y * q.y <= rad * rad {
					put(b, c, m)
				}
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Basalt columns: clustered 2x2 prisms of varying height (volcanic, lava
// fields, scree). They pack into tall 2x2 bricks.

Basalt_Params :: struct {
	columns: int,
	height:  [2]i32, // plates
	colors:  [2]RGBA,
}

basalt_params :: proc(scale: f32 = 1) -> Basalt_Params {
	return Basalt_Params{columns = 9, height = {6, max(9, i32(30 * scale))}, colors = {{46, 46, 52, 255}, {90, 90, 96, 255}}}
}

generate_basalt :: proc(p: Basalt_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	ms := [2]u8{mat(&b, p.colors[0], role = .Stone), mat(&b, p.colors[1], role = .Stone)}
	// columns on a 2-stud grid, spiralling outwards, tallest in the middle
	OFFS := [?][2]i32{{0, 0}, {2, 0}, {0, 2}, {-2, 0}, {0, -2}, {2, 2}, {-2, 2}, {-2, -2}, {2, -2}, {4, 0}, {0, 4}, {-4, 0}, {0, -4}, {4, 2}, {-4, -2}, {2, 4}}
	n := min(p.columns, len(OFFS))
	for i in 0 ..< n {
		o := OFFS[i]
		fall := 1 - f32(i) / f32(n + 2)
		h := max(p.height[0], i32(f32(p.height[1]) * fall * rng_range(&r, 0.6, 1.0)))
		fill_cells(&b, {o.x, o.y, 0}, {o.x + 1, o.y + 1, h - 1}, ms[rng_int(&r, 0, 2)])
	}
	return finish(&b, ASSET_NAMES[.Basalt_Columns], seed, allocator)
}

// ---------------------------------------------------------------------------
// Crystal cluster: tilted, pointed prisms bursting from a rocky base
// (crystal biome, ice planet, alien desert, volcanic sulfur).

Crystal_Params :: struct {
	crystals: int,
	length:   [2]f32, // studs
	radius:   [2]f32,
	tilt:     f32, // max tilt from vertical (radians)
	colors:   [3]RGBA,
	base:     RGBA, // a = 0: no rock base
	glow:     bool,
}

crystal_params :: proc(scale: f32 = 1) -> Crystal_Params {
	return Crystal_Params {
		crystals = 6,
		length = {3 * scale, 8 * scale},
		radius = {0.7 * scale, 1.3 * scale},
		tilt = 0.6,
		colors = {{94, 216, 242, 255}, {154, 94, 242, 255}, {232, 232, 242, 255}},
		base = {58, 58, 74, 255},
		glow = true,
	}
}

generate_crystals :: proc(p: Crystal_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	fx := p.glow ? FX_GLOW : FX_NONE
	ms: [3]u8
	for c, i in p.colors {
		ms[i] = add_material(&b, Material{color = c, priority = 2, color_fx = fx})
	}
	if p.base.a > 0 {
		base := add_material(&b, Material{color = p.base, priority = 1, role = .Stone})
		fill_ellipsoid(&b, Ellipsoid{center = {0, 0, 0}, radii = {p.radius[1] * 2, p.radius[1] * 2, p.radius[1]}, noise_amp = 0.3, noise_freq = 0.6, noise_seed = b.noise_seed}, base)
	}
	start := rng_float(&r) * math.TAU
	for i in 0 ..< p.crystals {
		a := start + f32(i) * GOLDEN_ANGLE
		tilt := i == 0 ? 0 : rng_range(&r, 0.15, p.tilt)
		dir := Vec3{math.sin(tilt) * math.cos(a), math.sin(tilt) * math.sin(a), math.cos(tilt)}
		root := ring_point({0, 0, 0.2}, i == 0 ? 0 : rng_range(&r, 0.3, 1) * p.radius[1], a)
		length := i == 0 ? p.length[1] : rng_range(&r, p.length[0], p.length[1])
		rad := rng_range(&r, p.radius[0], p.radius[1])
		// prism body, then a pointed tip
		body := root + dir * length * 0.75
		fill_capsule(&b, root, body, rad, rad, ms[i % 3])
		fill_capsule(&b, body, root + dir * length, rad, 0.1, ms[i % 3])
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Crystal_Cluster], seed, allocator)
}

// ---------------------------------------------------------------------------
// Standing stones: a lone menhir or a small stone circle, lichen-spotted
// (moor, tundra, graveyard).

Standing_Stones_Params :: struct {
	stones: int, // 1 = single menhir
	height: [2]f32, // studs
	ring:   f32, // circle radius
	stone:  RGBA,
	lichen: RGBA,
}

standing_stones_params :: proc(scale: f32 = 1) -> Standing_Stones_Params {
	return Standing_Stones_Params{stones = 1, height = {5 * scale, 9 * scale}, ring = 6 * scale, stone = {126, 126, 120, 255}, lichen = {169, 184, 106, 255}}
}

generate_standing_stones :: proc(p: Standing_Stones_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	stone := add_material(&b, Material{color = p.stone, grain = {1, 1, 3}, role = .Stone})
	n := max(p.stones, 1)
	start := rng_float(&r) * math.TAU
	for i in 0 ..< n {
		a := start + f32(i) * math.TAU / f32(n)
		at := n == 1 ? Vec3{} : ring_point({}, p.ring, a)
		h := rng_range(&r, p.height[0], p.height[1]) * (n == 1 ? 1 : 0.7)
		w := Vec3{math.cos(a + math.PI / 2), math.sin(a + math.PI / 2), 0} // slab faces the centre
		t := Vec3{-w.y, w.x, 0}
		up := normalize3(UP + Vec3{rng_signed(&r), rng_signed(&r), 0} * 0.08)
		fill_oriented_ellipsoid(&b, at + Vec3{0, 0, h * 0.45}, {w, t, up}, {h * 0.22, max(0.9, h * 0.12), h * 0.55}, stone)
	}
	clear_below(&b, 0)
	lichen := add_material(&b, Material{color = p.lichen, priority = 2})
	add_moss(&b, lichen, 0.3)
	return finish(&b, ASSET_NAMES[.Standing_Stones], seed, allocator)
}

// ---------------------------------------------------------------------------
// Grave: a headstone or cross over a low earth mound, sometimes inside a
// fence made of the default "1x4x2 Fence" brick (graveyard, blood marsh).

Grave_Params :: struct {
	stone: RGBA,
	earth: RGBA,
	moss:  RGBA,
	fence: RGBA,
	fence_chance: f32,
	cross_chance: f32,
}

grave_params :: proc(scale: f32 = 1) -> Grave_Params {
	_ = scale
	return Grave_Params{stone = {184, 184, 172, 255}, earth = {74, 64, 56, 255}, moss = {74, 107, 58, 255}, fence = {46, 46, 52, 255}, fence_chance = 0.35, cross_chance = 0.35}
}

generate_grave :: proc(p: Grave_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	stone := mat(&b, p.stone, .Bricks, 2, role = .Stone)
	earth := mat(&b, p.earth)
	// plot: 3 studs wide (x 1..3), headstone row at y = 1, mound y 2..4
	fill_cells(&b, {1, 2, 0}, {3, 4, 0}, earth)
	put(&b, {2, 3, 1}, earth)
	if rng_chance(&r, p.cross_chance) {
		fill_cells(&b, {2, 1, 0}, {2, 1, 9}, stone)
		fill_cells(&b, {1, 1, 6}, {3, 1, 7}, stone)
	} else {
		h := i32(rng_int(&r, 6, 10))
		fill_cells(&b, {1, 1, 0}, {3, 1, h - 1}, stone)
		put(&b, {1, 1, h - 1}, EMPTY) // rounded shoulders
		put(&b, {3, 1, h - 1}, EMPTY)
	}
	moss := mat(&b, p.moss, .Bricks, 3)
	add_moss(&b, moss, 0.2)
	if rng_chance(&r, p.fence_chance) {
		// pinwheel of four 1x4x2 fences closing a 5x5 square around the plot
		place_brick(&b, .Fence_1x4x2, {0, 0, 0}, p.fence, 0)
		place_brick(&b, .Fence_1x4x2, {4, 0, 0}, p.fence, 1)
		place_brick(&b, .Fence_1x4x2, {1, 4, 0}, p.fence, 0)
		place_brick(&b, .Fence_1x4x2, {0, 1, 0}, p.fence, 1)
	}
	return finish(&b, ASSET_NAMES[.Grave], seed, allocator)
}

// ---------------------------------------------------------------------------
// Jungle plant (elephant ear / banana): a short stalk with large drooping
// leaves (jungle, swamp, alien jungle understorey).

Jungle_Plant_Params :: struct {
	leaves: int,
	size:   f32, // leaf length in studs
	stalk:  RGBA,
	colors: [2]RGBA,
}

jungle_plant_params :: proc(scale: f32 = 1) -> Jungle_Plant_Params {
	return Jungle_Plant_Params{leaves = 4, size = 3 * scale, stalk = {58, 125, 46, 255}, colors = {{52, 179, 74, 255}, {30, 138, 58, 255}}}
}

generate_jungle_plant :: proc(p: Jungle_Plant_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	stalk := mat(&b, p.stalk, role = .Foliage)
	ms := [2]u8{mat(&b, p.colors[0], .Plates, role = .Foliage), mat(&b, p.colors[1], .Plates, role = .Foliage)}
	top := Vec3{0.5, 0.5, p.size * 0.9}
	fill_line(&b, {0.5, 0.5, 0.2}, top, stalk)
	start := rng_float(&r) * math.TAU
	for i in 0 ..< p.leaves {
		a := start + f32(i) * GOLDEN_ANGLE
		out := Vec3{math.cos(a), math.sin(a), 0}
		side := Vec3{-out.y, out.x, 0}
		// leaf blade: an arc of short cross strokes, widest in the middle,
		// rising from the stalk then drooping at the tip
		prev := top
		STEPS :: 8
		for s in 1 ..= STEPS {
			t := f32(s) / STEPS
			pt := top + out * (p.size * t * 0.8) + Vec3{0, 0, p.size * (1.2 * t - 1.5 * t * t)}
			fill_line(&b, prev, pt, ms[i % 2])
			w := p.size * 0.22 * math.sin(t * math.PI)
			fill_line(&b, pt - side * w, pt + side * w, ms[i % 2])
			prev = pt
		}
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Jungle_Plant], seed, allocator)
}

// ---------------------------------------------------------------------------
// Tentacle plant: curling alien stalks with glowing tips (alien jungle,
// alien desert, toxic, fungal).

Tentacle_Plant_Params :: struct {
	stalks: int,
	height: [2]f32, // studs
	stalk:  [2]RGBA,
	tip:    RGBA,
	glow:   bool,
}

tentacle_plant_params :: proc(scale: f32 = 1) -> Tentacle_Plant_Params {
	return Tentacle_Plant_Params{stalks = 4, height = {4 * scale, 8 * scale}, stalk = {{122, 74, 154, 255}, {58, 42, 90, 255}}, tip = {94, 242, 200, 255}, glow = true}
}

generate_tentacle_plant :: proc(p: Tentacle_Plant_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	ms := [2]u8{mat(&b, p.stalk[0]), mat(&b, p.stalk[1])}
	start := rng_float(&r) * math.TAU
	for i in 0 ..< p.stalks {
		a := start + f32(i) * math.TAU / f32(p.stalks)
		h := rng_range(&r, p.height[0], p.height[1])
		curl := rng_range(&r, 1.5, 3.5) // radians of twist along the stalk
		prev := ring_point({0.5, 0.5, 0.2}, 0.8, a)
		SEGS :: 10
		for s in 1 ..= SEGS {
			t := f32(s) / SEGS
			ang := a + curl * t
			// spiral outwards and up, curling over at the top
			rad := 0.8 + 2.2 * t * t
			pt := Vec3{0.5 + math.cos(ang) * rad, 0.5 + math.sin(ang) * rad, h * math.sin(t * math.PI * 0.6)}
			fill_capsule(&b, prev, pt, lerp(0.7, 0.35, t), lerp(0.7, 0.35, t), ms[i % 2])
			prev = pt
		}
		// glowing bulb at the tip
		place_touching(&b, .Round_1x1, to_cell(prev) + Cell{0, 0, 1}, p.tip, p.glow ? FX_GLOW : FX_NONE)
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Tentacle_Plant], seed, allocator)
}
