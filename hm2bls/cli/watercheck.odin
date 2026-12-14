package main

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import hm "../utils"
import a2b "../asset2bls"

// watercheck: headless proofs for the explicit Water level feature.
//
//   1. encoding/decoding round-trips and old/missing values default to Auto
//      (the legacy 5% percentile water table, unchanged);
//   2. explicit levels resolve to the expected height-range plate and reject
//      flat/empty grids;
//   3. synthetic below/above-water grid: zero tree anchors at or below the
//      water level, zero Coral_Atoll coral above it, land trees unchanged
//      against the ungated scatter, deterministic reruns, surface violations 0;
//   4. live preview estimate == the real generate flora count with the same
//      explicit water level, and saves are byte-identical on rerun (the water
//      plane itself is view-only Preview metadata, never a save input);
//   5. Make preserves the Water level setting: Auto (encoded 0) and explicit
//      percent round-trip through --save-settings / --settings unchanged,
//      generation never rewrites the setting, and higher Sea still floods
//      more of the map floor;
//   6. Settings JSON round-trips water_level explicitly and old presets load
//      as Auto (0 = legacy behaviour).

WC_TREE_CLASSES :: bit_set[hm.Flora_Class]{.Tree_Conifer, .Tree_Broadleaf, .Tree_Wet, .Tree_Dry, .Tree_Palm, .Tree_Alien}
WC_CORAL_KINDS :: bit_set[a2b.Asset_Kind]{.Tentacle_Plant, .Jungle_Plant}

Water_Check_State :: struct {
	fail:   int,
	checks: int,
}

wc_expect :: proc(wc: ^Water_Check_State, ok: bool, msg: string) {
	wc.checks += 1
	if !ok {
		wc.fail += 1
		fmt.printf("FAIL: %s\n", msg)
	}
}

wc_floor_count :: proc(hs: []f32) -> int {
	if len(hs) == 0 {
		return 0
	}
	mn := f32(1)
	for v in hs {
		c := clamp(v, 0, 1)
		if c < mn {
			mn = c
		}
	}
	n := 0
	for v in hs {
		if clamp(v, 0, 1) <= mn + 1e-6 {
			n += 1
		}
	}
	return n
}

// Flat low half (the lake/sea floor at plate 0) and flat high half (land at
// max_z): an unambiguous synthetic below/above-water split.
wc_ramp_heights :: proc(w, h, max_z: int) -> []int {
	out := make([]int, w * h)
	half := w / 2
	for y in 0 ..< h {
		for x in 0 ..< w {
			out[y*w+x] = 0 if x < half else max_z
		}
	}
	return out
}

wc_count_tree_land :: proc(ps: []hm.Flora_Placement) -> int {
	n := 0
	for p in ps {
		if p.class in WC_TREE_CLASSES && p.terrain == .Land {
			n += 1
		}
	}
	return n
}

wc_make_heights :: proc(theme, sea, size, seed: int) -> []f32 {
	recipe := hm.PROC_RECIPES[clamp(theme, 0, hm.BIOME_COUNT - 1)]
	sea_user := (50 - f32(clamp(sea, 0, 100))) / 50 * 0.2
	hs := hm.procgen_heights2(size, seed, recipe, 4, 1, sea_user)
	hm.proc_apply_continental_mask(hs, size, size, .None, seed, recipe.amp)
	hm.proc_erode_hydraulic(hs, size, size, 12, 0, u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x12345)
	hm.proc_erode(hs, size, size, 5)
	_ = hm.procgen_stretch_peak(hs)
	return hs
}

wc_run_emit :: proc(
	heights: []int,
	size: int,
	cs: ^hm.Colorset,
	biome: a2b.Biome,
	water_level: int,
	placements: ^[dynamic]hm.Flora_Placement,
	bb: ^strings.Builder,
	violations: ^int,
) -> int {
	ctx := hm.Flora_Ctx {
		heights     = heights,
		w           = size,
		h           = size,
		shape_x     = 1,
		shape_z     = 15,
		cs          = cs,
		bl_id       = 999999,
		biome       = int(biome),
		seed        = hm.FLORA_SEED_GEN,
		density     = 1,
		water_level = water_level,
		placements  = placements,
		surface_violations = violations,
	}
	return hm.flora_emit(bb, ctx)
}

