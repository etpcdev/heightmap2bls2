package main

import "core:fmt"
import "core:math"
import hm "../utils"

// makecheck: headless acceptance sweep for the Make-tab generation features
// (continental masks + flow/river hydraulic erosion).
//
//   1. off = old bytes: mask none + age 0 reproduces the legacy pipeline
//      exactly (direct procgen_heights2 -> proc_erode_droplets -> talus ->
//      stretch), including erosion 0;
//   2. determinism: every mask/age configuration builds byte-identical
//      float grids on reruns (same seed);
//   3. masks: at the same seed each continental mask changes the land/water
//      ratio measurably (both legacy droplets and no erosion), with land and
//      water both present and the presets distinct;
//   4. erosion: flow age > 0 is finite/in-range, deterministic, and increases
//      valley incision (local 4-neighbour concavity + incised-cell share)
//      compared with the un-eroded field and the legacy droplet baseline;
//      max age/erosion stays bounded (no NaN/Inf).
//
// Exit 0 only when every check passes. Measurements are printed so the
// numbers can be cited in the PR.

MAKECHECK_SIZE :: 128
MAKECHECK_SEED :: 1234
MAKECHECK_THEME :: 0
MAKECHECK_EROSION :: 12

Make_Heights :: []f32

makecheck_build :: proc(
	size, theme, seed, er, age: int,
	mask: hm.Proc_Mask,
	scale_mult, sea_user: f32,
) -> Make_Heights {
	recipe := hm.PROC_RECIPES[clamp(theme, 0, hm.BIOME_COUNT - 1)]
	hs := hm.procgen_heights2(size, seed, recipe, 4, scale_mult, sea_user)
	hm.proc_apply_continental_mask(hs, size, size, mask, seed, recipe.amp)
	hm.proc_erode_hydraulic(
		hs,
		size,
		size,
		clamp(er, 0, hm.PROC_FLOW_ER_MAX),
		clamp(age, 0, hm.PROC_FLOW_AGE_MAX),
		u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x12345,
	)
	hm.proc_erode(hs, size, size, 5)
	_ = hm.procgen_stretch_peak(hs)
	return hs
}

makecheck_legacy :: proc(size, theme, seed, er: int, scale_mult, sea_user: f32) -> Make_Heights {
	recipe := hm.PROC_RECIPES[clamp(theme, 0, hm.BIOME_COUNT - 1)]
	hs := hm.procgen_heights2(size, seed, recipe, 4, scale_mult, sea_user)
	hm.proc_erode_droplets(
		hs,
		size,
		size,
		clamp(er, 0, 60) * 2000,
		u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x12345,
	)
	hm.proc_erode(hs, size, size, 5)
	_ = hm.procgen_stretch_peak(hs)
	return hs
}

makecheck_bytes_equal :: proc(a, b: []f32) -> bool {
	if len(a) != len(b) {
		return false
	}
	ab := cast([^]u8)raw_data(a)
	bb := cast([^]u8)raw_data(b)
	for i in 0 ..< len(a) * 4 {
		if ab[i] != bb[i] {
			return false
		}
	}
	return true
}

makecheck_checksum :: proc(a: []f32) -> u64 {
	h := u64(1469598103934665603)
	ab := cast([^]u8)raw_data(a)
	for i in 0 ..< len(a) * 4 {
		h ~= u64(ab[i])
		h *= 1099511628211
	}
	return h
}

makecheck_land_ratio :: proc(hs: []f32) -> f32 {
	n := 0
	for v in hs {
		if v > 0 {
			n += 1
		}
	}
	return f32(n) / f32(len(hs))
}

Make_Incision :: struct {
	concav:   f32, // mean positive (4-neighbour mean - height)
	big:      f32, // share of cells with concavity > BIG threshold
	finite:   bool,
	in_range: bool,
	mn:       f32,
	mx:       f32,
}

MAKECHECK_BIG_CONCAV :: f32(0.005)
MAKECHECK_RANGE :: f32(2.0)

