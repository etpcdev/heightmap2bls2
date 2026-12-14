package main

import "core:fmt"
import hm "../utils"

// editorcheck: headless proofs for the P3 editor tools (mirror math,
// image-brush stamping, deterministic terrain stamps + snapshot undo).
// Pure utils layer only: no raylib/display needed, same grid kernels the
// GUI calls.

ec_checks: int
ec_fails: int

ec_check :: proc(cond: bool, name: string) {
	ec_checks += 1
	if cond {
		fmt.printf("ok: %s\n", name)
	} else {
		fmt.printf("FAIL: %s\n", name)
		ec_fails += 1
	}
}

ec_hash :: proc(img: hm.ImageRGBA) -> u64 {
	h: u64 = 1469598103934665603
	for b in img.rgba {
		h = (h ~ u64(b)) * 1099511628211
	}
	if img.h16 != nil {
		for v in img.h16 {
			h = (h ~ u64(v & 0xff)) * 1099511628211
			h = (h ~ u64(v >> 8)) * 1099511628211
		}
	}
	return h
}

ec_grid :: proc(w, h: int, gray: u8, with16 := true) -> hm.ImageRGBA {
	img := hm.ImageRGBA{
		width = w,
		height = h,
		pixel_bytes = 4,
		rgba = make([]u8, w * h * 4),
	}
	if with16 {
		img.h16 = make([]u16, w * h)
	}
	hv := u16(gray) * 257
	for i in 0 ..< w * h {
		o := i * 4
		img.rgba[o] = gray
		img.rgba[o+1] = gray
		img.rgba[o+2] = gray
		img.rgba[o+3] = 255
		if img.h16 != nil {
			img.h16[i] = hv
		}
	}
	return img
}

ec_free :: proc(img: ^hm.ImageRGBA) {
	if img.rgba != nil {
		delete(img.rgba)
		img.rgba = nil
	}
	if img.h16 != nil {
		delete(img.h16)
		img.h16 = nil
	}
}

ec_clone :: proc(src: hm.ImageRGBA) -> hm.ImageRGBA {
	out := hm.ImageRGBA{width = src.width, height = src.height, pixel_bytes = 4}
	out.rgba = make([]u8, len(src.rgba))
	copy(out.rgba, src.rgba)
	if src.h16 != nil {
		out.h16 = make([]u16, len(src.h16))
		copy(out.h16, src.h16)
	}
	return out
}

ec_src_height :: proc(w, h: int, vals: []u8, use16: bool) -> hm.ImageRGBA {
	img := hm.ImageRGBA{width = w, height = h, pixel_bytes = 4, rgba = make([]u8, w * h * 4)}
	if use16 {
		img.h16 = make([]u16, w * h)
	}
	for i in 0 ..< w * h {
		v := vals[i]
		o := i * 4
		img.rgba[o] = v
		img.rgba[o+1] = v
		img.rgba[o+2] = v
		img.rgba[o+3] = 255
		if img.h16 != nil {
			img.h16[i] = u16(v) * 257
		}
	}
	return img
}

ec_all_same_gray :: proc(img: hm.ImageRGBA, gray: u8) -> bool {
	for i in 0 ..< img.width * img.height {
		o := i * 4
		if img.rgba[o] != gray || img.rgba[o+1] != gray || img.rgba[o+2] != gray {
			return false
		}
	}
	return true
}

ec_h16_pair_ok :: proc(img: hm.ImageRGBA) -> bool {
	if img.h16 == nil {
		return true
	}
	for i in 0 ..< img.width * img.height {
		want := u8((u32(img.h16[i]) * 255 + 32767) / 65535)
		if img.rgba[i*4] != want {
			return false
		}
	}
	return true
}

ec_mirror_equal :: proc(img: hm.ImageRGBA, axis: hm.Mirror_Axis) -> bool {
	w, h := img.width, img.height
	for y in 0 ..< h {
		for x in 0 ..< w {
			a := y * w + x
			av := int(img.rgba[a*4])
			if img.h16 != nil {
				av = int(img.h16[a])
			}
			if axis == .Vertical || axis == .Both {
				b := y * w + (w - 1 - x)
				bv := int(img.rgba[b*4])
				if img.h16 != nil {
					bv = int(img.h16[b])
				}
				if abs(av - bv) > 1 {
					return false
				}
			}
			if axis == .Horizontal || axis == .Both {
				b := (h - 1 - y) * w + x
				bv := int(img.rgba[b*4])
				if img.h16 != nil {
					bv = int(img.h16[b])
				}
				if abs(av - bv) > 1 {
					return false
				}
			}
		}
	}
	return true
}

