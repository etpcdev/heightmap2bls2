package main

import "core:fmt"
import "core:math"
import "core:slice"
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
//      water both present, ratios in a sensible band and presets distinct;
//   4. coast smoothness: every mask builds a wide, gentle coastal shelf
//      (mask-only coast max gradient and transition width measured against
//      the pre-smoothness mask reference);
//   5. composition: masks compose with the Sea slider and flow erosion;
//      max age/erosion stays bounded (no NaN/Inf);
//   6. CLI mask names/aliases parse (incl. peninsula -> coastline legacy).
//
// Exit 0 only when every check passes. Measurements are printed so the
// numbers can be cited in the PR.

MAKECHECK_SIZE :: 256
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

// ---------------------------------------------------------------------------
// Coast smoothness metric (mask-only field on a flat 0.25 pedestal)
// ---------------------------------------------------------------------------

MASK_METRIC_SIZE :: 128
MASK_COAST_T :: f32(0.025)
MASK_MAX_GRAD :: f32(0.0105) // every new mask must stay under this raw step/px

Mask_Coast :: struct {
	max_step:     f32,
	p95_step:     f32,
	mean_step:    f32,
	mean_width:   f32,
	median_width: f32,
	crossings:    int,
}

mask_coast_scan :: proc(hs: []f32, size, x, y, dx, dy: int, widths: ^[dynamic]f32) {
	ax, ay := x, y
	bx, by := x + dx, y + dy
	lx, ly, wx, wy := ax, ay, bx, by
	if hs[ay*size+ax] <= 0 {
		lx, ly, wx, wy = bx, by, ax, ay
	}
	llx, lly := lx, ly
	if hs[lly*size+llx] < MASK_COAST_T {
		for _ in 0 ..< 128 {
			nx := llx - dx
			ny := lly - dy
			if nx < 0 || nx >= size || ny < 0 || ny >= size {
				break
			}
			v := hs[ny*size+nx]
			if v <= 0 {
				break
			}
			llx, lly = nx, ny
			if v >= MASK_COAST_T {
				break
			}
		}
	}
	wwx, wwy := wx, wy
	if hs[wwy*size+wwx] > -MASK_COAST_T {
		for _ in 0 ..< 128 {
			nx := wwx + dx
			ny := wwy + dy
			if nx < 0 || nx >= size || ny < 0 || ny >= size {
				break
			}
			v := hs[ny*size+nx]
			if v >= 0 {
				break
			}
			wwx, wwy = nx, ny
			if v <= -MASK_COAST_T {
				break
			}
		}
	}
	dist := abs(wwx - llx) + abs(wwy - lly)
	append(widths, f32(max(dist, 1)))
}

// mask_coast_metric measures the coastal dropoff of a height field:
// max/p95/mean neighbour step on the land/water boundary edges themselves,
// and the mean/median pixel width of the ±T transition band across every
// land/water crossing (rows and columns).
mask_coast_metric :: proc(hs: []f32, size: int) -> Mask_Coast {
	steps := make([dynamic]f32)
	widths := make([dynamic]f32)
	defer delete(steps)
	defer delete(widths)
	max_step: f32 = 0
	sum_step: f32 = 0
	for y in 0 ..< size {
		for x in 0 ..< size {
			i := y * size + x
			if x + 1 < size && (hs[i] > 0) != (hs[i+1] > 0) {
				d := abs(hs[i] - hs[i+1])
				append(&steps, d)
				max_step = max(max_step, d)
				sum_step += d
			}
			if y + 1 < size && (hs[i] > 0) != (hs[i+size] > 0) {
				d := abs(hs[i] - hs[i+size])
				append(&steps, d)
				max_step = max(max_step, d)
				sum_step += d
			}
		}
	}
	for y in 0 ..< size {
		for x in 0 ..< size - 1 {
			if (hs[y*size+x] > 0) != (hs[y*size+x+1] > 0) {
				mask_coast_scan(hs, size, x, y, 1, 0, &widths)
			}
		}
	}
	for x in 0 ..< size {
		for y in 0 ..< size - 1 {
			if (hs[y*size+x] > 0) != (hs[(y+1)*size+x] > 0) {
				mask_coast_scan(hs, size, x, y, 0, 1, &widths)
			}
		}
	}
	m := Mask_Coast{
		max_step  = max_step,
		mean_step = sum_step / f32(max(len(steps), 1)),
		crossings = len(widths),
	}
	if len(steps) > 0 {
		slice.sort(steps[:])
		m.p95_step = steps[min(int(f32(len(steps)) * 0.95), len(steps) - 1)]
	}
	if len(widths) > 0 {
		s: f32 = 0
		for w in widths {
			s += w
		}
		m.mean_width = s / f32(len(widths))
		slice.sort(widths[:])
		m.median_width = widths[len(widths) / 2]
	}
	return m
}

