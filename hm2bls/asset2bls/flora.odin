package asset2bls

import "core:math"

// Flora: flowers, flower patches, mushrooms, cacti and deadwood (logs and
// stumps). Small plants mix explicit round/cone/disc bricks (petals, caps,
// buds) with voxel stems, so they read well at Blockland's 1-stud resolution.

Flower_Kind :: enum u8 {
	Tulip,
	Daisy,
	Sunflower,
	Lupine,
}

Flower_Params :: struct {
	kind:   Flower_Kind,
	height: i32, // stem height in plates
	bloom:  RGBA,
	center: RGBA,
	stem:   RGBA,
}

FLOWER_COLORS := [?]RGBA {
	{220, 30, 40, 255},
	{240, 120, 30, 255},
	{250, 210, 40, 255},
	{250, 250, 245, 255},
	{240, 160, 200, 255},
	{170, 90, 210, 255},
	{110, 100, 220, 255},
}

flower_params :: proc(kind: Flower_Kind, r: ^Rng, scale: f32 = 1) -> Flower_Params {
	p := Flower_Params {
		kind   = kind,
		height = i32(f32(rng_int(r, 3, 6)) * scale),
		bloom  = FLOWER_COLORS[rng_int(r, 0, len(FLOWER_COLORS))],
		center = {250, 210, 40, 255},
		stem   = {60, 120, 46, 255},
	}
	switch kind {
	case .Tulip:
	case .Daisy:
		p.bloom = {250, 250, 245, 255}
		p.height = i32(f32(rng_int(r, 2, 5)) * scale)
	case .Sunflower:
		p.height = i32(f32(rng_int(r, 14, 22)) * scale)
		p.bloom = {250, 210, 40, 255}
		p.center = {82, 54, 32, 255}
	case .Lupine:
		p.height = i32(f32(rng_int(r, 4, 7)) * scale)
		lupine := [?]RGBA{{170, 90, 210, 255}, {110, 100, 220, 255}, {240, 160, 200, 255}}
		p.bloom = lupine[rng_int(r, 0, len(lupine))]
	}
	p.height = max(p.height, 2)
	return p
}

generate_flower :: proc(p: Flower_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	add_flower(&b, p, Cell{0, 0, 0}, &r)
	return finish(&b, ASSET_NAMES[FLOWER_KIND[p.kind]], seed, allocator)
}

@(private)
FLOWER_KIND := [Flower_Kind]Asset_Kind {
	.Tulip     = .Tulip,
	.Daisy     = .Daisy,
	.Sunflower = .Sunflower,
	.Lupine    = .Lupine,
}

// A stem of stacked 1x1 Rounds (plus a 1x1F Round to make up the height):
// round bricks read much thinner than square 1-stud voxel columns. Placed
// only if every piece fits.
@(private)
round_stem :: proc(b: ^Builder, at: Cell, h: i32, color: RGBA) -> bool {
	z: i32 = 0
	for z + 3 <= h {
		if !can_place(b, .Round_1x1, at + Cell{0, 0, z}) {
			return false
		}
		z += 3
	}
	for z < h {
		if !can_place(b, .Round_1x1F, at + Cell{0, 0, z}) {
			return false
		}
		z += 1
	}
	z = 0
	for z + 3 <= h {
		place_brick(b, .Round_1x1, at + Cell{0, 0, z}, color)
		z += 3
	}
	for z < h {
		place_brick(b, .Round_1x1F, at + Cell{0, 0, z}, color)
		z += 1
	}
	return true
}

