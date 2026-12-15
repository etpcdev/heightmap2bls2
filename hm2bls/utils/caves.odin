package utils

import "core:math"

// 3D cave / tunnel authoring and auto-caving for ModTer Full.
//
// Everything here is pure and deterministic. Ops/points are authored in
// normalised source-image coordinates (0..1) so they survive target resizing
// and granularity changes; the pipeline rasterises them into a cell-aligned
// 3D void volume (base cell x base cell x 10-plate layers), applies bounded
// entrance cuts, clamps the void under the local terrain, mirrors both with
// the terrain, and finally builds a THIN closed ModTer brick shell around
// every carved void:
//
//   * one base-cell floor slab directly under the void [lo-shell, lo),
//   * one base-cell ceiling slab directly above it [hi, hi+shell),
//   * one-base-cell-thick side walls in adjacent non-void cells, spanning
//     only the void's own vertical envelope [lo-shell, hi+shell) (clamped to
//     the local terrain bottom; a buried shell need NOT reach terrain
//     bottom and never becomes a solid mass under the map),
//   * ring bricks (legacy CLI compatibility only) are one thin shell cube
//     sitting on portal-cleared ground.
//
// The shell thickness is the smallest shipped cube class at or above one
// 10-plate layer (10 plates at gran 4/8/16, 20 at gran 32, 40 at gran 64).
// Void/portal/wall cells suppress the terrain filler ladder (`no_fill_mask`)
// so the terrain shell above the cave never overlaps the cave shell.

// Cave vertical quantum (plates). Matches the ModTer Full fixed quantum.
CAVE_QUANT :: MODTER_QUANTUM

// Minimum clear height (plates) for a carved void: one 10-plate layer.
CAVE_MIN_CLEAR :: CAVE_QUANT
// Kept as the proof alias (one layer is walkable-minimum; auto caves use 2).
CAVE_HEADROOM :: CAVE_MIN_CLEAR

// Auto caves carve a forgiving 20-plate (8 stud tall) tunnel by default;
// 10 plates is still accepted as the hard minimum by the proof.
CAVE_AUTO_CLEAR :: 20

// Ring thickness in base cells for a legacy Arch_Ring op.
CAVE_RING_THICK :: 1.0

// Bounded entrance/mouth cut: never lower the terrain more than one
// shell+headroom envelope at a mouth cell (no top-to-bottom shafts).
// At gran 4 this is 40 plates (16 studs); it scales with the base cell
// brick height at coarser LODs where one terrain shell is taller.
cave_cover_plates :: proc(gran: int) -> int {
	g := modter_gran_valid(gran)
	step := modter_step(g)
	max_rise := 2 * step if modter_has_steep(g) else step
	return max_rise + cave_shell_rise(g)
}

cave_mouth_max_drop :: proc(gran: int) -> int {
	g := modter_gran_valid(gran)
	return CAVE_AUTO_CLEAR + cave_cover_plates(g)
}

// Cave shell thickness: smallest shipped cube class with rise >= 10 plates.
cave_shell_rise :: proc(gran: int) -> int {
	g := modter_gran_valid(gran)
	tbl := modter_pieces(g)
	best := 0
	for c in 0 ..< 5 {
		if c == MT_HSTEEP || tbl.cube[c].ui_name == "" {
			continue
		}
		r := modter_corner_rise(g, c)
		if r >= CAVE_QUANT && (best == 0 || r < best) {
			best = r
		}
	}
	if best == 0 {
		return modter_step(g)
	}
	return best
}

cave_shell_pick :: proc(gran: int) -> (cls: int, rise: int) {
	g := modter_gran_valid(gran)
	r := cave_shell_rise(g)
	c, ok := cave_class_for_rise(g, r)
	if !ok {
		return MT_HFULL, modter_step(g)
	}
	return c, r
}

Cave_Op_Kind :: enum {
	Tunnel, // capsule/path void [floor,ceil) with optional arched ceiling
	Portal, // legacy bounded entrance/mouth surface cut (CLI only)
	Arch_Ring, // legacy thin ring on bounded portal-cleared ground (CLI only)
}

// Cave_Op is one authored primitive. x0/y0/x1/y1 are normalised cell-centre
// coordinates in [0,1] (source image orientation). radius is in studs (one
// image pixel = 4 studs in Full); floor/ceil are plates. Sloped tubes
// (3D editor) interpolate floor/ceil to floor1/ceil1 along the segment.
Cave_Op :: struct {
	kind:   Cave_Op_Kind,
	x0:     f32,
	y0:     f32,
	x1:     f32,
	y1:     f32,
	radius: f32, // studs
	floor:  int, // plates (quantised down to 10 and clamped to the Full lift)
	ceil:   int, // plates (quantised up to 10)
	arch:   bool, // Tunnel: arched (stepped) cross-section (CLI compat)
	floor1: int, // Tunnel sloped: floor at the x1/y1 end
	ceil1:  int, // Tunnel sloped: ceiling at the x1/y1 end
	sloped: bool,
}

// Cave_Point is one editable 3D control point of the path brush: x/y are
// normalised source-image coordinates, z is the tunnel floor in plates.
Cave_Point :: struct {
	x: f32,
	y: f32,
	z: f32,
}

// Elastic drag smoothing: moving point i by delta moves neighbour j at
// index distance d by delta * w(d), with
//   w(d) = strength * ((radius + 1 - d) / (radius + 1))^2
// for 1 <= d <= radius, plus `CAVE_SMOOTH_PASSES` Laplacian relaxation
// passes on the local neighbourhood (dragged point pinned to the target):
//   p_j <- (1 - lambda) * p_j + lambda * (p_{j-1} + p_{j+1}) / 2
// so dragging any single point produces a smoothly curved tube, not a
// rigidly translated/collapsed segment.
CAVE_SMOOTH_RADIUS   :: 3
CAVE_SMOOTH_STRENGTH :: f32(0.55)
CAVE_SMOOTH_LAMBDA   :: f32(0.25)
CAVE_SMOOTH_PASSES   :: 2

cave_smooth_weight :: proc(d, radius: int, strength := CAVE_SMOOTH_STRENGTH) -> f32 {
	if d <= 0 || d > radius || radius < 0 {
		return 0
	}
	t := f32(radius + 1 - d) / f32(radius + 1)
	return strength * t * t
}

