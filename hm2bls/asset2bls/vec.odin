package asset2bls

import "core:math"

// All generator geometry is expressed in "stud space": X and Y are measured in
// studs, and Z is *also* measured in studs (not plates) so that spheres look
// round in game. One plate is PLATE studs tall (0.2 / 0.5 world units).
Vec3 :: [3]f32
Cell :: [3]i32

PLATE :: f32(0.4) // height of one plate, in studs
STUD_UNITS :: f32(0.5) // world units per stud
PLATE_UNITS :: f32(0.2) // world units per plate

UP :: Vec3{0, 0, 1}

dot3 :: proc(a, b: Vec3) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

cross3 :: proc(a, b: Vec3) -> Vec3 {
	return Vec3{a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

length3 :: proc(a: Vec3) -> f32 {
	return math.sqrt(dot3(a, a))
}

// Normalises `a`; returns `fallback` for (near) zero vectors.
normalize3 :: proc(a: Vec3, fallback := UP) -> Vec3 {
	l := length3(a)
	if l < 1e-6 {
		return fallback
	}
	return a / l
}

lerp :: proc(a, b, t: f32) -> f32 {
	return a + (b - a) * t
}

lerp3 :: proc(a, b: Vec3, t: f32) -> Vec3 {
	return a + (b - a) * t
}

saturate :: proc(x: f32) -> f32 {
	return clamp(x, 0, 1)
}

smoothstep :: proc(e0, e1, x: f32) -> f32 {
	t := saturate((x - e0) / (e1 - e0))
	return t * t * (3 - 2 * t)
}

// Parameter t in [0,1] of the point on segment ab closest to p.
segment_t :: proc(a, b, p: Vec3) -> f32 {
	ab := b - a
	l2 := dot3(ab, ab)
	if l2 < 1e-9 {
		return 0
	}
	return saturate(dot3(p - a, ab) / l2)
}

// Any unit vector perpendicular to `n`.
perpendicular :: proc(n: Vec3) -> Vec3 {
	ref := abs(n.z) < 0.9 ? UP : Vec3{1, 0, 0}
	return normalize3(cross3(n, ref))
}

// Rodrigues rotation of v around the (unit) axis k by `angle` radians.
rotate_axis :: proc(v, k: Vec3, angle: f32) -> Vec3 {
	c := math.cos(angle)
	s := math.sin(angle)
	return v * c + cross3(k, v) * s + k * dot3(k, v) * (1 - c)
}

// Centre of a grid cell, in stud space.
cell_center :: proc(c: Cell) -> Vec3 {
	return Vec3{f32(c.x) + 0.5, f32(c.y) + 0.5, (f32(c.z) + 0.5) * PLATE}
}

// Grid cell containing a stud-space point.
to_cell :: proc(p: Vec3) -> Cell {
	return Cell{i32(math.floor(p.x)), i32(math.floor(p.y)), i32(math.floor(p.z / PLATE))}
}

cell_min :: proc(a, b: Cell) -> Cell {
	return Cell{min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)}
}

cell_max :: proc(a, b: Cell) -> Cell {
	return Cell{max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)}
}