// Adds one flower whose stem starts at cell `at`. Small flowers are kept
// deliberately simple (round stem + one or two round heads); at 1-stud
// resolution extra detail only makes them look chunky. Returns false when
// the flower didn't fit (e.g. crowded in a patch); nothing is placed then.
@(private)
add_flower :: proc(b: ^Builder, p: Flower_Params, at: Cell, r: ^Rng) -> bool {
	p := p
	if !blooms_alive(b.attrs) {
		p.bloom = mix_rgba(p.bloom, WILT, 0.7)
		p.center = mix_rgba(p.center, WILT, 0.7)
	}
	p.stem = foliage_tint(p.stem, b.attrs)
	h := p.height
	#partial switch p.kind {
	case .Tulip:
		// cup on a round stem, one leaf plate on the ground beside it
		if !can_place(b, .Round_1x1, at + Cell{0, 0, h}) || !round_stem(b, at, h, p.stem) {
			return false
		}
		place_brick(b, .Round_1x1, at + Cell{0, 0, h}, p.bloom)
		d := rotate_xy({1, 0}, u8(rng_int(r, 0, 4)))
		place_brick(b, .P1x1, at + Cell{d.x, d.y, 0}, p.stem)
		return true
	case .Daisy:
		// white flower head with a yellow eye
		if !can_place(b, .Round_1x1F, at + Cell{0, 0, h}) || !can_place(b, .Round_1x1F, at + Cell{0, 0, h + 1}) || !round_stem(b, at, h, p.stem) {
			return false
		}
		place_brick(b, .Round_1x1F, at + Cell{0, 0, h}, p.bloom)
		place_brick(b, .Round_1x1F, at + Cell{0, 0, h + 1}, p.center)
		d := rotate_xy({1, 0}, u8(rng_int(r, 0, 4)))
		place_brick(b, .P1x1, at + Cell{d.x, d.y, 0}, p.stem)
		return true
	case .Sunflower:
		if !round_stem(b, at, h, p.stem) {
			return false
		}
		// two leaf plates against the stem
		for i in i32(0) ..< 2 {
			d := rotate_xy({1, 0}, u8(i * 2))
			place_brick(b, .P1x1, at + Cell{d.x, d.y, h / 3 + i * 3}, p.stem)
		}
		petal := mat(b, p.bloom, .Bricks, 2, role = .Bloom)
		disk := mat(b, p.center, .Bricks, 3)
		// head: a vertical disc in the slab right in front of the stem top
		face := rotate_xy({1, 0}, u8(rng_int(r, 0, 4)))
		side := Vec3{f32(-face.y), f32(face.x), 0}
		hc := cell_center(at + Cell{face.x, face.y, h - 2})
		lo, hi := cells_for_box(hc - Vec3{3, 3, 3}, hc + Vec3{3, 3, 3})
		for z in lo.z ..= hi.z {
			for y in lo.y ..= hi.y {
				for x in lo.x ..= hi.x {
					c := Cell{x, y, z}
					if (face.x != 0 && c.x != at.x + face.x) || (face.y != 0 && c.y != at.y + face.y) {
						continue
					}
					q := cell_center(c) - hc
					u := dot3(q, side)
					rr := math.sqrt(u * u + q.z * q.z)
					if rr <= 1.0 {
						put(b, c, disk)
					} else if rr <= 2.2 {
						put(b, c, petal)
					}
				}
			}
		}
		return true
	case: // .Lupine
		spike_h := h / 2 + 4
		if !can_place(b, .Round_1x1, at + Cell{0, 0, h}) || !round_stem(b, at, h, p.stem) {
			return false
		}
		// palmate leaves around the base
		leaf := mat(b, p.stem, role = .Foliage)
		for i in 0 ..< 5 {
			a := f32(i) * math.TAU / 5 + rng_float(r)
			c := cell_center(at)
			fill_line(b, c + Vec3{0, 0, 0.2}, c + Vec3{math.cos(a) * 1.8, math.sin(a) * 1.8, 0.2}, leaf)
		}
		// tapering flower spike of round plates
		spike := mat(b, p.bloom, .Round_Plates, 2, role = .Bloom)
		for z in i32(0) ..< spike_h {
			put(b, at + Cell{0, 0, h + z}, spike)
		}
		return true
	}
}

