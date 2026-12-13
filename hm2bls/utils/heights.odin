package utils

import "core:math"

// H16 CONTRACT (feat/h16-heights; slices A-D implement against this):
// - heights_f32_from_image is THE read path for heights (0..1 floats):
//   h16/65535 when h16 present, else R/255. 8-bit v maps to v*257, so
//   v/255 is exact and every 8-bit consumer is bit-preserving.
// - finalize_heights_f32 is the float twin of finalize_heights (same
//   order: resize, clamp/step, ground, Full lift). Resize rounds like
//   the int path (exact-half parity, slice A finding); clamp snaps to
//   step multiples; ground/lift are exact. The pipeline keeps ONE
//   height array ([]f32, plate units after this) and rounds to integer
//   plates once, at brick emission.
// - Merged-block identity (optimize) compares rounded plate values.
// - Undo/memory: height snapshots hold both arrays; the 64MB depth
//   budget counts 6 bytes/px when h16 != nil, 4 otherwise.
// - Heightmap PNG export writes 16-bit (png16.odin) when h16 present,
//   8-bit as today otherwise.
heights_f32_from_image :: proc(img: ImageRGBA, allocator := context.allocator) -> (h: []f32, ok: bool) {
	n := img.width * img.height
	if n <= 0 || img.rgba == nil {
		return nil, false
	}
	out := make([]f32, n, allocator)
	if img.h16 != nil && len(img.h16) == n {
		for p in 0 ..< n {
			out[p] = f32(img.h16[p]) / 65535.0
		}
	} else {
		for p in 0 ..< n {
			out[p] = f32(img.rgba[p*4]) / 255.0
		}
	}
	return out, true
}

// finalize_heights_f32: float twin of finalize_heights (see contract
// above). Same order: resize, clamp/step, ground. Resize rounds exactly like
// resize_z (see its note); only the clamp snaps otherwise, and ground keeps
// full precision. Caller rounds the result to int plates once, at point of
// use.
//
// ModTer FULL does NOT come through here any more: its surface model lives in
// modter_prepare_heights (utils/modter_tile.odin), which applies the fixed
// 10-plate quantum and the granularity-sized lift on the reduced cell grid.
// The `.ModTerFull` branches below are kept only for the historical contract
// and are unreachable from the app (pipeline and preview both branch to Full
// before calling this).
finalize_heights_f32 :: proc(
	h: []f32,
	max_z: int,
	step: f32,
	do_ground: bool,
	preset: Brick_Preset,
	modter_size: int,
) -> (
	estep, unit: int,
) {
	if max_z > 0 {
		resize_z_f32(h, max_z)
	}
	estep = int(math.round(step))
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
			clamp_step_f32(h, f32(unit))
		}
	} else if estep > 1 {
		clamp_step_f32(h, f32(estep))
	}
	if uground {
		ground_heights_f32(h)
	}
	if preset == .ModTerFull {
		for v, i in h {
			h[i] = v + f32(estep)
		}
	}
	return estep, unit
}

// resize_z_f32 stretches f32 heights so the range spans z plates above
// minimum: h = min+round((h-min)/(max-min)*z). The rounding mirrors
// resize_z exactly: without it, exact-half clamp inputs (integer
// (min+round(R)) = k*estep+estep/2, which the int path rounds up) arrive
// as just-below-half fractions and round down, shifting ~2.5% of bricks
// a full step for even steps (modter estep=20). The rounding decision
// runs in f64 with the legacy op order so 8-bit reads stay bit-identical;
// output is integer-valued f32 either way. No-op when z == 0 or range 0.
resize_z_f32 :: proc(h: []f32, z: int) {
	if z == 0 || len(h) == 0 {
		return
	}
	mn := h[0]
	mx := h[0]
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
	// f64 of exact integer-valued diffs (8-bit plates are integral, so
	// this matches resize_z's f64(mx-mn) / f64(v-mn) bit for bit).
	span := f64(mx - mn)
	zf := f64(z)
	mnf := f64(mn)
	for v, i in h {
		h[i] = f32(mnf + math.round((f64(v) - mnf) / span * zf))
	}
}

// clamp_step_f32 rounds f32 heights to the nearest multiple of step.
clamp_step_f32 :: proc(h: []f32, step: f32) {
	if step <= 1 {
		return
	}
	for v, i in h {
		h[i] = math.round(v / step) * step
	}
}

// ground_heights_f32 subtracts the global minimum (f32, no rounding).
ground_heights_f32 :: proc(h: []f32) {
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
