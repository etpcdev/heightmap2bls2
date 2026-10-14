package asset2bls

import "core:math"

// Branch skeletons: a list of tapered segments plus leaf blobs, produced by
// one of three growth models and then rasterised into the voxel grid.
//
//  * grow_recursive  - recursive splitting in the spirit of Weber & Penn
//    (SIGGRAPH '95) as adapted by Veloren's ProceduralTree: every branch
//    spawns `splits` children spread along it with a golden-angle "screw",
//    blending between a random and an evenly spaced layout (proportionality)
//    and between the parent and target directions (straightness).
//  * grow_colonization - Runions, Lane & Prusinkiewicz, "Modeling Trees with a
//    Space Colonization Algorithm" (2007): attraction points fill a crown
//    envelope and branch tips compete for them.
//  * L-systems (lsystem.odin) - Prusinkiewicz & Lindenmayer, "The Algorithmic
//    Beauty of Plants": string rewriting interpreted by a 3D turtle.

Segment :: struct {
	a, b:   Vec3,
	ra, rb: f32,
	depth:  i32,
}

Leaf_Blob :: struct {
	center: Vec3,
	radius: f32,
	vscale: f32, // vertical squash (1 = sphere)
	depth:  i32,
}

Skeleton :: struct {
	segments: [dynamic]Segment,
	leaves:   [dynamic]Leaf_Blob,
}

skeleton_init :: proc(s: ^Skeleton, allocator := context.allocator) {
	s.segments = make([dynamic]Segment, allocator)
	s.leaves = make([dynamic]Leaf_Blob, allocator)
}

skeleton_destroy :: proc(s: ^Skeleton) {
	delete(s.segments)
	delete(s.leaves)
}

// ---------------------------------------------------------------------------
// Recursive splitting
// ---------------------------------------------------------------------------

Recursive_Config :: struct {
	trunk_len:          f32, // studs
	trunk_radius:       f32,
	child_len:          f32, // child length relative to parent
	child_radius:       f32, // child radius relative to parent
	radius_lerp:        bool, // children taper from the parent radius
	leaf_radius_min:    f32,
	leaf_radius_max:    f32,
	leaf_radius_scaled: f32, // extra radius, biased by position along parent
	straightness:       f32, // 0 chaotic .. 1 straight (negative droops)
	max_depth:          int,
	splits_min:         f32,
	splits_max:         f32,
	split_min:          f32, // where along the parent children start (0..1+)
	split_max:          f32,
	len_bias:           f32, // -1: tip children longer .. 1: base children longer
	leaf_vscale:        f32,
	proportionality:    f32, // 0 random spacing .. 1 even spacing
	gravity:            f32, // per-depth downward pull (willows)
	up_pull:            f32, // per-depth upward pull (phototropism)
	min_radius:         f32,
	wind:               Vec3, // horizontal lean of the trunk + per-depth downwind pull
}

GOLDEN_ANGLE :: f32(math.TAU * 0.618)

grow_recursive :: proc(s: ^Skeleton, cfg: Recursive_Config, base: Vec3, r: ^Rng) {
	dir := normalize3(Vec3{rng_signed(r) * 0.1, rng_signed(r) * 0.1, 1} + cfg.wind)
	add_branch(s, cfg, base, dir, cfg.trunk_len, cfg.trunk_radius, cfg.trunk_radius, 0, 1, r)
}