// cave_apply_point_drag applies the elastic falloff + Laplacian smoothing
// around point `idx` whose new position is `target`. Operates in place on
// x/y (normalised) and z (plates) together.
cave_apply_point_drag :: proc(
	pts: []Cave_Point,
	idx: int,
	target: Cave_Point,
	strength := CAVE_SMOOTH_STRENGTH,
	radius := CAVE_SMOOTH_RADIUS,
	passes := CAVE_SMOOTH_PASSES,
) {
	if idx < 0 || idx >= len(pts) {
		return
	}
	old := pts[idx]
	dx := target.x - old.x
	dy := target.y - old.y
	dz := target.z - old.z
	for i in 0 ..< len(pts) {
		if i == idx {
			continue
		}
		w := cave_smooth_weight(abs(i - idx), radius, strength)
		if w <= 0 {
			continue
		}
		pts[i].x += dx * w
		pts[i].y += dy * w
		pts[i].z += dz * w
	}
	pts[idx] = target
	if passes <= 0 || len(pts) < 3 {
		return
	}
	tmp := make([]Cave_Point, len(pts))
	defer delete(tmp)
	for _ in 0 ..< passes {
		copy(tmp, pts)
		for i in 0 ..< len(pts) {
			if i == idx {
				continue
			}
			if abs(i - idx) > radius {
				continue
			}
			prev := pts[i-1] if i > 0 else pts[i]
			next := pts[i+1] if i + 1 < len(pts) else pts[i]
			tmp[i].x = pts[i].x * (1 - CAVE_SMOOTH_LAMBDA) + (prev.x + next.x) * 0.5 * CAVE_SMOOTH_LAMBDA
			tmp[i].y = pts[i].y * (1 - CAVE_SMOOTH_LAMBDA) + (prev.y + next.y) * 0.5 * CAVE_SMOOTH_LAMBDA
			tmp[i].z = pts[i].z * (1 - CAVE_SMOOTH_LAMBDA) + (prev.z + next.z) * 0.5 * CAVE_SMOOTH_LAMBDA
		}
		copy(pts, tmp)
		pts[idx] = target
	}
}

// cave_ops_from_points converts an editable 3D path into deterministic
// Tunnel ops (one sloped tube segment per adjacent point pair; a single
// point becomes a one-cell chamber). clear_plates is clamped to >= 10 and
// quantised down to the 10-plate layer grid.
cave_ops_from_points :: proc(
	pts: []Cave_Point,
	radius_studs: f32,
	clear_plates: int,
	allocator := context.allocator,
) -> []Cave_Op {
	if len(pts) == 0 {
		return nil
	}
	clear_h := max(CAVE_MIN_CLEAR, (clear_plates / CAVE_QUANT) * CAVE_QUANT)
	rad := max(radius_studs, 1)
	qz :: proc(v: f32) -> int {
		return max(0, int(math.round(f64(v) / f64(CAVE_QUANT))) * CAVE_QUANT)
	}
	if len(pts) == 1 {
		out := make([]Cave_Op, 1, allocator)
		z := qz(pts[0].z)
		out[0] = Cave_Op{
			kind = .Tunnel,
			x0 = pts[0].x, y0 = pts[0].y,
			x1 = pts[0].x, y1 = pts[0].y,
			radius = rad,
			floor = z, ceil = z + clear_h,
		}
		return out
	}
	out := make([]Cave_Op, len(pts) - 1, allocator)
	for i in 0 ..< len(pts) - 1 {
		z0 := qz(pts[i].z)
		z1 := qz(pts[i+1].z)
		out[i] = Cave_Op{
			kind = .Tunnel,
			x0 = pts[i].x, y0 = pts[i].y,
			x1 = pts[i+1].x, y1 = pts[i+1].y,
			radius = rad,
			floor = z0, ceil = z0 + clear_h,
			floor1 = z1, ceil1 = z1 + clear_h,
			sloped = z0 != z1,
		}
	}
	return out
}

// Cave auto-generation configuration (heightmap-aware, deterministic from
// the terrain heights + these settings; ModTer Full only).
Cave_Auto :: struct {
	enabled: bool,
	count:   int, // target number of cave systems (0 = default 3)
	depth:   int, // extra plates below the minimum-cover floor (0 = default 100)
	seed:    u64, // deterministic RNG seed
}

CAVE_AUTO_COUNT_DEF :: 3
CAVE_AUTO_COUNT_MAX :: 16
CAVE_AUTO_DEPTH_DEF :: 100
CAVE_AUTO_SEED_DEF  :: 1234

Cave_Brick :: struct {
	col:     int,
	row:     int,
	size:    int, // studs = full granularity
	bottom:  int, // plates
	rise:    int, // plates
	class:   int, // MT_HQ1 .. MT_HFULL
	kind:    u8, // MT_CUBE (future piece kinds)
	variant: u8, // MT_CA .. MT_CD when kind == MT_CORNER
	angle:   int,
	color:   u8,
}

// Cave_Volume is the rasterised 3D occupancy for one Full cell grid.
//
// void bits: per cell, one bit per 10-plate layer (layer-major inside the
// cell's bitset word run). portal[cell] >= 0 means the terrain surface is
// cut down to that plate height (bounded mouth/entrance). ring_lo/ring_hi
// >= 0 mark legacy ring cells.
Cave_Volume :: struct {
	w, h:    int,
	layers:  int,
	words:   int, // u64 words per cell
	bits:    []u64,
	portal:  []int,
	ring_lo: []int,
	ring_hi: []int,
}

cave_volume_destroy :: proc(v: ^Cave_Volume) {
	if v.bits != nil {
		delete(v.bits)
	}
	if v.portal != nil {
		delete(v.portal)
	}
	if v.ring_lo != nil {
		delete(v.ring_lo)
	}
	if v.ring_hi != nil {
		delete(v.ring_hi)
	}
	v^ = {}
}

cave_volume_empty :: proc(v: ^Cave_Volume) -> bool {
	if v == nil || v.w <= 0 || v.h <= 0 || len(v.portal) != v.w * v.h {
		return true
	}
	for p in v.portal {
		if p >= 0 {
			return false
		}
	}
	for r in v.ring_lo {
		if r >= 0 {
			return false
		}
	}
	for b in v.bits {
		if b != 0 {
			return false
		}
	}
	return true
}

