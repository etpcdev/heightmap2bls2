package main

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import hm "../utils"

// curvecheck: headless proofs for the height curve editor (utils/height_curve).
//
//   1. identity is an exact no-op: map_f32 returns x bit-identically, image
//      apply returns false and touches neither rgba nor h16, and an old
//      preset with no height_curve field loads as identity;
//   2. endpoints are exact and random-ish 3..7 point curves are monotone
//      (f32 samples + the full 65536-entry h16 LUT non-decreasing);
//   3. control-point helpers (add/remove/set) keep the 3..7 count, ordering
//      and monotonicity invariants;
//   4. Settings/preset JSON round-trips the curve exactly (in-memory marshal
//      plus settings_save/settings_load through HM2BLS_PRESETS_DIR);
//   5. apply_image preserves h16 precision (full u16 LUT, display bytes
//      re-derived with paint_set_h's rounding, alpha kept), is deterministic,
//      and leaves legacy 8-bit grids on the 8-bit formula.

Curve_Check_State :: struct {
	fail:   int,
	checks: int,
}

cc_expect :: proc(cc: ^Curve_Check_State, ok: bool, msg: string) {
	cc.checks += 1
	if !ok {
		cc.fail += 1
		fmt.printf("FAIL: %s\n", msg)
	}
}

cc_rand_next :: proc(state: ^u64) -> u32 {
	state^ = state^ * 6364136223846793005 + 1442695040888963407
	return u32(state^ >> 32)
}

cc_rand_f32 :: proc(state: ^u64, lo, hi: f32) -> f32 {
	return lo + (hi - lo) * (f32(cc_rand_next(state) & 0xffffff) / 16777216.0)
}

cc_sort_f32 :: proc(a: []f32) {
	for i in 1 ..< len(a) {
		v := a[i]
		j := i - 1
		for j >= 0 && a[j] > v {
			a[j + 1] = a[j]
			j -= 1
		}
		a[j + 1] = v
	}
}

// cc_random_curve builds a valid 3..7 point curve: sorted interior x with
// comfortable spacing and non-decreasing random y (every 5th curve has flats).
cc_random_curve :: proc(state: ^u64, idx: int) -> hm.Height_Curve {
	n := 3 + int(cc_rand_next(state) % 5) // 3..7
	c: hm.Height_Curve
	c.count = n
	span := f32(1) / f32(n - 1)
	for i in 1 ..< n - 1 {
		jitter := (cc_rand_f32(state, 0, 1) - 0.5) * 0.4 * span
		c.xs[i] = f32(i) * span + jitter
	}
	ys: [hm.HEIGHT_CURVE_MAX_POINTS]f32
	for i in 0 ..< n {
		ys[i] = cc_rand_f32(state, 0, 1)
	}
	cc_sort_f32(ys[:n])
	if idx % 5 == 0 && n >= 4 {
		ys[1] = ys[0] // flat floor
		ys[n - 2] = ys[n - 1] // flat ceiling
	}
	for i in 0 ..< n {
		c.ys[i] = ys[i]
	}
	return hm.height_curve_normalized(c)
}

cc_curve_equal :: proc(a, b: hm.Height_Curve) -> bool {
	if a.count != b.count {
		return false
	}
	for i in 0 ..< a.count {
		if a.xs[i] != b.xs[i] || a.ys[i] != b.ys[i] {
			return false
		}
	}
	return true
}

cc_make_image16 :: proc(w, h: int, seed: u64) -> hm.ImageRGBA {
	n := w * h
	img := hm.ImageRGBA{width = w, height = h, pixel_bytes = 4, rgba = make([]u8, n * 4), h16 = make([]u16, n)}
	st := seed
	for i in 0 ..< n {
		var_h := u16(cc_rand_next(&st) & 0xffff)
		if i == 0 {
			var_h = 0
		} else if i == 1 {
			var_h = 65535
		}
		img.h16[i] = var_h
		g := u8((u32(var_h) * 255 + 32767) / 65535)
		o := i * 4
		img.rgba[o] = g
		img.rgba[o + 1] = g
		img.rgba[o + 2] = g
		img.rgba[o + 3] = u8(200 + i % 56)
	}
	return img
}

