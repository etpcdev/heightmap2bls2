package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import hm "../utils"

// stampcheck: headless proofs for the P3 stamp library.
//
//   1. path override + name validation (HM2BLS_PRESETS_DIR/stamps);
//   2. capture -> save -> reload round-trips mask/height/h16/colour bytes
//      and metadata exactly, and saved file bytes are deterministic;
//   3. rename/delete/list behaviour (no clobber, bad names rejected);
//   4. paste math/bounds: exact cells, mask honoured (holes untouched),
//      edge clipping (right/bottom, negative left/top), off-grid refusal,
//      cross-map reuse on two different grids;
//   5. determinism + idempotence of paste, 8-bit/h16 pairing rules, colour
//      plane into a separate colour grid, missing-plane refusals.

sc_checks: int
sc_fails: int

sc_check :: proc(cond: bool, msg: string) {
	sc_checks += 1
	if cond {
		fmt.printf("ok: %s\n", msg)
	} else {
		fmt.printf("FAIL: %s\n", msg)
		sc_fails += 1
	}
}

sc_grid_free :: proc(img: ^hm.ImageRGBA) {
	if img.rgba != nil {
		delete(img.rgba)
		img.rgba = nil
	}
	if img.h16 != nil {
		delete(img.h16)
		img.h16 = nil
	}
}

sc_grid_clone :: proc(src: ^hm.ImageRGBA) -> hm.ImageRGBA {
	out := hm.ImageRGBA{width = src.width, height = src.height, pixel_bytes = 4}
	out.rgba = make([]u8, len(src.rgba))
	copy(out.rgba, src.rgba)
	if src.h16 != nil {
		out.h16 = make([]u16, len(src.h16))
		copy(out.h16, src.h16)
	}
	return out
}

sc_hash_u8s :: proc(xs: []u8) -> u64 {
	h: u64 = 1469598103934665603
	for b in xs {
		h = (h ~ u64(b)) * 1099511628211
	}
	return h
}

sc_hash_grid :: proc(img: ^hm.ImageRGBA) -> u64 {
	h := sc_hash_u8s(img.rgba)
	if img.h16 != nil {
		for v in img.h16 {
			h = (h ~ u64(v & 0xff)) * 1099511628211
			h = (h ~ u64(v >> 8)) * 1099511628211
		}
	}
	return h
}

sc_hash_stamp :: proc(st: ^hm.Stamp) -> u64 {
	h: u64 = 1469598103934665603
	for b in st.mask {
		h = (h ~ u64(b)) * 1099511628211
	}
	for b in st.height_rgba {
		h = (h ~ u64(b)) * 1099511628211
	}
	for v in st.height_h16 {
		h = (h ~ u64(v & 0xff)) * 1099511628211
		h = (h ~ u64(v >> 8)) * 1099511628211
	}
	for b in st.colour_rgba {
		h = (h ~ u64(b)) * 1099511628211
	}
	return h
}

sc_stamp_equal :: proc(a, b: ^hm.Stamp) -> bool {
	if a.name != b.name || a.width != b.width || a.height != b.height || a.mask_count != b.mask_count {
		return false
	}
	if a.has_height != b.has_height || a.has_h16 != b.has_h16 || a.has_colour != b.has_colour {
		return false
	}
	if a.colour_source != b.colour_source || a.origin_x != b.origin_x || a.origin_y != b.origin_y {
		return false
	}
	if len(a.mask) != len(b.mask) || len(a.height_rgba) != len(b.height_rgba) ||
		len(a.height_h16) != len(b.height_h16) || len(a.colour_rgba) != len(b.colour_rgba) {
		return false
	}
	for i in 0 ..< len(a.mask) {
		if a.mask[i] != b.mask[i] {
			return false
		}
	}
	for i in 0 ..< len(a.height_rgba) {
		if a.height_rgba[i] != b.height_rgba[i] {
			return false
		}
	}
	for i in 0 ..< len(a.height_h16) {
		if a.height_h16[i] != b.height_h16[i] {
			return false
		}
	}
	for i in 0 ..< len(a.colour_rgba) {
		if a.colour_rgba[i] != b.colour_rgba[i] {
			return false
		}
	}
	return true
}