@(private = "file")
add_branch :: proc(s: ^Skeleton, cfg: Recursive_Config, start, dir: Vec3, length, radius, parent_radius: f32, depth: int, proportion: f32, r: ^Rng) {
	end := start + dir * length
	ra := cfg.radius_lerp ? parent_radius : radius
	append(&s.segments, Segment{start, end, max(ra, cfg.min_radius), max(radius, cfg.min_radius), i32(depth)})

	if depth == cfg.max_depth {
		lr := rng_range(r, cfg.leaf_radius_min, cfg.leaf_radius_max)
		lr += cfg.leaf_radius_scaled * lerp(1, 1 - proportion, abs(cfg.len_bias))
		if lr > 0.05 {
			append(&s.leaves, Leaf_Blob{end, lr, cfg.leaf_vscale, i32(depth)})
		}
		return
	}

	x_axis := normalize3(cross3(dir, rng_in_sphere(r)), perpendicular(dir))
	y_axis := normalize3(cross3(dir, x_axis), perpendicular(dir))
	screw_shift := rng_float(r) * math.TAU
	splits := int(math.round(rng_range(r, cfg.splits_min, cfg.splits_max)))
	for i in 0 ..< splits {
		prop := splits > 1 ? f32(i) / f32(splits - 1) : 1
		dist := lerp(rng_float(r), prop, cfg.proportionality)
		ang := screw_shift + f32(i) * GOLDEN_ANGLE
		screw := x_axis * math.sin(ang) + y_axis * math.cos(ang)
		split_factor := lerp(cfg.split_min, cfg.split_max, dist)
		jitter := Vec3{rng_signed(r), rng_signed(r), rng_signed(r)}
		tgt := lerp3(start, end, split_factor) + lerp3(jitter, screw, cfg.proportionality)
		t := segment_t(start, end, tgt)
		branch_start := lerp3(start, end, t)
		bdir := normalize3(lerp3(tgt - branch_start, dir, cfg.straightness), dir)
		bdir = normalize3(bdir + (Vec3{0, 0, cfg.up_pull - cfg.gravity} + cfg.wind) * f32(depth + 1), bdir)
		child_len := length * cfg.child_len * (1 - (split_factor - 0.5) * 2 * clamp(cfg.len_bias, -1, 1))
		add_branch(s, cfg, branch_start, bdir, max(child_len, 0.5), radius * cfg.child_radius, radius, depth + 1, prop, r)
	}
}

// ---------------------------------------------------------------------------
// Space colonization
// ---------------------------------------------------------------------------

Envelope_Shape :: enum u8 {
	Ellipsoid,
	Cone, // wide at the bottom (conifer-like)
	Inverted_Cone, // wide at the top (umbrella / vase)
	Cylinder,
	Hemisphere, // dome
}

Colonization_Config :: struct {
	trunk_height:   f32, // where the crown starts
	crown_height:   f32,
	crown_radius:   f32,
	shape:          Envelope_Shape,
	attractors:     int,
	influence:      f32, // d_i: radius in which attractors pull nodes
	kill:           f32, // d_k: attractors closer than this are consumed
	step:           f32, // D: node spacing
	max_iterations: int,
	tropism:        Vec3, // constant bias added to every growth direction
	tip_radius:     f32,
	pipe_exponent:  f32, // da Vinci / pipe-model exponent (2..3)
	max_radius:     f32,
	leaf_radius:    f32,
	leaf_vscale:    f32,
	offset:         Vec3, // horizontal shift of the crown envelope (wind)
}

// Whether `p` (relative to the crown's base centre) lies inside the envelope.
envelope_contains :: proc(cfg: Colonization_Config, p: Vec3) -> bool {
	h := cfg.crown_height
	if p.z < 0 || p.z > h {
		return false
	}
	t := p.z / h
	rr := p.x * p.x + p.y * p.y
	R := cfg.crown_radius
	switch cfg.shape {
	case .Ellipsoid:
		d := Vec3{p.x / R, p.y / R, (p.z - h * 0.5) / (h * 0.5)}
		return dot3(d, d) <= 1
	case .Cone:
		lim := R * (1 - t)
		return rr <= lim * lim
	case .Inverted_Cone:
		lim := R * (0.15 + 0.85 * t)
		return rr <= lim * lim
	case .Cylinder:
		return rr <= R * R
	case .Hemisphere:
	}
	d := Vec3{p.x / R, p.y / R, p.z / h} // .Hemisphere
	return dot3(d, d) <= 1
}

@(private = "file")
SC_Node :: struct {
	pos:    Vec3,
	parent: int,
	grow:   Vec3, // accumulated attraction this iteration
	count:  int,
	radius: f32,
	kids:   int,
}

