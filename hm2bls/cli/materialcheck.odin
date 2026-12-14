package main

import "core:fmt"
import "core:math"
import hm "../utils"

// materialcheck: headless acceptance proof for the Auto-material colour source
// (utils/material.odin). It runs on synthetic height fields only — no input
// files needed — and checks:
//
//   1. the rule table itself (pure material_classify): steep -> rock, high
//      flat -> snow, low at sea -> sand, shore ring -> sand, mid slope ->
//      scree, gentle low -> grass, valley -> moss, ridge -> soil, gentle high
//      -> soil, altitude cap on shore sand;
//   2. the grid painter on synthetic fields: a terraced field yields sand at
//      the low terrace, grass on the gentle mid terrace, snow on the high
//      flat, rock on the 1-px cliff and scree on the moderate step; an island
//      field yields a sand coast ring and a snow cap; a gaussian valley yields
//      moss just above the floor; a hill field yields soil on a low convex
//      crest;
//   3. determinism: two paints of the same field are byte-identical, and the
//      material grid is identical too;
//   4. palette independence: a custom in-memory colourset holding the
//      canonical material RGBs at known slots maps every probe cell to that
//      exact slot (nearest colour); the shipped/default colourset maps the
//      canonical colours onto >= 4 distinct slots with valid indices.
//
// Exits 0 when every check passes, 1 otherwise. `--out PNG` writes the
// showcase field painted with the canonical material colours (eye test).

MC_W :: 128
MC_H :: 128

mc_fails: int

mc_check :: proc(name: string, ok: bool) {
	if ok {
		fmt.printf("ok: %s\n", name)
	} else {
		fmt.printf("FAIL: %s\n", name)
		mc_fails += 1
	}
}

mc_expect :: proc(name: string, got, want: hm.Material) {
	if got == want {
		fmt.printf("ok: %s (%s)\n", name, hm.MATERIAL_NAME[int(got)])
	} else {
		fmt.printf(
			"FAIL: %s (got %s, want %s)\n",
			name,
			hm.MATERIAL_NAME[int(got)],
			hm.MATERIAL_NAME[int(want)],
		)
		mc_fails += 1
	}
}

// --- pure rule table --------------------------------------------------------

mc_rule_checks :: proc() {
	// material_classify(h01, slope, lap, tpi, sea, nLap, nTpi, near_water)
	nLap, nTpi := f32(0.01), f32(0.01)
	sea := f32(0.05)
	mc_expect("rule1 steep -> rock", hm.material_classify(0.5, 0.30, 0, 0, sea, nLap, nTpi, false), .Rock)
	mc_expect("rule1 steep high -> rock (snow sheds)", hm.material_classify(0.95, 0.30, 0, 0, sea, nLap, nTpi, false), .Rock)
	mc_expect("rule2 high flat -> snow", hm.material_classify(0.85, 0.0, 0, 0, sea, nLap, nTpi, false), .Snow)
	mc_expect("rule3 low at sea -> sand", hm.material_classify(0.05, 0.0, 0, 0, sea, nLap, nTpi, false), .Sand)
	mc_expect("rule4 shore ring -> sand", hm.material_classify(0.20, 0.0, 0, 0, sea, nLap, nTpi, true), .Sand)
	mc_expect("rule4 altitude cap -> soil", hm.material_classify(0.60, 0.02, 0, 0, sea, nLap, nTpi, true), .Soil)
	mc_expect("rule5 moderate slope -> scree", hm.material_classify(0.5, 0.17, 0, 0, sea, nLap, nTpi, false), .Scree)
	mc_expect("rule6 gentle low -> grass", hm.material_classify(0.30, 0.02, 0, 0, sea, nLap, nTpi, false), .Grass)
	mc_expect("rule6 valley -> moss", hm.material_classify(0.30, 0.02, 0.05, 0.05, sea, nLap, nTpi, false), .Moss)
	mc_expect("rule6 ridge -> soil", hm.material_classify(0.30, 0.02, -0.05, -0.05, sea, nLap, nTpi, false), .Soil)
	mc_expect("rule7 gentle high -> soil", hm.material_classify(0.60, 0.02, 0, 0, sea, nLap, nTpi, false), .Soil)
}