// sc_height_grid builds a 16-bit-truth heightmap whose h16 values exercise
// full 16-bit bytes (not just high-byte*257) with the paired display copy.
sc_height_grid :: proc(w, h: int, seed: int) -> hm.ImageRGBA {
	img := hm.ImageRGBA{width = w, height = h, pixel_bytes = 4}
	img.rgba = make([]u8, w * h * 4)
	img.h16 = make([]u16, w * h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			i := y * w + x
			v := u16((x * 1319 + y * 7081 + seed * 9973 + (x * y) * 37) & 0xffff)
			// Keep at least some values well away from an 8-bit multiple so
			// h16 truth differs from R*257.
			img.h16[i] = v
			g := u8((u32(v) * 255 + 32767) / 65535)
			o := i * 4
			img.rgba[o] = g
			img.rgba[o+1] = g
			img.rgba[o+2] = g
			img.rgba[o+3] = 255
		}
	}
	return img
}

sc_height8_grid :: proc(w, h: int, seed: int) -> hm.ImageRGBA {
	img := hm.ImageRGBA{width = w, height = h, pixel_bytes = 4}
	img.rgba = make([]u8, w * h * 4)
	for y in 0 ..< h {
		for x in 0 ..< w {
			i := y * w + x
			v := u8((x * 17 + y * 31 + seed * 13) & 0xff)
			o := i * 4
			img.rgba[o] = v
			img.rgba[o+1] = v
			img.rgba[o+2] = v
			img.rgba[o+3] = 255
		}
	}
	return img
}

sc_colour_grid :: proc(w, h: int, seed: int) -> hm.ImageRGBA {
	img := hm.ImageRGBA{width = w, height = h, pixel_bytes = 4}
	img.rgba = make([]u8, w * h * 4)
	for y in 0 ..< h {
		for x in 0 ..< w {
			i := y * w + x
			o := i * 4
			img.rgba[o] = u8((x * 7 + y * 3 + seed * 11) & 0xff)
			img.rgba[o+1] = u8((x * 5 + y * 13 + seed * 17 + 40) & 0xff)
			img.rgba[o+2] = u8((x * 11 + y * 9 + seed * 23 + 90) & 0xff)
			img.rgba[o+3] = u8(210 + ((x + y + seed) % 3) * 15)
		}
	}
	return img
}

// sc_ellipse_mask makes an ellipse selection mask with a rectangular hole
// (so the bbox contains uncovered interior cells).
sc_make_mask :: proc(w, h, cx, cy, rx, ry: int) -> ([]u8, int, int, int, int) {
	mask := make([]u8, w * h)
	lo_x, lo_y := w, h
	hi_x, hi_y := -1, -1
	for y in 0 ..< h {
		for x in 0 ..< w {
			dx := f32(x - cx) / f32(rx)
			dy := f32(y - cy) / f32(ry)
			if dx * dx + dy * dy <= 1.0 {
				// hole: small rectangle around the centre
				if x >= cx - 2 && x <= cx + 1 && y >= cy - 2 && y <= cy + 1 {
					continue
				}
				mask[y * w + x] = 1
				if x < lo_x {
					lo_x = x
				}
				if x > hi_x {
					hi_x = x
				}
				if y < lo_y {
					lo_y = y
				}
				if y > hi_y {
					hi_y = y
				}
			}
		}
	}
	return mask, lo_x, lo_y, hi_x, hi_y
}