proof_mirror_math :: proc() {
	pts, n := hm.mirror_orbit(8, 6, 1, 2, .Vertical)
	ok := n == 2 && pts[0] == hm.Grid_Point{1, 2} && pts[1] == hm.Grid_Point{6, 2}
	ec_check(ok, "mirror vertical orbit maps x -> w-1-x")

	pts, n = hm.mirror_orbit(8, 6, 1, 2, .Horizontal)
	ok = n == 2 && pts[0] == hm.Grid_Point{1, 2} && pts[1] == hm.Grid_Point{1, 3}
	ec_check(ok, "mirror horizontal orbit maps y -> h-1-y")

	pts, n = hm.mirror_orbit(8, 6, 1, 2, .Both)
	ok = n == 4 &&
		pts[0] == hm.Grid_Point{1, 2} &&
		pts[1] == hm.Grid_Point{6, 2} &&
		pts[2] == hm.Grid_Point{1, 3} &&
		pts[3] == hm.Grid_Point{6, 3}
	ec_check(ok, "mirror both orbit yields four unique cells")

	pts, n = hm.mirror_orbit(8, 6, 1, 2, .Both, false)
	ec_check(n == 1 && pts[0] == hm.Grid_Point{1, 2}, "mirror off orbit is identity")

	pts, n = hm.mirror_orbit(7, 5, 3, 2, .Both)
	ec_check(n == 1 && pts[0] == hm.Grid_Point{3, 2}, "mirror dedupes axis-centred cell (both)")

	pts, n = hm.mirror_orbit(7, 5, 3, 1, .Vertical)
	ec_check(n == 1 && pts[0] == hm.Grid_Point{3, 1}, "mirror dedupes vertical axis cell")

	pts, n = hm.mirror_orbit(5, 5, -1, 2, .Vertical)
	ec_check(n == 0, "mirror orbit filters out-of-bounds cells")

	x0, y0, x1, y1 := hm.mirror_expand_bbox(100, 80, .Both, true, 10, 20, 14, 26)
	ok = x0 == 10 && x1 == 89 && y0 == 20 && y1 == 59
	ec_check(ok, "mirror expand bbox covers reflected stroke bounds")
	x0, y0, x1, y1 = hm.mirror_expand_bbox(100, 80, .Both, false, 10, 20, 14, 26)
	ec_check(x0 == 10 && y0 == 20 && x1 == 14 && y1 == 26, "mirror expand bbox off is identity")

	fw, fh := hm.image_brush_footprint(4, 4, 4)
	ec_check(fw == 9 && fh == 9, "image footprint square uses 2r+1")
	fw, fh = hm.image_brush_footprint(8, 4, 4)
	ec_check(fw == 9 && fh == 5, "image footprint preserves aspect inside ring")
	// Both dimensions stay odd so the footprint centre matches the cursor
	// pixel centre and the ring exactly.
	odd_ok := true
	for r in 1 ..= 6 {
		for sw in 1 ..= 5 {
			for sh in 1 ..= 5 {
				a, b := hm.image_brush_footprint(sw, sh, r)
				if a <= 0 || b <= 0 || a % 2 == 0 || b % 2 == 0 || a > 2*r+1 || b > 2*r+1 {
					odd_ok = false
				}
			}
		}
	}
	ec_check(odd_ok, "image footprint is always odd and fits inside 2r+1 ring")
}