wc_run_ungated :: proc(
	heights: []int,
	size: int,
	cs: ^hm.Colorset,
	biome: a2b.Biome,
	water_level: int,
	all_allow: ^[hm.Flora_Class]hm.Flora_Context,
	no_denies: ^[a2b.Biome]hm.Biome_Habitat,
	placements: ^[dynamic]hm.Flora_Placement,
) {
	ctx := hm.Flora_Ctx {
		heights     = heights,
		w           = size,
		h           = size,
		shape_x     = 1,
		shape_z     = 15,
		cs          = cs,
		bl_id       = 999999,
		biome       = int(biome),
		seed        = hm.FLORA_SEED_GEN,
		density     = 1,
		water_level = water_level,
		placements  = placements,
	}
	fs: hm.Flora_Scatter
	hm.flora_scatter_begin(&fs, ctx)
	defer hm.flora_scatter_end(&fs)
	fs.habitat.classes = all_allow
	fs.habitat.biomes = no_denies
	occ: a2b.Occupancy
	a2b.occupancy_init(&occ)
	defer a2b.occupancy_destroy(&occ)
	save: a2b.Save
	a2b.save_init(&save, fs.acs)
	defer a2b.save_destroy(&save)
	hi := i32(size)
	hm.flora_scatter(&fs, &save, &occ, biome, {0, 0}, {hi, hi}, hm.FLORA_SEED_GEN, 1)
}

wc_status_flora_count :: proc(status: string) -> (n: int, ok: bool) {
	marker := "(flora "
	idx := strings.index(status, marker)
	if idx < 0 {
		return 0, false
	}
	rest := status[idx + len(marker):]
	end := len(rest)
	for i in 0 ..< len(rest) {
		if rest[i] == ',' || rest[i] == ')' {
			end = i
			break
		}
	}
	v, pok := strconv.parse_int(strings.trim_space(rest[:end]))
	return v, pok
}