// sc_verify_paste_height checks every cell of dst against a reference-free
// expectation: covered stamp cells inside bounds must equal stamp bytes;
// everything else must equal `before`.
sc_verify_paste_height :: proc(
	dst, before: ^hm.ImageRGBA,
	st: ^hm.Stamp,
	ax, ay: int,
	written, clipped: int,
) -> (cells_ok: bool, counts_ok: bool) {
	sw, sh := st.width, st.height
	dw, dh := dst.width, dst.height
	want_written := 0
	want_clipped := 0
	cells_ok = true
	for sy in 0 ..< sh {
		for sx in 0 ..< sw {
			si := sy * sw + sx
			if st.mask[si] == 0 {
				continue
			}
			dx := ax + sx
			dy := ay + sy
			if dx < 0 || dy < 0 || dx >= dw || dy >= dh {
				want_clipped += 1
				continue
			}
			want_written += 1
			di := dy * dw + dx
			so := si * 4
			dof := di * 4
			for ch in 0 ..< 4 {
				if dst.rgba[dof+ch] != st.height_rgba[so+ch] {
					cells_ok = false
				}
			}
			if dst.h16 != nil {
				// stamp has h16 in these checks; target-has-h16-only case
				// is checked separately.
				if st.has_h16 {
					if dst.h16[di] != st.height_h16[si] {
						cells_ok = false
					}
				}
			}
		}
	}
	// Uncovered / outside cells must equal before exactly.
	for y in 0 ..< dh {
		for x in 0 ..< dw {
			sx := x - ax
			sy := y - ay
			covered := false
			if sx >= 0 && sy >= 0 && sx < sw && sy < sh {
				covered = st.mask[sy * sw + sx] != 0
			}
			if covered {
				continue
			}
			di := y * dw + x
			o := di * 4
			if dst.rgba[o] != before.rgba[o] || dst.rgba[o+1] != before.rgba[o+1] ||
				dst.rgba[o+2] != before.rgba[o+2] || dst.rgba[o+3] != before.rgba[o+3] {
				cells_ok = false
			}
			if dst.h16 != nil && before.h16 != nil && dst.h16[di] != before.h16[di] {
				cells_ok = false
			}
		}
	}
	counts_ok = want_written == written && want_clipped == clipped
	return
}

sc_verify_paste_colour :: proc(
	dst, before: ^hm.ImageRGBA,
	st: ^hm.Stamp,
	ax, ay: int,
	written, clipped: int,
) -> (cells_ok: bool, counts_ok: bool) {
	sw, sh := st.width, st.height
	dw, dh := dst.width, dst.height
	want_written := 0
	want_clipped := 0
	cells_ok = true
	for sy in 0 ..< sh {
		for sx in 0 ..< sw {
			si := sy * sw + sx
			if st.mask[si] == 0 {
				continue
			}
			dx := ax + sx
			dy := ay + sy
			if dx < 0 || dy < 0 || dx >= dw || dy >= dh {
				want_clipped += 1
				continue
			}
			want_written += 1
			di := dy * dw + dx
			so := si * 4
			dof := di * 4
			for ch in 0 ..< 4 {
				if dst.rgba[dof+ch] != st.colour_rgba[so+ch] {
					cells_ok = false
				}
			}
		}
	}
	for y in 0 ..< dh {
		for x in 0 ..< dw {
			sx := x - ax
			sy := y - ay
			covered := false
			if sx >= 0 && sy >= 0 && sx < sw && sy < sh {
				covered = st.mask[sy * sw + sx] != 0
			}
			if covered {
				continue
			}
			di := y * dw + x
			o := di * 4
			if dst.rgba[o] != before.rgba[o] || dst.rgba[o+1] != before.rgba[o+1] ||
				dst.rgba[o+2] != before.rgba[o+2] || dst.rgba[o+3] != before.rgba[o+3] {
				cells_ok = false
			}
		}
	}
	counts_ok = want_written == written && want_clipped == clipped
	return
}