grow_colonization :: proc(s: ^Skeleton, cfg: Colonization_Config, base: Vec3, r: ^Rng) {
	crown_base := base + Vec3{0, 0, cfg.trunk_height} + cfg.offset
	points := make([dynamic]Vec3, context.temp_allocator)
	for tries := 0; len(points) < cfg.attractors && tries < cfg.attractors * 50; tries += 1 {
		p := Vec3{rng_signed(r) * cfg.crown_radius, rng_signed(r) * cfg.crown_radius, rng_float(r) * cfg.crown_height}
		if envelope_contains(cfg, p) {
			append(&points, crown_base + p)
		}
	}

	nodes := make([dynamic]SC_Node, context.temp_allocator)
	// Trunk: a straight run of nodes up to the crown base.
	append(&nodes, SC_Node{pos = base, parent = -1})
	steps := max(1, int(cfg.trunk_height / cfg.step))
	for i in 1 ..= steps {
		append(&nodes, SC_Node{pos = base + Vec3{0, 0, cfg.trunk_height * f32(i) / f32(steps)}, parent = i - 1})
	}

	alive := make([]bool, len(points), context.temp_allocator)
	for &a in alive {
		a = true
	}
	remaining := len(points)
	for _ in 0 ..< cfg.max_iterations {
		if remaining == 0 {
			break
		}
		// Each attractor influences only its closest node within d_i.
		for p, pi in points {
			if !alive[pi] {
				continue
			}
			best := -1
			best_d := cfg.influence
			for n, ni in nodes {
				d := length3(p - n.pos)
				if d < cfg.kill {
					alive[pi] = false
					remaining -= 1
					best = -1
					break
				}
				if d < best_d {
					best_d = d
					best = ni
				}
			}
			if best >= 0 {
				nodes[best].grow += normalize3(p - nodes[best].pos)
				nodes[best].count += 1
			}
		}
		grew := false
		count := len(nodes)
		for ni in 0 ..< count {
			if nodes[ni].count == 0 {
				continue
			}
			dir := normalize3(normalize3(nodes[ni].grow) + cfg.tropism)
			append(&nodes, SC_Node{pos = nodes[ni].pos + dir * cfg.step, parent = ni})
			nodes[ni].grow = {}
			nodes[ni].count = 0
			grew = true
		}
		if !grew {
			break
		}
	}

	// Pipe model (da Vinci's rule): r_parent^n = sum(r_child^n). Children are
	// always appended after their parent, so one reverse sweep suffices.
	n_exp := max(cfg.pipe_exponent, 1)
	for i := len(nodes) - 1; i >= 0; i -= 1 {
		if p := nodes[i].parent; p >= 0 {
			nodes[p].kids += 1
		}
	}
	acc := make([]f32, len(nodes), context.temp_allocator)
	for i := len(nodes) - 1; i >= 0; i -= 1 {
		rad := nodes[i].kids == 0 ? cfg.tip_radius : min(math.pow(acc[i], 1 / n_exp), cfg.max_radius)
		nodes[i].radius = rad
		if p := nodes[i].parent; p >= 0 {
			acc[p] += math.pow(rad, n_exp)
		}
	}

	for n, i in nodes {
		if n.parent < 0 {
			continue
		}
		par := nodes[n.parent]
		append(&s.segments, Segment{par.pos, n.pos, par.radius, n.radius, 0})
		if n.kids == 0 && i > steps {
			append(&s.leaves, Leaf_Blob{n.pos, cfg.leaf_radius, cfg.leaf_vscale, 1})
		}
	}
}

// ---------------------------------------------------------------------------
// Rasterisation
// ---------------------------------------------------------------------------

Skeleton_Materials :: struct {
	wood:        u8, // trunk (depth 0)
	branch:      u8, // deeper segments; 0 = use wood
	leaves:      []u8, // one is picked per blob; empty = no leaves
	leaf_noise:  f32, // lumpiness of leaf blobs
	branch_from: i32, // segments with depth >= this use `branch`
}

rasterize_skeleton :: proc(b: ^Builder, s: ^Skeleton, mats: Skeleton_Materials) {
	if len(mats.leaves) > 0 {
		for l in s.leaves {
			m := mats.leaves[rng_int(&b.rng, 0, len(mats.leaves))]
			fill_ellipsoid(b, Ellipsoid{center = l.center, radii = {l.radius, l.radius, l.radius * l.vscale}, noise_amp = mats.leaf_noise, noise_freq = 0.45, noise_seed = b.noise_seed + i64(l.depth)}, m)
		}
		// Snap foliage *before* drawing wood: snapping clears sparse leaf
		// blocks, and wood drawn afterwards fills those holes, so trunks and
		// branches always reach the canopy instead of leaving it floating.
		snap_all(b)
	}
	for seg in s.segments {
		m := mats.wood
		if mats.branch != EMPTY && seg.depth >= mats.branch_from {
			m = mats.branch
		}
		fill_capsule(b, seg.a, seg.b, seg.ra, seg.rb, m)
	}
}