makecheck_incision :: proc(hs: []f32, size: int) -> Make_Incision {
	out := Make_Incision{mn = 1e9, mx = -1e9, finite = true, in_range = true}
	sum: f32 = 0
	big := 0
	cnt := 0
	for v in hs {
		if math.is_nan(v) || math.is_inf(v) {
			out.finite = false
		}
		if v < -MAKECHECK_RANGE || v > MAKECHECK_RANGE {
			out.in_range = false
		}
		out.mn = min(out.mn, v)
		out.mx = max(out.mx, v)
	}
	for y in 1 ..< size - 1 {
		for x in 1 ..< size - 1 {
			i := y * size + x
			avg := (hs[i-1] + hs[i+1] + hs[i-size] + hs[i+size]) * 0.25
			c := avg - hs[i]
			if c > 0 {
				sum += c
			}
			if c > MAKECHECK_BIG_CONCAV {
				big += 1
			}
			cnt += 1
		}
	}
	out.concav = sum / f32(max(cnt, 1))
	out.big = f32(big) / f32(max(cnt, 1))
	return out
}

makecheck_check :: proc(name: string, ok: bool, fail: ^int) {
	if ok {
		fmt.printf("ok: %s\n", name)
	} else {
		fmt.printf("FAIL: %s\n", name)
		fail^ += 1
	}
}

