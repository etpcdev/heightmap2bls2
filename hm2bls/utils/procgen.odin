package utils

import "core:math"

// Procedural map generation for the Make tab: seeded value-noise fBm
// height fields smoothed by thermal-erosion (talus) passes. Pure procs,
// no GUI state — headless-testable. Deterministic: same
// (size, seed, scale, octaves, erosion) yields byte-identical grids.

// proc_hash2 is a deterministic 2D lattice hash (splitmix64-style mix
// of the cell coords + seed). Negative coords are fine (wrapping
// multiply), though the generator only samples x, y >= 0.
proc_hash2 :: proc(x, y: int, seed: u64) -> u64 {
	z := u64(x) * 0x9E3779B97F4A7C15 + u64(y) * 0xBF58476D1CE4E5B9 + seed * 0x94D049BB133111EB
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}

// proc_lattice returns the pseudo-random gradient-free value [0, 1] of
// one lattice cell (top 24 bits of the hash — plenty for 8-bit maps).
proc_lattice :: proc(x, y: int, seed: u64) -> f32 {
	return f32(proc_hash2(x, y, seed) >> 40) / f32(1 << 24)
}

// proc_value_noise samples smooth value noise at float coords: bilinear
// blend of the four lattice corners under a smootherstep curve.
proc_value_noise :: proc(x, y: f32, seed: u64) -> f32 {
	xi := int(math.floor(x))
	yi := int(math.floor(y))
	xf := x - f32(xi)
	yf := y - f32(yi)
	sx := xf * xf * xf * (xf * (xf * 6 - 15) + 10)
	sy := yf * yf * yf * (yf * (yf * 6 - 15) + 10)
	a := proc_lattice(xi, yi, seed)
	b := proc_lattice(xi + 1, yi, seed)
	c := proc_lattice(xi, yi + 1, seed)
	d := proc_lattice(xi + 1, yi + 1, seed)
	return a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy
}

// proc_fbm stacks octaves of value noise (2x frequency, 0.5x amplitude
// each), normalized by total amplitude so the output stays in [0, 1].
proc_fbm :: proc(x, y: f32, octaves: int, seed: u64) -> f32 {
	amp := f32(0.5)
	freq := f32(1)
	sum := f32(0)
	norm := f32(0)
	for o in 0 ..< max(1, octaves) {
		// Distinct stream per octave (offset the seed, not the coords,
		// so octave 0 tiles identically at any octave count).
		sum += amp * proc_value_noise(x * freq, y * freq, seed + u64(o) * 0x9E3779B97F4A7C15)
		norm += amp
		amp *= 0.5
		freq *= 2
	}
	return sum / norm
}

// procgen_heights builds a size x size height field in [0, 1] (row-major,
// owned by the caller). scale 1 = ~4 features across the map, 8 = ~32.
procgen_heights :: proc(size, seed, scale, octaves: int, allocator := context.allocator) -> []f32 {
	s := max(16, size)
	out := make([]f32, s * s, allocator)
	f := f32(max(1, scale)) * 4 / f32(s)
	sd := u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x12345
	for y in 0 ..< s {
		for x in 0 ..< s {
			out[y * s + x] = proc_fbm(f32(x) * f, f32(y) * f, octaves, sd)
		}
	}
	return out
}

PROC_TALUS :: f32(0.02) // normalized-height cliff limit per talus pass

// proc_erode runs thermal-erosion (talus) passes in place: any cell
// standing more than PROC_TALUS above its lowest 4-neighbour sheds a
// quarter of the excess downhill. In-place row-major order is
// deterministic; each pass strictly reduces total excess, so steep%
// falls monotonically with the iteration count.
proc_erode :: proc(h: []f32, w, height, iters: int) {
	if len(h) != w * height || w <= 0 || height <= 0 {
		return
	}
	for _ in 0 ..< max(0, iters) {
		for y in 0 ..< height {
			for x in 0 ..< w {
				i := y * w + x
				// Lowest of the 4-neighbourhood (edges clamp inward;
				// ties keep the first in x-, x+, y-, y+ order).
				lo := h[i]
				lo_dir := -1
				if x > 0 && h[i-1] < lo {
					lo, lo_dir = h[i-1], 0
				}
				if x < w - 1 && h[i+1] < lo {
					lo, lo_dir = h[i+1], 1
				}
				if y > 0 && h[i-w] < lo {
					lo, lo_dir = h[i-w], 2
				}
				if y < height - 1 && h[i+w] < lo {
					lo, lo_dir = h[i+w], 3
				}
				drop := h[i] - lo
				if drop > PROC_TALUS {
					move := (drop - PROC_TALUS) * 0.25
					h[i] -= move
					switch lo_dir {
					case 0:
						h[i-1] += move
					case 1:
						h[i+1] += move
					case 2:
						h[i-w] += move
					case 3:
						h[i+w] += move
					}
				}
			}
		}
	}
}