run_stampcheck :: proc() -> int {
	fmt.println("stampcheck: P3 stamp library proofs")
	sc_checks = 0
	sc_fails = 0

	// --- 1. path override + name validation -------------------------------
	dir := fmt.tprintf("/tmp/opencode/hm2bls_stampcheck_%d", os.get_pid())
	os.remove_all(dir)
	os.set_env(hm.PRESETS_DIR_ENV, dir)
	want_stamps := fmt.tprintf("%s/stamps", dir)
	{
		got := hm.stamps_dir(context.temp_allocator)
		sc_check(got == want_stamps, "stamps_dir honours HM2BLS_PRESETS_DIR (<dir>/stamps)")
		p, ok := hm.stamp_path("valid name", context.temp_allocator)
		sc_check(ok && strings.has_prefix(p, want_stamps) && strings.has_suffix(p, "valid name.json"),
			"stamp_path resolves under the per-user stamps folder")
		_, bad1 := hm.stamp_path("")
		_, bad2 := hm.stamp_path("..")
		_, bad3 := hm.stamp_path("a/b")
		_, bad4 := hm.stamp_path("a\\b")
		_, bad5 := hm.stamp_path(strings.repeat("x", hm.STAMP_MAX_NAME + 1, context.temp_allocator))
		_, bad6 := hm.stamp_path("bad:name")
		sc_check(!bad1 && !bad2 && !bad3 && !bad4 && !bad5 && !bad6, "stamp_path rejects empty/traversal/separator/overlong/bad names")
		sc_check(hm.stamp_name_ok("my stamp_2") && !hm.stamp_name_ok("nope!"), "stamp_name_ok alphabet")
	}

	// --- 2. capture / save / load round-trip + deterministic file ---------
	src_w, src_h := 48, 36
	src_h16 := sc_height_grid(src_w, src_h, 7)
	src_col := sc_colour_grid(src_w, src_h, 9)
	mask, bx0, by0, bx1, by1 := sc_make_mask(src_w, src_h, 24, 18, 16, 11)
	stamp_a, cap_ok := hm.stamp_capture(
		"roundtrip", bx0, by0, bx1, by1,
		mask, src_w, src_h,
		&src_h16, &src_col, 1,
	)
	sc_check(cap_ok, "capture from height+colour selection succeeds")
	w := bx1 - bx0 + 1
	h := by1 - by0 + 1
	sc_check(stamp_a.width == w && stamp_a.height == h, "capture dimensions match selection bbox")
	sc_check(stamp_a.has_height && stamp_a.has_h16 && stamp_a.has_colour, "capture stores height + h16 + colour planes")
	sc_check(stamp_a.colour_source == 1 && stamp_a.origin_x == bx0 && stamp_a.origin_y == by0, "capture metadata (source + origin)")
	{
		want_count := 0
		exact := true
		zero_outside := true
		for sy in 0 ..< h {
			for sx in 0 ..< w {
				gx := bx0 + sx
				gy := by0 + sy
				mi := gy * src_w + gx
				si := sy * w + sx
				if mask[mi] == 0 {
					if stamp_a.mask[si] != 0 || stamp_a.height_rgba[si*4] != 0 ||
						stamp_a.height_h16[si] != 0 || stamp_a.colour_rgba[si*4] != 0 {
						zero_outside = false
					}
					continue
				}
				want_count += 1
				if stamp_a.mask[si] != 1 {
					exact = false
				}
				so := mi * 4
				dof := si * 4
				for ch in 0 ..< 4 {
					if stamp_a.height_rgba[dof+ch] != src_h16.rgba[so+ch] ||
						stamp_a.colour_rgba[dof+ch] != src_col.rgba[so+ch] {
						exact = false
					}
				}
				if stamp_a.height_h16[si] != src_h16.h16[mi] {
					exact = false
				}
			}
		}
		sc_check(stamp_a.mask_count == want_count && want_count > 0, "capture mask_count matches covered cells")
		sc_check(exact, "capture copies exact height/h16/colour bytes for covered cells")
		sc_check(zero_outside, "capture zeroes uncovered cells (deterministic files)")
	}
	path, _ := hm.stamp_path("roundtrip", context.temp_allocator)
	sc_check(hm.stamp_save(&stamp_a), "stamp_save writes roundtrip.json")
	sc_check(os.exists(path), "stamp file exists under <presets>/stamps")
	data1, rerr1 := os.read_entire_file(path, context.temp_allocator)
	sc_check(rerr1 == nil, "stamp file readable")
	sc_check(hm.stamp_save(&stamp_a), "stamp_save repeat succeeds")
	data2, rerr2 := os.read_entire_file(path, context.temp_allocator)
	sc_check(rerr2 == nil && strings.compare(string(data1), string(data2)) == 0, "saved stamp JSON bytes are deterministic")
	stamp_rt, load_ok := hm.stamp_load("roundtrip")
	sc_check(load_ok, "stamp_load reads roundtrip.json")
	sc_check(sc_stamp_equal(&stamp_a, &stamp_rt), "save -> reload round-trips every stamp field/buffer exactly")
	names := hm.stamp_list(context.temp_allocator)
	found_name := false
	for n in names {
		if n == "roundtrip" {
			found_name = true
		}
	}
	sc_check(found_name, "stamp_list includes the saved stamp")

	// height-only capture (8-bit, no colour) with colour_source 0
	h8 := sc_height8_grid(20, 16, 3)
	mask8 := make([]u8, 20 * 16)
	for i in 0 ..< len(mask8) {
		mask8[i] = 1
	}
	stamp_h8, h8_ok := hm.stamp_capture("h8only", 2, 1, 12, 9, mask8, 20, 16, &h8, nil, 0)
	sc_check(h8_ok && stamp_h8.has_height && !stamp_h8.has_h16 && !stamp_h8.has_colour,
		"8-bit height-only capture has no h16/colour")
	saved_h8 := hm.stamp_save(&stamp_h8)
	stamp_h8rt, h8rt_ok := hm.stamp_load("h8only")
	sc_check(saved_h8 && h8rt_ok && sc_stamp_equal(&stamp_h8, &stamp_h8rt),
		"8-bit stamp saves/loads round-trip exact")
	if h8rt_ok {
		hm.stamp_free(&stamp_h8rt)
	}

	// --- 3. rename / delete / corrupt files --------------------------------
	{
		st_tmp, ok_tmp := hm.stamp_capture("temp stamp", 2, 1, 12, 9, mask8, 20, 16, &h8, nil, 0)
		sc_check(ok_tmp && hm.stamp_save(&st_tmp), "temp stamp saved for rename/delete tests")
		sc_check(!hm.stamp_rename("temp stamp", "roundtrip"), "rename refuses to clobber an existing stamp")
		rt_again, rt_ok := hm.stamp_load("roundtrip")
		sc_check(rt_ok && sc_stamp_equal(&stamp_a, &rt_again), "refused rename leaves target untouched")
		hm.stamp_free(&rt_again)
		sc_check(hm.stamp_rename("temp stamp", "temp renamed"), "rename moves the stamp")
		old_path, _ := hm.stamp_path("temp stamp", context.temp_allocator)
		sc_check(!os.exists(old_path), "rename removes the old file")
		st_ren, ren_ok := hm.stamp_load("temp renamed")
		sc_check(ren_ok && st_ren.name == "temp renamed", "renamed stamp loads under new name (metadata updated)")
		sc_check(ren_ok && sc_hash_stamp(&st_ren) == sc_hash_stamp(&st_tmp), "rename preserves all stamp bytes")
		hm.stamp_free(&st_ren)
		sc_check(hm.stamp_delete("temp renamed"), "delete removes the stamp")
		sc_check(!hm.stamp_delete("temp renamed"), "deleting a missing stamp reports false")
		sc_check(!hm.stamp_rename("temp stamp", "bad/name"), "rename rejects invalid new name")
		bad_path, _ := hm.stamp_path("broken", context.temp_allocator)
		_ = os.write_entire_file(bad_path, transmute([]u8)string("{not json"))
		_, broken_ok := hm.stamp_load("broken")
		sc_check(!broken_ok, "corrupt stamp file fails to load cleanly")
		_ = hm.stamp_delete("broken")
		hm.stamp_free(&st_tmp)
	}

	// --- 4. paste math / bounds / cross-map reuse / determinism ------------
	// Reuse the stamp loaded fresh from disk (proves persistence -> paste).
	{
		st := &stamp_rt
		// Map 1: larger map, fully inside anchor.
		map1 := sc_height_grid(64, 48, 21)
		before1 := sc_grid_clone(&map1)
		anchor_x, anchor_y := 10, 8
		res1, pst1 := hm.stamp_paste_height(&map1, st, anchor_x, anchor_y)
		sc_check(pst1 == .Ok, "height paste inside bounds returns Ok")
		sc_check(res1.covered == st.mask_count && res1.written == st.mask_count && res1.clipped == 0,
			"inside-bounds paste writes every covered cell")
		ok_cells, ok_counts := sc_verify_paste_height(&map1, &before1, st, anchor_x, anchor_y, res1.written, res1.clipped)
		sc_check(ok_cells, "paste height exact on covered cells; mask holes and outside untouched")
		sc_check(ok_counts, "paste result counts match covered/written/clipped")
		// Determinism across two independent clones.
		m1a := sc_grid_clone(&before1)
		m1b := sc_grid_clone(&before1)
		defer sc_grid_free(&m1a)
		defer sc_grid_free(&m1b)
		ra, sa := hm.stamp_paste_height(&m1a, st, anchor_x, anchor_y)
		rb, sb := hm.stamp_paste_height(&m1b, st, anchor_x, anchor_y)
		sc_check(sa == .Ok && sb == .Ok && ra.written == rb.written && ra.clipped == rb.clipped &&
			sc_hash_grid(&m1a) == sc_hash_grid(&m1b), "paste is deterministic on identical maps")
		// Idempotence: second paste changes nothing.
		res_again, pst_again := hm.stamp_paste_height(&m1a, st, anchor_x, anchor_y)
		sc_check(pst_again == .Ok && res_again.changed == 0 &&
			sc_hash_grid(&m1a) == sc_hash_grid(&map1), "re-pasting the same stamp is idempotent")

		// Map 2: different dimensions + different content (reuse across maps),
		// edge clipping bottom/right.
		map2 := sc_height_grid(40, 30, 55)
		before2 := sc_grid_clone(&map2)
		ax2, ay2 := 25, 18
		res2, pst2 := hm.stamp_paste_height(&map2, st, ax2, ay2)
		sc_check(pst2 == .Ok, "height paste clipped at right/bottom edge returns Ok")
		sc_check(res2.covered == st.mask_count && res2.written > 0 && res2.written < st.mask_count &&
			res2.clipped == st.mask_count - res2.written, "edge paste clips covered cells sanely")
		ok_cells2, ok_counts2 := sc_verify_paste_height(&map2, &before2, st, ax2, ay2, res2.written, res2.clipped)
		sc_check(ok_cells2, "edge-clipped paste writes exact covered in-bounds cells only")
		sc_check(ok_counts2, "edge-clipped paste counts add up")

		// Negative anchor clips left/top on a fresh copy of the base map.
		map2b := sc_grid_clone(&before2)
		defer sc_grid_free(&map2b)
		res3, pst3 := hm.stamp_paste_height(&map2b, st, -5, -4)
		sc_check(pst3 == .Ok && res3.written > 0 && res3.written < st.mask_count &&
			res3.clipped == st.mask_count - res3.written, "negative anchor clips left/top")
		ok_cells3, ok_counts3 := sc_verify_paste_height(&map2b, &before2, st, -5, -4, res3.written, res3.clipped)
		sc_check(ok_cells3 && ok_counts3, "negative-anchor paste exact and bounded")

		// Completely off-grid refuses and leaves the map untouched.
		h_off := sc_hash_grid(&map2)
		res_off, pst_off := hm.stamp_paste_height(&map2, st, map2.width + 5, 0)
		sc_check(pst_off == .Off_Grid && res_off.written == 0 && res_off.clipped == st.mask_count,
			"off-grid anchor returns Off_Grid")
		sc_check(sc_hash_grid(&map2) == h_off, "off-grid paste leaves destination untouched")
		res_off2, pst_off2 := hm.stamp_paste_height(&map2, st, 0, -st.height)
		sc_check(pst_off2 == .Off_Grid && res_off2.written == 0, "off-grid above map returns Off_Grid")

		// --- colour paste (same stamp, separate colour grids) -------------
		col1 := sc_colour_grid(64, 48, 33)
		col_before1 := sc_grid_clone(&col1)
		res_c1, pst_c1 := hm.stamp_paste_colour(&col1, st, 12, 9)
		sc_check(pst_c1 == .Ok && res_c1.written == st.mask_count && res_c1.clipped == 0, "colour paste inside bounds")
		ok_cc1, ok_ck1 := sc_verify_paste_colour(&col1, &col_before1, st, 12, 9, res_c1.written, res_c1.clipped)
		sc_check(ok_cc1 && ok_ck1, "colour paste exact incl alpha; mask holes untouched")
		col2 := sc_colour_grid(44, 34, 77)
		col_before2 := sc_grid_clone(&col2)
		res_c2, pst_c2 := hm.stamp_paste_colour(&col2, st, 30, 22)
		sc_check(pst_c2 == .Ok && res_c2.written > 0 && res_c2.written < st.mask_count &&
			res_c2.clipped == st.mask_count - res_c2.written, "colour paste edge clipping")
		ok_cc2, ok_ck2 := sc_verify_paste_colour(&col2, &col_before2, st, 30, 22, res_c2.written, res_c2.clipped)
		sc_check(ok_cc2 && ok_ck2, "edge-clipped colour paste exact")
		cc_a := sc_grid_clone(&col_before1)
		cc_b := sc_grid_clone(&col_before1)
		defer sc_grid_free(&cc_a)
		defer sc_grid_free(&cc_b)
		hm.stamp_paste_colour(&cc_a, st, 12, 9)
		hm.stamp_paste_colour(&cc_b, st, 12, 9)
		sc_check(sc_hash_grid(&cc_a) == sc_hash_grid(&cc_b), "colour paste deterministic")
		res_c_again, _ := hm.stamp_paste_colour(&cc_a, st, 12, 9)
		sc_check(res_c_again.changed == 0 && sc_hash_grid(&cc_a) == sc_hash_grid(&col1), "colour paste idempotent")

		// --- missing plane refusals ---------------------------------------
		_, pst_nocol := hm.stamp_paste_colour(&col2, &stamp_h8, 1, 1)
		sc_check(pst_nocol == .No_Plane, "height-only stamp refuses colour paste (No_Plane)")
		col_small := sc_colour_grid(20, 16, 5)
		defer sc_grid_free(&col_small)
		col_only, co_ok := hm.stamp_capture("colonly", 1, 1, 10, 8, mask8, 20, 16, nil, &col_small, 0)
		sc_check(co_ok && col_only.has_colour && !col_only.has_height, "colour-only capture stores no height plane")
		if co_ok {
			defer hm.stamp_free(&col_only)
			_, pst_noh := hm.stamp_paste_height(&map2, &col_only, 1, 1)
			sc_check(pst_noh == .No_Plane, "colour-only stamp refuses height paste (No_Plane)")
		}

		// --- 8-bit / h16 pairing rules ------------------------------------
		// h16 stamp -> 8-bit target: exact 8-bit display bytes, h16 stays nil.
		t8 := sc_height8_grid(64, 48, 3)
		before_t8 := sc_grid_clone(&t8)
		res_t8, pst_t8 := hm.stamp_paste_height(&t8, st, 4, 4)
		ok_t8, _ := sc_verify_paste_height(&t8, &before_t8, st, 4, 4, res_t8.written, res_t8.clipped)
		sc_check(pst_t8 == .Ok && ok_t8 && t8.h16 == nil, "h16 stamp -> 8-bit map keeps exact 8-bit display bytes and no h16")
		sc_grid_free(&before_t8)
		// 8-bit stamp -> h16 target: rgba exact + h16 = R*257.
		t16 := sc_height_grid(32, 24, 6)
		before_t16 := sc_grid_clone(&t16)
		res_t16, pst_t16 := hm.stamp_paste_height(&t16, &stamp_h8, 3, 2)
		pair_ok := pst_t16 == .Ok
		if pair_ok {
			for sy in 0 ..< stamp_h8.height {
				for sx in 0 ..< stamp_h8.width {
					si := sy * stamp_h8.width + sx
					if stamp_h8.mask[si] == 0 {
						continue
					}
					dx := 3 + sx
					dy := 2 + sy
					if dx < 0 || dy < 0 || dx >= t16.width || dy >= t16.height {
						continue
					}
					di := dy * t16.width + dx
					so := si * 4
					dof := di * 4
					if t16.rgba[dof] != stamp_h8.height_rgba[so] ||
						t16.h16[di] != u16(stamp_h8.height_rgba[so]) * 257 {
						pair_ok = false
					}
				}
			}
		}
		sc_check(pair_ok && res_t16.written > 0, "8-bit stamp -> h16 map pairs h16 = R*257")
		// untouched cells kept their original rgba + h16 (anchor 3,2 -> (0,0) is outside)
		sc_check(t16.h16[0] == before_t16.h16[0] && t16.rgba[0] == before_t16.rgba[0],
			"8-bit stamp -> h16 map leaves untouched cells intact")
		sc_grid_free(&before_t16)
		sc_grid_free(&t8)
		sc_grid_free(&t16)

		// clean up the local grids
		sc_grid_free(&map1)
		sc_grid_free(&before1)
		sc_grid_free(&map2)
		sc_grid_free(&before2)
		sc_grid_free(&col1)
		sc_grid_free(&col_before1)
		sc_grid_free(&col2)
		sc_grid_free(&col_before2)
	}

	hm.stamp_free(&stamp_a)
	hm.stamp_free(&stamp_rt)
	hm.stamp_free(&stamp_h8)
	sc_grid_free(&src_h16)
	sc_grid_free(&src_col)
	sc_grid_free(&h8)
	delete(mask)
	delete(mask8)
	os.remove_all(dir)

	fmt.printf("stampcheck: %d checks, %d failures\n", sc_checks, sc_fails)
	return 0 if sc_fails == 0 else 1
}