// --- synthetic fields -------------------------------------------------------

// mc_terraces: flat low shelf (x < 18), flat mid shelf (x 18..45), flat high
// plateau (x >= 46): two sharp steps (0.35 and 0.65) in a 0..1 field.
mc_terraces :: proc(w, h: int) -> []f32 {
	out := make([]f32, w * h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			v: f32 = 0.35
			if x < 18 {
				v = 0.0
			} else if x >= 46 {
				v = 1.0
			}
			out[y*w+x] = v
		}
	}
	return out
}

// mc_ramp: low plane, a 5-px moderate ramp (0.17/px), high plateau. The ramp
// slope sits between MOD (0.12) and STEEP (0.22): loose scree.
mc_ramp :: proc(w, h: int) -> []f32 {
	out := make([]f32, w * h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			v: f32
			if x < 20 {
				v = 0.0
			} else if x <= 24 {
				v = 0.17 * f32(x - 19)
			} else {
				v = 1.0
			}
			out[y*w+x] = v
		}
	}
	return out
}

// mc_island: radial cone (gentle slope 1/R everywhere), sea all around.
mc_island :: proc(w, h: int) -> []f32 {
	out := make([]f32, w * h)
	cx := f32(w - 1) / 2
	cy := f32(h - 1) / 2
	R := f32(min(w, h)) * 0.40
	for y in 0 ..< h {
		for x in 0 ..< w {
			dx := f32(x) - cx
			dy := f32(y) - cy
			d := math.sqrt(dx*dx + dy*dy)
			out[y*w+x] = clamp(1 - d / R, 0, 1)
		}
	}
	return out
}

// mc_valley: gaussian trough running along y (uniform in y), floor at 0 and
// plain at 1; just above the floor the cell sits in a concave bowl.
mc_valley :: proc(w, h: int) -> []f32 {
	out := make([]f32, w * h)
	cx := f32(w) / 2
	for y in 0 ..< h {
		for x in 0 ..< w {
			t := (f32(x) - cx) / 12
			out[y*w+x] = 1 - math.exp(-t * t)
		}
	}
	return out
}

// mc_hills: low baseline with a small sharp dome (crest in the grass band)
// and a tall wide hill that sets the map's max.
mc_hills :: proc(w, h: int) -> []f32 {
	out := make([]f32, w * h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			v: f32 = 0.1
			ax := (f32(x) - 24) / 5
			ay := (f32(y) - f32(h)/2) / 5
			v += 0.30 * math.exp(-(ax*ax + ay*ay))
			bx := (f32(x) - 96) / 40
			by := (f32(y) - f32(h)/2) / 40
			v += 0.90 * math.exp(-(bx*bx + by*by))
			out[y*w+x] = clamp(v, 0, 1)
		}
	}
	return out
}

// mc_showcase: an island with a steep ridge and a hill, for the --out PNG.
mc_showcase :: proc(w, h: int) -> []f32 {
	out := make([]f32, w * h)
	cx := f32(w) * 0.42
	cy := f32(h) * 0.52
	R := f32(min(w, h)) * 0.40
	for y in 0 ..< h {
		for x in 0 ..< w {
			dx := (f32(x) - cx) / R
			dy := (f32(y) - cy) / R
			d := math.sqrt(dx*dx + dy*dy)
			v := clamp(1 - d, 0, 1)
			// steep ridge running along y on the right side
			rx := (f32(x) - f32(w)*0.72) / 2
			ry := (f32(y) - f32(h)*0.5) / f32(h) * 2
			ridge := 0.55 * math.exp(-rx*rx) * clamp(1 - ry*ry, 0, 1)
			v = clamp(v * 0.8 + ridge, 0, 1)
			// gentle hill for soil / snow bands
			hx := (f32(x) - f32(w)*0.35) / 26
			hy := (f32(y) - f32(h)*0.35) / 26
			v = clamp(v + 0.35*math.exp(-(hx*hx + hy*hy)), 0, 1)
			out[y*w+x] = v
		}
	}
	return out
}