cave_volume_alloc :: proc(w, h, layers: int, allocator := context.allocator) -> Cave_Volume {
	v := Cave_Volume{w = w, h = h, layers = max(layers, 0)}
	v.words = (v.layers + 63) / 64
	if v.words < 1 {
		v.words = 1
	}
	v.bits = make([]u64, w * h * v.words, allocator)
	v.portal = make([]int, w * h, allocator)
	v.ring_lo = make([]int, w * h, allocator)
	v.ring_hi = make([]int, w * h, allocator)
	for i in 0 ..< w * h {
		v.portal[i] = -1
		v.ring_lo[i] = -1
		v.ring_hi[i] = -1
	}
	return v
}

cave_vol_set :: proc(v: ^Cave_Volume, col, row, layer: int) {
	if col < 0 || col >= v.w || row < 0 || row >= v.h || layer < 0 || layer >= v.layers {
		return
	}
	base := (row * v.w + col) * v.words
	word := layer / 64
	bit := u64(1) << u64(layer % 64)
	v.bits[base+word] |= bit
}

cave_vol_clear :: proc(v: ^Cave_Volume, col, row, layer: int) {
	if col < 0 || col >= v.w || row < 0 || row >= v.h || layer < 0 || layer >= v.layers {
		return
	}
	base := (row * v.w + col) * v.words
	word := layer / 64
	bit := u64(1) << u64(layer % 64)
	v.bits[base+word] &~= bit
}

cave_vol_clear_cell :: proc(v: ^Cave_Volume, col, row: int) {
	if col < 0 || col >= v.w || row < 0 || row >= v.h {
		return
	}
	base := (row * v.w + col) * v.words
	for k in 0 ..< v.words {
		v.bits[base+k] = 0
	}
}

cave_vol_get :: proc(v: ^Cave_Volume, col, row, layer: int) -> bool {
	if col < 0 || col >= v.w || row < 0 || row >= v.h || layer < 0 || layer >= v.layers {
		return false
	}
	base := (row * v.w + col) * v.words
	word := layer / 64
	bit := u64(1) << u64(layer % 64)
	return (v.bits[base+word] & bit) != 0
}

// cave_volume_merge unions src into dst (dst may be an empty zero value).
// Layers grow to the max of the two; portals take the lower cut and ring
// bounds the wider interval. Deterministic and allocation-safe.
cave_volume_merge :: proc(dst: ^Cave_Volume, src: ^Cave_Volume) {
	if src == nil || src.w <= 0 || src.h <= 0 || src.bits == nil {
		return
	}
	if dst.bits == nil || dst.w != src.w || dst.h != src.h {
		if dst.bits != nil {
			cave_volume_destroy(dst)
		}
		dst^ = cave_volume_alloc(src.w, src.h, src.layers)
		for i in 0 ..< src.w * src.h {
			dst.portal[i] = src.portal[i]
			dst.ring_lo[i] = src.ring_lo[i]
			dst.ring_hi[i] = src.ring_hi[i]
			for k in 0 ..< min(dst.words, src.words) {
				dst.bits[i*dst.words+k] = src.bits[i*src.words+k]
			}
		}
		return
	}
	layers := max(dst.layers, src.layers)
	nw := (layers + 63) / 64
	if nw < 1 {
		nw = 1
	}
	if layers != dst.layers || nw != dst.words {
		nb := make([]u64, dst.w * dst.h * nw)
		for i in 0 ..< dst.w * dst.h {
			for l in 0 ..< dst.layers {
				if cave_vol_get(dst, i % dst.w, i / dst.w, l) {
					base := i * nw + l / 64
					nb[base] |= u64(1) << u64(l % 64)
				}
			}
		}
		delete(dst.bits)
		dst.bits = nb
		dst.layers = layers
		dst.words = nw
	}
	for row in 0 ..< src.h {
		for col in 0 ..< src.w {
			i := row * src.w + col
			for l in 0 ..< src.layers {
				if cave_vol_get(src, col, row, l) {
					cave_vol_set(dst, col, row, l)
				}
			}
			if src.portal[i] >= 0 && (dst.portal[i] < 0 || src.portal[i] < dst.portal[i]) {
				dst.portal[i] = src.portal[i]
			}
			if src.ring_lo[i] >= 0 {
				if dst.ring_lo[i] < 0 || src.ring_lo[i] < dst.ring_lo[i] {
					dst.ring_lo[i] = src.ring_lo[i]
				}
				if src.ring_hi[i] > dst.ring_hi[i] {
					dst.ring_hi[i] = src.ring_hi[i]
				}
			}
		}
	}
}

cave_quant_floor10 :: proc(plate: int) -> int {
	if plate <= 0 {
		return 0
	}
	return (plate / CAVE_QUANT) * CAVE_QUANT
}

cave_quant_ceil10 :: proc(plate: int) -> int {
	if plate <= 0 {
		return 0
	}
	return ((plate + CAVE_QUANT - 1) / CAVE_QUANT) * CAVE_QUANT
}

cave_seg_dist :: proc(px, py, x0, y0, x1, y1: f32) -> f32 {
	dx, dy := x1 - x0, y1 - y0
	l2 := dx * dx + dy * dy
	if l2 <= 1e-9 {
		return math.sqrt((px - x0) * (px - x0) + (py - y0) * (py - y0))
	}
	t := ((px - x0) * dx + (py - y0) * dy) / l2
	t = clamp(t, 0, 1)
	cx, cy := x0 + t * dx, y0 + t * dy
	return math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy))
}

cave_seg_dist_t :: proc(px, py, x0, y0, x1, y1: f32) -> (d, t: f32) {
	dx, dy := x1 - x0, y1 - y0
	l2 := dx * dx + dy * dy
	if l2 <= 1e-9 {
		return math.sqrt((px - x0) * (px - x0) + (py - y0) * (py - y0)), 0
	}
	t = clamp(((px - x0) * dx + (py - y0) * dy) / l2, 0, 1)
	cx, cy := x0 + t * dx, y0 + t * dy
	return math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy)), t
}