Flower_Patch_Params :: struct {
	radius:   f32, // studs
	spacing:  f32, // minimum distance between flowers
	kinds:    bit_set[Flower_Kind],
	grass:    int,
	scale:    f32,
	blooms:   [3]RGBA, // a > 0: flower colours to pick from (else random)
	greens:   [2]RGBA, // grass and stem colours
}

flower_patch_params :: proc(scale: f32 = 1) -> Flower_Patch_Params {
	return Flower_Patch_Params{radius = 5 * scale, spacing = 2.2, kinds = {.Tulip, .Daisy, .Lupine}, grass = 10, scale = scale, greens = {{84, 148, 58, 255}, {118, 170, 70, 255}}}
}

generate_flower_patch :: proc(p: Flower_Patch_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	kinds: [len(Flower_Kind)]Flower_Kind
	nk := 0
	for k in p.kinds {
		kinds[nk] = k
		nk += 1
	}
	pts := poisson_disk(&r, p.radius * 2, p.radius * 2, max(p.spacing, 1.5), 30, context.temp_allocator)
	for pt in pts {
		q := pt - p.radius
		if nk == 0 || q.x * q.x + q.y * q.y > p.radius * p.radius {
			continue
		}
		fp := flower_params(kinds[rng_int(&r, 0, nk)], &r, p.scale)
		fp.stem = p.greens[0]
		if pick := p.blooms[rng_int(&r, 0, 3)]; pick.a > 0 {
			fp.bloom = pick
		}
		add_flower(&b, fp, to_cell(Vec3{q.x, q.y, 0}), &r)
	}
	grass := [2]u8{mat(&b, p.greens[0], role = .Foliage), mat(&b, p.greens[1], role = .Foliage)}
	add_blades(&b, Vec3{}, p.grass, p.radius, {0.8, 1.8}, 0.5, grass[:], &r)
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[.Flower_Patch], seed, allocator)
}

// ---------------------------------------------------------------------------

Mushroom_Params :: struct {
	giant:      bool,
	count:      int, // small mushrooms in the cluster
	cap:        RGBA,
	stem:       RGBA,
	spots:      RGBA,
	gills:      RGBA,
	height:     f32, // giant: stem height in studs
	cap_radius: f32, // giant
}

mushroom_params :: proc(giant: bool, scale: f32 = 1) -> Mushroom_Params {
	return Mushroom_Params {
		giant = giant,
		count = 4,
		cap = {210, 20, 20, 255},
		stem = {240, 236, 220, 255},
		spots = {250, 250, 245, 255},
		gills = {226, 200, 150, 255},
		height = 6 * scale,
		cap_radius = 5 * scale,
	}
}