// makecheck_mask_field builds the mask-only coast field: a flat 0.25 pedestal
// (Grasslands mean) plus the mask bias, no erosion or peak stretch. This
// isolates the mask's coastal dropoff from terrain roughness.
makecheck_mask_field :: proc(size, seed: int, mask: hm.Proc_Mask, amp: f32) -> []f32 {
	hs := make([]f32, size * size)
	for i in 0 ..< len(hs) {
		hs[i] = 0.25
	}
	hm.proc_apply_continental_mask(hs, size, size, mask, seed, amp)
	return hs
}

// Legacy pre-smoothness mask reference (same formulas as the old build):
// used only by makecheck to prove the new coast dropoff is measurably
// smoother than the old Island/Archipelago/Coastline(was Peninsula)/Continent.
makecheck_old_mask_field :: proc(size, seed: int, mask: hm.Proc_Mask, amp: f32) -> []f32 {
	hs := make([]f32, size * size)
	mseed := u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x5A17C3D9
	scale := clamp(amp / 0.48, 0.7, 1.55)
	ARCH_N :: 8
	cx, cy, cr: [ARCH_N]f32
	st := mseed | 1
	for i in 0 ..< ARCH_N {
		st = hm.proc_drop_next(&st)
		cx[i] = (f32((st >> 11) & 0xFFFFFF) / f32(1 << 24) - 0.5) * 1.30
		st = hm.proc_drop_next(&st)
		cy[i] = (f32((st >> 11) & 0xFFFFFF) / f32(1 << 24) - 0.5) * 1.30
		st = hm.proc_drop_next(&st)
		cr[i] = 0.23 + f32((st >> 11) & 0xFFFFFF) / f32(1 << 24) * 0.19
	}
	nseed_a := mseed ~ 0x3C6EF372FE94F82B
	nseed_b := mseed ~ 0xA54FF53A5F1D36F1
	for y in 0 ..< size {
		ny := (f32(y) + 0.5) * 2 / f32(size) - 1
		for x in 0 ..< size {
			nx := (f32(x) + 0.5) * 2 / f32(size) - 1
			n1 := hm.proc_fbm(nx * 1.55 + 7.3, ny * 1.55 + 2.9, 3, nseed_a)
			n2 := hm.proc_fbm(nx * 1.55 + 13.7, ny * 1.55 + 8.1, 3, nseed_b)
			delta: f32 = 0
			switch mask {
			case .Island:
				d := math.sqrt(nx * nx + ny * ny) + (n1 - 0.5) * 0.36
				v := 1 - hm.proc_smooth(0.35, 0.90, d)
				delta = (v * 0.58 - 0.30) * scale
			case .Archipelago:
				wx := nx + (n1 - 0.5) * 0.28
				wy := ny + (n2 - 0.5) * 0.28
				k: f32 = -2
				for j in 0 ..< ARCH_N {
					dx := wx - cx[j]
					dy := wy - cy[j]
					dd := math.sqrt(dx * dx + dy * dy)
					kk := 1 - dd / cr[j]
					if kk > k {
						k = kk
					}
				}
				delta = (k * 0.62 - 0.21) * scale
			case .Coastline:
				s := nx + (n1 - 0.5) * 0.45
				v := 1 - hm.proc_smooth(-0.40, 0.30, s)
				delta = (v * 0.60 - 0.31) * scale
			case .Continent:
				d := math.sqrt(nx * nx + ny * ny) + (n1 - 0.5) * 0.45
				v := 1 - hm.proc_smooth(0.65, 1.25, d)
				delta = (v * 0.62 - 0.31) * scale
			case .None, .Atoll, .Twin_Continents, .Fjords, .Rift, .Inland_Sea, .Scattered_Isles,
				.Mountain_Range, .Volcano, .Canyon, .Mesas:
				delta = 0
			}
			hs[y*size+x] = 0.25 + delta
		}
	}
	return hs
}