// cave_rasterize turns authored ops into a cell-aligned volume. Source
// orientation (the pipeline mirrors it together with the height grid).
cave_rasterize :: proc(
	ops: []Cave_Op,
	w, h, gran: int,
	allocator := context.allocator,
) -> Cave_Volume {
	max_plate := 0
	for op in ops {
		switch op.kind {
		case .Tunnel:
			max_plate = max(max_plate, cave_quant_ceil10(op.ceil))
			if op.sloped {
				max_plate = max(max_plate, cave_quant_ceil10(op.ceil1))
			}
		case .Arch_Ring:
			max_plate = max(max_plate, cave_quant_ceil10(op.ceil))
		case .Portal:
		}
	}
	layers := max((max_plate + CAVE_QUANT - 1) / CAVE_QUANT, 1)
	vol := cave_volume_alloc(w, h, layers, allocator)
	if w <= 0 || h <= 0 || len(ops) == 0 {
		return vol
	}
	g := modter_gran_valid(gran)
	lift := modter_gran_lift(g)
	for op in ops {
		switch op.kind {
		case .Tunnel:
			lo0 := max(cave_quant_floor10(op.floor), lift)
			hi0 := cave_quant_ceil10(op.ceil)
			if hi0 < lo0 + CAVE_MIN_CLEAR {
				hi0 = lo0 + CAVE_MIN_CLEAR
			}
			lo1, hi1 := lo0, hi0
			if op.sloped {
				lo1 = max(cave_quant_floor10(op.floor1), lift)
				hi1 = cave_quant_ceil10(op.ceil1)
				if hi1 < lo1 + CAVE_MIN_CLEAR {
					hi1 = lo1 + CAVE_MIN_CLEAR
				}
			}
			x0 := op.x0 * f32(w)
			y0 := op.y0 * f32(h)
			x1 := op.x1 * f32(w)
			y1 := op.y1 * f32(h)
			rc := max(op.radius / f32(g), 0.5)
			pad := int(math.ceil(f64(rc))) + 1
			c0 := clamp(int(math.floor(f64(min(x0, x1)))) - pad, 0, w - 1)
			c1 := clamp(int(math.ceil(f64(max(x0, x1)))) + pad, 0, w - 1)
			r0 := clamp(int(math.floor(f64(min(y0, y1)))) - pad, 0, h - 1)
			r1 := clamp(int(math.ceil(f64(max(y0, y1)))) + pad, 0, h - 1)
			any_set := false
			for row in r0 ..= r1 {
				for col in c0 ..= c1 {
					cx := f32(col) + 0.5
					cy := f32(row) + 0.5
					d, tt := cave_seg_dist_t(cx, cy, x0, y0, x1, y1)
					if d > rc + 0.0001 {
						continue
					}
					lo := lo0
					hi := hi0
					if op.sloped {
						lo_f := f32(lo0) + (f32(lo1) - f32(lo0)) * tt
						hi_f := f32(hi0) + (f32(hi1) - f32(hi0)) * tt
						lo = max((int(math.floor(f64(lo_f))) / CAVE_QUANT) * CAVE_QUANT, lift)
						hi = ((int(math.ceil(f64(hi_f))) + CAVE_QUANT - 1) / CAVE_QUANT) * CAVE_QUANT
						if hi < lo + CAVE_MIN_CLEAR {
							hi = lo + CAVE_MIN_CLEAR
						}
					}
					if op.arch && !op.sloped {
						t := clamp(d / rc, 0, 1)
						frac := f32(math.sqrt(f64(max(f32(0), 1 - t * t))))
						q := int(math.round(f64(f32(hi - lo) * frac) / f64(CAVE_QUANT))) * CAVE_QUANT
						if q < CAVE_MIN_CLEAR {
							q = CAVE_MIN_CLEAR
						}
						hi = min(hi, lo + q)
					}
					l0 := lo / CAVE_QUANT
					l1 := hi / CAVE_QUANT
					for l in l0 ..< l1 {
						cave_vol_set(&vol, col, row, l)
					}
					any_set = true
				}
			}
			if !any_set {
				// Ensure every op carves at least one base cell (minimum
				// footprint one 4x4 cube at gran 4).
				ec := clamp(int(math.floor(f64(x0))), 0, w - 1)
				er := clamp(int(math.floor(f64(y0))), 0, h - 1)
				for l in (lo0 / CAVE_QUANT) ..< (hi0 / CAVE_QUANT) {
					cave_vol_set(&vol, ec, er, l)
				}
			}
		case .Portal:
			target := max(cave_quant_floor10(op.floor), lift)
			cx0 := op.x0 * f32(w)
			cy0 := op.y0 * f32(h)
			rc := max(op.radius / f32(g), 0.5)
			pad := int(math.ceil(f64(rc))) + 1
			c0 := clamp(int(math.floor(f64(cx0))) - pad, 0, w - 1)
			c1 := clamp(int(math.ceil(f64(cx0))) + pad, 0, w - 1)
			r0 := clamp(int(math.floor(f64(cy0))) - pad, 0, h - 1)
			r1 := clamp(int(math.ceil(f64(cy0))) + pad, 0, h - 1)
			for row in r0 ..= r1 {
				for col in c0 ..= c1 {
					cx := f32(col) + 0.5
					cy := f32(row) + 0.5
					if math.sqrt((cx - cx0) * (cx - cx0) + (cy - cy0) * (cy - cy0)) > rc + 0.0001 {
						continue
					}
					i := row * w + col
					if vol.portal[i] < 0 || target < vol.portal[i] {
						vol.portal[i] = target
					}
				}
			}
		case .Arch_Ring:
			lo := max(cave_quant_floor10(op.floor), lift)
			hi := cave_quant_ceil10(op.ceil)
			if hi < lo + CAVE_QUANT {
				hi = lo + CAVE_QUANT
			}
			cx0 := op.x0 * f32(w)
			cy0 := op.y0 * f32(h)
			rc := max(op.radius / f32(g), 0.5)
			outer := rc + CAVE_RING_THICK
			pad := int(math.ceil(f64(outer))) + 1
			c0 := clamp(int(math.floor(f64(cx0))) - pad, 0, w - 1)
			c1 := clamp(int(math.ceil(f64(cx0))) + pad, 0, w - 1)
			r0 := clamp(int(math.floor(f64(cy0))) - pad, 0, h - 1)
			r1 := clamp(int(math.ceil(f64(cy0))) + pad, 0, h - 1)
			for row in r0 ..= r1 {
				for col in c0 ..= c1 {
					cx := f32(col) + 0.5
					cy := f32(row) + 0.5
					d := math.sqrt((cx - cx0) * (cx - cx0) + (cy - cy0) * (cy - cy0))
					if d > outer + 0.0001 {
						continue
					}
					i := row * w + col
					if vol.portal[i] < 0 || lo < vol.portal[i] {
						vol.portal[i] = lo
					}
					if d > rc + 0.0001 {
						if vol.ring_lo[i] < 0 || lo < vol.ring_lo[i] {
							vol.ring_lo[i] = lo
						}
						if hi > vol.ring_hi[i] {
							vol.ring_hi[i] = hi
						}
					}
				}
			}
		}
	}
	return vol
}

