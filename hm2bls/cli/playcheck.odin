package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import hm "../utils"

// playcheck: headless acceptance sweep for the P3 Playability pass.
//
// For every swept map (several themes x presets x sizes 128..512) it proves:
//   1. off = baseline bytes: playable=false output is a valid save (strict
//      structural validator), deterministic across reruns, and unchanged when
//      the play-step knob changes while the pass is off;
//   2. playable=true output is a valid save, deterministic, and differs from
//      the off bytes exactly when the route was carved (an already walkable
//      map stays byte-identical);
//   3. a shore-to-peak walking route exists after the pass (report.route_ok),
//      with the documented climb limit (play_step * cell pitch) and the
//      cliff cells/percent/faces reported (cliff counts recomputed by the
//      pass itself over the final carvable grid);
//   4. preview estimate == save: preview_compute with the same parameters
//      (overrides included) has est_bricks equal to the save's Linecount and
//      the same route/cliff report;
//   5. route coverage (reachable percent) and cliff totals are printed for
//      the PR report.
//
// Exit 0 when every case passes, 1 otherwise.

Playcheck_Case :: struct {
	theme:  int,
	preset: hm.Brick_Preset,
	size:   int,
	gran:   int,
}

Playcheck_Grids :: struct {
	hm_img: hm.ImageRGBA,
	cm_img: hm.ImageRGBA,
}

playcheck_join :: proc(a, b: string) -> string {
	return fmt.tprintf("%s/%s", a, b)
}

playcheck_tmp_dir :: proc() -> string {
	root := fuzz_tmp_root()
	dir := playcheck_join(root, "hm2bls_playcheck")
	_ = os.remove_all(dir)
	_ = os.make_directory(dir)
	return dir
}

playcheck_make_grids :: proc(theme, size, seed: int) -> Playcheck_Grids {
	recipe := hm.PROC_RECIPES[clamp(theme, 0, hm.BIOME_COUNT - 1)]
	hs := hm.procgen_heights2(size, seed, recipe, 4, 1.0 / 3, 0)
	defer delete(hs)
	hm.proc_erode_hydraulic(
		hs,
		size,
		size,
		12,
		0,
		u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x12345,
	)
	hm.proc_erode(hs, size, size, 5)
	height_ref := hm.procgen_stretch_peak(hs)
	out := Playcheck_Grids{
		hm_img = hm.ImageRGBA{
			width = size,
			height = size,
			pixel_bytes = 4,
			rgba = make([]u8, size * size * 4),
			h16 = make([]u16, size * size),
		},
		cm_img = hm.ImageRGBA{
			width = size,
			height = size,
			pixel_bytes = 4,
			rgba = make([]u8, size * size * 4),
		},
	}
	for i in 0 ..< size * size {
		v := u8(clamp(int(hs[i] * 255 + 0.5), 0, 255))
		off := i * 4
		out.hm_img.rgba[off] = v
		out.hm_img.rgba[off + 1] = v
		out.hm_img.rgba[off + 2] = v
		out.hm_img.rgba[off + 3] = 255
		out.hm_img.h16[i] = u16(clamp(hs[i] * 65535.0 + 0.5, 0, 65535))
	}
	hs2, hs2_ok := hm.heights_f32_from_image(out.hm_img)
	if !hs2_ok {
		return out
	}
	defer delete(hs2)
	hm.biome_paint(hs2, size, size, theme, seed, out.cm_img.rgba, nil, nil, height_ref)
	return out
}

playcheck_grids_free :: proc(g: ^Playcheck_Grids) {
	if g.hm_img.rgba != nil {
		delete(g.hm_img.rgba)
	}
	if g.hm_img.h16 != nil {
		delete(g.hm_img.h16)
	}
	if g.cm_img.rgba != nil {
		delete(g.cm_img.rgba)
	}
	g^ = {}
}

playcheck_params :: proc(
	g: ^Playcheck_Grids,
	theme, size: int,
	preset: hm.Brick_Preset,
	gran: int,
	cs_path, out_path: string,
	playable: bool,
	play_step: int,
) -> hm.Generate_Params {
	return hm.Generate_Params{
		cs_path = cs_path,
		out_path = out_path,
		target_w = size,
		target_l = size,
		max_z = 300,
		step = 1,
		bl_id = 999999,
		do_ground = false,
		do_gapfill = true,
		do_optimize = false,
		preset = preset,
		write_owner = false,
		modter_wedges = true,
		modter_size = 8,
		modter_gran = gran,
		modter_smooth = 0,
		print_name = "Letters/-space",
		hm_override = g.hm_img,
		use_hm_override = true,
		cm_override = g.cm_img,
		use_cm_override = true,
		flora = false,
		flora_biome = theme,
		flora_seed = hm.flora_seed(1234),
		flora_density = 1,
		perceptual_colour = false,
		colour_dither = false,
		hillshade = false,
		slope_tint = false,
		colour_source = .File,
		colour_theme = theme,
		colour_seed = 0,
		lod = false,
		budget = 0,
		playable = playable,
		play_step = play_step,
	}
}

