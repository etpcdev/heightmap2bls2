package asset2bls

import "core:math"

// Rocks. The boulder model follows the common "noise-displaced sphere cut by
// random planes" recipe used by Houdini/ZBrush rock workflows and procedural
// rock tools: fBm displacement gives lumps, while a handful of half-space cuts
// give the flat faces and blunt edges that make a blob read as stone. Moss is
// grown on upward-facing cells with low-frequency noise, strata are horizontal
// noise bands, and 45° ramps cap the stepped ledges.

Rock_Kind :: enum u8 {
	Boulder,
	Cluster,
	Spire,
	Lava, // dark boulder with glowing cracks
	Pebbles, // a scatter of small smooth river stones
}

Rock_Params :: struct {
	kind:          Rock_Kind,
	radii:         Vec3, // studs
	noise_amp:     f32,
	noise_freq:    f32,
	facets:        int, // random cutting planes
	facet_depth:   [2]f32, // plane offset range, relative to radius
	sink:          f32, // fraction of the height buried below ground
	buried_plates: i32, // how far below z = 0 to keep; 0 = flat base on the anchor plane
	stone:         RGBA,
	stone_dark:    RGBA,
	moss:          RGBA,
	moss_amount:   f32, // 0..1
	strata:        bool,
	ramps:         bool,
	satellites:    int, // cluster: number of extra stones
	spire_height:  f32, // spire: height in studs
	bands:         [3]RGBA, // spire: sandstone banding
	cap_rock:      bool, // spire: hoodoo cap
	cracks:        RGBA, // a > 0: glowing crack lines (lava rock)
	pebble_colors: [3]RGBA, // pebbles: one is picked per stone
}

rock_params :: proc(kind: Rock_Kind, r: ^Rng, scale: f32 = 1) -> Rock_Params {
	s := scale * (0.8 + rng_float(r) * 0.4)
	p := Rock_Params {
		kind          = kind,
		radii         = Vec3{rng_range(r, 4.5, 6.5), rng_range(r, 4, 5.5), rng_range(r, 3, 4.2)} * s,
		noise_amp     = 0.18,
		noise_freq    = 0.22,
		facets        = 5,
		facet_depth   = {0.55, 0.9},
		sink          = 0.2,
		buried_plates = 0,
		stone         = {132, 130, 128, 255},
		stone_dark    = {100, 100, 104, 255},
		moss          = {84, 128, 58, 255},
		moss_amount   = 0.35,
		strata        = true,
		ramps         = true,
		satellites    = 0,
		spire_height  = 14 * s,
		bands         = {{206, 170, 120, 255}, {186, 120, 76, 255}, {226, 200, 150, 255}},
		cap_rock      = rng_chance(r, 0.5),
	}
	switch kind {
	case .Boulder:
	case .Cluster:
		p.radii *= 0.8
		p.satellites = rng_int(r, 2, 5)
	case .Spire:
		p.radii = Vec3{3, 3, 0} * s
		p.moss_amount = 0.1
		p.strata = false
	case .Lava:
		p.stone = {46, 46, 52, 255}
		p.stone_dark = {26, 26, 30, 255}
		p.cracks = {242, 84, 26, 255}
		p.moss_amount = 0
		p.noise_amp = 0.25
	case .Pebbles:
		p.satellites = rng_int(r, 4, 9)
		p.moss_amount = 0.15
		p.strata = false
		p.ramps = false
		p.pebble_colors = {{154, 154, 144, 255}, {122, 116, 106, 255}, {200, 176, 136, 255}}
	}
	return p
}

generate_rock :: proc(p: Rock_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	p := p
	// age weathers stone: young rock is angular and lumpy, old rock is
	// rounded with few facets (relative to the preset, which is age 0.6)
	weather := saturate(b.attrs.age)
	p.noise_amp *= lerp(1.3, 0.6, weather) / lerp(1.3, 0.6, 0.6)
	p.facets = int(math.round(f32(p.facets) * lerp(1.4, 0.4, weather) / lerp(1.4, 0.4, 0.6)))
	stone := rock_mat(&b, p.stone, p.ramps)
	r := rng_fork(&b.rng)
	switch p.kind {
	case .Boulder, .Lava:
		add_boulder(&b, p, Vec3{0, 0, 0}, p.radii, stone, &r)
	case .Pebbles:
		// smooth, flattened stones: no facets, gentle noise, varied colours
		pm: [3]u8
		for c, i in p.pebble_colors {
			pm[i] = add_material(&b, Material{color = c, priority = 1, role = .Stone})
		}
		smooth := p
		smooth.facets = 0
		smooth.noise_amp = 0.08
		smooth.sink = 0.35
		for i in 0 ..< p.satellites {
			a := rng_float(&r) * math.TAU
			off := ring_point({}, i == 0 ? 0 : rng_range(&r, 1.5, 4.5), a)
			radii := Vec3{rng_range(&r, 0.9, 1.8), rng_range(&r, 0.8, 1.5), rng_range(&r, 0.5, 0.9)}
			add_boulder(&b, smooth, off, radii, pm[i % 3], &r)
		}
	case .Cluster:
		add_boulder(&b, p, Vec3{0, 0, 0}, p.radii, stone, &r)
		for i in 0 ..< p.satellites {
			a := f32(i) * math.TAU / f32(p.satellites) + rng_signed(&r) * 0.5
			k := rng_range(&r, 0.3, 0.55)
			radii := p.radii * k
			off := ring_point({}, (p.radii.x + radii.x) * rng_range(&r, 0.75, 1.0), a)
			add_boulder(&b, p, off, radii, stone, &r)
		}
	case .Spire:
		add_spire(&b, p, &r)
	}
	if p.strata {
		dark := rock_mat(&b, p.stone_dark, p.ramps)
		Strata :: struct {
			seed: i64,
		}
		st := Strata{b.noise_seed + 77}
		recolor(&b, stone, dark, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			q := cell_center(c)
			s := (^Strata)(data)
			return math.sin(q.z * 2.2 + 1.5 * noise3(s.seed, q * 0.15)) > 0.55
		}, &st)
	}
	if p.cracks.a > 0 {
		glow := add_material(&b, Material{color = p.cracks, priority = 2, color_fx = FX_GLOW})
		Cracks :: struct {
			seed: i64,
		}
		cr := Cracks{b.noise_seed + 101}
		for m in 1 ..< len(b.materials) - 1 {
			recolor(&b, u8(m), glow, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
				d := (^Cracks)(data)
				// thin ridges of the noise field read as cracks
				return is_exposed(b, c) && abs(noise3(d.seed, cell_center(c) * 0.35)) < 0.09
			}, &cr)
		}
	}
	if p.moss_amount > 0 {
		moss := mat(&b, p.moss, .Bricks, 2, false)
		add_moss(&b, moss, p.moss_amount)
	}
	clear_below(&b, -p.buried_plates)
	return finish(&b, ASSET_NAMES[ROCK_KIND[p.kind]], seed, allocator)
}