// cave_mirror_columns mirrors a volume left-to-right in place (matching the
// pipeline's X fix on the height/colour grids).
cave_mirror_columns :: proc(v: ^Cave_Volume) {
	if v.w <= 1 || v.h <= 0 {
		return
	}
	nb := make([]u64, len(v.bits))
	np := make([]int, len(v.portal))
	nrlo := make([]int, len(v.ring_lo))
	nrhi := make([]int, len(v.ring_hi))
	for row in 0 ..< v.h {
		for col in 0 ..< v.w {
			dst := row * v.w + col
			src := row * v.w + (v.w - 1 - col)
			if v.words > 0 {
				doff := dst * v.words
				soff := src * v.words
				for k in 0 ..< v.words {
					nb[doff+k] = v.bits[soff+k]
				}
			}
			np[dst] = v.portal[src]
			nrlo[dst] = v.ring_lo[src]
			nrhi[dst] = v.ring_hi[src]
		}
	}
	delete(v.bits)
	delete(v.portal)
	delete(v.ring_lo)
	delete(v.ring_hi)
	v.bits = nb
	v.portal = np
	v.ring_lo = nrlo
	v.ring_hi = nrhi
}

// cave_apply_tunnel_mouths opens a bounded entrance at a manual tunnel
// endpoint when that cell's terrain is within one mouth depth of the tunnel
// floor: the endpoint cell becomes a bounded portal cut (never a deep shaft)
// and its void is cleared so the adjacent tunnel cell connects horizontally.
cave_apply_tunnel_mouths :: proc(
	surf: []int,
	w, h, gran: int,
	ops: []Cave_Op,
	vol: ^Cave_Volume,
) -> int {
	if vol == nil || len(ops) == 0 || len(surf) != w * h {
		return 0
	}
	g := modter_gran_valid(gran)
	lift := modter_gran_lift(g)
	mm := cave_mouth_max_drop(g)
	n := 0
	for op in ops {
		if op.kind != .Tunnel {
			continue
		}
		ends := [2]struct {
			x, y: f32,
			z:    int,
		}{
			{op.x0, op.y0, op.floor},
			{op.x1, op.y1, op.floor1 if op.sloped else op.floor},
		}
		for e in ends {
			col := clamp(int(math.floor(f64(e.x * f32(w)))), 0, w - 1)
			row := clamp(int(math.floor(f64(e.y * f32(h)))), 0, h - 1)
			i := row*w + col
			if vol.portal[i] >= 0 || !cave_vol_has_any(vol, col, row) {
				continue
			}
			floor := max(cave_quant_floor10(e.z), lift)
			drop := surf[i] - floor
			if drop < 0 || drop > mm {
				continue
			}
			// Only open if a 4-neighbour still has void (don't erase a
			// single-cell chamber into nothing).
			has_nbr := false
			for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
				nc, nr := col + d[0], row + d[1]
				if nc >= 0 && nc < w && nr >= 0 && nr < h && cave_vol_has_any(vol, nc, nr) && vol.portal[nr*w+nc] < 0 {
					has_nbr = true
					break
				}
			}
			if !has_nbr {
				continue
			}
			cave_vol_clear_cell(vol, col, row)
			vol.portal[i] = floor
			n += 1
		}
	}
	return n
}

// cave_apply_portals cuts the terrain surface grid down to each portal's
// bounded mouth floor. Bounded: a portal never lowers terrain by more than
// cave_mouth_max_drop(gran), and never below the Full lift. Runs in source
// orientation before the mirror + tiler.
cave_apply_portals :: proc(
	surf: []int,
	w, h: int,
	vol: ^Cave_Volume,
	gran: int = 0,
) -> int {
	if vol == nil || len(vol.portal) != w * h {
		return 0
	}
	g := modter_gran_valid(gran if gran > 0 else 4)
	lift := modter_gran_lift(g)
	mm := cave_mouth_max_drop(g)
	n := 0
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			p := vol.portal[i]
			if p < 0 {
				continue
			}
			lower := max(p, lift)
			target := max(lower, surf[i] - mm)
			if target > surf[i] {
				target = max(surf[i], lift)
			}
			if target < surf[i] {
				surf[i] = target
				n += 1
			}
			vol.portal[i] = target
		}
	}
	return n
}

// cave_clamp_volume trims every void cell to the local rock envelope:
//   * floor >= Full lift,
//   * ceiling top <= terrain surface - (one base step + shell thickness),
//   * at least CAVE_MIN_CLEAR (10 plates) clear, else the cell is dropped.
// Runs in source orientation after portal cuts, before the mirror.
cave_clamp_volume :: proc(
	vol: ^Cave_Volume,
	surf: []int,
	w, h, gran: int,
) {
	if vol == nil || vol.w != w || vol.h != h || len(surf) != w * h {
		return
	}
	g := modter_gran_valid(gran)
	lift := modter_gran_lift(g)
	shell := cave_shell_rise(g)
	cover := cave_cover_plates(g)
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if vol.portal[i] >= 0 {
				cave_vol_clear_cell(vol, col, row)
				continue
			}
			if !cave_vol_has_any(vol, col, row) {
				continue
			}
			allowed_hi := surf[i] - cover
			allowed_hi = (allowed_hi / CAVE_QUANT) * CAVE_QUANT
			for l in 0 ..< vol.layers {
				if !cave_vol_get(vol, col, row, l) {
					continue
				}
				lo_l := l * CAVE_QUANT
				hi_l := (l + 1) * CAVE_QUANT
				if lo_l < lift || hi_l > allowed_hi {
					cave_vol_clear(vol, col, row, l)
				}
			}
			first, last := -1, -1
			for l in 0 ..< vol.layers {
				if cave_vol_get(vol, col, row, l) {
					if first < 0 {
						first = l
					}
					last = l
				}
			}
			if first < 0 || (last - first + 1) * CAVE_QUANT < CAVE_MIN_CLEAR {
				cave_vol_clear_cell(vol, col, row)
			}
		}
	}
}

// --- auto caves -----------------------------------------------------------

Cave_Rng :: struct {
	s: u64,
}

cave_rng_next :: proc(r: ^Cave_Rng) -> u64 {
	x := r.s
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	r.s = x
	return x * 2685821657736338717
}

cave_rng_int :: proc(r: ^Cave_Rng, n: int) -> int {
	if n <= 1 {
		return 0
	}
	return int(cave_rng_next(r) % u64(n))
}

