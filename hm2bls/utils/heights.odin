package utils

import "core:math"

// Heights are integer plates (0..255 native from R channel, stretched by resize_z).
heights_from_image_rgba :: proc(img: ImageRGBA, allocator := context.allocator) -> (h: []int, ok: bool) {
	n := img.width * img.height
	out := make([]int, n, allocator)
	for p in 0 ..< n {
		out[p] = int(img.rgba[p*4])
	}
	return out, true
}

// resize_z stretches heights so the range spans z plates above minimum:
// h = min + (h-min)/(max-min) * z, rounded. No-op when z == 0 or range is 0.
resize_z :: proc(h: []int, z: int) {
	if z == 0 || len(h) == 0 {
		return
	}
	mn, mx := h[0], h[0]
	for v in h {
		if v < mn {
			mn = v
		}
		if v > mx {
			mx = v
		}
	}
	if mx == mn {
		return
	}
	span := f64(mx - mn)
	for v, i in h {
		h[i] = mn + int(math.round(f64(v-mn) / span * f64(z)))
	}
}

// clamp_step rounds heights to the nearest multiple of step.
clamp_step :: proc(h: []int, step: int) {
	if step <= 1 {
		return
	}
	for v, i in h {
		h[i] = int(math.round(f64(v) / f64(step))) * step
	}
}

// ground subtracts the global minimum so the lowest column sits at plate 0.
ground_heights :: proc(h: []int) {
	if len(h) == 0 {
		return
	}
	mn := h[0]
	for v in h {
		if v < mn {
			mn = v
		}
	}
	if mn == 0 {
		return
	}
	for v, i in h {
		h[i] = v - mn
	}
}
