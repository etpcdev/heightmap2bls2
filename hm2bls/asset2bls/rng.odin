package asset2bls

import "core:math"

// Rng is a PCG32 generator (O'Neill, "PCG: A Family of Simple Fast
// Space-Efficient Statistically Good Algorithms for Random Number Generation").
//
// We deliberately do not use core:math/rand so that a given seed produces the
// exact same asset on every platform and every Odin release: the terrain
// program can store just (kind, seed) per placement and regenerate later.
Rng :: struct {
	state: u64,
	inc:   u64,
}

DEFAULT_STREAM :: u64(0x14057b7ef767814f)

rng_make :: proc(seed: u64, stream: u64 = DEFAULT_STREAM) -> Rng {
	r := Rng{0, (stream << 1) | 1}
	_ = rng_u32(&r)
	r.state += seed
	_ = rng_u32(&r)
	return r
}

rng_u32 :: proc(r: ^Rng) -> u32 {
	old := r.state
	r.state = old * 6364136223846793005 + r.inc
	xorshifted := u32(((old >> 18) ~ old) >> 27)
	rot := u32(old >> 59)
	return (xorshifted >> rot) | (xorshifted << ((32 - rot) & 31))
}

rng_u64 :: proc(r: ^Rng) -> u64 {
	hi := u64(rng_u32(r))
	lo := u64(rng_u32(r))
	return (hi << 32) | lo
}

// Uniform float in [0, 1).
rng_float :: proc(r: ^Rng) -> f32 {
	return f32(rng_u32(r) >> 8) * (1.0 / 16777216.0)
}

// Uniform float in [lo, hi).
rng_range :: proc(r: ^Rng, lo, hi: f32) -> f32 {
	return lo + (hi - lo) * rng_float(r)
}

// Uniform integer in [lo, hi). Returns lo when the range is empty.
rng_int :: proc(r: ^Rng, lo, hi: int) -> int {
	if hi <= lo {
		return lo
	}
	return lo + int(rng_u32(r) % u32(hi - lo))
}

rng_chance :: proc(r: ^Rng, p: f32) -> bool {
	return rng_float(r) < p
}

// Signed float in [-1, 1).
rng_signed :: proc(r: ^Rng) -> f32 {
	return rng_float(r) * 2 - 1
}

// Uniformly distributed point inside the unit ball (rejection sampling).
rng_in_sphere :: proc(r: ^Rng) -> Vec3 {
	for {
		p := Vec3{rng_signed(r), rng_signed(r), rng_signed(r)}
		if dot3(p, p) <= 1 {
			return p
		}
	}
}

// Uniformly distributed direction on the unit sphere.
rng_unit_vec3 :: proc(r: ^Rng) -> Vec3 {
	z := rng_signed(r)
	a := rng_float(r) * math.TAU
	s := math.sqrt(max(0, 1 - z * z))
	return Vec3{s * math.cos(a), s * math.sin(a), z}
}

// Derive an independent generator, e.g. one per sub-feature, so that changing
// one feature's random consumption doesn't reshuffle every other feature.
rng_fork :: proc(r: ^Rng) -> Rng {
	seed := rng_u64(r)
	stream := rng_u64(r)
	return rng_make(seed, stream)
}

// Picks an index according to non-negative weights. Returns -1 if all weights
// are zero or the slice is empty.
rng_weighted :: proc(r: ^Rng, weights: []f32) -> int {
	total: f32 = 0
	for w in weights {
		total += max(w, 0)
	}
	x := rng_float(r) * total
	result := -1
	acc: f32 = 0
	for w, i in weights {
		if w <= 0 {
			continue
		}
		// Remember the last positive weight so floating point slack can never
		// fall off the end of the table.
		result = i
		acc += w
		if x < acc {
			break
		}
	}
	return result
}