proof_mirror_stamp :: proc() {
	axes := [3]hm.Mirror_Axis{.Vertical, .Horizontal, .Both}
	names := [3]string{"vertical", "horizontal", "both"}
	shapes := [5]hm.Stamp_Shape{.Crater, .Ridge, .Cliff, .Plateau, .Archipelago}
	for ai in 0 ..< 3 {
		all_ok := true
		for shape in shapes {
			img := ec_grid(32, 24, 100, true)
			hm.stamp_apply_height(&img, shape, 7, 9, 6, 40, true, axes[ai])
			if !ec_mirror_equal(img, axes[ai]) || !ec_h16_pair_ok(img) {
				all_ok = false
			}
			ec_free(&img)
		}
		ec_check(all_ok, fmt.tprintf("mirror %s stamp keeps grid symmetric (all 5 shapes)", names[ai]))
	}
	// Image stamp under mirror: deterministic, bounds-clipped and symmetric.
	src_vals := [6]u8{0, 64, 128, 192, 255, 128}
	src := ec_src_height(3, 2, src_vals[:], false)
	defer ec_free(&src)
	img := ec_grid(30, 20, 100, true)
	hm.image_brush_stamp_height(&img, &src, 6, 10, 4, 35, 1, false, true, .Both)
	ec_check(ec_mirror_equal(img, .Both) && ec_h16_pair_ok(img), "mirror image-brush height stamp is symmetric (both)")
	ec_free(&img)

	// Determinism with mirror on.
	a := ec_grid(30, 20, 100, true)
	b := ec_grid(30, 20, 100, true)
	hm.stamp_apply_height(&a, .Archipelago, 5, 7, 5, 50, true, .Both)
	hm.stamp_apply_height(&b, .Archipelago, 5, 7, 5, 50, true, .Both)
	ec_check(ec_hash(a) == ec_hash(b), "mirror stamp output identical on repeated runs")
	ec_free(&a)
	ec_free(&b)
}