run_watercheck :: proc(o: Gen_Opts) -> int {
	wc: Water_Check_State
	cs_path := o.cs_path
	if cs_path == "" {
		base := cli_base_dir(context.temp_allocator)
		cs_path, _ = filepath.join({base, "hm2bls", "resources", "colorset_default.txt"}, context.temp_allocator)
	}
	cs, cs_ok := hm.load_colorset(cs_path)
	if !cs_ok {
		fmt.printf("error: cannot load colorset: %s\n", cs_path)
		return 1
	}
	defer hm.colorset_destroy(&cs)

	// --- 1. encoding / decode + legacy default -----------------------------
	{
		a := hm.water_level_decode(hm.water_level_encode(true, 77))
		wc_expect(&wc, a.auto && a.pct == hm.WATER_AUTO_DISPLAY_PCT, "Auto round-trips to Auto (legacy default)")
		b := hm.water_level_decode(hm.water_level_encode(false, 0))
		wc_expect(&wc, !b.auto && b.pct == 0, "explicit 0% round-trips")
		c := hm.water_level_decode(hm.water_level_encode(false, 33))
		wc_expect(&wc, !c.auto && c.pct == 33, "explicit 33% round-trips")
		d := hm.water_level_decode(hm.water_level_encode(false, 100))
		wc_expect(&wc, !d.auto && d.pct == 100, "explicit 100% round-trips")
		old := hm.water_level_decode(0)
		wc_expect(&wc, old.auto, "missing/old water_level (0) loads as Auto")
		bad := hm.water_level_decode(999)
		wc_expect(&wc, bad.auto, "out-of-range water_level falls back to Auto")
	}

	// --- 2. explicit plate resolution + flat guard --------------------------
	{
		ramp := []int{0, 50, 100, 150, 200}
		p0, ok0 := hm.water_pct_plate(ramp, 0)
		p50, ok50 := hm.water_pct_plate(ramp, 50)
		p100, ok100 := hm.water_pct_plate(ramp, 100)
		wc_expect(&wc, ok0 && p0 == 0 && ok50 && p50 == 100 && ok100 && p100 == 200, "height-range percent resolves min/50%/max")
		flat := []int{7, 7, 7, 7}
		_, fok := hm.water_pct_plate(flat, 50)
		wc_expect(&wc, !fok, "flat grid has no water concept")
		// Auto setting must be byte-for-byte the legacy flora_water.
		auto_w := hm.flora_water_for(ramp, 5, 1, hm.water_level_encode(true, 5))
		legacy := hm.flora_water(ramp, 5, 1)
		wc_expect(&wc, auto_w == legacy, "Auto water table equals legacy flora_water")
		exp_w := hm.flora_water_for(ramp, 5, 1, hm.water_level_encode(false, 50))
		wc_expect(&wc, exp_w.valid && exp_w.sea == 100, "explicit water level resolves sea plate 100")
	}

	// --- 3. synthetic below/above-water flora gates -------------------------
	const_w := 96
	const_h := 96
	const_z := 300
	ramp_h := wc_ramp_heights(const_w, const_h, const_z)
	defer delete(ramp_h)
	wl25 := hm.water_level_encode(false, 25) // sea = 75
	wt25 := hm.flora_water_for(ramp_h, const_w, const_h, wl25)
	wc_expect(&wc, wt25.valid && wt25.sea == 75, "synthetic ramp 25% sea = 75")

	all_allow: [hm.Flora_Class]hm.Flora_Context
	for &c in all_allow {
		c = {waterbed = 1, shore = 1, land = 1}
	}
	no_denies: [a2b.Biome]hm.Biome_Habitat

	// Trees: all tree classes denied at/below water; land forests intact.
	bb_a := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&bb_a)
	bb_b := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&bb_b)
	ps_a: [dynamic]hm.Flora_Placement
	defer delete(ps_a)
	ps_b: [dynamic]hm.Flora_Placement
	defer delete(ps_b)
	va, vb: int
	_ = wc_run_emit(ramp_h, const_w, &cs, .Pine, wl25, &ps_a, &bb_a, &va)
	_ = wc_run_emit(ramp_h, const_w, &cs, .Pine, wl25, &ps_b, &bb_b, &vb)
	wc_expect(&wc, strings.to_string(bb_a) == strings.to_string(bb_b), "synthetic tree emit deterministic")
	wc_expect(&wc, va == 0 && vb == 0, "synthetic tree emit surface_violations == 0")
	tree_at_or_below := 0
	tree_land := 0
	for p in ps_a {
		if p.class not_in WC_TREE_CLASSES {
			continue
		}
		h_at := ramp_h[int(p.at.y)*const_w + int(p.at.x)]
		if h_at <= wt25.sea {
			tree_at_or_below += 1
		}
		if p.terrain == .Land {
			tree_land += 1
		}
	}
	wc_expect(&wc, tree_at_or_below == 0, "zero tree anchors at/below explicit water level")
	wc_expect(&wc, tree_land > 0, "synthetic land forest non-empty")
	before_ps: [dynamic]hm.Flora_Placement
	defer delete(before_ps)
	wc_run_ungated(ramp_h, const_w, &cs, .Pine, wl25, &all_allow, &no_denies, &before_ps)
	wc_expect(&wc, wc_count_tree_land(ps_a[:]) == wc_count_tree_land(before_ps[:]), "land trees unchanged vs ungated scatter")

	// Coral_Atoll: coral (Tentacle_Plant/Jungle_Plant) only at/below water.
	coral_ps: [dynamic]hm.Flora_Placement
	defer delete(coral_ps)
	coral_ps_b: [dynamic]hm.Flora_Placement
	defer delete(coral_ps_b)
	cb_a := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&cb_a)
	cb_b := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&cb_b)
	cv_a, cv_b: int
	_ = wc_run_emit(ramp_h, const_w, &cs, .Coral_Atoll, wl25, &coral_ps, &cb_a, &cv_a)
	_ = wc_run_emit(ramp_h, const_w, &cs, .Coral_Atoll, wl25, &coral_ps_b, &cb_b, &cv_b)
	wc_expect(&wc, strings.to_string(cb_a) == strings.to_string(cb_b), "synthetic coral emit deterministic")
	wc_expect(&wc, cv_a == 0 && cv_b == 0, "synthetic coral emit surface_violations == 0")
	coral_n, coral_above := 0, 0
	for p in coral_ps {
		if p.kind in WC_CORAL_KINDS {
			coral_n += 1
			h_at := ramp_h[int(p.at.y)*const_w + int(p.at.x)]
			if p.terrain != .Waterbed || h_at > wt25.sea {
				coral_above += 1
			}
		}
	}
	wc_expect(&wc, coral_n > 0, "synthetic coral placed below water (non-vacuous)")
	wc_expect(&wc, coral_above == 0, "zero coral above explicit water level")

	// Raising the explicit level must still never let a tree in at/below it.
	wl60 := hm.water_level_encode(false, 60)
	wt60 := hm.flora_water_for(ramp_h, const_w, const_h, wl60)
	ps_hi: [dynamic]hm.Flora_Placement
	defer delete(ps_hi)
	bb_hi := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&bb_hi)
	vhi := 0
	_ = wc_run_emit(ramp_h, const_w, &cs, .Pine, wl60, &ps_hi, &bb_hi, &vhi)
	hi_below := 0
	for p in ps_hi {
		if p.class in WC_TREE_CLASSES {
			h_at := ramp_h[int(p.at.y)*const_w + int(p.at.x)]
			if h_at <= wt60.sea {
				hi_below += 1
			}
		}
	}
	wc_expect(&wc, hi_below == 0 && vhi == 0, "60% water level: zero trees at/below water, violations 0")

	// --- 4. preview estimate == save with explicit water level -------------
	{
		S := 40
		img := hm.ImageRGBA {
			width       = S,
			height      = S,
			pixel_bytes = 4,
			rgba        = make([]u8, S * S * 4),
		}
		cm_img := hm.ImageRGBA {
			width       = S,
			height      = S,
			pixel_bytes = 4,
			rgba        = make([]u8, S * S * 4),
		}
		defer delete(img.rgba)
		defer delete(cm_img.rgba)
		for y in 0 ..< S {
			for x in 0 ..< S {
				i := y*S + x
				h := u8(clamp((x * 220) / (S - 1) + (y * 30) / (S - 1), 0, 255))
				img.rgba[i*4+0] = h
				img.rgba[i*4+1] = h
				img.rgba[i*4+2] = h
				img.rgba[i*4+3] = 255
				cm_img.rgba[i*4+0] = 60
				cm_img.rgba[i*4+1] = u8(90 + (x * 100) / S)
				cm_img.rgba[i*4+2] = 50
				cm_img.rgba[i*4+3] = 255
			}
		}
		wl_prev := hm.water_level_encode(false, 20)
		p := hm.Generate_Params {
			hm_path = "",
			cm_path = "",
			cs_path = cs_path,
			out_path = "",
			target_w = S,
			target_l = S,
			max_z = 100,
			step = 1,
			bl_id = 999999,
			do_ground = false,
			do_gapfill = true,
			do_optimize = false,
			write_owner = false,
			preset = .Default,
			modter_size = 8,
			modter_gran = 4,
			modter_smooth = 0,
			print_name = "",
			hm_override = img,
			use_hm_override = true,
			cm_override = cm_img,
			use_cm_override = true,
			flora = true,
			flora_biome = int(a2b.Biome.Grasslands),
			flora_seed = hm.FLORA_SEED_GEN,
			flora_density = 1,
			water_level = wl_prev,
			colour_source = .File,
		}
		pv, pok := hm.preview_compute(
			"", "", cs_path,
			S, S, 100, 1,
			.Default,
			8,
			4,
			0,
			999999,
			false, true, false, false,
			true,
			"",
			true,
			int(a2b.Biome.Grasslands),
			hm.FLORA_SEED_GEN,
			f32(1),
			S, S,
			img, true,
			cm_img, true,
			nil,
			false, false,
			.File, 0,
			context.allocator,
			false, 0,
			false, 0, nil,
			wl_prev,
		)
		defer hm.preview_free(&pv)
		wc_expect(&wc, pok, "preview_compute with explicit water level succeeds")
		wc_expect(&wc, pv.water_valid, "preview carries a valid water plane level")
		if pok && pv.water_valid && pv.hmax > pv.hmin {
			want_sea := pv.hmin + int(math.floor(f64(pv.hmax - pv.hmin) * 20.0 / 100.0))
			wc_expect(&wc, pv.water_plate == want_sea, "preview water plate matches 20% of preview height range")
		}
		dir := fmt.tprintf("/tmp/opencode/hm2bls_watercheck_%d", os.get_pid())
		os.remove_all(dir)
		os.make_directory(dir)
		out1, _ := filepath.join({dir, "a.bls"}, context.temp_allocator)
		out2, _ := filepath.join({dir, "b.bls"}, context.temp_allocator)
		p.out_path = out1
		st1, ok1 := hm.generate(p)
		p.out_path = out2
		st2, ok2 := hm.generate(p)
		wc_expect(&wc, ok1 && ok2, "generate with explicit water level succeeds")
		fc1, fok1 := wc_status_flora_count(st1)
		fc2, fok2 := wc_status_flora_count(st2)
		pvs_ok := fok1 && fok2 && fc1 == pv.est_flora && fc1 == fc2
		if !pvs_ok {
			fmt.printf("  detail: st1='%s' st2='%s' est=%d fc1=%d fc2=%d\n", st1, st2, pv.est_flora, fc1, fc2)
		}
		wc_expect(&wc, pvs_ok, "preview flora estimate == save flora count (preview == save)")
		wc_expect(&wc, strings.contains(st1, "surface violations 0"), "generate surface_violations == 0")
		b1, r1 := os.read_entire_file(out1, context.temp_allocator)
		b2, r2 := os.read_entire_file(out2, context.temp_allocator)
		wc_expect(&wc, r1 == nil && r2 == nil && len(b1) == len(b2) && string(b1) == string(b2), "explicit-water saves byte-identical on rerun")
		// The water plane is Preview metadata only: generate's params carry
		// no plane toggle, so flipping the view can never change save bytes.
		os.remove_all(dir)
	}

	// --- 5. Make preserves Water level; Sea still shapes terrain -----------
	{
		// CLI default: Auto stays encoded 0 (legacy 5% percentile), never an
		// explicit 0% level (encoded 1) — the reported regression.
		def_o := default_opts()
		wc_expect(&wc, def_o.water_auto && def_o.water_pct == hm.WATER_AUTO_DISPLAY_PCT,
			"CLI default opts keep Water level Auto")
		wc_expect(&wc, hm.water_level_encode(true, hm.WATER_AUTO_DISPLAY_PCT) == 0,
			"CLI Auto encodes water_level 0 (not explicit 0%)")

		// Settings load -> opts -> settings round-trips both Auto and
		// explicit water percent untouched.
		exp_s := hm.Settings{version = hm.SETTINGS_VERSION, water_level = hm.water_level_encode(false, 25)}
		exp_o := default_opts()
		apply_settings_to_opts(&exp_o, exp_s)
		exp_rt := hm.water_level_decode(opts_to_settings(exp_o).water_level)
		wc_expect(&wc, !exp_o.water_auto && exp_o.water_pct == 25 && !exp_rt.auto && exp_rt.pct == 25,
			"CLI settings load -> opts -> settings preserves explicit 25%")
		auto_s := hm.Settings{version = hm.SETTINGS_VERSION, water_level = 0}
		auto_o := default_opts()
		apply_settings_to_opts(&auto_o, auto_s)
		wc_expect(&wc, auto_o.water_auto && opts_to_settings(auto_o).water_level == 0,
			"CLI settings load -> opts -> settings preserves Auto (0)")

		// Regression proof through the real make pipeline: default make with
		// --save-settings must keep Auto (water_level 0) after generation (no
		// derived override / post-make rewrite), and explicit --water 25 must
		// stay 25% (encoded 26).
		dir := fmt.tprintf("/tmp/opencode/hm2bls_watercheck_make_%d", os.get_pid())
		os.remove_all(dir)
		os.make_directory(dir)

		out_a, _ := filepath.join({dir, "make_auto.bls"}, context.temp_allocator)
		set_a, _ := filepath.join({dir, "make_auto.json"}, context.temp_allocator)
		args_a := []string{
			"--cs", cs_path, "--out", out_a, "--size", "48", "--seed", "1234",
			"--theme", "Pine", "--save-settings", set_a,
		}
		o_a, pa_ok := setup_opts(args_a)
		run_a_ok := pa_ok && run_make(o_a) == 0
		sa, la_ok := load_settings_ref(set_a)
		wa := hm.water_level_decode(sa.water_level)
		wc_expect(&wc, run_a_ok && la_ok && sa.water_level == 0 && wa.auto,
			"regression: make default + --save-settings writes Auto (water_level 0, not explicit 0%)")

		out_b, _ := filepath.join({dir, "make_25.bls"}, context.temp_allocator)
		set_b, _ := filepath.join({dir, "make_25.json"}, context.temp_allocator)
		args_b := []string{
			"--cs", cs_path, "--out", out_b, "--size", "48", "--seed", "1234",
			"--theme", "Pine", "--water", "25", "--save-settings", set_b,
		}
		o_b, pb_ok := setup_opts(args_b)
		run_b_ok := pb_ok && run_make(o_b) == 0
		sb, lb_ok := load_settings_ref(set_b)
		wb := hm.water_level_decode(sb.water_level)
		wc_expect(&wc, run_b_ok && lb_ok && sb.water_level == 26 && !wb.auto && wb.pct == 25,
			"regression: make --water 25 + --save-settings preserves explicit 25% (water_level 26)")
		wc_expect(&wc, hm.water_level_encode(o_b.water_auto, o_b.water_pct) == 26,
			"Make explicit --water 25 feeds generate/params as encoded 26")
		os.remove_all(dir)

		// Higher Sea still floods more of the generated map floor.
		MS := 96
		hs_dry := wc_make_heights(int(a2b.Biome.Swamp), 10, MS, 1234)
		hs_wet := wc_make_heights(int(a2b.Biome.Swamp), 90, MS, 1234)
		defer delete(hs_dry)
		defer delete(hs_wet)
		wc_expect(&wc, wc_floor_count(hs_wet) > wc_floor_count(hs_dry), "Make: higher Sea floods more of the map")
	}

	// --- 6. Settings JSON round-trip + old presets -------------------------
	{
		s := hm.Settings {
			version = hm.SETTINGS_VERSION,
			target_w = 64,
			water_level = hm.water_level_encode(false, 37),
		}
		data, err := json.marshal(s, {pretty = true, use_spaces = true}, context.temp_allocator)
		wc_expect(&wc, err == nil && strings.contains(string(data), "\"water_level\""), "Settings JSON carries water_level")
		parsed: hm.Settings
		uerr := json.unmarshal(data, &parsed)
		wl := hm.water_level_decode(parsed.water_level)
		wc_expect(&wc, uerr == nil && !wl.auto && wl.pct == 37, "Settings JSON water_level round-trips")
		old_json := `{"version":1,"target_w":64}`
		old_s: hm.Settings
		oerr := json.unmarshal(transmute([]u8)old_json, &old_s)
		owl := hm.water_level_decode(old_s.water_level)
		wc_expect(&wc, oerr == nil && owl.auto, "old preset JSON loads as Auto (legacy behaviour)")
		dir := fmt.tprintf("/tmp/opencode/hm2bls_watercheck_s_%d", os.get_pid())
		os.remove_all(dir)
		os.set_env(hm.PRESETS_DIR_ENV, dir)
		if hm.settings_ensure_dir() {
			ok_save := hm.settings_save("watercheck_rt", s)
			loaded, lok := hm.settings_load("watercheck_rt", context.temp_allocator)
			lwl := hm.water_level_decode(loaded.water_level)
			wc_expect(&wc, ok_save && lok && !lwl.auto && lwl.pct == 37, "preset file round-trips water_level")
			_ = hm.settings_delete("watercheck_rt")
		} else {
			wc_expect(&wc, false, "temp presets dir created")
		}
		os.remove_all(dir)
	}

	if wc.fail > 0 {
		fmt.printf("watercheck: FAIL (%d/%d checks failed)\n", wc.fail, wc.checks)
		return 1
	}
	fmt.printf(
		"watercheck: ok (%d checks: encoding/legacy default, explicit plate, synthetic trees/coral gates + land forests, determinism, preview == save + byte-identical rerun, Make preserves Water level + Sea, Settings round-trip)\n",
		wc.checks,
	)
	return 0
}