cc_make_image8 :: proc(w, h: int, seed: u64) -> hm.ImageRGBA {
	n := w * h
	img := hm.ImageRGBA{width = w, height = h, pixel_bytes = 4, rgba = make([]u8, n * 4)}
	st := seed
	for i in 0 ..< n {
		v := u8(cc_rand_next(&st) & 0xff)
		o := i * 4
		img.rgba[o] = v
		img.rgba[o + 1] = v
		img.rgba[o + 2] = v
		img.rgba[o + 3] = u8(180 + i % 76)
	}
	return img
}

cc_slice_u8_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

cc_slice_u16_equal :: proc(a, b: []u16) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

run_curvecheck :: proc() -> int {
	cc: Curve_Check_State
	id := hm.height_curve_default()
	cc_expect(&cc, hm.height_curve_is_identity(id), "default curve is identity")
	zero: hm.Height_Curve
	cc_expect(&cc, hm.height_curve_is_identity(zero), "absent/zero curve is identity")

	// --- 1. identity exact no-op -----------------------------------------
	{
		st: u64 = 0x12345678
		for k in 0 ..< 200 {
			x := cc_rand_f32(&st, 0, 1)
			if k == 0 {
				x = 0
			}
			y := hm.height_curve_map_f32(id, x)
			if y != x {
				cc_expect(&cc, false, "identity map_f32 not bit-exact")
				break
			}
		}
		cc_expect(&cc, hm.height_curve_map_f32(id, 0.37) == 0.37, "identity map_f32 exact 0.37")
		cc_expect(&cc, hm.height_curve_map_h16(id, 43210) == 43210, "identity map_h16 exact")
		cc_expect(&cc, hm.height_curve_map_f32(zero, 0.37) == 0.37, "zero-curve map_f32 exact")

		img8 := cc_make_image8(24, 16, 99)
		defer delete(img8.rgba)
		before8 := make([]u8, len(img8.rgba))
		defer delete(before8)
		copy(before8, img8.rgba)
		applied8 := hm.height_curve_apply_image(&img8, id)
		cc_expect(&cc, !applied8, "identity apply_image(8-bit) returns false")
		cc_expect(&cc, cc_slice_u8_equal(before8, img8.rgba), "identity leaves 8-bit bytes untouched")
		cc_expect(&cc, hm.height_curve_apply_image(&img8, zero) == false, "zero curve apply_image returns false")

		img16 := cc_make_image16(24, 16, 123)
		defer delete(img16.rgba)
		defer delete(img16.h16)
		before16 := make([]u8, len(img16.rgba))
		defer delete(before16)
		copy(before16, img16.rgba)
		beforeh := make([]u16, len(img16.h16))
		defer delete(beforeh)
		copy(beforeh, img16.h16)
		applied16 := hm.height_curve_apply_image(&img16, id)
		cc_expect(&cc, !applied16, "identity apply_image(h16) returns false")
		cc_expect(&cc, cc_slice_u8_equal(before16, img16.rgba), "identity leaves h16 rgba untouched")
		cc_expect(&cc, cc_slice_u16_equal(beforeh, img16.h16), "identity leaves h16 untouched")
	}

	// --- 2. monotone random-ish curves + endpoints ------------------------
	{
		st: u64 = 0x9E3779B97F4A7C15
		mono_curves := 0
		for ci in 0 ..< 200 {
			c := cc_random_curve(&st, ci)
			n := c.count
			ok_shape := n >= 3 && n <= 7 && c.xs[0] == 0 && c.xs[n - 1] == 1
			for i in 1 ..< n {
				if !(c.xs[i] > c.xs[i - 1]) || !(c.ys[i] >= c.ys[i - 1]) {
					ok_shape = false
				}
			}
			cc_expect(&cc, ok_shape, "random curve shape/order/monotone y")
			y0 := hm.height_curve_map_f32(c, 0)
			y1 := hm.height_curve_map_f32(c, 1)
			cc_expect(&cc, y0 == c.ys[0], "endpoint x=0 maps exactly to ys[0]")
			cc_expect(&cc, y1 == c.ys[n - 1], "endpoint x=1 maps exactly to ys[n-1]")
			prev := hm.height_curve_map_f32(c, 0)
			ok_mono := true
			for k in 1 ..= 512 {
				x := f32(k) / 512.0
				y := hm.height_curve_map_f32(c, x)
				if y < prev - 1e-5 || y < 0 || y > 1 {
					ok_mono = false
					break
				}
				prev = y
			}
			cc_expect(&cc, ok_mono, "random curve monotone on 512 f32 samples")
			if ok_mono && ok_shape {
				mono_curves += 1
			}
		}
		cc_expect(&cc, mono_curves == 200, "all 200 random curves monotone")

		// Non-monotone control y input is repaired by normalization.
		bad := hm.Height_Curve{count = 4, xs = {0, 0.2, 0.6, 1, 0, 0, 0}, ys = {0.5, 0.1, 0.9, 0.2, 0, 0, 0}}
		bn := hm.height_curve_normalized(bad)
		cc_expect(&cc, bn.ys[0] == 0.5 && bn.ys[1] == 0.5 && bn.ys[2] == 0.9 && bn.ys[3] == 0.9, "normalization clamps y non-decreasing")
		prev := f32(0)
		ok := true
		for k in 0 ..= 128 {
			y := hm.height_curve_map_f32(bn, f32(k) / 128.0)
			if y < prev - 1e-5 {
				ok = false
				break
			}
			prev = y
		}
		cc_expect(&cc, ok, "normalized non-monotone input evaluates monotone")

		// Full h16 LUT monotonicity on a non-trivial curve.
		c := hm.Height_Curve {
			count = 5,
			xs = {0, 0.2, 0.45, 0.75, 1, 0, 0},
			ys = {0.05, 0.1, 0.55, 0.6, 0.98, 0, 0},
		}
		cn := hm.height_curve_normalized(c)
		img := hm.ImageRGBA{width = 256, height = 256, pixel_bytes = 4, rgba = make([]u8, 65536 * 4), h16 = make([]u16, 65536)}
		defer delete(img.rgba)
		defer delete(img.h16)
		for i in 0 ..< 65536 {
			img.h16[i] = u16(i)
			g := u8((u32(i) * 255 + 32767) / 65535)
			o := i * 4
			img.rgba[o] = g
			img.rgba[o + 1] = g
			img.rgba[o + 2] = g
			img.rgba[o + 3] = 255
		}
		cc_expect(&cc, hm.height_curve_apply_image(&img, cn), "apply on 65536-value h16 grid")
		ok_lut := true
		non_8bit := 0
		for i in 0 ..< 65536 {
			if i > 0 && img.h16[i] < img.h16[i - 1] {
				ok_lut = false
				break
			}
			if i > 0 && img.h16[i] > img.h16[i - 1] {
				if int(img.h16[i]) % 257 != 0 || int(img.h16[i - 1]) % 257 != 0 {
					non_8bit += 1
				}
			}
		}
		cc_expect(&cc, ok_lut, "16-bit LUT is non-decreasing across all 65536 values")
		cc_expect(&cc, non_8bit > 1000, "16-bit LUT preserves sub-8-bit precision")
		cc_expect(&cc, img.h16[0] == u16(math.round(f64(hm.height_curve_map_f32(cn, 0)) * 65535.0)), "LUT h=0 matches curve endpoint")
		cc_expect(&cc, img.h16[65535] == u16(math.round(f64(hm.height_curve_map_f32(cn, 1)) * 65535.0)), "LUT h=65535 matches curve endpoint")
		sample_ok := true
		for k in 0 ..< 256 {
			h := u16(k * 257)
			want := hm.height_curve_map_h16(cn, h)
			if img.h16[h] != want {
				sample_ok = false
				break
			}
		}
		cc_expect(&cc, sample_ok, "LUT matches direct map_h16 on samples")
		// Display byte derived with paint_set_h's rounding.
		pair_ok := true
		for i in 0 ..< 65536 {
			want := u8((u32(img.h16[i]) * 255 + 32767) / 65535)
			o := i * 4
			if img.rgba[o] != want || img.rgba[o + 1] != want || img.rgba[o + 2] != want || img.rgba[o + 3] != 255 {
				pair_ok = false
				break
			}
		}
		cc_expect(&cc, pair_ok, "h16 display pair matches paint_set_h rounding and alpha kept")
	}

	// --- 3. control point helpers -----------------------------------------
	{
		c := hm.height_curve_default()
		added, ok := hm.height_curve_add_point(c, 0.375)
		cc_expect(&cc, ok && added.count == 6 && added.xs[2] == 0.375, "add_point inserts sorted at midpoint")
		cc_expect(&cc, added.ys[2] == hm.height_curve_map_f32(c, 0.375), "new point sits on the old curve")
		removed, ok2 := hm.height_curve_remove_point(added, 2)
		cc_expect(&cc, ok2 && removed.count == 5, "remove_point drops interior point")
		_, ok3 := hm.height_curve_remove_point(removed, 0)
		cc_expect(&cc, !ok3, "remove_point refuses endpoint")
		moved := hm.height_curve_set_point(c, 2, 0.6, 0.9)
		cc_expect(&cc, moved.xs[2] == 0.6 && moved.ys[2] == 0.75, "set_point clamps y to neighbour bound")
		ep := hm.height_curve_set_point(c, 0, 0.5, 0.3)
		cc_expect(&cc, ep.xs[0] == 0 && ep.ys[0] == 0.25, "endpoint x fixed; y clamped to next point")
		// Fill to max, then refuse another.
		cur := hm.height_curve_default()
		for k in 1 ..< 6 {
			cur, _ = hm.height_curve_add_point(cur, f32(k) / 7.0)
		}
		cc_expect(&cc, cur.count == hm.HEIGHT_CURVE_MAX_POINTS, "add_point reaches 7 points")
		_, okfull := hm.height_curve_add_point(cur, 0.5)
		cc_expect(&cc, !okfull, "add_point refuses beyond max")
	}

	// --- 4. Settings/preset JSON round-trip --------------------------------
	{
		c := hm.Height_Curve {
			count = 4,
			xs = {0, 0.3, 0.62, 1, 0, 0, 0},
			ys = {0.1, 0.25, 0.7, 0.9, 0, 0, 0},
		}
		cn := hm.height_curve_normalized(c)
		s := hm.Settings{version = hm.SETTINGS_VERSION, target_w = 123, height_curve = cn}
		data, err := json.marshal(s, {pretty = true, use_spaces = true}, context.temp_allocator)
		cc_expect(&cc, err == nil, "settings json marshal")
		js := string(data)
		cc_expect(&cc, strings.contains(js, "\"height_curve\""), "settings JSON carries height_curve field")
		var_s: hm.Settings
		uerr := json.unmarshal(data, &var_s)
		cc_expect(&cc, uerr == nil, "settings json unmarshal")
		cc_expect(&cc, cc_curve_equal(cn, hm.height_curve_normalized(var_s.height_curve)), "settings JSON curve round-trips exactly")

		old := `{"version":1,"target_w":64}`
		old_s: hm.Settings
		oerr := json.unmarshal(transmute([]u8)old, &old_s)
		cc_expect(&cc, oerr == nil && old_s.height_curve.count == 0, "old preset JSON lacks curve (zero count)")
		cc_expect(&cc, hm.height_curve_is_identity(old_s.height_curve), "absent curve loads as identity")

		// Real settings_save / settings_load file round-trip in a temp dir.
		dir := fmt.tprintf("/tmp/opencode/hm2bls_curvecheck_%d", os.get_pid())
		os.remove_all(dir)
		os.set_env(hm.PRESETS_DIR_ENV, dir)
		ok_dir := hm.settings_ensure_dir()
		cc_expect(&cc, ok_dir, "temp presets dir created")
		if ok_dir {
			full := hm.Settings {
				version = hm.SETTINGS_VERSION,
				hm_path = "hm.png",
				cm_path = "cm.png",
				cs_path = "cs.txt",
				out_path = "out.bls",
				target_w = 200,
				target_l = 180,
				max_z = 300,
				step = 1,
				bl_id = 999999,
				height_curve = cn,
			}
			cc_expect(&cc, hm.settings_save("curvecheck_rt", full), "preset save")
			loaded, lok := hm.settings_load("curvecheck_rt", context.temp_allocator)
			cc_expect(&cc, lok, "preset load")
			cc_expect(&cc, cc_curve_equal(cn, hm.height_curve_normalized(loaded.height_curve)), "preset file curve round-trips exactly")
			_ = hm.settings_delete("curvecheck_rt")
		}
		os.remove_all(dir)
	}

	// --- 5. apply_image determinism / 8-bit formula / h16 precision --------
	{
		st: u64 = 0xDEADBEEF
		// Non-trivial monotone curve from random helper.
		c := cc_random_curve(&st, 3)
		// Ensure it is not accidentally identity.
		if hm.height_curve_is_identity(c) {
			c = hm.height_curve_normalized(hm.Height_Curve{count = 4, xs = {0, 0.3, 0.7, 1, 0, 0, 0}, ys = {0.05, 0.2, 0.75, 0.95, 0, 0, 0}})
		}
		img8 := cc_make_image8(48, 32, 77)
		img8b := cc_make_image8(48, 32, 77)
		defer delete(img8.rgba)
		defer delete(img8b.rgba)
		orig8 := make([]u8, len(img8.rgba))
		defer delete(orig8)
		copy(orig8, img8.rgba)
		cc_expect(&cc, hm.height_curve_apply_image(&img8, c), "apply_image returns true for non-identity 8-bit")
		cc_expect(&cc, hm.height_curve_apply_image(&img8b, c), "apply_image returns true for second copy")
		cc_expect(&cc, cc_slice_u8_equal(img8.rgba, img8b.rgba), "8-bit apply deterministic")
		ok8 := true
		for i in 0 ..< 48 * 32 {
			o := i * 4
			want := u8(clamp(int(math.round(f64(hm.height_curve_map_f32(c, f32(orig8[o]) / 255.0)) * 255.0)), 0, 255))
			if img8.rgba[o] != want || img8.rgba[o + 1] != want || img8.rgba[o + 2] != want || img8.rgba[o + 3] != orig8[o + 3] {
				ok8 = false
				break
			}
		}
		cc_expect(&cc, ok8, "8-bit apply matches curve formula and preserves alpha")

		img16 := cc_make_image16(40, 30, 555)
		img16b := cc_make_image16(40, 30, 555)
		defer delete(img16.rgba)
		defer delete(img16.h16)
		defer delete(img16b.rgba)
		defer delete(img16b.h16)
		orig16 := make([]u8, len(img16.rgba))
		defer delete(orig16)
		copy(orig16, img16.rgba)
		origh := make([]u16, len(img16.h16))
		defer delete(origh)
		copy(origh, img16.h16)
		cc_expect(&cc, hm.height_curve_apply_image(&img16, c), "apply_image returns true for non-identity h16")
		cc_expect(&cc, hm.height_curve_apply_image(&img16b, c), "apply_image h16 second copy")
		cc_expect(&cc, cc_slice_u16_equal(img16.h16, img16b.h16) && cc_slice_u8_equal(img16.rgba, img16b.rgba), "h16 apply deterministic")
		ok16 := true
		for i in 0 ..< 40 * 30 {
			want_h := hm.height_curve_map_h16(c, origh[i])
			want_g := u8((u32(want_h) * 255 + 32767) / 65535)
			o := i * 4
			if img16.h16[i] != want_h || img16.rgba[o] != want_g || img16.rgba[o + 1] != want_g || img16.rgba[o + 2] != want_g || img16.rgba[o + 3] != orig16[o + 3] {
				ok16 = false
				break
			}
		}
		cc_expect(&cc, ok16, "h16 apply matches map_h16 pair and preserves alpha")
		// Determinism across reruns on the same input is already covered by
		// the twin compare; check the empty-image guard too.
		empty := hm.ImageRGBA{}
		cc_expect(&cc, !hm.height_curve_apply_image(&empty, c), "empty image refused")
	}

	if cc.fail > 0 {
		fmt.printf("curvecheck: FAIL (%d/%d checks failed)\n", cc.fail, cc.checks)
		return 1
	}
	fmt.printf(
		"curvecheck: ok (%d checks: identity exact no-op, endpoints + 200 monotone curves + 65536 h16 LUT monotone, point helpers, preset JSON round-trip, apply precision/determinism)\n",
		cc.checks,
	)
	return 0
}
