package asset2bls

import "core:math"

// Foliage: bushes (blob clusters, like Minecraft/Veloren shrubs), ferns
// (pinnate fronds grown by an L-system with downward tropism), grass tufts
// and reeds/cattails (thin blades rendered as single-cell lines, which the
// packer merges into tall 1x1 bricks).

Bush_Kind :: enum u8 {
	Leafy,
	Berry,
	Flowering,
}

Bush_Params :: struct {
	kind:        Bush_Kind,
	radius:      f32, // studs
	height:      f32,
	blobs:       int,
	leaves:      [2]RGBA,
	stem:        RGBA,
	accents:     int, // berries / blossoms
	accent:      [2]RGBA,
	leaf_style:  Pack_Style,
}

bush_params :: proc(kind: Bush_Kind, r: ^Rng, scale: f32 = 1) -> Bush_Params {
	s := scale * (0.8 + rng_float(r) * 0.4)
	p := Bush_Params {
		kind       = kind,
		radius     = 3 * s,
		height     = 3.2 * s,
		blobs      = rng_int(r, 3, 7),
		leaves     = {{46, 94, 38, 255}, {60, 120, 46, 255}},
		stem       = {82, 54, 32, 255},
		leaf_style = .Bricks,
	}
	switch kind {
	case .Leafy:
	case .Berry:
		p.accents = rng_int(r, 8, 16)
		p.accent = {{220, 30, 40, 255}, {120, 30, 40, 255}}
	case .Flowering:
		p.accents = rng_int(r, 6, 11)
		p.accent = {{240, 160, 200, 255}, {220, 150, 165, 255}}
		p.leaves = {{34, 70, 30, 255}, {46, 94, 38, 255}}
	}
	return p
}

generate_bush :: proc(p: Bush_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	stem := mat(&b, p.stem, .Bricks, 1, role = .Wood)
	leaves: [2]u8
	for c, i in p.leaves {
		leaves[i] = add_material(&b, Material{color = c, style = p.leaf_style, priority = 2, grain = {1, 1, 3}, role = .Foliage})
	}
	center := Vec3{0, 0, p.height * 0.45}
	keep := foliage_keep(b.attrs)
	for i in 0 ..< p.blobs {
		a := rng_float(&r) * math.TAU
		off := ring_point({}, p.radius * rng_range(&r, 0, 0.55), a)
		c := center + off + Vec3{0, 0, rng_range(&r, -0.2, 0.3) * p.height}
		rad := p.radius * rng_range(&r, 0.45, 0.7)
		if rng_chance(&r, keep) || (i == 0 && keep > 0) {
			fill_ellipsoid(&b, Ellipsoid{center = c, radii = {rad, rad, rad * 0.75}, noise_amp = 0.3, noise_freq = 0.5, noise_seed = b.noise_seed + i64(i)}, leaves[i % 2])
		}
		fill_capsule(&b, Vec3{0, 0, 0}, c, 0.45, 0.3, stem)
	}
	clear_below(&b, 0)
	snap_all(&b) // accents must touch the final (snapped) foliage
	if blooms_alive(b.attrs) {
		add_surface_accents(&b, center, p.accents, p.accent, p.kind == .Flowering ? .Round_2x2F : .Round_1x1F, &r)
	}
	return finish(&b, ASSET_NAMES[BUSH_KIND[p.kind]], seed, allocator)
}

@(private)
BUSH_KIND := [Bush_Kind]Asset_Kind {
	.Leafy     = .Bush,
	.Berry     = .Berry_Bush,
	.Flowering = .Flowering_Bush,
}