// --- grid proofs ------------------------------------------------------------

mc_at :: proc(mats: []hm.Material, w, x, y: int) -> hm.Material {
	return mats[y*w+x]
}

mc_expect_at :: proc(label: string, mats: []hm.Material, w, x, y: int, want: hm.Material) {
	mc_expect(fmt.tprintf("%s at (%d,%d)", label, x, y), mc_at(mats, w, x, y), want)
}

mc_grid_checks :: proc() {
	// Terraced field: sand low shelf, grass gentle mid shelf, snow high flat,
	// rock on the 1-px cliff face, scree on the moderate step.
	tf := mc_terraces(MC_W, MC_H)
	defer delete(tf)
	tm := make([]hm.Material, MC_W * MC_H)
	defer delete(tm)
	hm.material_grid(tf, MC_W, MC_H, tm)
	mc_expect_at("terraces low shelf -> sand", tm, MC_W, 8, MC_H/2, .Sand)
	mc_expect_at("terraces mid shelf -> grass", tm, MC_W, 32, MC_H/2, .Grass)
	mc_expect_at("terraces high flat -> snow", tm, MC_W, 56, MC_H/2, .Snow)
	mc_expect_at("terraces 1-px cliff -> rock", tm, MC_W, 46, MC_H/2, .Rock)
	mc_expect_at("terraces moderate step -> scree", tm, MC_W, 18, MC_H/2, .Scree)

	// Ramp field: slope 0.17/px (MOD < s < STEEP) -> scree.
	rf := mc_ramp(MC_W, MC_H)
	defer delete(rf)
	rm := make([]hm.Material, MC_W * MC_H)
	defer delete(rm)
	hm.material_grid(rf, MC_W, MC_H, rm)
	mc_expect_at("ramp moderate slope -> scree", rm, MC_W, 22, MC_H/2, .Scree)
	mc_expect_at("ramp high plateau -> snow", rm, MC_W, 50, MC_H/2, .Snow)

	// Island field: sand coast ring, snow cap, gentle mid slope not rock.
	isf := mc_island(MC_W, MC_H)
	defer delete(isf)
	ism := make([]hm.Material, MC_W * MC_H)
	defer delete(ism)
	hm.material_grid(isf, MC_W, MC_H, ism)
	// center (64,64) is the peak; R = 51.2 -> coast ring around d = 48..51.
	mc_expect_at("island cap -> snow", ism, MC_W, 64, 64, .Snow)
	mc_expect_at("island coast ring -> sand", ism, MC_W, 64 + 49, 64, .Sand)
	mc_expect_at("island sea -> sand", ism, MC_W, 2, 2, .Sand)

	// Valley field: the floor is the map minimum (sand, waterbed); just above
	// it the cell is concave and low -> moss.
	vf := mc_valley(MC_W, MC_H)
	defer delete(vf)
	vm := make([]hm.Material, MC_W * MC_H)
	defer delete(vm)
	hm.material_grid(vf, MC_W, MC_H, vm)
	fmt.printf("valley profile (dx from centre):")
	for dx in 0 ..= 12 {
		fmt.printf(" %d:%s", dx, hm.MATERIAL_NAME[int(mc_at(vm, MC_W, MC_W/2 + dx, MC_H/2))])
	}
	fmt.println()
	mc_expect_at("valley floor (minimum) -> sand", vm, MC_W, MC_W/2, MC_H/2, .Sand)
	mc_expect_at("valley wall above floor -> moss", vm, MC_W, MC_W/2 + 8, MC_H/2, .Moss)

	// Hills field: low convex dome crest -> soil.
	hf := mc_hills(MC_W, MC_H)
	defer delete(hf)
	hmats := make([]hm.Material, MC_W * MC_H)
	defer delete(hmats)
	hm.material_grid(hf, MC_W, MC_H, hmats)
	mc_expect_at("low ridge crest -> soil", hmats, MC_W, 24, MC_H/2, .Soil)

	// Census on the terraced field: every rule material is reachable.
	cnt := [hm.MATERIAL_COUNT]int{}
	for m in tm {
		cnt[int(m)] += 1
	}
	fmt.printf("terraces census:")
	for m in 0 ..< hm.MATERIAL_COUNT {
		fmt.printf(" %s=%d", hm.MATERIAL_NAME[m], cnt[m])
	}
	fmt.println()
	mc_check("terraces exercises sand/grass/snow/rock/scree", cnt[int(hm.Material.Sand)] > 0 && cnt[int(hm.Material.Grass)] > 0 && cnt[int(hm.Material.Snow)] > 0 && cnt[int(hm.Material.Rock)] > 0 && cnt[int(hm.Material.Scree)] > 0)
}