run_makecheck :: proc(o: Gen_Opts) -> int {
	size := clamp(o.proc_size, 32, 512)
	seed := o.proc_seed
	theme := clamp(o.theme, 0, hm.BIOME_COUNT - 1)
	er := clamp(o.proc_erosion, 0, hm.PROC_FLOW_ER_MAX)
	scale_mult := f32(clamp(o.proc_scale, 1, 8)) / 3
	sea_user := (50 - f32(clamp(o.proc_sea, 0, 100))) / 50 * 0.2
	fail := 0

	fmt.printf(
		"makecheck: %dx%d theme %s seed %d erosion %d\n",
		size,
		size,
		hm.BIOME_TABLE[theme].name,
		seed,
		er,
	)

	// 1. Off = legacy bytes (mask none + age 0, and erosion 0).
	legacy := makecheck_legacy(size, theme, seed, er, scale_mult, sea_user)
	defer delete(legacy)
	off := makecheck_build(size, theme, seed, er, 0, .None, scale_mult, sea_user)
	defer delete(off)
	makecheck_check("mask none + age 0 is byte-identical to legacy pipeline", makecheck_bytes_equal(legacy, off), &fail)
	legacy0 := makecheck_legacy(size, theme, seed, 0, scale_mult, sea_user)
	defer delete(legacy0)
	off0 := makecheck_build(size, theme, seed, 0, 0, .None, scale_mult, sea_user)
	defer delete(off0)
	makecheck_check("erosion 0 + mask none + age 0 is byte-identical to legacy pipeline", makecheck_bytes_equal(legacy0, off0), &fail)

	// 2. Determinism per mask/age config.
	det_ok := true
	for mask in hm.Proc_Mask {
		a := makecheck_build(size, theme, seed, er, 0, mask, scale_mult, sea_user)
		b := makecheck_build(size, theme, seed, er, 0, mask, scale_mult, sea_user)
		if !makecheck_bytes_equal(a, b) {
			det_ok = false
		}
		delete(a)
		delete(b)
	}
	fa := makecheck_build(size, theme, seed, er, 20, .None, scale_mult, sea_user)
	fb := makecheck_build(size, theme, seed, er, 20, .None, scale_mult, sea_user)
	makecheck_check("same seed + mask/age = byte-identical grids", det_ok && makecheck_bytes_equal(fa, fb), &fail)
	delete(fa)
	delete(fb)

	// 3. Mask land/water ratios at the same seed.
	none_ratio := makecheck_land_ratio(legacy)
	fmt.printf("mask ratios (legacy erosion): none %.3f\n", none_ratio)
	mask_ok := true
	ratios: [hm.PROC_MASK_COUNT]f32
	ratios[0] = none_ratio
	for mask in hm.Proc_Mask {
		if mask == .None {
			continue
		}
		hs := makecheck_build(size, theme, seed, er, 0, mask, scale_mult, sea_user)
		r := makecheck_land_ratio(hs)
		ratios[int(mask)] = r
		diff := abs(r - none_ratio)
		has_both := r > 0.05 && r < 0.95
		fmt.printf(
			"  %-11s land %.3f water %.3f delta-vs-none %.3f\n",
			hm.PROC_MASK_NAMES[int(mask)],
			r,
			1 - r,
			r - none_ratio,
		)
		if diff < 0.05 || !has_both {
			mask_ok = false
		}
		delete(hs)
	}
	// Distinct presets: every pair differs by >= 0.05 land ratio.
	all_distinct := true
	for i in 0 ..< hm.PROC_MASK_COUNT {
		for j in i + 1 ..< hm.PROC_MASK_COUNT {
			if abs(ratios[i] - ratios[j]) < 0.05 {
				all_distinct = false
				fmt.printf(
					"  close masks: %s %.3f vs %s %.3f\n",
					hm.PROC_MASK_NAMES[i],
					ratios[i],
					hm.PROC_MASK_NAMES[j],
					ratios[j],
				)
			}
		}
	}
	makecheck_check("each mask changes land/water ratio measurably at same seed", mask_ok, &fail)
	makecheck_check("all five mask presets are distinct land/water ratios", all_distinct, &fail)

	// Masks also move the ratio with erosion off (Sea/theme still compose).
	none0_ratio := makecheck_land_ratio(off0)
	mask0_ok := true
	fmt.printf("mask ratios (erosion 0): none %.3f\n", none0_ratio)
	for mask in hm.Proc_Mask {
		if mask == .None {
			continue
		}
		hs := makecheck_build(size, theme, seed, 0, 0, mask, scale_mult, sea_user)
		r := makecheck_land_ratio(hs)
		fmt.printf("  %-11s land %.3f\n", hm.PROC_MASK_NAMES[int(mask)], r)
		if abs(r - none0_ratio) < 0.05 {
			mask0_ok = false
		}
		delete(hs)
	}
	makecheck_check("each mask changes land/water ratio with erosion off too", mask0_ok, &fail)

	// 4. Erosion incision + stability.
	base := makecheck_incision(off0, size)
	leg := makecheck_incision(legacy, size)
	flow := makecheck_build(size, theme, seed, er, 20, .None, scale_mult, sea_user)
	defer delete(flow)
	inc := makecheck_incision(flow, size)
	fmt.printf(
		"incision (local concavity): none %.5f big %.3f | legacy %.5f big %.3f | flow age20 %.5f big %.3f\n",
		base.concav,
		base.big,
		leg.concav,
		leg.big,
		inc.concav,
		inc.big,
	)
	makecheck_check("flow erosion 20x incises valleys vs un-eroded base", inc.concav > base.concav * 2 && inc.big > base.big + 0.05, &fail)
	makecheck_check("flow erosion 20x incises more than legacy droplets", inc.concav > leg.concav * 1.15, &fail)
	makecheck_check("flow erosion output finite and in range", inc.finite && inc.in_range, &fail)

	// Extreme age/erosion stays finite/bounded (no NaN/out of range).
	ext := makecheck_build(size, theme, seed, hm.PROC_FLOW_ER_MAX, hm.PROC_FLOW_AGE_MAX, .None, scale_mult, sea_user)
	defer delete(ext)
	ext2 := makecheck_build(size, theme, seed, hm.PROC_FLOW_ER_MAX, hm.PROC_FLOW_AGE_MAX, .None, scale_mult, sea_user)
	defer delete(ext2)
	einc := makecheck_incision(ext, size)
	makecheck_check("max erosion/age deterministic", makecheck_bytes_equal(ext, ext2), &fail)
	makecheck_check("max erosion/age finite and in range", einc.finite && einc.in_range && einc.mx <= 1.001 && einc.mx > 0.5, &fail)

	// Mask + flow combined deterministic/stable.
	combo := makecheck_build(size, theme, seed, er, 20, .Island, scale_mult, sea_user)
	combo2 := makecheck_build(size, theme, seed, er, 20, .Island, scale_mult, sea_user)
	defer delete(combo)
	defer delete(combo2)
	ci := makecheck_incision(combo, size)
	makecheck_check(
		"mask + flow combined deterministic, finite, in range",
		makecheck_bytes_equal(combo, combo2) && ci.finite && ci.in_range,
		&fail,
	)

	fmt.printf("checksums: legacy %016x off %016x flow20 %016x\n", makecheck_checksum(legacy), makecheck_checksum(off), makecheck_checksum(flow))
	if fail == 0 {
		fmt.println("makecheck: all checks passed")
		return 0
	}
	fmt.printf("makecheck: %d check(s) failed\n", fail)
	return 1
}