// Shoots rays out of `center` and places a small round brick in the first
// free cell past the foliage surface (berries, blossoms, flowers).
@(private)
add_surface_accents :: proc(b: ^Builder, center: Vec3, count: int, colors: [2]RGBA, id: Brick_ID, r: ^Rng) -> int {
	placed := 0
	for i in 0 ..< count * 4 {
		if placed >= count {
			break
		}
		d := rng_unit_vec3(r)
		d.z = abs(d.z) * 0.8 + 0.1 // mostly sideways / upwards
		d = normalize3(d)
		p := center
		inside := false
		for _ in 0 ..< 80 {
			p += d * 0.25
			solid := get(b, to_cell(p)) != EMPTY
			if solid {
				inside = true
			} else if inside {
				break
			}
		}
		if !inside {
			continue
		}
		if touches_solid(b, id, to_cell(p)) && place_brick(b, id, to_cell(p), colors[i % 2]) {
			placed += 1
		}
	}
	return placed
}

// ---------------------------------------------------------------------------

Fern_Params :: struct {
	fronds:      int,
	frond_steps: int, // L-system iterations = leaflet pairs
	step:        f32, // studs per rachis segment
	leaflet:     f32, // leaflet length in studs
	elevation:   f32, // initial frond elevation (radians)
	droop:       f32, // tropism strength pulling fronds down
	leaves:      [2]RGBA,
}

fern_params :: proc(scale: f32 = 1) -> Fern_Params {
	return Fern_Params {
		fronds = 5,
		frond_steps = 9,
		step = 0.85 * scale,
		leaflet = 1.1 * scale,
		elevation = 1.05,
		droop = 0.07,
		leaves = {{60, 120, 46, 255}, {84, 148, 58, 255}},
	}
}

generate_fern :: proc(p: Fern_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	leaves := [2]u8{mat(&b, p.leaves[0], .Plates, 1, role = .Foliage), mat(&b, p.leaves[1], .Plates, 1, role = .Foliage)}
	// Rachis with alternating leaflets that shrink towards the tip.
	rules := [?]L_Rule{{'X', "F[+Y][-Y]!X", 1}, {'Y', "F", 1}}
	frond := lsystem_expand("X", rules[:], p.frond_steps, &r, context.temp_allocator)
	start := rng_float(&r) * math.TAU
	for i in 0 ..< p.fronds {
		a := start + f32(i) * GOLDEN_ANGLE
		elev := p.elevation + rng_signed(&r) * 0.15
		heading := Vec3{math.cos(a) * math.cos(elev), math.sin(a) * math.cos(elev), math.sin(elev)}
		sk: Skeleton
		skeleton_init(&sk, context.temp_allocator)
		cfg := Turtle_Config {
			step         = p.step,
			angle        = 70,
			angle_jitter = 6,
			radius       = 0.2,
			radius_decay = 0.9,
			step_decay   = 0.9,
			tropism      = {0, 0, -1},
			tropism_k    = p.droop,
		}
		lsystem_interpret(&sk, frond, cfg, Vec3{0, 0, 0.2}, heading, &r)
		m := leaves[i % 2]
		for seg in sk.segments {
			// leaflets (deeper than the rachis) are scaled to leaflet length
			if seg.depth > 0 {
				dir := normalize3(seg.b - seg.a)
				fill_line(&b, seg.a, seg.a + dir * p.leaflet * (seg.ra / 0.2), m)
			} else {
				fill_line(&b, seg.a, seg.b, m)
			}
		}
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Fern], seed, allocator)
}

// ---------------------------------------------------------------------------

Grass_Params :: struct {
	blades: int,
	radius: f32, // studs
	height: [2]i32, // blade height range in plates
	tips:   f32, // chance of a 1x1 cone on top of a blade
	colors: [3]RGBA,
}

grass_params :: proc(scale: f32 = 1) -> Grass_Params {
	return Grass_Params {
		blades = 9,
		radius = 2.2 * scale,
		height = {2, max(3, i32(7 * scale))},
		tips = 0.4,
		colors = {{84, 148, 58, 255}, {118, 170, 70, 255}, {128, 140, 70, 255}},
	}
}

