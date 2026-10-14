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

// finalize_heights applies the pipeline height math in place: resize_z,
// clamp (ModTer overrides the step from the cell size; Full clamps to the
// unit grid), grounding (forced for ModTer) and the Full surface lift.
// Shared by generate and the flora-estimate height rebuild so both see
// identical full-resolution heights. Returns the effective step + unit.
finalize_heights :: proc(
	h: []int,
	max_z, step: int,
	do_ground: bool,
	preset: Brick_Preset,
	modter_size: int,
) -> (
	estep, unit: int,
) {
	if max_z > 0 {
		resize_z(h, max_z)
	}
	estep = step
	uground := do_ground
	unit = 1
	if preset_is_modter(preset) {
		s := modter_valid_size(modter_size)
		probe, _ := modter_set(s)
		estep = probe.shape_z
		unit = modter_unit(s)
		uground = true
	}
	if preset == .ModTerFull {
		if unit > 1 {
			clamp_step(h, unit)
		}
	} else if estep > 1 {
		clamp_step(h, estep)
	}
	if uground {
		ground_heights(h)
	}
	if preset == .ModTerFull {
		for v, i in h {
			h[i] = v + estep
		}
	}
	return estep, unit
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