@(private)
ROCK_KIND := [Rock_Kind]Asset_Kind {
	.Boulder = .Boulder,
	.Cluster = .Rock_Cluster,
	.Spire   = .Rock_Spire,
	.Lava    = .Lava_Rock,
	.Pebbles = .Pebbles,
}

// Stone is snapped to brick-height layers so ledges are 3 plates tall, which
// is exactly what the 45° ramp capping needs.
@(private = "file")
rock_mat :: proc(b: ^Builder, c: RGBA, ramps: bool) -> u8 {
	return add_material(b, Material{color = c, style = .Bricks, priority = 1, ramps = ramps, grain = {1, 1, 3}, role = .Stone})
}

// Noise-displaced ellipsoid intersected with random half-spaces.
@(private = "file")
add_boulder :: proc(b: ^Builder, p: Rock_Params, at: Vec3, radii: Vec3, m: u8, r: ^Rng) {
	MAX_FACETS :: 16
	normals: [MAX_FACETS]Vec3
	offsets: [MAX_FACETS]f32
	nf := min(p.facets, MAX_FACETS)
	for i in 0 ..< nf {
		n := rng_unit_vec3(r)
		n.z *= 0.6 // fewer cuts straight from above: keeps a domed top
		normals[i] = normalize3(n)
		offsets[i] = rng_range(r, p.facet_depth[0], p.facet_depth[1])
	}
	center := at + Vec3{0, 0, radii.z * (1 - 2 * p.sink)}
	pad := radii * (1 + p.noise_amp)
	lo, hi := cells_for_box(center - pad, center + pad)
	seed := b.noise_seed + i64(rng_u32(r))
	for z in lo.z ..= hi.z {
		for y in lo.y ..= hi.y {
			for x in lo.x ..= hi.x {
				c := Cell{x, y, z}
				q := (cell_center(c) - center) / radii
				if length3(q) > 1 + p.noise_amp * fbm3(seed, cell_center(c) * p.noise_freq, 3) {
					continue
				}
				inside := true
				for i in 0 ..< nf {
					if dot3(q, normals[i]) > offsets[i] {
						inside = false
						break
					}
				}
				if inside {
					put(b, c, m)
				}
			}
		}
	}
}

// Layered column (hoodoo / sea stack) with banded colours.
@(private = "file")
add_spire :: proc(b: ^Builder, p: Rock_Params, r: ^Rng) {
	band_mats: [3]u8
	for c, i in p.bands {
		band_mats[i] = rock_mat(b, c, p.ramps)
	}
	h := p.spire_height
	plates := i32(h / PLATE)
	seed := b.noise_seed + 5
	band := 0
	band_left := 0
	for z in -p.buried_plates ..< plates {
		if band_left <= 0 {
			band = rng_int(r, 0, 3)
			band_left = rng_int(r, 3, 10)
		}
		band_left -= 1
		t := saturate(f32(z) / f32(plates))
		// strata: radius steps per band, tapering upwards
		base := p.radii.x * (1 - 0.45 * t) * (1 + 0.18 * noise3(seed, Vec3{0, 0, f32(band) * 3 + f32(z / 6)}))
		if p.cap_rock && t > 0.86 {
			base = p.radii.x * 1.05
		}
		R := i32(base) + 2
		for y in -R ..= R {
			for x in -R ..= R {
				c := Cell{x, y, z}
				q := cell_center(c)
				ang := math.atan2(q.y, q.x)
				wobble := 1 + 0.15 * noise3(seed + 9, Vec3{math.cos(ang) * 2, math.sin(ang) * 2, q.z * 0.2})
				if length3(Vec3{q.x, q.y, 0}) <= base * wobble {
					put(b, c, band_mats[band])
				}
			}
		}
	}
}

// Recolours upward-facing cells with low-frequency noise patches of moss.
@(private)
add_moss :: proc(b: ^Builder, moss: u8, amount: f32) {
	Moss :: struct {
		seed:      i64,
		threshold: f32,
		moss:      u8,
	}
	data := Moss{b.noise_seed + 31, 1 - 2 * saturate(amount), moss}
	for m in 1 ..< len(b.materials) {
		if u8(m) == moss {
			continue
		}
		recolor(b, u8(m), moss, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			d := (^Moss)(data)
			return is_top_exposed(b, c) && fbm3(d.seed, cell_center(c) * 0.2, 2) > d.threshold
		}, &data)
	}
}
