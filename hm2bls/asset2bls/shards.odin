package asset2bls

import "core:math"

// Shard-batch generators: obsidian/glass shards, impact craters and spore
// pods. (Obsidian shards, crater rims and spore clusters for the volcanic,
// moon/Mars/ash and toxic/fungal worlds.)


// ---------------------------------------------------------------------------
// Obsidian shards: 2-5 sharp black spikes jutting at angles out of a low
// base (volcanic, lava field, ember wastes, shattered earth). A pale tint
// reads as glass shards (glass desert).

Obsidian_Shards_Params :: struct {
	shards:     int,
	length:     [2]f32, // studs
	radius:     [2]f32,
	tilt:       f32, // max tilt from vertical (radians)
	shard:      RGBA,
	shard_dark: RGBA,
	base:       RGBA,
}

obsidian_shards_params :: proc(scale: f32 = 1) -> Obsidian_Shards_Params {
	return Obsidian_Shards_Params {
		shards = 4,
		length = {4 * scale, 9 * scale},
		radius = {0.6 * scale, 1.1 * scale},
		tilt = 0.75,
		shard = {20, 20, 24, 255},
		shard_dark = {46, 46, 52, 255},
		base = {30, 30, 34, 255},
	}
}

generate_obsidian_shards :: proc(p: Obsidian_Shards_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	ms := [2]u8 {
		add_material(&b, Material{color = p.shard, priority = 2, role = .Stone}),
		add_material(&b, Material{color = p.shard_dark, priority = 2, role = .Stone}),
	}
	if p.base.a > 0 {
		base := add_material(&b, Material{color = p.base, priority = 1, role = .Stone})
		fill_ellipsoid(&b, Ellipsoid{center = {0, 0, 0}, radii = {p.radius[1] * 2, p.radius[1] * 2, p.radius[1]}, noise_amp = 0.3, noise_freq = 0.6, noise_seed = b.noise_seed}, base)
	}
	start := rng_float(&r) * math.TAU
	for i in 0 ..< p.shards {
		a := start + f32(i) * GOLDEN_ANGLE
		tilt := i == 0 ? 0.08 : rng_range(&r, 0.25, p.tilt)
		dir := Vec3{math.sin(tilt) * math.cos(a), math.sin(tilt) * math.sin(a), math.cos(tilt)}
		root := ring_point({0, 0, 0.2}, i == 0 ? 0 : rng_range(&r, 0.3, 1) * p.radius[1], a)
		length := i == 0 ? p.length[1] : rng_range(&r, p.length[0], p.length[1])
		rad := rng_range(&r, p.radius[0], p.radius[1])
		body := root + dir * length * 0.72
		fill_capsule(&b, root, body, rad, rad * 0.7, ms[i % 2])
		fill_capsule(&b, body, root + dir * length, rad * 0.7, 0.1, ms[i % 2])
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Obsidian_Shards], seed, allocator)
}

// ---------------------------------------------------------------------------
// Impact crater: a shallow raised ring rim of rubble around a flat floor at
// z = 0 (never dug below ground), plus scattered ejecta stones. The floor
// disc connects everything; ejecta rest on the ground.

Impact_Crater_Params :: struct {
	radius:     f32, // outer rim radius, studs
	rim_height: f32, // studs above the floor
	ejecta:     int,
	rim:        RGBA,
	floor:      RGBA,
}

impact_crater_params :: proc(scale: f32 = 1) -> Impact_Crater_Params {
	return Impact_Crater_Params {
		radius = 8 * scale,
		rim_height = 2.4 * scale,
		ejecta = 5,
		rim = {122, 122, 128, 255},
		floor = {90, 90, 96, 255},
	}
}