generate_mushroom :: proc(p: Mushroom_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	if p.giant {
		stem := mat(&b, p.stem)
		cap := mat(&b, p.cap, .Bricks, 2, role = .Bloom)
		gills := mat(&b, p.gills, .Bricks, 2)
		spots := mat(&b, p.spots, .Bricks, 3)
		lean := Vec3{rng_signed(&r), rng_signed(&r), 0} * p.height * 0.12
		top := Vec3{0, 0, p.height} + lean
		fill_capsule(&b, Vec3{0, 0, 0}, top, p.height * 0.22, p.height * 0.17, stem)
		R := p.cap_radius
		// dome: upper half of an ellipsoid; the bottom slab is the gills
		lo, hi := cells_for_box(top - Vec3{R, R, 0.5}, top + Vec3{R, R, R * 0.6})
		for z in lo.z ..= hi.z {
			for y in lo.y ..= hi.y {
				for x in lo.x ..= hi.x {
					c := Cell{x, y, z}
					q := cell_center(c) - top
					if q.z < -0.4 {
						continue
					}
					e := Vec3{q.x / R, q.y / R, max(q.z, 0) / (R * 0.55)}
					if dot3(e, e) <= 1 {
						put(&b, c, q.z < 0.1 ? gills : cap)
					}
				}
			}
		}
		Spots :: struct {
			seed: i64,
		}
		sp := Spots{b.noise_seed + 3}
		recolor(&b, cap, spots, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			s := (^Spots)(data)
			return is_top_exposed(b, c) && noise3(s.seed, cell_center(c) * 0.7) > 0.5
		}, &sp)
	} else {
		placed := 0
		for i in 0 ..< p.count * 4 {
			if placed >= p.count {
				break
			}
			a := rng_float(&r) * math.TAU
			at := to_cell(ring_point({}, placed == 0 ? 0 : 2.5 + f32(i) * 0.6, a))
			tall := rng_chance(&r, 0.5)
			cap_z := tall ? i32(6) : i32(3)
			// Check the stem and the cap together (with a one-stud gap around
			// the cap) so a mushroom is either complete or not placed at all.
			ok := can_place(&b, .Round_1x1, at) && (!tall || can_place(&b, .Round_1x1, at + Cell{0, 0, 3}))
			for y in i32(-2) ..= 2 {
				for x in i32(-2) ..= 2 {
					ok &&= get(&b, at + Cell{x, y, cap_z}) == EMPTY
				}
			}
			if !ok {
				continue
			}
			place_brick(&b, .Round_1x1, at, p.stem)
			if tall {
				place_brick(&b, .Round_1x1, at + Cell{0, 0, 3}, p.stem)
			}
			place_brick(&b, .Disc_2x2, at + Cell{-1, -1, cap_z}, p.cap)
			if i % 2 == 0 {
				place_brick(&b, .Round_1x1F, at + Cell{0, 0, cap_z + 1}, p.spots)
			}
			placed += 1
		}
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[p.giant ? .Giant_Mushroom : .Mushrooms], seed, allocator)
}

// ---------------------------------------------------------------------------

Cactus_Kind :: enum u8 {
	Saguaro,
	Barrel,
	Prickly_Pear,
}

Cactus_Params :: struct {
	kind:    Cactus_Kind,
	height:  f32, // studs
	radius:  f32,
	arms:    int,
	body:    RGBA,
	ribs:    RGBA,
	flowers: int,
	flower:  RGBA,
}

cactus_params :: proc(kind: Cactus_Kind, scale: f32 = 1) -> Cactus_Params {
	p := Cactus_Params {
		kind    = kind,
		height  = 13 * scale,
		radius  = 1.3 * scale,
		arms    = 3,
		body    = {60, 120, 46, 255},
		ribs    = {46, 94, 38, 255},
		flowers = 3,
		flower  = {250, 250, 245, 255},
	}
	switch kind {
	case .Saguaro:
	case .Barrel:
		p.height = 3.5 * scale
		p.radius = 2.2 * scale
		p.arms = 0
		p.flowers = 5
		p.flower = {250, 210, 40, 255}
	case .Prickly_Pear:
		p.height = 5 * scale
		p.radius = 1.7 * scale
		p.arms = 4
		p.flower = {200, 40, 120, 255}
		p.body = {98, 150, 60, 255}
		p.ribs = {84, 148, 58, 255}
	}
	return p
}