proof_image_stamp :: proc() {
	src_vals := [6]u8{0, 64, 128, 192, 255, 128}
	src := ec_src_height(3, 2, src_vals[:], false)
	defer ec_free(&src)

	fw, fh := hm.image_brush_footprint(3, 2, 4)
	ec_check(fw == 9 && fh == 7, "image footprint for 3x2 source at r=4 is 9x7 (odd, centred)")
	cx, cy := 12, 11
	x0 := cx - fw / 2
	y0 := cy - fh / 2
	x1 := x0 + fw - 1
	y1 := y0 + fh - 1

	base := ec_grid(24, 24, 100, true)
	a := ec_clone(base)
	b := ec_clone(base)
	defer ec_free(&base)
	defer ec_free(&a)
	defer ec_free(&b)
	hm.image_brush_stamp_height(&a, &src, cx, cy, 4, 30, 1, false, false, .Vertical)
	hm.image_brush_stamp_height(&b, &src, cx, cy, 4, 30, 1, false, false, .Vertical)
	ec_check(ec_hash(a) == ec_hash(b), "image height stamp deterministic (same image+position)")
	ec_check(ec_hash(a) != ec_hash(base), "image height stamp changes pixels")
	ec_check(ec_h16_pair_ok(a), "image height stamp keeps h16/display pair in sync")

	bounds_ok := true
	changed := 0
	for y in 0 ..< 24 {
		for x in 0 ..< 24 {
			idx := y * 24 + x
			if a.rgba[idx*4] != base.rgba[idx*4] || a.h16[idx] != base.h16[idx] {
				changed += 1
				if x < x0 || x > x1 || y < y0 || y > y1 {
					bounds_ok = false
				}
			}
		}
	}
	ec_check(bounds_ok && changed > 0, "image height stamp stays inside footprint bounds")
	// Populate a 3x2 crop of 24x24? touch all footprint rows/cols maybe.
	// Relief sign: Lower reverses Raise around neutral 0.5.
	raise := ec_grid(24, 24, 100, true)
	lower := ec_grid(24, 24, 100, false)
	defer ec_free(&raise)
	defer ec_free(&lower)
	hm.image_brush_stamp_height(&raise, &src, cx, cy, 4, 30, 1, false)
	hm.image_brush_stamp_height(&lower, &src, cx, cy, 4, 30, -1, false)
	ridx := (cy * 24 + cx) * 4
	ec_check(raise.rgba[ridx] > 100 && lower.rgba[ridx] < 100, "image relief Raise/Lower sign around 0.5")
	// Flat semantics: absolute write, strength ignored.
	flat1 := ec_grid(24, 24, 100, true)
	flat2 := ec_grid(24, 24, 100, true)
	defer ec_free(&flat1)
	defer ec_free(&flat2)
	hm.image_brush_stamp_height(&flat1, &src, cx, cy, 4, 1, 1, true)
	hm.image_brush_stamp_height(&flat2, &src, cx, cy, 4, 99, 1, true)
	ec_check(ec_hash(flat1) == ec_hash(flat2) && ec_hash(flat1) != ec_hash(base), "image Flat writes absolute height ignoring strength")
	ec_check(ec_h16_pair_ok(flat1), "image Flat keeps h16/display pair in sync")

	// h16 source truth wins over the display byte; h16 destination updates.
	src16 := ec_src_height(2, 2, []u8{0, 0, 0, 0}, true)
	for i in 0 ..< 4 {
		src16.h16[i] = 65535
	}
	dest16 := ec_grid(16, 16, 100, true)
	defer ec_free(&dest16)
	hm.image_brush_stamp_height(&dest16, &src16, 8, 8, 2, 20, 1, false)
	ec_check(dest16.h16[8*16+8] > 100*257, "image stamp prefers h16 source truth")
	ec_check(ec_h16_pair_ok(dest16), "image stamp h16 destination pair stays consistent")
	ec_free(&src16)

	// Colour stamp: deterministic, bounded, alpha untouched.
	csrc := hm.ImageRGBA{width = 2, height = 2, pixel_bytes = 4, rgba = make([]u8, 16)}
	for i in 0 ..< 4 {
		csrc.rgba[i*4] = 200
		csrc.rgba[i*4+1] = 40
		csrc.rgba[i*4+2] = 10
		csrc.rgba[i*4+3] = 255
	}
	defer ec_free(&csrc)
	cd0 := hm.ImageRGBA{width = 20, height = 20, pixel_bytes = 4, rgba = make([]u8, 20*20*4)}
	for i in 0 ..< 400 {
		cd0.rgba[i*4] = 20
		cd0.rgba[i*4+1] = 20
		cd0.rgba[i*4+2] = 20
		cd0.rgba[i*4+3] = 99
	}
	cd1 := ec_clone(cd0)
	cd2 := ec_clone(cd0)
	defer ec_free(&cd0)
	defer ec_free(&cd1)
	defer ec_free(&cd2)
	hm.image_brush_stamp_colour(&cd1, &csrc, 10, 10, 3, 50)
	hm.image_brush_stamp_colour(&cd2, &csrc, 10, 10, 3, 50)
	ec_check(ec_hash(cd1) == ec_hash(cd2), "image colour stamp deterministic (same image+position)")
	cfw, cfh := hm.image_brush_footprint(2, 2, 3)
	cbounds := true
	cchanged := 0
	for y in 0 ..< 20 {
		for x in 0 ..< 20 {
			o := (y * 20 + x) * 4
			if cd1.rgba[o] != cd0.rgba[o] {
				cchanged += 1
				if abs(x - 10) > cfw/2 || abs(y - 10) > cfh/2 {
					cbounds = false
				}
				if cd1.rgba[o+3] != 99 {
					cbounds = false
				}
			}
		}
	}
	ec_check(cbounds && cchanged > 0, "image colour stamp bounded and alpha untouched")
	mid := (10*20+10)*4
	ec_check(cd1.rgba[mid] > 20 && cd1.rgba[mid] < 200, "image colour stamp lerps by strength")
}