makecheck_old_mask_has_ref :: proc(mask: hm.Proc_Mask) -> bool {
	return mask == .Island || mask == .Archipelago || mask == .Coastline || mask == .Continent
}

// ---------------------------------------------------------------------------
// Organic island layout + feature-mask proof helpers
// ---------------------------------------------------------------------------

Make_Comp :: struct {
	area: int,
	cx:   f32,
	cy:   f32,
}

// makecheck_components finds 4-connected land components (hs > 0) of at
// least 4 pixels, returning their areas/centroids (sorted largest first).
makecheck_components :: proc(hs: []f32, size: int) -> []Make_Comp {
	seen := make([]bool, len(hs))
	defer delete(seen)
	out := make([dynamic]Make_Comp)
	for i in 0 ..< len(hs) {
		if seen[i] || hs[i] <= 0 {
			continue
		}
		stack := make([dynamic]int)
		append(&stack, i)
		seen[i] = true
		area := 0
		sx: f32 = 0
		sy: f32 = 0
		for len(stack) > 0 {
			j := pop(&stack)
			x := j % size
			y := j / size
			area += 1
			sx += f32(x)
			sy += f32(y)
			if x > 0 && !seen[j-1] && hs[j-1] > 0 {
				seen[j-1] = true
				append(&stack, j-1)
			}
			if x + 1 < size && !seen[j+1] && hs[j+1] > 0 {
				seen[j+1] = true
				append(&stack, j+1)
			}
			if y > 0 && !seen[j-size] && hs[j-size] > 0 {
				seen[j-size] = true
				append(&stack, j-size)
			}
			if y + 1 < size && !seen[j+size] && hs[j+size] > 0 {
				seen[j+size] = true
				append(&stack, j+size)
			}
		}
		delete(stack)
		if area >= 4 {
			append(&out, Make_Comp{area = area, cx = sx / f32(area), cy = sy / f32(area)})
		}
	}
	slice.sort_by(out[:], proc(a, b: Make_Comp) -> bool { return a.area > b.area })
	return out[:]
}

// makecheck_organic_check asserts an island layout is NOT a uniform grid:
// multiple separate components, strongly varied component sizes (area CV /
// max-min ratio, no single blob), and a clearly different layout for the
// next seed.
makecheck_organic_check :: proc(mask: hm.Proc_Mask, seed: int, amp: f32, fail: ^int) {
	size := MASK_METRIC_SIZE
	fa := makecheck_mask_field(size, seed, mask, amp)
	defer delete(fa)
	comps := makecheck_components(fa, size)
	defer delete(comps)
	count := len(comps)
	total := 0
	max_a := 0
	min_a := 1 << 30
	for c in comps {
		total += c.area
		max_a = max(max_a, c.area)
		min_a = min(min_a, c.area)
	}
	mean := f32(total) / f32(max(count, 1))
	var_sum: f32 = 0
	for c in comps {
		d := f32(c.area) - mean
		var_sum += d * d
	}
	cv := math.sqrt(var_sum / f32(max(count, 1))) / max(mean, 0.001)
	largest_share := f32(max_a) / f32(max(total, 1))
	size_ratio := f32(max_a) / f32(max(min_a, 1))
	fb := makecheck_mask_field(size, seed + 1, mask, amp)
	defer delete(fb)
	mismatch := 0
	for i in 0 ..< len(fa) {
		if (fa[i] > 0) != (fb[i] > 0) {
			mismatch += 1
		}
	}
	mismatch_frac := f32(mismatch) / f32(len(fa))
	min_comps := 8
	if mask == .Archipelago {
		min_comps = 4
	}
	ok := count >= min_comps &&
		cv > 0.30 &&
		size_ratio > 3.0 &&
		largest_share < 0.72 &&
		mismatch_frac > 0.03
	fmt.printf(
		"  %-15s organic: comps %d area-CV %.2f max/min %.1fx largest %.0f%% seed-mismatch %.0f%%\n",
		hm.PROC_MASK_NAMES[int(mask)],
		count,
		cv,
		size_ratio,
		100 * largest_share,
		100 * mismatch_frac,
	)
	makecheck_check(
		fmt.tprintf(
			"%s is organic/non-uniform (varied sizes, clusters, seed-variant layout)",
			hm.PROC_MASK_NAMES[int(mask)],
		),
		ok,
		fail,
	)
}

