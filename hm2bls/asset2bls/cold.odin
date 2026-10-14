package asset2bls

import "core:math"

// Cold-climate ground detail: ice spike clusters, wind-sculpted snow drifts
// and stacked-stone cairns (trail markers).

// ---------------------------------------------------------------------------
// Ice spikes: a cluster of tilted, tapered ice crystals bursting from a low
// ice base (glacier, ice planet, snowfield). Pale blue/white, colour only
// (no transparency in the engine) and deliberately no glow.

Ice_Spikes_Params :: struct {
	spikes: int,
	length: [2]f32, // studs
	radius: [2]f32,
	tilt:   f32, // max tilt from vertical (radians)
	colors: [3]RGBA,
	base:   RGBA,
}

ice_spikes_params :: proc(scale: f32 = 1) -> Ice_Spikes_Params {
	return Ice_Spikes_Params {
		spikes = 7,
		length = {4 * scale, 10 * scale},
		radius = {0.6 * scale, 1.2 * scale},
		tilt = 0.55,
		colors = {{142, 237, 244, 255}, {255, 255, 255, 255}, {229, 229, 229, 255}},
		base = {26, 117, 195, 255},
	}
}

generate_ice_spikes :: proc(p: Ice_Spikes_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	ms: [3]u8
	for c, i in p.colors {
		ms[i] = add_material(&b, Material{color = c, priority = 2})
	}
	base := add_material(&b, Material{color = p.base, priority = 1, role = .Stone})
	fill_ellipsoid(&b, Ellipsoid{center = {0, 0, 0}, radii = {p.radius[1] * 2.2, p.radius[1] * 2.2, p.radius[1] * 1.2}, noise_amp = 0.3, noise_freq = 0.6, noise_seed = b.noise_seed}, base)
	start := rng_float(&r) * math.TAU
	for i in 0 ..< p.spikes {
		a := start + f32(i) * GOLDEN_ANGLE
		tilt := i == 0 ? 0 : rng_range(&r, 0.15, p.tilt)
		dir := Vec3{math.sin(tilt) * math.cos(a), math.sin(tilt) * math.sin(a), math.cos(tilt)}
		root := ring_point({0, 0, 0.2}, i == 0 ? 0 : rng_range(&r, 0.3, 1) * p.radius[1], a)
		length := i == 0 ? p.length[1] : rng_range(&r, p.length[0], p.length[1])
		rad := rng_range(&r, p.radius[0], p.radius[1])
		body := root + dir * length * 0.75
		fill_capsule(&b, root, body, rad, rad, ms[i % 3])
		fill_capsule(&b, body, root + dir * length, rad, 0.1, ms[i % 3])
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Ice_Spikes], seed, allocator)
}

// ---------------------------------------------------------------------------
// Snow drift: a low wind-sculpted mound of snow, solid (keeps collision).
// The profile is a skewed hemisphere: the windward side is a gentle tail,
// the leeward side drops steeply. Brick-layer grain plus ramp capping gives
// the smooth stepped look.

Snow_Drift_Params :: struct {
	radii: Vec3, // studs (x along the wind when generated)
	skew:  f32, // leeward shift per stud of height
	snow:  RGBA,
	crust: RGBA, // wind-packed shadow tone
}

snow_drift_params :: proc(scale: f32 = 1) -> Snow_Drift_Params {
	return Snow_Drift_Params{radii = {4.2 * scale, 3.0 * scale, 1.4 * scale}, skew = 0.5, snow = {255, 255, 255, 255}, crust = {191, 191, 191, 255}}
}

generate_snow_drift :: proc(p: Snow_Drift_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	snow := add_material(&b, Material{color = p.snow, priority = 1, ramps = true, grain = {1, 1, 3}})
	crust := add_material(&b, Material{color = p.crust, priority = 1, ramps = true, grain = {1, 1, 3}})
	// random wind direction; the mound elongates and leans downwind
	wind_a := rng_float(&r) * math.TAU
	cos_a := math.cos(wind_a)
	sin_a := math.sin(wind_a)
	center := Vec3{0, 0, 0}
	pad := p.radii * 1.4
	lo, hi := cells_for_box(center - pad, center + pad)
	nseed := b.noise_seed + 11
	for z in lo.z ..= hi.z {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				c := Cell{x, y, z}
				q := cell_center(c) - center
				// wind frame: u along the wind, v across it
				u := q.x * cos_a + q.y * sin_a - p.skew * q.z
				v := -q.x * sin_a + q.y * cos_a
				d := Vec3{u / p.radii.x, v / p.radii.y, q.z / p.radii.z}
				limit: f32 = 1 + 0.15 * fbm3(nseed, cell_center(c) * 0.35, 2)
				if dot3(d, d) <= limit * limit {
					put(&b, c, snow)
				}
			}
		}
	}
	Crust_Data :: struct {
		seed:  i64,
		crust: u8,
	}
	cd := Crust_Data{nseed + 23, crust}
	for m in 1 ..< len(b.materials) {
		if u8(m) == crust {
			continue
		}
		recolor(&b, u8(m), crust, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			d := (^Crust_Data)(data)
			// wind-packed streaks on exposed faces
			return is_exposed(b, c) && noise3(d.seed, cell_center(c) * 0.5) > 0.35
		}, &cd)
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Snow_Drift], seed, allocator)
}

// ---------------------------------------------------------------------------
// Cairn: a stacked pile of flat stones, decreasing to the top (trail
// marker for tundra, moor, scree, storm world). Grey Stone role so moss and
// snow attributes apply; alternating tones keep the slab lines visible.

Cairn_Params :: struct {
	stones:        int,
	base_radius:   f32, // studs
	stone_height:  f32, // full height of one slab, studs
	stone:         RGBA,
	stone_dark:    RGBA,
}

cairn_params :: proc(scale: f32 = 1) -> Cairn_Params {
	return Cairn_Params{stones = 5, base_radius = 2.6 * scale, stone_height = 1.1 * scale, stone = {191, 191, 191, 255}, stone_dark = {127, 127, 127, 255}}
}

generate_cairn :: proc(p: Cairn_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	light := add_material(&b, Material{color = p.stone, priority = 1, role = .Stone})
	dark := add_material(&b, Material{color = p.stone_dark, priority = 1, role = .Stone})
	z_cursor: f32 = 0
	denom := f32(max(p.stones - 1, 1))
	for i in 0 ..< p.stones {
		t := f32(i) / denom
		rx := p.base_radius * (1 - 0.62 * t) * rng_range(&r, 0.9, 1.05)
		ry := rx * rng_range(&r, 0.75, 0.9)
		rz := p.stone_height * 0.5 * rng_range(&r, 0.85, 1.1) * (1 - 0.15 * t)
		a := rng_float(&r) * math.TAU
		off := ring_point({}, rng_range(&r, 0, 0.6) * (1 - t * 0.5), a)
		center := Vec3{off.x, off.y, z_cursor + rz}
		m := i % 2 == 0 ? light : dark
		fill_ellipsoid(&b, Ellipsoid{center = center, radii = {rx, ry, rz}, noise_amp = 0.18, noise_freq = 0.55, noise_seed = b.noise_seed + i64(i * 13)}, m)
		z_cursor += rz * 2 - 0.4
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Cairn], seed, allocator)
}