// mc_paint_field paints canonically and maps onto cs; returns mapped indices.
mc_paint_map :: proc(hs: []f32, w, h: int, cs: hm.Colorset) -> (rgba: []u8, indices: []u8) {
	rgba = make([]u8, w * h * 4)
	hm.material_paint(hs, w, h, rgba)
	img := hm.ImageRGBA{width = w, height = h, pixel_bytes = 4, rgba = rgba}
	idx, ok := hm.map_colors(img, cs)
	if !ok {
		return rgba, nil
	}
	return rgba, idx
}

mc_determinism_checks :: proc() {
	hs := mc_showcase(96, 96)
	defer delete(hs)
	a := make([]u8, 96 * 96 * 4)
	defer delete(a)
	b := make([]u8, 96 * 96 * 4)
	defer delete(b)
	hm.material_paint(hs, 96, 96, a)
	hm.material_paint(hs, 96, 96, b)
	same := true
	for v, i in a {
		if b[i] != v {
			same = false
			break
		}
	}
	mc_check("material_paint deterministic (byte-identical rerun)", same)

	// Alpha forced opaque everywhere.
	opaque := true
	for i in 0 ..< 96 * 96 {
		if a[i*4+3] != 255 {
			opaque = false
			break
		}
	}
	mc_check("material_paint alpha 255 everywhere", opaque)

	ma := make([]hm.Material, 96 * 96)
	defer delete(ma)
	mb := make([]hm.Material, 96 * 96)
	defer delete(mb)
	hm.material_grid(hs, 96, 96, ma)
	hm.material_grid(hs, 96, 96, mb)
	gsame := true
	for m, i in ma {
		if mb[i] != m {
			gsame = false
			break
		}
	}
	mc_check("material_grid deterministic", gsame)
}

// mc_custom_colorset builds a 16-slot palette of greys with the canonical
// material RGBs planted at known, non-adjacent slots.
mc_custom_colorset :: proc(slots: ^[hm.MATERIAL_COUNT]int) -> hm.Colorset {
	colors := make([]hm.ColorF, 16)
	for i in 0 ..< 16 {
		colors[i] = hm.ColorF{r = f32(i) / 20, g = f32(i) / 20, b = f32(i) / 20, a = 1}
	}
	plants := [hm.MATERIAL_COUNT]int{3, 5, 7, 9, 11, 13, 15}
	for m in 0 ..< hm.MATERIAL_COUNT {
		rgb := hm.MATERIAL_RGB[m]
		colors[plants[m]] = hm.ColorF {
			r = f32(rgb[0]) / 255,
			g = f32(rgb[1]) / 255,
			b = f32(rgb[2]) / 255,
			a = 1,
		}
	}
	slots^ = plants
	return hm.Colorset{colors = colors, count = 16}
}