cave_vol_add_layers :: proc(v: ^Cave_Volume, col, row, lo, hi: int) {
	l0 := max(lo / CAVE_QUANT, 0)
	l1 := max(hi / CAVE_QUANT, l0 + 1)
	for l in l0 ..< l1 {
		cave_vol_set(v, col, row, l)
	}
}

// cave_auto_build generates heightmap-aware cave systems directly on the
// terrain cell grid (source orientation, after hydro/playability). It picks
// hill peaks with enough rock, places a tunnel floor `depth` plates below
// the minimum-cover floor under the peak, walks a deterministic winding
// path (plus one branch) through cells whose terrain still gives full
// shell cover, and opens a bounded portal mouth where the terrain meets the
// tunnel floor. Every carve is at least one base cell wide and 20 plates
// tall (>= the 10-plate proof minimum). Returns an allocated volume.
cave_auto_build :: proc(
	surf: []int,
	w, h, gran: int,
	cfg: Cave_Auto,
	allocator := context.allocator,
) -> Cave_Volume {
	g := modter_gran_valid(gran)
	lift := modter_gran_lift(g)
	shell := cave_shell_rise(g)
	clear_h := max(CAVE_AUTO_CLEAR, CAVE_MIN_CLEAR)
	count := cfg.count
	if count <= 0 {
		count = CAVE_AUTO_COUNT_DEF
	}
	count = clamp(count, 1, CAVE_AUTO_COUNT_MAX)
	extra := cfg.depth
	if extra <= 0 {
		extra = CAVE_AUTO_DEPTH_DEF
	}
	extra = max(extra, CAVE_AUTO_CLEAR)
	cover := cave_cover_plates(g)
	min_depth := clear_h + cover // floor -> peak minimum for full cover
	depth := min_depth + extra
	mm := cave_mouth_max_drop(g)

	max_surf := lift
	for v in surf {
		max_surf = max(max_surf, v)
	}
	layers := max((max_surf + CAVE_QUANT - 1) / CAVE_QUANT + 1, 1)
	vol := cave_volume_alloc(w, h, layers, allocator)
	if w <= 0 || h <= 0 || len(surf) != w * h {
		return vol
	}
	seed := cfg.seed
	if seed == 0 {
		seed = CAVE_AUTO_SEED_DEF
	}
	rng := Cave_Rng{s = seed ~ 0x9E3779B97F4A7C15}
	dirs := [4][2]int{{1, 0}, {0, 1}, {-1, 0}, {0, -1}}
	visited := make([]bool, w * h)
	defer delete(visited)
	path := make([dynamic]int, 0, 128)
	defer delete(path)
	placed := 0
	attempts := 0
	max_attempts := count * 96 + 64
	for placed < count && attempts < max_attempts {
		for ci in path {
			if ci >= 0 && ci < len(visited) {
				visited[ci] = false
			}
		}
		clear(&path)
		attempts += 1
		// random seed cell, then climb uphill to a local maximum.
		ac := cave_rng_int(&rng, w)
		ar := cave_rng_int(&rng, h)
		for _ in 0 ..< w * h {
			best := ar*w + ac
			bh := surf[best]
			for d in ([8][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {1, -1}, {-1, 1}, {-1, -1}}) {
				nc, nr := ac + d[0], ar + d[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				v := surf[nr*w+nc]
				if v > bh {
					bh = v
					best = nr*w + nc
				}
			}
			if best == ar*w + ac {
				break
			}
			ac, ar = best % w, best / w
		}
		peak := surf[ar*w+ac]
		floor := (peak - depth) / CAVE_QUANT * CAVE_QUANT
		if floor < lift {
			floor = lift
		}
		mask_thresh := floor + clear_h + cover
		if peak < mask_thresh {
			continue
		}
		// Walk a winding path through fully-covered cells.
		cur := ar*w + ac
		append(&path, cur)
		visited[cur] = true
		heading := cave_rng_int(&rng, 4)
		target_len := clamp((w + h) / 3, 8, 48)
		target_len += cave_rng_int(&rng, max(target_len / 2, 1))
		for _ in 0 ..< target_len {
			cc, cr := cur % w, cur / w
			// preference order: straight, random turn, other turn, back
			roll := cave_rng_int(&rng, 4)
			order := [4]int{heading, (heading + 1) % 4, (heading + 3) % 4, (heading + 2) % 4}
			if roll == 0 {
				order = [4]int{heading, (heading + 3) % 4, (heading + 1) % 4, (heading + 2) % 4}
			}
			chosen := -1
			for d in order {
				nc, nr := cc + dirs[d][0], cr + dirs[d][1]
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				ni := nr*w + nc
				if visited[ni] || surf[ni] < mask_thresh {
					continue
				}
				chosen = d
				break
			}
			if chosen < 0 {
				break
			}
			cur = (cr + dirs[chosen][1])*w + (cc + dirs[chosen][0])
			heading = chosen
			visited[cur] = true
			append(&path, cur)
		}
		if len(path) < 3 {
			continue
		}
		// One branch from a mid path cell for a small network.
		if len(path) >= 4 {
			bi := 1 + cave_rng_int(&rng, len(path) - 2)
			bstart := path[bi]
			bcur := bstart
			bheading := cave_rng_int(&rng, 4)
			blen := min(max(len(path) / 2, 2), 12)
			for _ in 0 ..< blen {
				cc, cr := bcur % w, bcur / w
				order := [4]int{bheading, (bheading + 1) % 4, (bheading + 3) % 4, (bheading + 2) % 4}
				chosen := -1
				for d in order {
					nc, nr := cc + dirs[d][0], cr + dirs[d][1]
					if nc < 0 || nc >= w || nr < 0 || nr >= h {
						continue
					}
					ni := nr*w + nc
					if ni == bstart || visited[ni] || surf[ni] < mask_thresh {
						continue
					}
					chosen = d
					break
				}
				if chosen < 0 {
					break
				}
				bcur = (cr + dirs[chosen][1])*w + (cc + dirs[chosen][0])
				bheading = chosen
				visited[bcur] = true
				append(&path, bcur)
			}
		}
		// Find a bounded entrance mouth cell adjacent to the path where the
		// natural terrain is within one mouth depth of the floor.
		portal_idx := -1
		portal_drop := max(int)
		for ci in path {
			cc, cr := ci % w, ci / w
			for d in dirs {
				nc, nr := cc + d[0], cr + d[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				ni := nr*w + nc
				if visited[ni] || vol.portal[ni] >= 0 || cave_vol_has_any(&vol, nc, nr) {
					continue
				}
				drop := surf[ni] - floor
				if drop < 0 || drop > mm {
					continue
				}
				if drop < portal_drop || (drop == portal_drop && ni < portal_idx) {
					portal_drop = drop
					portal_idx = ni
				}
			}
		}
		if portal_idx < 0 {
			continue
		}
		// Do not merge two systems into the same column with disjoint
		// vertical intervals: skip this system cleanly and retry.
		conflict := vol.portal[portal_idx] >= 0 || cave_vol_has_any(&vol, portal_idx % w, portal_idx / w)
		if !conflict {
			for ci in path {
				if cave_vol_has_any(&vol, ci % w, ci / w) || vol.portal[ci] >= 0 {
					conflict = true
					break
				}
			}
		}
		if conflict {
			continue
		}
		// Commit this system.
		for ci in path {
			if ci == portal_idx {
				continue
			}
			cave_vol_add_layers(&vol, ci % w, ci / w, floor, floor + clear_h)
		}
		vol.portal[portal_idx] = floor
		placed += 1
	}
	return vol
}

cave_class_for_rise :: proc(size, rise: int) -> (cls: int, ok: bool) {
	if rise <= 0 {
		return -1, false
	}
	tbl := modter_pieces(size)
	for c in 0 ..< 5 {
		if tbl.cube[c].ui_name != "" && modter_corner_rise(size, c) == rise {
			return c, true
		}
	}
	return -1, false
}

// cave_interval_fillable reports how a solid interval [bottom, top) is built
// from base-cell cubes: `full` full-step cubes plus (when rem != 0) one class
// cube of height `rem` at the top. Fails when no shipped class matches rem.
cave_interval_fillable :: proc(
	size, bottom, top: int,
) -> (
	full: int,
	rem_cls: int,
	rem: int,
	ok: bool,
) {
	if top <= bottom {
		return 0, -1, 0, false
	}
	step := modter_step(size)
	total := top - bottom
	full = total / step
	rem = total % step
	if rem == 0 {
		return full, -1, 0, true
	}
	c, cok := cave_class_for_rise(size, rem)
	if !cok {
		return full, -1, rem, false
	}
	return full, c, rem, true
}

cave_emit_interval :: proc(
	bricks: ^[dynamic]Cave_Brick,
	col, row, size, bottom, top: int,
	color: u8,
) -> bool {
	full, rem_cls, rem, ok := cave_interval_fillable(size, bottom, top)
	if !ok {
		return false
	}
	step := modter_step(size)
	b := bottom
	for _ in 0 ..< full {
		append(bricks, Cave_Brick{
			col = col,
			row = row,
			size = size,
			bottom = b,
			rise = step,
			class = MT_HFULL,
			kind = MT_CUBE,
			color = color,
		})
		b += step
	}
	if rem > 0 {
		append(bricks, Cave_Brick{
			col = col,
			row = row,
			size = size,
			bottom = b,
			rise = rem,
			class = rem_cls,
			kind = MT_CUBE,
			color = color,
		})
	}
	return true
}

// cave_fit_interval finds a representable solid interval [b, top] covering
// [need_lo, need_hi] with b >= 0 and top <= limit. For styling we want the
// fewest extra plates; the interval height is rounded up to a multiple of
// modter_unit(gran), lowering the bottom first when that stays >= 0.
cave_fit_interval :: proc(
	gran, need_lo, need_hi, limit: int,
) -> (bottom, top: int, ok: bool) {
	if need_hi <= need_lo || need_lo < 0 || limit <= need_lo || need_hi > limit {
		return 0, 0, false
	}
	unit := modter_unit(gran)
	h := need_hi - need_lo
	k := (h + unit - 1) / unit
	if k < 1 {
		k = 1
	}
	// Prefer the exact needed top and extend the bottom downward (within
	// one unit of the envelope); fall back to lifting the bottom to 0 if
	// that would go below the floor.
	top = need_hi
	bottom = top - k * unit
	if bottom < 0 {
		bottom = 0
		top = k * unit
		if top > limit {
			return 0, 0, false
		}
	}
	if bottom > need_lo || top < need_hi || top > limit || (top - bottom) % unit != 0 {
		return 0, 0, false
	}
	if _, _, _, ok2 := cave_interval_fillable(gran, bottom, top); !ok2 {
		return 0, 0, false
	}
	return bottom, top, true
}

// cave_brick_def resolves the ModTer brick definition for one cave brick.
cave_brick_def :: proc(plan: ^Modter_Plan, b: Cave_Brick) -> BrickDef {
	return modter_plan_def(plan, Modter_Piece{
		col = b.col,
		row = b.row,
		span = 1,
		size = b.size,
		kind = b.kind,
		class = b.class,
		variant = b.variant,
		angle = b.angle,
		rise = b.rise,
		pbot = b.bottom,
		color = b.color,
	})
}

// cave_build_plan appends the THIN closed shell bricks around the volume's
// void to `plan` (and adds their count to plan.bricks). The plan must
// already hold the game-orientation terrain tile. Mutates `vol` when the
// local terrain bottom forces a top-layer clip/drop so check sees exactly
// the carved volume. Returns built brick count, clipped void cell count and
// accepted void cell count.
cave_build_plan :: proc(
	plan: ^Modter_Plan,
	vol: ^Cave_Volume,
) -> (
	built: int,
	clipped: int,
	accepted: int,
) {
	if plan == nil || vol == nil || plan.w <= 0 || plan.h <= 0 {
		return 0, 0, 0
	}
	w, h, gran := plan.w, plan.h, modter_gran_valid(plan.gran)
	if vol.w != w || vol.h != h {
		return 0, 0, 0
	}
	lift := modter_gran_lift(gran)
	shell_cls, shell := cave_shell_pick(gran)
	ncell := w * h
	terrain_bottom := make([]int, ncell)
	defer delete(terrain_bottom)
	for pc in plan.pieces {
		bot := int(math.round(f64(modter_cell_bot(pc))))
		for dr in 0 ..< pc.span {
			for dc in 0 ..< pc.span {
				nc, nr := pc.col + dc, pc.row + dr
				if nc >= 0 && nc < w && nr >= 0 && nr < h {
					terrain_bottom[nr*w+nc] = bot
				}
			}
		}
	}
	accepted_map := make([]u8, ncell)
	defer delete(accepted_map)
	floor_lo := make([]int, ncell)
	defer delete(floor_lo)
	ceil_hi := make([]int, ncell)
	defer delete(ceil_hi)
	wall_lo := make([]int, ncell)
	defer delete(wall_lo)
	wall_hi := make([]int, ncell)
	defer delete(wall_hi)
	for i in 0 ..< ncell {
		wall_lo[i] = -1
	}

	// --- classify void columns (portal cells stay open) ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if vol.portal[i] >= 0 {
				continue
			}
			first, last := -1, -1
			for l in 0 ..< vol.layers {
				if cave_vol_get(vol, col, row, l) {
					if first < 0 {
						first = l
					}
					last = l
				}
			}
			if first < 0 {
				continue
			}
			lo := first * CAVE_QUANT
			hi := (last + 1) * CAVE_QUANT
			if lo < lift {
				clipped += 1
				cave_vol_clear_cell(vol, col, row)
				continue
			}
			// Clip top layers so ceiling slab top stays under the terrain
			// piece bottom (never overlaps terrain).
			allowed_hi := terrain_bottom[i] - shell
			allowed_hi = (allowed_hi / CAVE_QUANT) * CAVE_QUANT
			if hi > allowed_hi {
				for l in 0 ..< vol.layers {
					if (l + 1) * CAVE_QUANT > allowed_hi {
						cave_vol_clear(vol, col, row, l)
					}
				}
				last = -1
				for l in 0 ..< vol.layers {
					if cave_vol_get(vol, col, row, l) {
						last = l
					}
				}
				if last < 0 {
					clipped += 1
					cave_vol_clear_cell(vol, col, row)
					continue
				}
				hi = (last + 1) * CAVE_QUANT
			}
			if hi - lo < CAVE_MIN_CLEAR || lo - shell < 0 {
				clipped += 1
				cave_vol_clear_cell(vol, col, row)
				continue
			}
			accepted_map[i] = 1
			accepted += 1
			floor_lo[i] = lo
			ceil_hi[i] = hi
		}
	}

	bricks := make([dynamic]Cave_Brick, 0)
	defer delete(bricks)

	// --- thin floor + ceiling slabs in each void cell ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if accepted_map[i] == 0 {
				continue
			}
			ci := plan.colours[i]
			lo := floor_lo[i]
			hi := ceil_hi[i]
			// floor slab [lo - shell, lo)
			append(&bricks, Cave_Brick{
				col = col,
				row = row,
				size = gran,
				bottom = lo - shell,
				rise = shell,
				class = shell_cls,
				kind = MT_CUBE,
				color = ci,
			})
			// ceiling slab [hi, hi + shell)
			append(&bricks, Cave_Brick{
				col = col,
				row = row,
				size = gran,
				bottom = hi,
				rise = shell,
				class = shell_cls,
				kind = MT_CUBE,
				color = ci,
			})
		}
	}

	// --- collect thin wall envelopes around accepted void ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if accepted_map[i] == 0 {
				continue
			}
			wlo := floor_lo[i] - shell
			whi := ceil_hi[i] + shell
			for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
				nc, nr := col + d[0], row + d[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				ni := nr*w + nc
				if accepted_map[ni] != 0 {
					continue
				}
				// Open portals/mouths and ring columns are not walled.
				if vol.portal[ni] >= 0 || vol.ring_lo[ni] >= 0 {
					continue
				}
				if wall_lo[ni] < 0 || wlo < wall_lo[ni] {
					wall_lo[ni] = wlo
				}
				if whi > wall_hi[ni] {
					wall_hi[ni] = whi
				}
			}
		}
	}

	// --- emit walls: one base cell thick, clamped to terrain bottom ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			wb := wall_lo[i]
			if wb < 0 || accepted_map[i] != 0 {
				continue
			}
			tb := terrain_bottom[i]
			if tb <= wb {
				// Terrain already occupies the whole wall envelope.
				continue
			}
			top_want := min(wall_hi[i], tb)
			if top_want <= wb {
				continue
			}
			b, t, ok := cave_fit_interval(gran, wb, top_want, tb)
			if !ok {
				clipped += 1
				continue
			}
			ci := plan.colours[i]
			if !cave_emit_interval(&bricks, col, row, gran, b, t, ci) {
				clipped += 1
			}
		}
	}

	// --- legacy arch ring: one thin shell cube on cleared ground ---
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			lo := vol.ring_lo[i]
			if lo < 0 || accepted_map[i] != 0 {
				continue
			}
			ci := plan.colours[i]
			base := plan.heights[i]
			append(&bricks, Cave_Brick{
				col = col,
				row = row,
				size = gran,
				bottom = base,
				rise = shell,
				class = shell_cls,
				kind = MT_CUBE,
				color = ci,
			})
		}
	}

	built = len(bricks)
	if built > 0 {
		plan.cave_bricks = make([]Cave_Brick, built)
		copy(plan.cave_bricks, bricks[:])
		plan.bricks += built
	}
	return built, clipped, accepted
}