generate_cactus :: proc(p: Cactus_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	body := mat(&b, p.body, role = .Foliage)
	tops := make([dynamic]Vec3, context.temp_allocator)
	p := p
	p.height *= rng_range(&r, 0.85, 1.15)
	p.radius *= rng_range(&r, 0.9, 1.1)
	switch p.kind {
	case .Saguaro:
		top := Vec3{0, 0, p.height}
		fill_capsule(&b, Vec3{0, 0, 0}, top, p.radius, p.radius * 0.9, body)
		append(&tops, top + Vec3{0, 0, p.radius})
		start := rng_float(&r) * math.TAU
		for i in 0 ..< p.arms {
			a := start + f32(i) * GOLDEN_ANGLE
			hz := p.height * rng_range(&r, 0.35, 0.65)
			out := p.radius + rng_range(&r, 1.2, 2.2)
			elbow := ring_point(Vec3{0, 0, hz}, out, a)
			tip := elbow + Vec3{0, 0, rng_range(&r, 2, p.height - hz - 1)}
			ar := p.radius * 0.7
			fill_capsule(&b, Vec3{0, 0, hz - 0.6}, elbow, ar, ar, body)
			fill_capsule(&b, elbow, tip, ar, ar * 0.95, body)
			append(&tops, tip + Vec3{0, 0, ar})
		}
	case .Barrel:
		fill_ellipsoid(&b, Ellipsoid{center = {0, 0, p.height * 0.45}, radii = {p.radius, p.radius, p.height * 0.6}}, body)
		start := rng_float(&r) * math.TAU
		for i in 0 ..< p.flowers {
			append(&tops, ring_point(Vec3{0, 0, p.height}, p.radius * rng_range(&r, 0.2, 0.6), start + f32(i) * math.TAU / f32(p.flowers)))
		}
	case .Prickly_Pear:
		// Chained paddles. Paddles are axis aligned (so a 1-stud-thick pad
		// is a clean wall, not a diagonal staircase of corner-touching
		// cells), each child grows from the upper edge of its parent along
		// the parent's broad axis, and a joint capsule guarantees contact.
		Paddle :: struct {
			c:   Vec3,
			yaw: f32,
		}
		pads := make([dynamic]Paddle, context.temp_allocator)
		first := Paddle{Vec3{0, 0, p.height * 0.35}, f32(rng_int(&r, 0, 2)) * math.PI / 2}
		append(&pads, first)
		fill_capsule(&b, Vec3{0, 0, 0}, first.c, p.radius * 0.4, p.radius * 0.35, body) // woody base
		add_paddle(&b, first.c, first.yaw, 0, p, body)
		for _ in 0 ..< p.arms {
			parent := pads[rng_int(&r, 0, len(pads))]
			side: f32 = rng_chance(&r, 0.5) ? 1 : -1
			w := Vec3{math.cos(parent.yaw), math.sin(parent.yaw), 0}
			c := parent.c + w * (side * p.radius * 0.7) + Vec3{0, 0, p.height * 0.5}
			yaw := parent.yaw + f32(rng_int(&r, 0, 2)) * math.PI / 2
			add_paddle(&b, c, yaw, side * rng_range(&r, 0.1, 0.4), p, body)
			fill_capsule(&b, parent.c + Vec3{0, 0, p.height * 0.2}, c, 0.6, 0.6, body)
			append(&pads, Paddle{c, yaw})
			append(&tops, c + Vec3{0, 0, p.height * 0.4})
		}
	}
	// Ribs: alternate stud columns on the surface get the darker green.
	ribs := mat(&b, p.ribs, role = .Foliage)
	recolor(&b, body, ribs, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
		return is_exposed(b, c) && (c.x + c.y) % 2 == 0
	})
	n := 0
	for t in tops {
		if n >= p.flowers || !blooms_alive(b.attrs) {
			break
		}
		c := to_cell(t)
		for c.z > 0 && get(&b, c) == EMPTY && get(&b, c - Cell{0, 0, 1}) == EMPTY {
			c.z -= 1 // drop onto the body
		}
		for get(&b, c) != EMPTY {
			c.z += 1
		}
		if get(&b, c - Cell{0, 0, 1}) != EMPTY && place_brick(&b, .Round_1x1F, c, p.flower) {
			n += 1
		}
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[CACTUS_KIND[p.kind]], seed, allocator)
}

@(private)
CACTUS_KIND := [Cactus_Kind]Asset_Kind {
	.Saguaro      = .Saguaro,
	.Barrel       = .Barrel_Cactus,
	.Prickly_Pear = .Prickly_Pear,
}

@(private = "file")
add_paddle :: proc(b: ^Builder, c: Vec3, yaw, tilt: f32, p: Cactus_Params, m: u8) {
	w := Vec3{math.cos(yaw), math.sin(yaw), 0} // broad axis
	t := Vec3{-w.y, w.x, 0} // thin axis
	up := rotate_axis(UP, w, tilt)
	t = rotate_axis(t, w, tilt)
	fill_oriented_ellipsoid(b, c, {w, t, up}, {p.radius, max(0.6, p.radius * 0.35), p.height * 0.4}, m)
}

