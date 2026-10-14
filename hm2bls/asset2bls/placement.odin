package asset2bls

// Helpers for dropping assets onto the terrain produced by the host program
// (heightmap / Perlin noise + erosion). The terrain is described by a callback
// returning the top of the ground, in plates, for a stud column; assets are
// then placed so that no part of their ground contact floats.

// Ground height (in plates, i.e. the z of the first free plate above the
// terrain) at stud column (x, y).
Height_Proc :: #type proc(x, y: i32, user: rawptr) -> i32

// Stud columns (local to the asset) where the asset touches its ground anchor
// plane: every column covered by a brick that spans plate z = 0.
ground_contact :: proc(a: ^Asset, allocator := context.allocator) -> [dynamic][2]i32 {
	seen := make(map[[2]i32]struct{}, allocator = context.temp_allocator)
	out := make([dynamic][2]i32, allocator)
	for b in a.bricks {
		s := brick_size(b)
		if b.pos.z > 0 || b.pos.z + s.z <= 0 {
			continue
		}
		for y in b.pos.y ..< b.pos.y + s.y {
			for x in b.pos.x ..< b.pos.x + s.x {
				c := [2]i32{x, y}
				if c not_in seen {
					seen[c] = {}
					append(&out, c)
				}
			}
		}
	}
	return out
}

// Origin z (plates) for placing asset `a` with its anchor at stud column
// `at`: the lowest terrain height under its ground contact, so the asset
// rests on the lowest point and its buried part (trees, rocks and stumps
// extend a few plates below z = 0) fills the slope instead of floating.
// Also returns the height range under the contact, which callers can use to
// reject spots that are too steep (`hi - lo` larger than the asset's burial).
placement_height :: proc(a: ^Asset, at: [2]i32, height: Height_Proc, user: rawptr = nil) -> (z, lo, hi: i32) {
	contact := ground_contact(a, context.temp_allocator)
	if len(contact) == 0 {
		h := height(at.x, at.y, user)
		return h, h, h
	}
	lo, hi = max(i32), min(i32)
	for c in contact {
		h := height(at.x + c.x, at.y + c.y, user)
		lo = min(lo, h)
		hi = max(hi, h)
	}
	return lo, lo, hi
}

// How many plates of the asset are buried below its anchor (0 for assets
// that sit on top of the ground, like flowers).
asset_burial :: proc(a: ^Asset) -> i32 {
	return max(0, -a.bounds_min.z)
}