// cave_shell_mask marks every cell whose terrain filler ladder must be
// suppressed so the cave shell can occupy the space cleanly: all void,
// portal and ring cells plus the 4-neighbour wall cells around void. The
// tiler keeps the top terrain piece at these cells but emits no fillers;
// the thin cave shell never needs to reach the terrain bottom. Returns nil
// when the volume has no cave content.
cave_shell_mask :: proc(vol: ^Cave_Volume) -> []u8 {
	if vol == nil || vol.w <= 0 || vol.h <= 0 {
		return nil
	}
	w, h := vol.w, vol.h
	mask := make([]u8, w * h)
	any := false
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			has_void := false
			if vol.portal[i] < 0 {
				for l in 0 ..< vol.layers {
					if cave_vol_get(vol, col, row, l) {
						has_void = true
						break
					}
				}
			}
			if has_void || vol.portal[i] >= 0 || vol.ring_lo[i] >= 0 {
				mask[i] = 1
				any = true
			}
		}
	}
	// wall neighbours of void cells
	for row in 0 ..< h {
		for col in 0 ..< w {
			i := row * w + col
			if vol.portal[i] >= 0 || !cave_vol_has_any(vol, col, row) {
				continue
			}
			for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
				nc, nr := col + d[0], row + d[1]
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				mask[nr*w+nc] = 1
			}
		}
	}
	if !any {
		delete(mask)
		return nil
	}
	return mask
}

cave_vol_has_any :: proc(vol: ^Cave_Volume, col, row: int) -> bool {
	for l in 0 ..< vol.layers {
		if cave_vol_get(vol, col, row, l) {
			return true
		}
	}
	return false
}