generate_impact_crater :: proc(p: Impact_Crater_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	rim := add_material(&b, Material{color = p.rim, priority = 2, ramps = true, role = .Stone})
	floor := add_material(&b, Material{color = p.floor, priority = 1, role = .Stone})
	R := p.radius
	inner := R * 0.6
	// floor disc under the whole crater so the rim always sits on something
	// and every ejecta-adjacent cell stays connected through the ground plane
	Fr := i32(math.ceil(R)) + 1
	for y in -Fr ..= Fr {
		for x in -Fr ..= Fr {
			d := math.sqrt(f32(x * x + y * y))
			if d <= R {
				put(&b, {x, y, 0}, floor)
			}
		}
	}
	// raised rubble ring: profile peaks mid-ring, wobbled with noise
	for y in -Fr ..= Fr {
		for x in -Fr ..= Fr {
			q := Vec3{f32(x) + 0.5, f32(y) + 0.5, 0}
			d := math.sqrt(q.x * q.x + q.y * q.y)
			if d < inner || d > R {
				continue
			}
			t := (d - inner) / max(R - inner, 0.001)
			prof := math.sin(t * math.PI)
			wobble := 1 + 0.3 * noise3(b.noise_seed + 13, Vec3{q.x * 0.4, q.y * 0.4, 0})
			h := (0.4 + p.rim_height * math.pow(max(prof, 0), 0.8) * wobble)
			plates := i32(math.ceil(h / PLATE))
			for z in i32(1) ..< plates {
				put(&b, {x, y, z}, rim)
			}
		}
	}
	// ejecta stones outside the rim
	start := rng_float(&r) * math.TAU
	for i in 0 ..< p.ejecta {
		a := start + f32(i) * math.TAU / f32(max(p.ejecta, 1)) + rng_signed(&r) * 0.3
		dist := R + rng_range(&r, 1.5, 4.5)
		at := Vec3{math.cos(a) * dist, math.sin(a) * dist, 0.5}
		rad := rng_range(&r, 0.7, 1.4) * max(p.radius / 8, 0.6)
		fill_ellipsoid(&b, Ellipsoid{center = at, radii = {rad, rad, rad * 0.7}, noise_amp = 0.25, noise_freq = 0.6, noise_seed = b.noise_seed + i64(i)}, rim)
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Impact_Crater], seed, allocator)
}

// ---------------------------------------------------------------------------
// Spore pods: a small cluster of bulbous glowing pods on short stalks
// (toxic, fungal, mushroom world, alien jungle). Variant 1 (Biome_Entry
// variant field) disables the glow for gas giant skies.

Spore_Pods_Params :: struct {
	pods:       int,
	height:     [2]f32, // stalk height, studs
	pod_radius: [2]f32,
	stalk:      RGBA,
	pod:        [2]RGBA,
	glow:       bool,
}

spore_pods_params :: proc(scale: f32 = 1) -> Spore_Pods_Params {
	return Spore_Pods_Params {
		pods = 4,
		height = {2.5 * scale, 4.5 * scale},
		pod_radius = {0.7 * scale, 1.05 * scale},
		stalk = {58, 168, 74, 255},
		pod = {{122, 216, 26, 255}, {232, 232, 58, 255}},
		glow = true,
	}
}

generate_spore_pods :: proc(p: Spore_Pods_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	stalk := mat(&b, p.stalk, role = .Foliage)
	fx := p.glow ? FX_GLOW : FX_NONE
	pods: [2]u8
	for c, i in p.pod {
		pods[i] = add_material(&b, Material{color = c, style = .Rounds, priority = 2, color_fx = fx, role = .Bloom})
	}
	start := rng_float(&r) * math.TAU
	for i in 0 ..< p.pods {
		a := start + f32(i) * GOLDEN_ANGLE
		dist := i == 0 ? 0 : rng_range(&r, 1.2, 2.5)
		root := ring_point({0.5, 0.5, 0.2}, dist, a)
		h := rng_range(&r, p.height[0], p.height[1])
		lean := Vec3{rng_signed(&r), rng_signed(&r), 0} * 0.5
		top := root + Vec3{0, 0, h} + lean
		fill_capsule(&b, root, top, 0.45, 0.3, stalk)
		rad := rng_range(&r, p.pod_radius[0], p.pod_radius[1])
		center := top + Vec3{0, 0, rad * 0.4}
		fill_ellipsoid(&b, Ellipsoid{center = center, radii = {rad, rad * 0.9, rad}}, pods[i % 2])
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Spore_Pods], seed, allocator)
}