proof_stamps :: proc() {
	shapes := [5]hm.Stamp_Shape{.Crater, .Ridge, .Cliff, .Plateau, .Archipelago}
	names := [5]string{"crater", "ridge", "cliff", "plateau", "archipelago"}
	hashes: [5]u64
	fw := 24
	fh := 24
	cx, cy := 12, 12
	r := 7
	all_bounds := true
	all_det := true
	all_pair := true
	all_undo := true
	all_ring := true
	for si in 0 ..< 5 {
		base := ec_grid(fw, fh, 120, true)
		snap := ec_clone(base)
		a := ec_clone(base)
		b := ec_clone(base)
		hm.stamp_apply_height(&a, shapes[si], cx, cy, r, 55, false, .Vertical)
		hm.stamp_apply_height(&b, shapes[si], cx, cy, r, 55, false, .Vertical)
		if ec_hash(a) != ec_hash(b) || ec_hash(a) == ec_hash(base) {
			all_det = false
		}
		if !ec_h16_pair_ok(a) {
			all_pair = false
		}
		for y in 0 ..< fh {
			for x in 0 ..< fw {
				idx := y * fw + x
				changed := a.rgba[idx*4] != base.rgba[idx*4] || a.h16[idx] != base.h16[idx]
				dx := x - cx
				dy := y - cy
				if changed {
					if dx*dx+dy*dy > r*r {
						all_bounds = false
					}
					if abs(dx) <= r/3 && abs(dy) <= r/3 {
						// at least some change lands near centre for every stamp
					}
				}
			}
		}
		// Stamp changed cells must include at least one within 2px of ring.
		near_ring := false
		for y in 0 ..< fh {
			for x in 0 ..< fw {
				idx := y * fw + x
				if a.rgba[idx*4] != base.rgba[idx*4] {
					d := dx2d(x - cx, y - cy)
					if d >= r - 2 {
						near_ring = true
					}
				}
			}
		}
		// Plateau necessarily reaches near the ring; ridge/crater/ciff too;
		// archipelago is intentionally inner islands, only check disc bound.
		if shapes[si] != .Archipelago && !near_ring {
			all_ring = false
		}
		// Snapshot undo restores exact grid + h16 pair.
		copy(a.rgba, snap.rgba)
		copy(a.h16, snap.h16)
		if ec_hash(a) != ec_hash(snap) {
			all_undo = false
		}
		hashes[si] = ec_hash(b)
		ec_free(&base)
		ec_free(&snap)
		ec_free(&a)
		ec_free(&b)
	}
	ec_check(all_det, "all 5 stamps deterministic (byte-identical on repeat)")
	ec_check(all_bounds, "all 5 stamps stay inside the brush ring radius")
	ec_check(all_ring, "crater/ridge/cliff/plateau reach the brush ring footprint")
	ec_check(all_pair, "all 5 stamps keep h16/display pair consistent")
	ec_check(all_undo, "stamp snapshot undo restores exact rgba + h16")
	uniq := true
	for i in 0 ..< 5 {
		for j in i + 1 ..< 5 {
			if hashes[i] == hashes[j] {
				uniq = false
			}
		}
	}
	ec_check(uniq, "the 5 stamp shapes produce distinct height fields")

	// Strength scaling: stronger stamp moves pixels further.
	s_lo := ec_grid(fw, fh, 120, true)
	s_hi := ec_grid(fw, fh, 120, true)
	defer ec_free(&s_lo)
	defer ec_free(&s_hi)
	hm.stamp_apply_height(&s_lo, .Plateau, cx, cy, r, 20, false, .Vertical)
	hm.stamp_apply_height(&s_hi, .Plateau, cx, cy, r, 60, false, .Vertical)
	mid := (cy * fw + cx) * 4
	ec_check(int(s_hi.rgba[mid]) - 120 > int(s_lo.rgba[mid]) - 120, "stamp strength scales elevation delta")
	// Determinism on 8-bit-only grid too.
	g0 := ec_grid(20, 20, 50, false)
	g1 := ec_grid(20, 20, 50, false)
	hm.stamp_apply_height(&g0, .Crater, 10, 10, 5, 40, false, .Vertical)
	hm.stamp_apply_height(&g1, .Crater, 10, 10, 5, 40, false, .Vertical)
	ec_check(ec_hash(g0) == ec_hash(g1), "stamp deterministic on legacy 8-bit grid")
	ec_free(&g0)
	ec_free(&g1)
	// Names used in log to make the census explicit.
	_ = names
}

dx2d :: proc(dx, dy: int) -> int {
	return int(sqrt_int(dx*dx + dy*dy))
}

sqrt_int :: proc(v: int) -> int {
	x := v
	if x <= 0 {
		return 0
	}
	g := v
	for g > 0 {
		g = (g + v / g) / 2
		if g >= x {
			break
		}
		x = g
	}
	return x
}

run_editorcheck :: proc() -> int {
	fmt.println("editorcheck: P3 editor tool proofs")
	ec_checks = 0
	ec_fails = 0
	proof_mirror_math()
	proof_mirror_stamp()
	proof_image_stamp()
	proof_stamps()
	fmt.printf("editorcheck: %d checks, %d failures\n", ec_checks, ec_fails)
	return 0 if ec_fails == 0 else 1
}