playcheck_status_bricks :: proc(status: string) -> int {
	sp := strings.index_byte(status, ' ')
	if sp <= 0 {
		return -1
	}
	n, ok := strconv.parse_int(status[:sp])
	if !ok {
		return -1
	}
	return n
}

playcheck_preset_name :: proc(p: hm.Brick_Preset) -> string {
	switch p {
	case .Default:
		return "default"
	case .Mini:
		return "mini"
	case .Mini_Tall:
		return "minitall"
	case .ModTerLayered:
		return "layered"
	case .ModTerFull:
		return "full"
	}
	return "?"
}

playcheck_preview :: proc(
	g: ^Playcheck_Grids,
	theme, size: int,
	preset: hm.Brick_Preset,
	gran: int,
	cs_path: string,
	play_step: int,
) -> (pv: hm.Preview, ok: bool) {
	return hm.preview_compute(
		"",
		"",
		cs_path,
		size,
		size,
		300,
		1,
		preset,
		8,
		gran,
		0,
		999999,
		false,
		true,
		false,
		false,
		true,
		"Letters/-space",
		false,
		theme,
		hm.flora_seed(1234),
		1,
		size,
		size,
		g.hm_img,
		true,
		g.cm_img,
		true,
		nil,
		false,
		false,
		false,
		false,
		.File,
		theme,
		context.allocator,
		false,
		0,
		true,
		play_step,
	)
}

playcheck_check :: proc(name: string, ok: bool, fail: ^int) {
	if ok {
		fmt.printf("  ok: %s\n", name)
	} else {
		fmt.printf("  FAIL: %s\n", name)
		fail^ += 1
	}
}