// ---------------------------------------------------------------------------

Deadwood_Params :: struct {
	stump:  bool,
	length: f32, // log length / stump height, studs
	radius: f32,
	bark:   RGBA,
	cut:    RGBA, // exposed wood on cut faces
	rings:  RGBA,
	moss:   RGBA,
	moss_amount: f32,
	roots:  int,
}

deadwood_params :: proc(stump: bool, scale: f32 = 1) -> Deadwood_Params {
	return Deadwood_Params {
		stump = stump,
		length = (stump ? 2.4 : 10) * scale,
		radius = (stump ? 2.0 : 1.5) * scale,
		bark = {82, 54, 32, 255},
		cut = {196, 160, 112, 255},
		rings = {150, 108, 68, 255},
		moss = {84, 128, 58, 255},
		moss_amount = 0.3,
		roots = 5,
	}
}

generate_deadwood :: proc(p: Deadwood_Params, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	b: Builder
	begin(&b, seed, opts, allocator)
	r := rng_fork(&b.rng)
	bark := mat(&b, p.bark, role = .Wood)
	cut := mat(&b, p.cut, .Bricks, 2, role = .Wood)
	rings := mat(&b, p.rings, .Bricks, 3)
	Ends :: struct {
		a, b:   Vec3,
		radius: f32,
	}
	ends: Ends
	if p.stump {
		top := Vec3{0, 0, p.length}
		fill_cylinder(&b, Vec3{0, 0, 0}, p.radius, p.length, bark)
		for i in 0 ..< p.roots {
			a := f32(i) * math.TAU / f32(p.roots) + rng_signed(&r) * 0.3
			fill_capsule(&b, ring_point(Vec3{0, 0, 1}, p.radius * 0.6, a), ring_point(Vec3{0, 0, -0.3}, p.radius * 1.8, a), 0.8, 0.4, bark)
		}
		// cut top: light wood with a darker growth ring
		ends = Ends{top, top, p.radius}
		recolor(&b, bark, cut, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			e := (^Ends)(data)
			return is_top_exposed(b, c) && cell_center(c).z > e.a.z - 0.5
		}, &ends)
	} else {
		a := rng_float(&r) * math.PI
		dir := Vec3{math.cos(a), math.sin(a), 0}
		cz := p.radius * 0.85
		e0 := Vec3{0, 0, cz} - dir * p.length * 0.5
		e1 := Vec3{0, 0, cz} + dir * p.length * 0.5
		fill_cylinder_between(&b, e0, e1, p.radius, bark)
		// a broken branch stub
		mid := lerp3(e0, e1, rng_range(&r, 0.3, 0.7))
		fill_capsule(&b, mid, mid + normalize3(Vec3{dir.y, -dir.x, 1.2}) * p.radius * 2, 0.6, 0.45, bark)
		ends = Ends{e0, e1, p.radius}
		recolor(&b, bark, cut, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			e := (^Ends)(data)
			t := segment_t(e.a, e.b, cell_center(c))
			return (t <= 0.001 || t >= 0.999) && is_exposed(b, c)
		}, &ends)
	}
	recolor(&b, cut, rings, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
		e := (^Ends)(data)
		p := cell_center(c)
		t := segment_t(e.a, e.b, p)
		d := length3(p - lerp3(e.a, e.b, t)) / e.radius
		return d > 0.45 && d < 0.65
	}, &ends)
	if p.moss_amount > 0 {
		moss := mat(&b, p.moss, .Bricks, 4)
		add_moss(&b, moss, p.moss_amount)
	}
	clear_below(&b, 0)
	return finish(&b, ASSET_NAMES[p.stump ? .Stump : .Log], seed, allocator)
}