mc_palette_checks :: proc(cs_path: string) {
	// Custom colourset: each probe cell must resolve to the planted slot of
	// its material (proves nearest-colour mapping of canonical RGBs works on
	// an arbitrary palette).
	slots: [hm.MATERIAL_COUNT]int
	custom := mc_custom_colorset(&slots)
	defer delete(custom.colors)
	tf := mc_terraces(MC_W, MC_H)
	defer delete(tf)
	rgba, idx := mc_paint_map(tf, MC_W, MC_H, custom)
	defer delete(rgba)
	defer delete(idx)
	if idx == nil {
		mc_check("custom colorset mapping", false)
		return
	}
	probe :: proc(label: string, idx: []u8, w, x, y: int, want_slot: int) {
		got := int(idx[y*w+x])
		if got == want_slot {
			fmt.printf("ok: custom colorset %s -> slot %d\n", label, got)
		} else {
			fmt.printf("FAIL: custom colorset %s -> slot %d (want %d)\n", label, got, want_slot)
			mc_fails += 1
		}
	}
	probe("sand", idx, MC_W, 8, MC_H/2, slots[int(hm.Material.Sand)])
	probe("grass", idx, MC_W, 32, MC_H/2, slots[int(hm.Material.Grass)])
	probe("snow", idx, MC_W, 56, MC_H/2, slots[int(hm.Material.Snow)])
	probe("rock", idx, MC_W, 46, MC_H/2, slots[int(hm.Material.Rock)])
	probe("scree", idx, MC_W, 18, MC_H/2, slots[int(hm.Material.Scree)])

	// Loaded colourset (shipped default unless --cs): the canonical colours
	// map onto valid, distinct slots for the common materials.
	cs, cs_ok := hm.load_colorset(cs_path, context.temp_allocator)
	if !cs_ok {
		mc_check(fmt.tprintf("load colorset %s", cs_path), false)
		return
	}
	rmats: [hm.MATERIAL_COUNT]u8
	n_distinct := 0
	for m in 0 ..< hm.MATERIAL_COUNT {
		rgb := hm.MATERIAL_RGB[m]
		pix := [4]u8{rgb[0], rgb[1], rgb[2], 255}
		img := hm.ImageRGBA {
			width       = 1,
			height      = 1,
			pixel_bytes = 4,
			rgba        = pix[:],
		}
		one, ok := hm.map_colors(img, cs, context.temp_allocator)
		if !ok || len(one) != 1 {
			mc_check(fmt.tprintf("map %s onto colourset", hm.MATERIAL_NAME[m]), false)
			return
		}
		rmats[m] = one[0]
		if int(one[0]) >= cs.count {
			mc_check(fmt.tprintf("%s maps inside colourset", hm.MATERIAL_NAME[m]), false)
			return
		}
	}
	// Count distinct mapped slots.
	for m in 0 ..< hm.MATERIAL_COUNT {
		is_new := true
		for k in 0 ..< m {
			if rmats[k] == rmats[m] {
				is_new = false
				break
			}
		}
		if is_new {
			n_distinct += 1
		}
	}
	fmt.printf("colorset (%s) material -> slot:", cs_path)
	for m in 0 ..< hm.MATERIAL_COUNT {
		fmt.printf(" %s=%d", hm.MATERIAL_NAME[m], rmats[m])
	}
	fmt.println()
	mc_check("shipped colorset maps canonical materials to >= 4 distinct slots", n_distinct >= 4)
}

run_materialcheck :: proc(cs_path, out_png: string) -> int {
	mc_fails = 0
	fmt.println("materialcheck: Auto-material rule table + synthetic-field proofs")
	fmt.println("rules: steep>=0.22 rock | h>=0.80 flat snow | <=sea+0.04 sand | shore ring sand | >=0.12 scree | low valley moss / ridge soil / else grass | mid soil")
	mc_rule_checks()
	mc_grid_checks()
	mc_determinism_checks()
	mc_palette_checks(cs_path)
	if out_png != "" {
		sw, sh := 256, 256
		hs := mc_showcase(sw, sh)
		defer delete(hs)
		img := hm.ImageRGBA {
			width       = sw,
			height      = sh,
			pixel_bytes = 4,
			rgba        = make([]u8, sw * sh * 4),
		}
		defer delete(img.rgba)
		hm.material_paint(hs, sw, sh, img.rgba)
		if hm.save_image_png(out_png, img) {
			fmt.printf("ok: wrote showcase -> %s\n", out_png)
		} else {
			fmt.printf("FAIL: cannot write %s\n", out_png)
			mc_fails += 1
		}
	}
	if mc_fails == 0 {
		fmt.println("materialcheck: all checks passed")
		return 0
	}
	fmt.printf("materialcheck: %d check(s) FAILED\n", mc_fails)
	return 1
}
