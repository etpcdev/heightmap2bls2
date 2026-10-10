package utils

// map_colors maps every pixel of an RGBA image to the nearest colorset index
// (Euclidean distance in RGBA, §7). Results are cached by packed pixel value.
map_colors :: proc(img: ImageRGBA, cs: Colorset, allocator := context.allocator) -> (indices: []u8, ok: bool) {
	n := img.width * img.height
	out := make([]u8, n, allocator)

	cache := make(map[u32]u8, allocator = context.temp_allocator)
	defer delete(cache)

	for p in 0 ..< n {
		o := p * 4
		key := u32(img.rgba[o]) | u32(img.rgba[o+1]) << 8 | u32(img.rgba[o+2]) << 16 | u32(img.rgba[o+3]) << 24
		if idx, found := cache[key]; found {
			out[p] = idx
			continue
		}
		pr := f32(img.rgba[o]) / 255
		pg := f32(img.rgba[o+1]) / 255
		pb := f32(img.rgba[o+2]) / 255
		pa := f32(img.rgba[o+3]) / 255

		best_idx := 0
		best_d := f32(1e30)
		for c, i in cs.colors {
			dr := pr - c.r
			dg := pg - c.g
			db := pb - c.b
			da := pa - c.a
			d := dr * dr + dg * dg + db * db + da * da
			if d < best_d {
				best_d = d
				best_idx = i
			}
		}
		out[p] = u8(best_idx)
		cache[key] = u8(best_idx)
	}

	return out, true
}