// Grass tuft: separate 1x1 columns of varying height, some tipped with a cone
// (blade tips), which reads far better at 1-stud resolution than leaning lines.
generate_grass :: proc(p: Grass_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	ms := [3]u8{mat(&b, p.colors[0], role = .Foliage), mat(&b, p.colors[1], role = .Foliage), mat(&b, p.colors[2], role = .Foliage)}
	placed := 0
	for _ in 0 ..< p.blades * 4 {
		if placed >= p.blades {
			break
		}
		c := to_cell(ring_point({}, p.radius * math.sqrt(rng_float(&r)), rng_float(&r) * math.TAU))
		c.z = 0
		// keep blades apart: skip if this or a neighbouring column is used
		crowded := false
		for d in DIRS_8 {
			crowded ||= get(&b, c + Cell{d.x, d.y, 0}) != EMPTY
		}
		if crowded || get(&b, c) != EMPTY {
			continue
		}
		h := i32(rng_int(&r, int(p.height[0]), int(p.height[1]) + 1))
		m := ms[rng_int(&r, 0, len(ms))]
		fill_cells(&b, c, c + Cell{0, 0, h - 1}, m)
		placed += 1
		if rng_chance(&r, p.tips) {
			place_brick(&b, .Cone_1x1, c + Cell{0, 0, h}, p.colors[0])
		}
	}
	return finish(&b, ASSET_NAMES[.Grass_Tuft], seed, allocator)
}

@(private)
DIRS_8 := [8][2]i32{{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {1, -1}, {-1, 1}, {-1, -1}}

// Thin, slightly leaning blades rooted within `radius` of `at`.
@(private)
add_blades :: proc(b: ^Builder, at: Vec3, count: int, radius: f32, height: [2]f32, lean: f32, ms: []u8, r: ^Rng) {
	for i in 0 ..< count {
		root := ring_point(at, radius * math.sqrt(rng_float(r)), rng_float(r) * math.TAU)
		tilt := rng_float(r) * lean
		az := rng_float(r) * math.TAU
		h := rng_range(r, height[0], height[1])
		dir := Vec3{math.sin(tilt) * math.cos(az), math.sin(tilt) * math.sin(az), math.cos(tilt)}
		fill_line(b, root + Vec3{0, 0, 0.2}, root + dir * h, ms[i % len(ms)])
	}
}

// ---------------------------------------------------------------------------

Reeds_Params :: struct {
	stalks:  int,
	radius:  f32,
	height:  [2]f32,
	heads:   f32, // fraction of stalks carrying a cattail head
	stalk:   RGBA,
	head:    RGBA,
	blades:  int,
}

reeds_params :: proc(scale: f32 = 1) -> Reeds_Params {
	return Reeds_Params {
		stalks = 7,
		radius = 1.8 * scale,
		height = {4.5 * scale, 7.5 * scale},
		heads = 0.6,
		stalk = {98, 120, 52, 255},
		head = {100, 49, 0, 255},
		blades = 8,
	}
}

generate_reeds :: proc(p: Reeds_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	stalk := mat(&b, p.stalk, role = .Foliage)
	for _ in 0 ..< p.stalks {
		root := ring_point({}, p.radius * math.sqrt(rng_float(&r)), rng_float(&r) * math.TAU)
		c := to_cell(root)
		h := i32(rng_range(&r, p.height[0], p.height[1]) / PLATE)
		fill_cells(&b, Cell{c.x, c.y, 0}, Cell{c.x, c.y, h - 1}, stalk)
		if rng_chance(&r, p.heads) {
			// cattail: two stacked 1x1 rounds, then the stalk tip
			// placed as a unit, so a missing head never leaves a floating tip
			if can_place(&b, .Round_1x1, Cell{c.x, c.y, h}) && can_place(&b, .Round_1x1, Cell{c.x, c.y, h + 3}) && get(&b, Cell{c.x, c.y, h + 6}) == EMPTY {
				place_brick(&b, .Round_1x1, Cell{c.x, c.y, h}, p.head)
				place_brick(&b, .Round_1x1, Cell{c.x, c.y, h + 3}, p.head)
				put(&b, Cell{c.x, c.y, h + 6}, stalk)
			}
		}
	}
	ms := [1]u8{stalk}
	add_blades(&b, Vec3{}, p.blades, p.radius, {p.height[0] * 0.5, p.height[0]}, 0.6, ms[:], &r)
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Reeds], seed, allocator)
}