makecheck_sorted_copy :: proc(hs: []f32) -> []f32 {
	v := make([]f32, len(hs))
	copy(v, hs)
	slice.sort(v)
	return v
}

makecheck_pct :: proc(v: []f32, p: f32) -> f32 {
	return v[clamp(int(p * f32(len(v))), 0, len(v) - 1)]
}

makecheck_feature_field :: proc(size, seed: int, mask: hm.Proc_Mask, scale_mult, sea_user: f32) -> []f32 {
	// Low-relief Grasslands theme, mask-only + talus, so feature forcing is
	// proven independent of a high-amplitude recipe.
	return makecheck_build(size, 0, seed, 0, 0, mask, scale_mult, sea_user)
}

makecheck_volcano_params :: proc(seed: int) -> hm.Proc_Mask_Volcano {
	mseed := u64(seed + 1) * u64(0x9E3779B97F4A7C15) + u64(0x5A17C3D9)
	fst: u64 = (mseed ~ u64(0xB7E151628AED2A6B)) | 1
	_ = hm.proc_mask_prepare_mountain(&fst)
	return hm.proc_mask_prepare_volcano(&fst)
}

makecheck_sample_norm :: proc(hs: []f32, size: int, nx, ny: f32) -> f32 {
	x := clamp(int((nx + 1) * 0.5 * f32(size)), 0, size - 1)
	y := clamp(int((ny + 1) * 0.5 * f32(size)), 0, size - 1)
	return hs[y*size+x]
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
	feature_ratio_ok := true
	ratios: [hm.PROC_MASK_COUNT]f32
	hashes: [hm.PROC_MASK_COUNT]u64
	ratios[0] = none_ratio
	hashes[0] = makecheck_checksum(legacy)
	lo_land: f32 = 0.02
	hi_land: f32 = 0.98
	if size >= 256 {
		lo_land = 0.05
		hi_land = 0.95
	}
	for mask in hm.Proc_Mask {
		if mask == .None {
			continue
		}
		hs := makecheck_build(size, theme, seed, er, 0, mask, scale_mult, sea_user)
		r := makecheck_land_ratio(hs)
		ratios[int(mask)] = r
		hashes[int(mask)] = makecheck_checksum(hs)
		if hm.proc_mask_is_feature(mask) {
			// Feature masks force landforms rather than coastlines; some are
			// legitimately dry/high (all land on a dry theme), so only a
			// broad non-degenerate ratio bound applies here.
			fmt.printf(
				"  %-16s land %.3f water %.3f (feature bounds)\n",
				hm.PROC_MASK_NAMES[int(mask)],
				r,
				1 - r,
			)
			if !(r > 0.02 && r <= 1.0) {
				feature_ratio_ok = false
			}
		} else {
			diff := abs(r - none_ratio)
			has_both := r > lo_land && r < hi_land
			fmt.printf(
				"  %-16s land %.3f water %.3f delta-vs-none %.3f\n",
				hm.PROC_MASK_NAMES[int(mask)],
				r,
				1 - r,
				r - none_ratio,
			)
			if diff < 0.05 || !has_both {
				mask_ok = false
			}
		}
		delete(hs)
	}
	makecheck_check("each coastal mask changes land/water ratio measurably at same seed (sensible band)", mask_ok, &fail)
	makecheck_check("each feature mask keeps land/water ratio in bounds (>2% land)", feature_ratio_ok, &fail)

	// Distinct presets: every grid hash differs; at normal map sizes every
	// pair of coastal masks also differs by >= 0.03 land ratio (feature masks
	// are covered by their own ratio bounds + shape assertions).
	shapes_distinct := true
	ratios_distinct := true
	for i in 1 ..< hm.PROC_MASK_COUNT {
		for j in i + 1 ..< hm.PROC_MASK_COUNT {
			if hashes[i] == hashes[j] {
				shapes_distinct = false
			}
			mi := hm.Proc_Mask(i)
			mj := hm.Proc_Mask(j)
			if hm.proc_mask_is_feature(mi) || hm.proc_mask_is_feature(mj) {
				continue
			}
			if abs(ratios[i] - ratios[j]) < 0.03 && size >= 256 {
				ratios_distinct = false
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
	makecheck_check("all mask presets are distinct grids", shapes_distinct, &fail)
	makecheck_check("coastal masks have distinct land/water ratios (normal size, >=0.03)", ratios_distinct, &fail)

	// Masks also move the ratio with erosion off (Sea/theme still compose).
	none0_ratio := makecheck_land_ratio(off0)
	mask0_ok := true
	feature0_ok := true
	fmt.printf("mask ratios (erosion 0): none %.3f\n", none0_ratio)
	for mask in hm.Proc_Mask {
		if mask == .None {
			continue
		}
		hs := makecheck_build(size, theme, seed, 0, 0, mask, scale_mult, sea_user)
		r := makecheck_land_ratio(hs)
		fmt.printf("  %-16s land %.3f\n", hm.PROC_MASK_NAMES[int(mask)], r)
		if hm.proc_mask_is_feature(mask) {
			if !(r > 0.02 && r <= 1.0) {
				feature0_ok = false
			}
		} else if abs(r - none0_ratio) < 0.05 {
			mask0_ok = false
		}
		delete(hs)
	}
	makecheck_check("each coastal mask changes land/water ratio with erosion off too", mask0_ok, &fail)
	makecheck_check("feature mask ratios in bounds with erosion off too", feature0_ok, &fail)

	// 4. Coast smoothness: mask-only coastal gradient + transition width,
	// compared against the pre-smoothness reference for the original masks.
	fmt.printf("coast smoothness (mask-only flat 0.25, %dx%d):\n", MASK_METRIC_SIZE, MASK_METRIC_SIZE)
	amp := hm.PROC_RECIPES[theme].amp
	grad_ok := true
	width_ok := true
	improved_ok := true
	volcano_coast_ok := true
	for mask in hm.Proc_Mask {
		if mask == .None {
			continue
		}
		nf := makecheck_mask_field(MASK_METRIC_SIZE, seed, mask, amp)
		nm := mask_coast_metric(nf, MASK_METRIC_SIZE)
		if hm.proc_mask_is_feature(mask) {
			// Feature masks intentionally force steep relief (canyons, mesas,
			// mountain ridges); only Volcano carries a coastal shelf, which is
			// still checked for the gentle coast bound.
			if mask == .Volcano {
				fmt.printf(
					"  %-16s new maxgrad %.4f width %.1f (feature coast)\n",
					hm.PROC_MASK_NAMES[int(mask)],
					nm.max_step,
					nm.mean_width,
				)
				if nm.max_step > MASK_MAX_GRAD || nm.mean_width < 5.0 {
					volcano_coast_ok = false
				}
			} else {
				fmt.printf(
					"  %-16s feature mask (steep relief intentional, coast metric n/a)\n",
					hm.PROC_MASK_NAMES[int(mask)],
				)
			}
			delete(nf)
			continue
		}
		has_old := makecheck_old_mask_has_ref(mask)
		if has_old {
			of := makecheck_old_mask_field(MASK_METRIC_SIZE, seed, mask, amp)
			om := mask_coast_metric(of, MASK_METRIC_SIZE)
			fmt.printf(
				"  %-16s new maxgrad %.4f width %.1f | old maxgrad %.4f width %.1f\n",
				hm.PROC_MASK_NAMES[int(mask)],
				nm.max_step,
				nm.mean_width,
				om.max_step,
				om.mean_width,
			)
			if nm.max_step > om.max_step * 0.65 {
				improved_ok = false
			}
			if nm.mean_width < om.mean_width * 1.4 {
				improved_ok = false
			}
			delete(of)
		} else {
			fmt.printf(
				"  %-16s new maxgrad %.4f width %.1f\n",
				hm.PROC_MASK_NAMES[int(mask)],
				nm.max_step,
				nm.mean_width,
			)
		}
		if nm.max_step > MASK_MAX_GRAD {
			grad_ok = false
		}
		if nm.mean_width < 5.0 {
			width_ok = false
		}
		delete(nf)
	}
	makecheck_check("every coastal mask coast max-gradient <= 0.0105 raw/px", grad_ok, &fail)
	makecheck_check("every coastal mask coast transition width >= 5 px", width_ok, &fail)
	makecheck_check("Volcano coastal shelf smooth (max-gradient/width bound)", volcano_coast_ok, &fail)
	makecheck_check(
		"original masks: coast max-gradient <= 0.65x old and width >= 1.4x old",
		improved_ok,
		&fail,
	)

	// 4b. Organic / non-uniform layout proof for the reworked island masks.
	fmt.printf("organic island layouts (mask-only %dx%d seed %d vs %d):\n", MASK_METRIC_SIZE, MASK_METRIC_SIZE, seed, seed + 1)
	makecheck_organic_check(.Archipelago, seed, 0.45, &fail)
	makecheck_organic_check(.Scattered_Isles, seed, 0.45, &fail)

	// 5. Composition: coastal masks + Sea slider + flow erosion.
	csize := clamp(size, 32, 128)
	sea_ok := true
	for mask in hm.Proc_Mask {
		if mask == .None || hm.proc_mask_is_feature(mask) {
			continue
		}
		dry := makecheck_build(csize, theme, seed, 0, 0, mask, scale_mult, 0.2)
		wet := makecheck_build(csize, theme, seed, 0, 0, mask, scale_mult, -0.2)
		dr := makecheck_land_ratio(dry)
		wr := makecheck_land_ratio(wet)
		if !(dr > wr + 0.01) {
			sea_ok = false
			fmt.printf("  sea compose weak: %s dry %.3f wet %.3f\n", hm.PROC_MASK_NAMES[int(mask)], dr, wr)
		}
		delete(dry)
		delete(wet)
	}
	makecheck_check("every coastal mask composes with Sea slider (dry > wet land)", sea_ok, &fail)

	// 6. Erosion incision + stability.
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

	// Mask + flow combined deterministic/stable: an original and a new mask.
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
	new_combo := makecheck_build(csize, theme, seed, er, 20, .Archipelago, scale_mult, sea_user)
	new_combo2 := makecheck_build(csize, theme, seed, er, 20, .Archipelago, scale_mult, sea_user)
	defer delete(new_combo)
	defer delete(new_combo2)
	nci := makecheck_incision(new_combo, csize)
	makecheck_check(
		"new mask (Archipelago) + flow combined deterministic, finite, in range",
		makecheck_bytes_equal(new_combo, new_combo2) && nci.finite && nci.in_range,
		&fail,
	)

	// 6b. Forced feature masks (11..14) on a fixed low-relief theme
	// (Grasslands): the feature must dominate the theme's own amplitude.
	f_none := makecheck_feature_field(size, seed, .None, scale_mult, sea_user)
	defer delete(f_none)
	f_none_s := makecheck_sorted_copy(f_none)
	defer delete(f_none_s)
	none_relief := makecheck_pct(f_none_s, 0.95) - makecheck_pct(f_none_s, 0.50)

	// Mountain Range: strong positive p95-p50 relief vs None.
	f_mt := makecheck_feature_field(size, seed, .Mountain_Range, scale_mult, sea_user)
	defer delete(f_mt)
	f_mt_s := makecheck_sorted_copy(f_mt)
	defer delete(f_mt_s)
	mt_relief := makecheck_pct(f_mt_s, 0.95) - makecheck_pct(f_mt_s, 0.50)
	fmt.printf(
		"feature Mountain Range: p95-p50 relief %.3f vs None %.3f (%.1fx)\n",
		mt_relief,
		none_relief,
		mt_relief / max(none_relief, 0.001),
	)
	makecheck_check(
		"Mountain Range forces strong positive relief vs None on low-relief theme",
		mt_relief > none_relief * 1.5 + 0.05 && mt_relief > 0.25,
		&fail,
	)

	// Volcano: central crater depression surrounded by a tall rim/summit,
	// coherent island coast outside.
	f_vol := makecheck_feature_field(size, seed, .Volcano, scale_mult, sea_user)
	defer delete(f_vol)
	vp := makecheck_volcano_params(seed)
	vol_center := makecheck_sample_norm(f_vol, size, vp.cx, vp.cy)
	ring_r := vp.cone_r * vp.crater_r * 1.12
	ring_sum: f32 = 0
	ring_n := 48
	for k in 0 ..< ring_n {
		a := f32(k) * 2 * math.PI / f32(ring_n)
		ring_sum += makecheck_sample_norm(
			f_vol,
			size,
			vp.cx + math.cos(a) * ring_r,
			vp.cy + math.sin(a) * ring_r,
		)
	}
	ring_avg := ring_sum / f32(ring_n)
	out_sum: f32 = 0
	out_r := vp.cone_r * 1.35
	for k in 0 ..< ring_n {
		a := f32(k) * 2 * math.PI / f32(ring_n)
		out_sum += makecheck_sample_norm(
			f_vol,
			size,
			vp.cx + math.cos(a) * out_r,
			vp.cy + math.sin(a) * out_r,
		)
	}
	out_avg := out_sum / f32(ring_n)
	vol_land := makecheck_land_ratio(f_vol)
	fmt.printf(
		"feature Volcano: crater dip %.3f (center %.3f ring %.3f) summit %.3f land %.3f\n",
		ring_avg - vol_center,
		vol_center,
		ring_avg,
		ring_avg - out_avg,
		vol_land,
	)
	makecheck_check(
		"Volcano forces tall cone with summit and central crater depression",
		ring_avg - vol_center > 0.15 &&
			ring_avg - out_avg > 0.35 &&
			vol_center > out_avg + 0.10 &&
			vol_land > 0.15 &&
			vol_land < 0.85,
		&fail,
	)

	// Canyon: high plateau with a deep low notch (small low-cell share).
	f_can := makecheck_feature_field(size, seed, .Canyon, scale_mult, sea_user)
	defer delete(f_can)
	f_can_s := makecheck_sorted_copy(f_can)
	defer delete(f_can_s)
	c05 := makecheck_pct(f_can_s, 0.05)
	c50 := makecheck_pct(f_can_s, 0.50)
	c90 := makecheck_pct(f_can_s, 0.90)
	can_low_thr := c50 - 0.25
	can_low := 0
	for v in f_can {
		if v < can_low_thr {
			can_low += 1
		}
	}
	can_low_frac := f32(can_low) / f32(len(f_can))
	fmt.printf(
		"feature Canyon: p05 %.3f p50 %.3f p90 %.3f deep-drop %.3f low-share %.2f\n",
		c05,
		c50,
		c90,
		c90 - c05,
		can_low_frac,
	)
	makecheck_check(
		"Canyon carves deep low notch inside a high plateau",
		c90 - c05 > 0.45 && c50 > 0.60 && can_low_frac < 0.35,
		&fail,
	)

	// Mesas: high flat-topped plateau cells with low local gradient.
	f_mes := makecheck_feature_field(size, seed, .Mesas, scale_mult, sea_user)
	defer delete(f_mes)
	mes_high: f32 = 0.60
	mes_high_n := 0
	mes_flat_n := 0
	mes_grad_sum: f32 = 0
	for y in 1 ..< size - 1 {
		for x in 1 ..< size - 1 {
			i := y * size + x
			if f_mes[i] > mes_high {
				g := (abs(f_mes[i+1] - f_mes[i-1]) + abs(f_mes[i+size] - f_mes[i-size])) * 0.5
				mes_high_n += 1
				mes_grad_sum += g
				if g < 0.004 {
					mes_flat_n += 1
				}
			}
		}
	}
	mes_high_frac := f32(mes_high_n) / f32(len(f_mes))
	mes_flat_frac := f32(mes_flat_n) / f32(len(f_mes))
	mes_flat_of_high := f32(mes_flat_n) / f32(max(mes_high_n, 1))
	fmt.printf(
		"feature Mesas: high-share %.2f flat-share %.2f flat-of-high %.2f high-mean-grad %.4f\n",
		mes_high_frac,
		mes_flat_frac,
		mes_flat_of_high,
		mes_grad_sum / f32(max(mes_high_n, 1)),
	)
	makecheck_check(
		"Mesas force high flat-topped plateaus/terraces",
		mes_high_frac > 0.12 && mes_flat_frac > 0.015 && mes_flat_of_high > 0.08,
		&fail,
	)

	// 7. CLI mask names / aliases parse (peninsula kept as coastline alias).
	canonical := [hm.PROC_MASK_COUNT]string{
		"none",
		"island",
		"archipelago",
		"coastline",
		"continent",
		"atoll",
		"twins",
		"fjords",
		"rift",
		"inlandsea",
		"isles",
		"mountainrange",
		"volcano",
		"canyon",
		"mesas",
	}
	alias_ok := true
	for i in 0 ..< hm.PROC_MASK_COUNT {
		m, ok := parse_mask(canonical[i])
		if !ok || int(m) != i {
			alias_ok = false
		}
	}
	if m, ok := parse_mask("peninsula"); !ok || m != .Coastline {
		alias_ok = false
	}
	if m, ok := parse_mask("arch"); !ok || m != .Archipelago {
		alias_ok = false
	}
	if m, ok := parse_mask("twin-continents"); !ok || m != .Twin_Continents {
		alias_ok = false
	}
	if m, ok := parse_mask("inland-sea"); !ok || m != .Inland_Sea {
		alias_ok = false
	}
	if m, ok := parse_mask("scattered-isles"); !ok || m != .Scattered_Isles {
		alias_ok = false
	}
	if m, ok := parse_mask("mountain"); !ok || m != .Mountain_Range {
		alias_ok = false
	}
	if m, ok := parse_mask("mountains"); !ok || m != .Mountain_Range {
		alias_ok = false
	}
	if m, ok := parse_mask("gorge"); !ok || m != .Canyon {
		alias_ok = false
	}
	if m, ok := parse_mask("mesa"); !ok || m != .Mesas {
		alias_ok = false
	}
	if m, ok := parse_mask("badlands"); !ok || m != .Mesas {
		alias_ok = false
	}
	if m, ok := parse_mask("11"); !ok || m != .Mountain_Range {
		alias_ok = false
	}
	if m, ok := parse_mask("12"); !ok || m != .Volcano {
		alias_ok = false
	}
	if m, ok := parse_mask("13"); !ok || m != .Canyon {
		alias_ok = false
	}
	if m, ok := parse_mask("14"); !ok || m != .Mesas {
		alias_ok = false
	}
	if _, ok := parse_mask("not-a-mask"); ok {
		alias_ok = false
	}
	makecheck_check("CLI mask names + aliases + numeric 0..14 parse (peninsula -> coastline)", alias_ok, &fail)

	fmt.printf("checksums: legacy %016x off %016x flow20 %016x\n", makecheck_checksum(legacy), makecheck_checksum(off), makecheck_checksum(flow))
	if fail == 0 {
		fmt.println("makecheck: all checks passed")
		return 0
	}
	fmt.printf("makecheck: %d check(s) failed\n", fail)
	return 1
}
