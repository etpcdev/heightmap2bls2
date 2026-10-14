package asset2bls

import "core:math"

// Poisson-disk sampling (Bridson, "Fast Poisson Disk Sampling in Arbitrary
// Dimensions", SIGGRAPH 2007 sketch). Produces natural-looking, evenly spaced
// scatter positions in [0, width) x [0, height) with no two points closer than
// `radius` -- used for flower patches and handy for placing assets on terrain.
poisson_disk :: proc(r: ^Rng, width, height, radius: f32, k := 30, allocator := context.allocator) -> [dynamic][2]f32 {
	points := make([dynamic][2]f32, allocator)
	if width <= 0 || height <= 0 || radius <= 0 {
		return points
	}
	cell := radius / math.SQRT_TWO
	gw := int(math.ceil(width / cell))
	gh := int(math.ceil(height / cell))
	grid := make([]int, gw * gh, context.temp_allocator)
	for &g in grid {
		g = -1
	}
	active := make([dynamic]int, context.temp_allocator)
	add :: proc(points: ^[dynamic][2]f32, grid: []int, active: ^[dynamic]int, gw: int, cell: f32, p: [2]f32) {
		append(points, p)
		idx := len(points) - 1
		grid[int(p.y / cell) * gw + int(p.x / cell)] = idx
		append(active, idx)
	}
	add(&points, grid, &active, gw, cell, {rng_float(r) * width, rng_float(r) * height})
	for len(active) > 0 {
		ai := rng_int(r, 0, len(active))
		base := points[active[ai]]
		found := false
		for _ in 0 ..< k {
			a := rng_float(r) * math.TAU
			d := radius * (1 + rng_float(r))
			p := base + [2]f32{math.cos(a), math.sin(a)} * d
			if p.x < 0 || p.y < 0 || p.x >= width || p.y >= height {
				continue
			}
			gx, gy := int(p.x / cell), int(p.y / cell)
			ok := true
			check: for y in max(gy - 2, 0) ..= min(gy + 2, gh - 1) {
				for x in max(gx - 2, 0) ..= min(gx + 2, gw - 1) {
					j := grid[y * gw + x]
					if j >= 0 {
						q := points[j] - p
						if q.x * q.x + q.y * q.y < radius * radius {
							ok = false
							break check
						}
					}
				}
			}
			if ok {
				add(&points, grid, &active, gw, cell, p)
				found = true
				break
			}
		}
		if !found {
			unordered_remove(&active, ai)
		}
	}
	return points
}