run_playcheck :: proc(o: Gen_Opts) -> int {
	cs_path := o.cs_path
	if cs_path == "" {
		base := cli_base_dir(context.temp_allocator)
		cs_path, _ = filepath.join(
			{base, "hm2bls", "resources", "colorset_default.txt"},
			context.temp_allocator,
		)
	}
	cs_owned := strings.clone(cs_path, context.allocator)
	defer delete(cs_owned)
	cs_path = cs_owned
	dir := strings.clone(playcheck_tmp_dir(), context.allocator)
	defer {
		os.remove_all(dir)
		delete(dir)
	}
	off_path := strings.clone(playcheck_join(dir, "off.bls"), context.allocator)
	off2_path := strings.clone(playcheck_join(dir, "off2.bls"), context.allocator)
	on_path := strings.clone(playcheck_join(dir, "on.bls"), context.allocator)
	on2_path := strings.clone(playcheck_join(dir, "on2.bls"), context.allocator)
	defer delete(off_path)
	defer delete(off2_path)
	defer delete(on_path)
	defer delete(on2_path)

	seed := o.proc_seed
	if seed == 0 {
		seed = 1234
	}
	play_step := hm.play_step_valid(o.play_step)
	themes128 := [4]int{0, 13, 9, 6} // Grasslands, Canyon, Snowfield, Beach
	presets := [5]hm.Brick_Preset{.Default, .Mini, .Mini_Tall, .ModTerLayered, .ModTerFull}
	cases := make([dynamic]Playcheck_Case, 0, 32)
	for t in themes128 {
		for p in presets {
			append(&cases, Playcheck_Case{theme = t, preset = p, size = 128, gran = 4})
		}
	}
	// Larger sweeps (256 / 512) across classic + ModTer presets.
	append(&cases, Playcheck_Case{theme = 13, preset = .Default, size = 256, gran = 4})
	append(&cases, Playcheck_Case{theme = 6, preset = .ModTerLayered, size = 256, gran = 4})
	append(&cases, Playcheck_Case{theme = 13, preset = .ModTerFull, size = 256, gran = 4})
	append(&cases, Playcheck_Case{theme = 11, preset = .Default, size = 512, gran = 4})
	append(&cases, Playcheck_Case{theme = 4, preset = .Mini, size = 512, gran = 4})

	start := time.now()
	fail := 0
	for c, ci in cases {
		g := playcheck_make_grids(c.theme, c.size, seed)
		theme_name := hm.BIOME_TABLE[c.theme].name
		fmt.printf(
			"[%d/%d] %s %s %dx%d (gran %d, step %d)\n",
			ci + 1,
			len(cases),
			theme_name,
			playcheck_preset_name(c.preset),
			c.size,
			c.size,
			c.gran,
			play_step,
		)

		// 1) off baseline: valid, deterministic, independent of the knob.
		p_off := playcheck_params(&g, c.theme, c.size, c.preset, c.gran, cs_path, off_path, false, play_step)
		st_off, ok_off := hm.generate(p_off)
		playcheck_check("off generate ok", ok_off, &fail)
		v_off, why_off := validate_bls(off_path, false)
		playcheck_check("off save valid" if v_off else fmt.tprintf("off save valid (%s)", why_off), v_off, &fail)
		p_off2 := playcheck_params(&g, c.theme, c.size, c.preset, c.gran, cs_path, off2_path, false, 57)
		st_off2, ok_off2 := hm.generate(p_off2)
		playcheck_check("off second generate ok", ok_off2, &fail)
		playcheck_check("off deterministic + knob ignored", fuzz_files_equal(off_path, off2_path), &fail)
		_ = st_off
		_ = st_off2

		// 2) playable on: valid, deterministic, route exists.
		rep: hm.Play_Report
		p_on := playcheck_params(&g, c.theme, c.size, c.preset, c.gran, cs_path, on_path, true, play_step)
		p_on.play_out = &rep
		st_on, ok_on := hm.generate(p_on)
		playcheck_check("playable generate ok", ok_on, &fail)
		v_on, why_on := validate_bls(on_path, false)
		playcheck_check("playable save valid" if v_on else fmt.tprintf("playable save valid (%s)", why_on), v_on, &fail)
		on_bricks := playcheck_status_bricks(st_on)
		playcheck_check("playable bricks parsed", on_bricks > 0, &fail)
		playcheck_check("report active", rep.active, &fail)
		playcheck_check("shore-to-peak route exists", rep.route_ok, &fail)
		expected_pitch := 1
		switch c.preset {
		case .Default:
			expected_pitch = 1
		case .Mini, .Mini_Tall:
			expected_pitch = 4
		case .ModTerLayered:
			expected_pitch = 8
		case .ModTerFull:
			expected_pitch = c.gran
		}
		playcheck_check(
			"climb limit = step * pitch",
			rep.climb_limit == play_step * expected_pitch && rep.pitch_studs == expected_pitch,
			&fail,
		)
		playcheck_check(
			"cliff report counts finite/sane",
			rep.cliff_before_cells >= 0 && rep.cliff_before_cells <= rep.cells &&
			rep.cliff_after_cells >= 0 && rep.cliff_after_cells <= rep.cells &&
			rep.cliff_after_pct >= 0 && rep.cliff_after_pct <= 100 &&
			rep.reachable_cells >= 1 && rep.reachable_cells <= rep.cells,
			&fail,
		)
		playcheck_check(
			"output differs only when carved",
			rep.route_carved > 0 \
				? !fuzz_files_equal(off_path, on_path) \
				: fuzz_files_equal(off_path, on_path),
			&fail,
		)
		p_on2 := playcheck_params(&g, c.theme, c.size, c.preset, c.gran, cs_path, on2_path, true, play_step)
		_, ok_on2 := hm.generate(p_on2)
		playcheck_check("playable second generate ok", ok_on2, &fail)
		playcheck_check("playable deterministic", fuzz_files_equal(on_path, on2_path), &fail)

		// 3) preview estimate == save + same playability report.
		pv, pv_ok := playcheck_preview(&g, c.theme, c.size, c.preset, c.gran, cs_path, play_step)
		playcheck_check("preview ok", pv_ok, &fail)
		if pv_ok {
			playcheck_check(
				fmt.tprintf("preview est_bricks == save (%d == %d)", pv.est_bricks, on_bricks),
				pv.est_bricks == on_bricks,
				&fail,
			)
			playcheck_check(
				"preview play report == save report",
				pv.play.active == rep.active &&
				pv.play.route_ok == rep.route_ok &&
				pv.play.route_len == rep.route_len &&
				pv.play.route_carved == rep.route_carved &&
				pv.play.cliff_after_cells == rep.cliff_after_cells &&
				pv.play.cliff_after_edges == rep.cliff_after_edges,
				&fail,
			)
			hm.preview_free(&pv)
		}
		fmt.printf(
			"  report: route=%v existing=%v steps=%d carved=%d cliffs=%.1f%% before=%.1f%% (%d cells, %d faces) coverage=%.1f%% bricks=%d\n",
			rep.route_ok,
			rep.had_route_before,
			rep.route_len,
			rep.route_carved,
			rep.cliff_after_pct,
			rep.cliff_before_pct,
			rep.cliff_after_cells,
			rep.cliff_after_edges,
			rep.reachable_pct,
			on_bricks,
		)
		playcheck_grids_free(&g)
		free_all(context.temp_allocator)
	}

	el := time.since(start)
	fmt.printf(
		"playcheck: %d maps, %d failures, %.2fs\n",
		len(cases),
		fail,
		time.duration_seconds(el),
	)
	return 0 if fail == 0 else 1
}
