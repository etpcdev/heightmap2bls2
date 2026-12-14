package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import hm "../utils"

// hydrocheck: headless acceptance sweep for river networks + lake flooding.
//
// Proves on synthetic fields and swept Make-tab maps:
//   1. off = identity (both toggles false leaves heights/colours untouched);
//   2. determinism (same seed + params -> byte-identical grids/masks);
//   3. lakes: flooded cells flat at the plane + water slot, dry land
//      unchanged (lakes-only run);
//   4. rivers: every river centre cell has a flow path to a sink (water or
//      map edge), every downstream step is non-increasing (no uphill), the
//      parent chain is acyclic, and the path stays on river centre cells;
//   5. synthetic depression/ridge field also routes without uphill;
//   6. preview == save on a 48x48 map with rivers + lakes (terrain columns
//      and colours reconstructed from the emitted .bls match preview);
//   7. generated saves pass the structural validator and have no duplicate
//      brick positions.

Hydro_Sweep_Row :: struct {
	name:          string,
	rivers:        int,
	channel:       int,
	flooded:       int,
	bank:          int,
	changed:       int,
	det_ok:        bool,
	off_ok:        bool,
	lakes_ok:      bool,
	dry_ok:        bool,
	river_ok:      bool,
	channel_ok:    bool,
	to_water:      int,
	to_edge:       int,
}

hydrocheck_check :: proc(name: string, ok: bool, fail: ^int) {
	if ok {
		fmt.printf("ok: %s\n", name)
	} else {
		fmt.printf("FAIL: %s\n", name)
		fail^ += 1
	}
}

hydrocheck_int_equal :: proc(a, b: []int) -> bool {
	if len(a) != len(b) {
		return false
	}
	for v, i in a {
		if v != b[i] {
			return false
		}
	}
	return true
}

hydrocheck_u8_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for v, i in a {
		if v != b[i] {
			return false
		}
	}
	return true
}

hydrocheck_bool_equal :: proc(a, b: []bool) -> bool {
	if len(a) != len(b) {
		return false
	}
	for v, i in a {
		if v != b[i] {
			return false
		}
	}
	return true
}

hydrocheck_is_boundary :: proc(i, w, h: int) -> bool {
	r := i / w
	c := i % w
	return r == 0 || r == h - 1 || c == 0 || c == w - 1
}

// hydrocheck_river_ok verifies the flow-network invariants using the masks
// and height grid hydro_apply produced. Returns (ok, paths_to_water,
// paths_to_edge).
hydrocheck_river_ok :: proc(
	heights: []int,
	w, h: int,
	res: hm.Hydro_Result,
) -> (ok: bool, to_water: int, to_edge: int) {
	ok = true
	n := w * h
	if res.flow_parent == nil || res.flow_rank == nil || res.river_center == nil {
		return false, 0, 0
	}
	for i in 0 ..< n {
		if !res.river_center[i] {
			continue
		}
		cur := i
		steps := 0
		sunk := false
		for steps <= n {
			p := res.flow_parent[cur]
			if p < 0 {
				// cur is a sink seed: must be map edge or water cell.
				is_w := res.water != nil && res.water[cur]
				is_b := hydrocheck_is_boundary(cur, w, h)
				if !is_w && !is_b {
					return false, to_water, to_edge
				}
				if is_w {
					to_water += 1
				} else {
					to_edge += 1
				}
				sunk = true
				break
			}
			pi := int(p)
			if !(res.flow_rank[pi] < res.flow_rank[cur]) {
				return false, to_water, to_edge
			}
			if heights[pi] > heights[cur] {
				return false, to_water, to_edge // uphill segment
			}
			if res.water != nil && res.water[pi] {
				// terminates at the lake surface (which is <= the channel).
				to_water += 1
				sunk = true
				break
			}
			if !res.river_center[pi] {
				return false, to_water, to_edge // river path broke
			}
			cur = pi
			steps += 1
		}
		if !sunk {
			return false, to_water, to_edge
		}
	}
	return ok, to_water, to_edge
}

hydrocheck_make_heights :: proc(theme, size, seed, max_z: int) -> []int {
	recipe := hm.PROC_RECIPES[clamp(theme, 0, hm.BIOME_COUNT - 1)]
	hs := hm.procgen_heights2(size, seed, recipe, 4, 1, 0)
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
	_ = hm.procgen_stretch_peak(hs)
	img := hm.ImageRGBA {
		width       = size,
		height      = size,
		pixel_bytes = 4,
		rgba        = make([]u8, size * size * 4),
		h16         = make([]u16, size * size),
	}
	defer delete(img.rgba)
	defer delete(img.h16)
	for v, i in hs {
		g := u8(clamp(int(v * 255 + 0.5), 0, 255))
		img.rgba[i*4+0] = g
		img.rgba[i*4+1] = g
		img.rgba[i*4+2] = g
		img.rgba[i*4+3] = 255
		img.h16[i] = u16(clamp(v * 65535.0 + 0.5, 0, 65535))
	}
	hf, ok := hm.heights_f32_from_image(img, context.temp_allocator)
	if !ok {
		return nil
	}
	for v, i in hf {
		hf[i] = v * 255.0
	}
	hm.finalize_heights_f32(hf, max_z, 1, false, .Default, 8)
	out := make([]int, size * size)
	for v, i in hf {
		out[i] = int(math.round(f64(v)))
	}
	return out
}

hydrocheck_synthetic_indices :: proc(h: []int, ncolors: int) -> []u8 {
	out := make([]u8, len(h))
	for v, i in h {
		out[i] = u8((i + v) % max(ncolors, 1))
	}
	return out
}

// hydrocheck_run_one applies hydro to a copy of `orig` (and a synthetic
// index grid), verifying off identity, determinism, lake and river
// invariants. Returns row stats.
hydrocheck_run_one :: proc(
	name: string,
	orig: []int,
	w, h: int,
	p: hm.Hydro_Params,
	roles: hm.Hydro_Roles,
	cs: ^hm.Colorset,
	floor, quantum: int,
	fail: ^int,
) -> Hydro_Sweep_Row {
	n := w * h
	row := Hydro_Sweep_Row{name = name}
	idx_orig := hydrocheck_synthetic_indices(orig, cs.count)
	defer delete(idx_orig)

	// 1. Off identity.
	off_h := make([]int, n)
	defer delete(off_h)
	copy(off_h, orig[:n])
	off_i := make([]u8, n)
	defer delete(off_i)
	copy(off_i, idx_orig)
	off_res, off_ok := hm.hydro_apply(off_h, off_i, w, h, hm.Hydro_Params{}, roles, floor, quantum)
	row.off_ok = off_ok &&
		hydrocheck_int_equal(off_h, orig[:n]) &&
		hydrocheck_u8_equal(off_i, idx_orig) &&
		off_res.water == nil && off_res.river_center == nil
	hm.hydro_result_destroy(&off_res)

	// 2. Apply twice for determinism.
	h1 := make([]int, n)
	defer delete(h1)
	copy(h1, orig[:n])
	i1 := make([]u8, n)
	defer delete(i1)
	copy(i1, idx_orig)
	r1, ok1 := hm.hydro_apply(h1, i1, w, h, p, roles, floor, quantum)
	h2 := make([]int, n)
	defer delete(h2)
	copy(h2, orig[:n])
	i2 := make([]u8, n)
	defer delete(i2)
	copy(i2, idx_orig)
	r2, ok2 := hm.hydro_apply(h2, i2, w, h, p, roles, floor, quantum)
	row.det_ok = ok1 && ok2 &&
		hydrocheck_int_equal(h1, h2) &&
		hydrocheck_u8_equal(i1, i2) &&
		hydrocheck_bool_equal(r1.river_center, r2.river_center) &&
		hydrocheck_bool_equal(r1.river_bank, r2.river_bank) &&
		hydrocheck_bool_equal(r1.water, r2.water)
	hm.hydro_result_destroy(&r2)

	if !ok1 {
		hydrocheck_check(fmt.tprintf("%s: hydro_apply ok", name), false, fail)
		hm.hydro_result_destroy(&r1)
		return row
	}

	row.rivers = r1.river_cells
	row.channel = r1.channel_cells
	row.flooded = r1.flooded
	row.bank = r1.bank_cells
	changed := 0
	for v, i in h1 {
		if v != orig[i] || i1[i] != idx_orig[i] {
			changed += 1
		}
	}
	row.changed = changed

	// 4a. Channel-only water colouring: only lake cells and carved river
	// channel cells may be recoloured (to the water slot); every bank cell
	// and every land cell outside the channel keeps its original colour (no
	// sand/soil role painting). Every river centre is inside the channel.
	channel_ok := true
	if p.rivers {
		if r1.river_channel == nil {
			channel_ok = false
		} else {
			if r1.channel_cells < r1.river_cells {
				channel_ok = false
			}
			channel_seen := 0
			for i in 0 ..< n {
				is_lake := r1.water != nil && r1.water[i]
				is_channel := r1.river_channel[i]
				if is_channel {
					channel_seen += 1
				}
				if r1.river_center[i] && !is_channel {
					channel_ok = false
				}
				if is_channel {
					if is_lake || i1[i] != roles.water {
						channel_ok = false
					}
				} else if is_lake {
					if i1[i] != roles.water {
						channel_ok = false
					}
				} else if i1[i] != idx_orig[i] {
					// Land/bank outside the channel: original colour kept.
					channel_ok = false
				}
				if r1.river_bank != nil && r1.river_bank[i] {
					if is_channel || i1[i] != idx_orig[i] {
						channel_ok = false
					}
				}
			}
			if channel_seen != r1.channel_cells {
				channel_ok = false
			}
		}
	}
	row.channel_ok = channel_ok

	// 3. Lakes: flooded flat at plane + water slot; dry land unchanged in a
	// lakes-only run.
	if p.lakes {
		lp := p
		lp.rivers = false
		lh := make([]int, n)
		defer delete(lh)
		copy(lh, orig[:n])
		li := make([]u8, n)
		defer delete(li)
		copy(li, idx_orig)
		lr, lok := hm.hydro_apply(lh, li, w, h, lp, roles, floor, quantum)
		lakes_ok := lok
		dry_ok := lok
		if lok {
			plane := lr.plane
			for i in 0 ..< n {
				if orig[i] < plane {
					if lh[i] != plane || !lr.water[i] || li[i] != roles.water {
						lakes_ok = false
					}
				} else {
					if lh[i] != orig[i] || li[i] != idx_orig[i] || lr.water[i] {
						dry_ok = false
					}
				}
			}
		}
		row.lakes_ok = lakes_ok
		row.dry_ok = dry_ok
		hm.hydro_result_destroy(&lr)

		// Combined lakes+rivers: every flooded cell stayed at the plane with
		// the water colour.
		if p.rivers && r1.water != nil {
			for i in 0 ..< n {
				if r1.water[i] {
					if h1[i] != r1.plane || i1[i] != roles.water {
						row.lakes_ok = false
					}
				}
			}
		}
	} else {
		row.lakes_ok = true
		row.dry_ok = true
	}

	// 4. Rivers: continuity, no uphill, reaches sink.
	if p.rivers {
		rok, tw, te := hydrocheck_river_ok(h1, w, h, r1)
		// Carving must actually change something when there are river cells
		// and the terrain has any room below the river floor.
		if r1.river_cells > 0 && changed == 0 && !p.lakes {
			rok = false
		}
		// Parent rank must be acyclic for every cell (not just river cells).
		if r1.flow_parent != nil && r1.flow_rank != nil {
			for i in 0 ..< n {
				pi := r1.flow_parent[i]
				if pi >= 0 && !(r1.flow_rank[int(pi)] < r1.flow_rank[i]) {
					rok = false
				}
			}
		}
		row.river_ok = rok
		row.to_water = tw
		row.to_edge = te
	} else {
		row.river_ok = true
	}
	hm.hydro_result_destroy(&r1)
	return row
}

// hydrocheck_preview_save proves preview == save for rivers+lakes on a small
// map with no preview cap: generates a real .bls from in-memory 48x48
// overrides, runs preview_compute with the same params, then reconstructs
// every terrain column (height + colour) from the save and compares against
// the preview grid (save columns are X-mirrored).
hydrocheck_preview_save :: proc(cs_path: string, cs: ^hm.Colorset, fail: ^int) -> bool {
	W :: 48
	H :: 48
	hm_img := hm.ImageRGBA {
		width       = W,
		height      = H,
		pixel_bytes = 4,
		rgba        = make([]u8, W * H * 4),
	}
	defer delete(hm_img.rgba)
	cm_img := hm.ImageRGBA {
		width       = W,
		height      = H,
		pixel_bytes = 4,
		rgba        = make([]u8, W * H * 4),
	}
	defer delete(cm_img.rgba)
	for y in 0 ..< H {
		for x in 0 ..< W {
			// A bowl + ridge terrain so lakes and rivers both trigger.
			dx := f32(x) / f32(W) - 0.5
			dy := f32(y) / f32(H) - 0.5
			d := math.sqrt(dx * dx + dy * dy) * 2
			base := f32(0.40) + f32(0.16) * (1 - d)
			ridge := f32(0.04) * math.abs(math.sin(f32(x) * 0.23 + f32(y) * 0.11))
			v := clamp(base + ridge + f32(y % 11) * f32(0.003), 0, 1)
			g := u8(v * 255)
			o := (y * W + x) * 4
			hm_img.rgba[o+0] = g
			hm_img.rgba[o+1] = g
			hm_img.rgba[o+2] = g
			hm_img.rgba[o+3] = 255
			cm_img.rgba[o+0] = u8(clamp(60 + x * 3, 0, 255))
			cm_img.rgba[o+1] = u8(clamp(110 + y * 2, 0, 255))
			cm_img.rgba[o+2] = u8(clamp(70 + (x + y), 0, 255))
			cm_img.rgba[o+3] = 255
		}
	}
	tmp_dir := os.get_env("TMPDIR", context.temp_allocator)
	if len(tmp_dir) == 0 {
		tmp_dir = "/tmp/opencode"
	}
	out_path, _ := filepath.join({tmp_dir, "hydrocheck_preview.bls"}, context.temp_allocator)
	hp := hm.Hydro_Params{
		rivers         = true,
		river_strength = 10,
		river_width    = 2,
		lakes          = true,
		lake_level     = hm.HYDRO_LAKE_LEVEL_AUTO,
		lake_level_pct = 30,
	}
	play_out: hm.Play_Report
	p := hm.Generate_Params{
		cs_path         = cs_path,
		out_path        = out_path,
		target_w        = 0,
		target_l        = 0,
		max_z           = 0,
		step            = 1,
		bl_id           = 999999,
		do_gapfill      = true,
		preset          = .Default,
		write_owner     = false,
		hm_override     = hm_img,
		use_hm_override = true,
		cm_override     = cm_img,
		use_cm_override = true,
		flora           = true,
		flora_biome     = 0,
		flora_seed      = 0,
		flora_density   = 1,
		signs           = true,
		sign_print      = hm.SIGN_PRINT_DEF,
		sign_count      = 2,
		no_collide_flora = true,
		playable        = true,
		play_step       = hm.PLAY_STEP_DEFAULT,
		play_out        = &play_out,
		rivers          = hp.rivers,
		river_strength  = hp.river_strength,
		river_width     = hp.river_width,
		lakes           = hp.lakes,
		lake_level      = hp.lake_level,
		lake_level_pct  = hp.lake_level_pct,
	}
	status, gok := hm.generate(p)
	if !gok {
		fmt.printf("  generate failed: %s\n", status)
		return false
	}
	reeds_n := 0
	if ri := strings.index(status, "reeds "); ri >= 0 {
		rest := status[ri+6:]
		if ci := strings.index_byte(rest, ','); ci > 0 {
			if n, nok := strconv.parse_int(rest[:ci]); nok {
				reeds_n = n
			}
		}
	}
	reeds_ok := reeds_n > 0 && strings.contains(status, "surface violations 0")
	v_ok, v_why := validate_bls(out_path, false)
	if !v_ok {
		fmt.printf("  preview save invalid: %s\n", v_why)
		return false
	}
	pv, pok := hm.preview_compute(
		"", "", cs_path,
		0, 0, 0, 1,
		.Default, 8, 4, 0, 999999,
		false, true, false, false, true, "", true,
		0, 0, f32(1),
		W, H,
		hm_img, true,
		cm_img, true,
		nil,
		false, false,
		.File, 0,
		context.allocator,
		false, 0,
		true, hm.PLAY_STEP_DEFAULT,
		nil, 0,
		hp.rivers, hp.river_strength, hp.river_width,
		hp.lakes, hp.lake_level, hp.lake_level_pct,
	)
	if !pok {
		fmt.println("  preview_compute failed")
		return false
	}
	defer hm.preview_free(&pv)
	if pv.w != W || pv.h != H {
		fmt.printf("  preview dims %dx%d != %dx%d\n", pv.w, pv.h, W, H)
		return false
	}

	data, rerr := os.read_entire_file(out_path, context.temp_allocator)
	if rerr != nil {
		return false
	}
	text := string(data)
	found := make([]bool, W * H)
	col_ok := make([]bool, W * H)
	seen_pos := make(map[string]struct{}, context.temp_allocator)
	dup := 0
	brick_lines := 0
	in_bricks := false
	it := text
	for raw_line in strings.split_lines_iterator(&it) {
		line := strings.trim_space(raw_line)
		if !in_bricks {
			if strings.has_prefix(line, "Linecount ") {
				in_bricks = true
			}
			continue
		}
		if len(line) == 0 || strings.has_prefix(line, "+-") {
			continue
		}
		brick_lines += 1
		q := strings.index_byte(line, '"')
		if q < 0 {
			continue
		}
		ui := line[:q]
		fields := strings.fields(line[q+1:], context.temp_allocator)
		if len(fields) < 6 {
			continue
		}
		x, xok := strconv.parse_f32(fields[0])
		y, yok := strconv.parse_f32(fields[1])
		z, zok := strconv.parse_f32(fields[2])
		ci, cok := strconv.parse_int(fields[5])
		if !xok || !yok || !zok || !cok {
			continue
		}
		key := fmt.tprintf("%s|%.2f|%.2f|%.1f", ui, x, y, z)
		if key in seen_pos {
			dup += 1
		} else {
			seen_pos[key] = struct{}{}
		}
		if ui != "1x1x5" {
			continue
		}
		scol := int(math.round(f64(2 * x - 0.5)))
		srow := int(math.round(f64(2 * y - 0.5)))
		if scol < 0 || scol >= W || srow < 0 || srow >= H {
			continue
		}
		bottom := int(math.round(f64((z - 1.5) / 0.2)))
		// Save grid is X-mirrored relative to the preview/source grid.
		pc := W - 1 - scol
		pi := srow * W + pc
		if bottom == pv.heights[pi] {
			found[pi] = true
			if ci >= 0 && ci < cs.count {
				cc := cs.colors[ci]
				pc_col := pv.colors[pi]
				if abs(cc.r - pc_col.r) < 0.001 && abs(cc.g - pc_col.g) < 0.001 &&
					abs(cc.b - pc_col.b) < 0.001 && abs(cc.a - pc_col.a) < 0.001 {
					col_ok[pi] = true
				}
			}
		}
	}
	all_found := true
	all_col := true
	for i in 0 ..< W * H {
		if !found[i] {
			all_found = false
		}
		if !col_ok[i] {
			all_col = false
		}
	}
	play_ok := pv.play.route_ok == play_out.route_ok &&
		pv.play.route_len == play_out.route_len &&
		pv.play.route_carved == play_out.route_carved
	fmt.printf(
		"  preview/save: %d brick lines, terrain columns matched %t, colours matched %t, duplicate positions %d, reeds %d ok %t, play report matched %t\n",
		brick_lines,
		all_found,
		all_col,
		dup,
		reeds_n,
		reeds_ok,
		play_ok,
	)
	return all_found && all_col && dup == 0 && reeds_ok && play_ok
}


// hydrocheck_full_preview_save proves the ModTer Full preview exact rebuild
// matches the saved brick count with rivers+lakes (the full-res tiler path
// runs the same hydro_apply surface grid).
hydrocheck_full_preview_save :: proc(cs_path: string, fail: ^int) -> bool {
	W :: 32
	H :: 32
	hm_img := hm.ImageRGBA {
		width       = W,
		height      = H,
		pixel_bytes = 4,
		rgba        = make([]u8, W * H * 4),
	}
	defer delete(hm_img.rgba)
	cm_img := hm.ImageRGBA {
		width       = W,
		height      = H,
		pixel_bytes = 4,
		rgba        = make([]u8, W * H * 4),
	}
	defer delete(cm_img.rgba)
	for y in 0 ..< H {
		for x in 0 ..< W {
			v := f32(60 + 10 * ((x / 3 + y / 4 + (x * y) % 5) % 10))
			o := (y * W + x) * 4
			g := u8(v)
			hm_img.rgba[o+0] = g
			hm_img.rgba[o+1] = g
			hm_img.rgba[o+2] = g
			hm_img.rgba[o+3] = 255
			cm_img.rgba[o+0] = u8(60 + x * 4)
			cm_img.rgba[o+1] = u8(120 + y * 3)
			cm_img.rgba[o+2] = 80
			cm_img.rgba[o+3] = 255
		}
	}
	tmp_dir := os.get_env("TMPDIR", context.temp_allocator)
	if len(tmp_dir) == 0 {
		tmp_dir = "/tmp/opencode"
	}
	out_path, _ := filepath.join({tmp_dir, "hydrocheck_preview_full.bls"}, context.temp_allocator)
	play_out: hm.Play_Report
	p := hm.Generate_Params{
		cs_path         = cs_path,
		out_path        = out_path,
		target_w        = 0,
		target_l        = 0,
		max_z           = 0,
		step            = 1,
		bl_id           = 999999,
		do_gapfill      = true,
		preset          = .ModTerFull,
		modter_gran     = 4,
		modter_smooth   = 0,
		write_owner     = false,
		hm_override     = hm_img,
		use_hm_override = true,
		cm_override     = cm_img,
		use_cm_override = true,
		playable        = true,
		play_step       = hm.PLAY_STEP_DEFAULT,
		play_out        = &play_out,
		rivers          = true,
		river_strength  = 12,
		river_width     = 2,
		lakes           = true,
		lake_level      = hm.HYDRO_LAKE_LEVEL_AUTO,
		lake_level_pct  = 25,
	}
	status, gok := hm.generate(p)
	if !gok {
		fmt.printf("  full generate failed: %s\n", status)
		return false
	}
	v_ok, v_why := validate_bls(out_path, false)
	if !v_ok {
		fmt.printf("  full preview save invalid: %s\n", v_why)
		return false
	}
	data, rerr := os.read_entire_file(out_path, context.temp_allocator)
	if rerr != nil {
		return false
	}
	saved_bricks := -1
	it := string(data)
	for line in strings.split_lines_iterator(&it) {
		t := strings.trim_space(line)
		if strings.has_prefix(t, "Linecount ") {
			if n, ok := strconv.parse_int(strings.trim_space(t[len("Linecount "):])); ok {
				saved_bricks = n
			}
			break
		}
	}
	pv, pok := hm.preview_compute(
		"", "", cs_path,
		0, 0, 0, 1,
		.ModTerFull, 8, 4, 0, 999999,
		false, true, false, false, true, "", false,
		0, 0, f32(1),
		W, H,
		hm_img, true,
		cm_img, true,
		nil,
		false, false,
		.File, 0,
		context.allocator,
		false, 0,
		true, hm.PLAY_STEP_DEFAULT,
		nil, 0,
		p.rivers, p.river_strength, p.river_width,
		p.lakes, p.lake_level, p.lake_level_pct,
	)
	if !pok {
		fmt.println("  full preview_compute failed")
		return false
	}
	defer hm.preview_free(&pv)
	play_ok := pv.play.route_ok == play_out.route_ok &&
		pv.play.route_len == play_out.route_len &&
		pv.play.route_carved == play_out.route_carved
	fmt.printf(
		"  full preview/save: preview est %d, saved Linecount %d, play report matched %t\n",
		pv.est_bricks,
		saved_bricks,
		play_ok,
	)
	return saved_bricks > 0 && pv.est_bricks == saved_bricks && play_ok
}



// hydrocheck_preview_lod_combo proves preview == save when rivers+lakes are
// combined with playability + LOD / budget + auto-biome colour source.
hydrocheck_preview_lod_combo :: proc(cs_path: string, fail: ^int) -> bool {
	W :: 64
	H :: 64
	hm_img := hm.ImageRGBA {
		width       = W,
		height      = H,
		pixel_bytes = 4,
		rgba        = make([]u8, W * H * 4),
	}
	defer delete(hm_img.rgba)
	for y in 0 ..< H {
		for x in 0 ..< W {
			dx := f32(x) / f32(W) - 0.5
			dy := f32(y) / f32(H) - 0.5
			d := math.sqrt(dx * dx + dy * dy) * 2
			v := clamp(f32(0.35) + f32(0.2) * (1 - d) + f32((x * 3 + y) % 7) * f32(0.01), 0, 1)
			g := u8(v * 255)
			o := (y * W + x) * 4
			hm_img.rgba[o+0] = g
			hm_img.rgba[o+1] = g
			hm_img.rgba[o+2] = g
			hm_img.rgba[o+3] = 255
		}
	}
	tmp_dir := os.get_env("TMPDIR", context.temp_allocator)
	if len(tmp_dir) == 0 {
		tmp_dir = "/tmp/opencode"
	}
	ok_all := true
	for variant in 0 ..< 2 {
		out_path, _ := filepath.join({tmp_dir, fmt.tprintf("hydrocheck_combo_%d.bls", variant)}, context.temp_allocator)
		play_out: hm.Play_Report
		p := hm.Generate_Params{
			cs_path         = cs_path,
			out_path        = out_path,
			target_w        = 0,
			target_l        = 0,
			max_z           = 0,
			step            = 1,
			bl_id           = 999999,
			do_gapfill      = true,
			preset          = .Default,
			write_owner     = false,
			hm_override     = hm_img,
			use_hm_override = true,
			colour_source   = .Auto_Biome,
			colour_theme    = 1,
			colour_seed     = 0,
			water_level     = hm.water_level_encode(false, 18),
			lod             = variant == 0,
			budget          = 1500 if variant == 1 else 0,
			playable        = true,
			play_step       = hm.PLAY_STEP_DEFAULT,
			play_out        = &play_out,
			rivers          = true,
			river_strength  = hm.HYDRO_RIVER_STRENGTH_DEFAULT,
			river_width     = hm.HYDRO_RIVER_WIDTH_DEFAULT,
			lakes           = true,
			lake_level      = hm.HYDRO_LAKE_LEVEL_AUTO,
			lake_level_pct  = hm.HYDRO_LAKE_PCT_DEFAULT,
		}
		status, gok := hm.generate(p)
		if !gok {
			fmt.printf("  combo %d generate failed: %s\n", variant, status)
			ok_all = false
			continue
		}
		v_ok, v_why := validate_bls(out_path, false)
		if !v_ok {
			fmt.printf("  combo %d invalid: %s\n", variant, v_why)
			ok_all = false
			continue
		}
		data, rerr := os.read_entire_file(out_path, context.temp_allocator)
		if rerr != nil {
			ok_all = false
			continue
		}
		saved_bricks := -1
		it := string(data)
		for line in strings.split_lines_iterator(&it) {
			t := strings.trim_space(line)
			if strings.has_prefix(t, "Linecount ") {
				if n, nok := strconv.parse_int(strings.trim_space(t[len("Linecount "):])); nok {
					saved_bricks = n
				}
				break
			}
		}
		pv, pok := hm.preview_compute(
			"", "", cs_path,
			0, 0, 0, 1,
			.Default, 8, 4, 0, 999999,
			false, true, false, false, true, "", false,
			0, 0, f32(1),
			W, H,
			hm_img, true,
			hm.ImageRGBA{}, false,
			nil,
			false, false,
			.Auto_Biome, 1,
			context.allocator,
			p.lod, p.budget,
			true, hm.PLAY_STEP_DEFAULT,
			nil, p.water_level,
			p.rivers, p.river_strength, p.river_width,
			p.lakes, p.lake_level, p.lake_level_pct,
		)
		if !pok {
			fmt.printf("  combo %d preview failed\n", variant)
			ok_all = false
			continue
		}
		defer hm.preview_free(&pv)
		cnt_ok := saved_bricks > 0 && pv.est_bricks == saved_bricks
		play_ok := pv.play.route_ok == play_out.route_ok &&
			pv.play.route_len == play_out.route_len &&
			pv.play.route_carved == play_out.route_carved
		fmt.printf(
			"  combo %d (%s): preview est %d, saved %d, play route %t/%t len %d/%d ok %t\n",
			variant,
			"LOD+auto" if variant == 0 else "budget+auto",
			pv.est_bricks,
			saved_bricks,
			pv.play.route_ok,
			play_out.route_ok,
			pv.play.route_len,
			play_out.route_len,
			cnt_ok && play_ok && play_out.route_ok,
		)
		if !(cnt_ok && play_ok && play_out.route_ok) {
			ok_all = false
		}
	}
	return ok_all
}

// hydrocheck_combined tests the integration order used by the pipeline:
// hydro_apply first (lakes + rivers), then playability_apply on the
// resulting heights. The playable route must exist while lake water stays
// flat at its plane and river flow stays downhill (no uphill segment).
hydrocheck_combined :: proc(
	themes: []int,
	size, seed, max_z: int,
	roles: hm.Hydro_Roles,
	fail: ^int,
) {
	ok_all := true
	route_all := true
	water_flat := true
	river_ok := true
	maps := 0
	seeds := [?]int{seed, seed + 101}
	for th in themes {
		for sd in seeds {
			heights := hydrocheck_make_heights(th, size, sd, max_z)
			if heights == nil {
				ok_all = false
				continue
			}
			idx := hydrocheck_synthetic_indices(heights, 64)
			hp := hm.Hydro_Params{
				rivers = true,
				river_strength = hm.HYDRO_RIVER_STRENGTH_DEFAULT,
				river_width = hm.HYDRO_RIVER_WIDTH_DEFAULT,
				lakes = true,
				lake_level = hm.HYDRO_LAKE_LEVEL_AUTO,
				lake_level_pct = hm.HYDRO_LAKE_PCT_DEFAULT,
			}
			res, hok := hm.hydro_apply(heights, idx, size, size, hp, roles, 0, 1)
			if !hok {
				ok_all = false
				delete(heights)
				delete(idx)
				continue
			}
			plane := res.plane
			water_n := res.flooded
			prot := hm.hydro_protected_mask(&res, size * size)
			rep := hm.playability_apply(heights, size, size, 1, hm.PLAY_STEP_DEFAULT, 1, prot)
			if prot != nil {
				delete(prot)
			}
			if !rep.route_ok {
				route_all = false
			}
			for i in 0 ..< size * size {
				if res.water[i] && heights[i] != plane {
					water_flat = false
				}
			}
			rok, _, _ := hydrocheck_river_ok(heights, size, size, res)
			if !rok {
				river_ok = false
			}
			maps += 1
			fmt.printf(
				"  combined %-16s/%d: water %d, route %t len %d start(%d,%d)=%d peak(%d,%d)=%d, carved %d, lake_flat %t, river_ok %t\n",
				hm.BIOME_TABLE[clamp(th, 0, hm.BIOME_COUNT - 1)].name,
				sd,
				water_n,
				rep.route_ok,
				rep.route_len,
				rep.start_col,
				rep.start_row,
				rep.start_height,
				rep.peak_col,
				rep.peak_row,
				rep.peak_height,
				rep.route_carved,
				water_flat,
				rok,
			)
			hm.hydro_result_destroy(&res)
			delete(heights)
			delete(idx)
		}
	}
	hydrocheck_check("combined hydro->playable: route exists on every map", maps > 0 && route_all, fail)
	hydrocheck_check("combined hydro->playable: lake water stays flat at plane", water_flat, fail)
	hydrocheck_check("combined hydro->playable: river paths stay downhill to sinks", river_ok, fail)
}

run_hydrocheck :: proc(o: Gen_Opts) -> int {
	size := clamp(o.proc_size, 48, 256)
	seed := o.proc_seed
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
	roles := hm.hydro_roles_from_colorset(&cs)
	fmt.printf(
		"hydrocheck: %dx%d map, seed %d; role slots water=%d soil=%d sand=%d\n",
		size,
		size,
		seed,
		int(roles.water),
		int(roles.soil),
		int(roles.sand),
	)
	fail := 0

	// Synthetic lake + basin field: a sloping bowl with a raised rim.
	SW :: 33
	SH :: 33
	syn := make([]int, SW * SH)
	defer delete(syn)
	for y in 0 ..< SH {
		for x in 0 ..< SW {
			dx := f32(x) - f32(SW - 1) / 2
			dy := f32(y) - f32(SH - 1) / 2
			d := math.sqrt(dx * dx + dy * dy)
			v := 120 - int(d * 7)
			if d > 13 {
				v = 30 + int((d - 13) * 15)
			}
			syn[y * SW + x] = clamp(v, 0, 200)
		}
	}
	lake_only := hm.Hydro_Params{
		lakes          = true,
		lake_level     = hm.HYDRO_LAKE_LEVEL_AUTO,
		lake_level_pct = 35,
	}
	full := hm.Hydro_Params{
		rivers         = true,
		river_strength = 10,
		river_width    = 2,
		lakes          = true,
		lake_level     = hm.HYDRO_LAKE_LEVEL_AUTO,
		lake_level_pct = 35,
	}
	syn_lake := hydrocheck_run_one("synthetic-lakes", syn, SW, SH, lake_only, roles, &cs, 0, 1, &fail)
	syn_both := hydrocheck_run_one("synthetic-rivers+lakes", syn, SW, SH, full, roles, &cs, 0, 1, &fail)
	syn_riv := hydrocheck_run_one("synthetic-rivers", syn, SW, SH, hm.Hydro_Params{
		rivers = true,
		river_strength = 10,
		river_width = 2,
		lake_level = -1,
	}, roles, &cs, 0, 1, &fail)
	syn_riv_w1 := hydrocheck_run_one("synthetic-rivers-w1", syn, SW, SH, hm.Hydro_Params{
		rivers = true,
		river_strength = 10,
		river_width = 1,
		lake_level = -1,
	}, roles, &cs, 0, 1, &fail)
	hydrocheck_check("synthetic: off identity", syn_lake.off_ok && syn_both.off_ok && syn_riv.off_ok && syn_riv_w1.off_ok, &fail)
	hydrocheck_check("synthetic: determinism", syn_lake.det_ok && syn_both.det_ok && syn_riv.det_ok && syn_riv_w1.det_ok, &fail)
	hydrocheck_check("synthetic lakes: flooded flat + dry unchanged", syn_lake.lakes_ok && syn_lake.dry_ok, &fail)
	hydrocheck_check(
		"rivers: only channel/lake cells recoloured water; bank/land colours unchanged",
		syn_riv.channel_ok && syn_both.channel_ok && syn_riv_w1.channel_ok,
		&fail,
	)
	hydrocheck_check(
		"rivers width 1: channel still at least 1 cell wide (every centre water-coloured)",
		syn_riv_w1.rivers > 0 && syn_riv_w1.channel >= syn_riv_w1.rivers && syn_riv_w1.channel_ok,
		&fail,
	)
	// Shared wave3 Water level setting: explicit water_level resolves the
	// lake plane from the same height-range percent; Auto keeps lake_level_pct.
	{
		wl_p := lake_only
		wl_p.water_level = hm.water_level_encode(false, 30)
		wl_dec := hm.water_level_decode(wl_p.water_level)
		expect_plate, expect_ok := hm.water_pct_plate(syn, wl_dec.pct)
		wl_row := hydrocheck_run_one("synthetic-lakes-water", syn, SW, SH, wl_p, roles, &cs, 0, 1, &fail)
		wl_h := make([]int, len(syn))
		defer delete(wl_h)
		copy(wl_h, syn)
		wl_i := hydrocheck_synthetic_indices(syn, cs.count)
		defer delete(wl_i)
		wres, wok := hm.hydro_apply(wl_h, wl_i, SW, SH, wl_p, roles, 0, 1)
		wl_ok := wok && expect_ok && wres.plane == hm.snap_down(expect_plate, 0, 1) && wl_row.lakes_ok && wl_row.dry_ok
		if wok && wres.flooded == 0 {
			wl_ok = false
		}
		hm.hydro_result_destroy(&wres)
		hydrocheck_check("shared water_level setting drives the lake plane (explicit 30%)", wl_ok, &fail)
	}
	hydrocheck_check("synthetic rivers: no uphill + every river reaches sink", syn_riv.river_ok && syn_both.river_ok, &fail)
	hydrocheck_check("synthetic lakes+rivers: lake cells stay flat at plane", syn_both.lakes_ok, &fail)

	// Explicit water level snaps down to the height lattice (ModTer quantum
	// / step): 117 with quantum 10 becomes 110, flooded cells == 110, dry cells
	// untouched.
	{
		PW :: 11
		PH :: 11
		ph := make([]int, PW * PH)
		defer delete(ph)
		for y in 0 ..< PH {
			for x in 0 ..< PW {
				ph[y * PW + x] = 10 * (1 + (x + y) % 12)
			}
		}
		ph[PH / 2 * PW + PW / 2] = 0 // a deep pit below the snapped plane
		pidx := hydrocheck_synthetic_indices(ph, cs.count)
		defer delete(pidx)
		hp_lake := hm.Hydro_Params{
			lakes          = true,
			lake_level     = 117,
			lake_level_pct = 0,
			river_strength = hm.HYDRO_RIVER_STRENGTH_DEFAULT,
			river_width    = hm.HYDRO_RIVER_WIDTH_DEFAULT,
		}
		hres, hok := hm.hydro_apply(ph, pidx, PW, PH, hp_lake, roles, 0, 10)
		snap_ok := hok && hres.plane == 110
		if hok {
			for i in 0 ..< PW * PH {
				if hres.water[i] && ph[i] != 110 {
					snap_ok = false
				}
				if !hres.water[i] && ph[i] % 10 != 0 {
					snap_ok = false
				}
			}
		}
		hydrocheck_check("explicit lake level snaps to lattice plane (117 -> 110 @ quantum 10)", snap_ok, &fail)
		hm.hydro_result_destroy(&hres)
	}

	// ModTer Full lattice: floor=lift, quantum=10; every output height stays
	// on {floor + k*10} after lakes+rivers.
	{
		FW :: 27
		FH :: 27
		fh := make([]int, FW * FH)
		defer delete(fh)
		for y in 0 ..< FH {
			for x in 0 ..< FW {
				fh[y * FW + x] = 10 + 10 * ((x * 3 + y * 2 + (x * y) % 7) % 9)
			}
		}
		fidx := hydrocheck_synthetic_indices(fh, cs.count)
		defer delete(fidx)
		hp_full := hm.Hydro_Params{
			rivers         = true,
			river_strength = 12,
			river_width    = 2,
			lakes          = true,
			lake_level     = hm.HYDRO_LAKE_LEVEL_AUTO,
			lake_level_pct = 25,
		}
		fres, fok := hm.hydro_apply(fh, fidx, FW, FH, hp_full, roles, 10, hm.MODTER_QUANTUM)
		lat_ok := fok
		if fok {
			for v in fh {
				if v < 10 || (v - 10) % hm.MODTER_QUANTUM != 0 {
					lat_ok = false
				}
			}
		}
		hydrocheck_check("ModTer Full: hydro writes stay on floor+10k lattice", lat_ok, &fail)
		hm.hydro_result_destroy(&fres)
	}

	// Swept Make-tab maps: several themes x seeds, rivers-only and both.
	themes := [?]int{0, 2, 3, 6, 9, 13, 15} // Grasslands, Temperate, Pine, Beach, Snowfield, Canyon, Riverbank
	seeds := [?]int{seed, seed + 777}
	all_det := true
	all_off := true
	all_lake := true
	all_dry := true
	all_riv := true
	all_channel := true
	total_rivers := 0
	total_to_water := 0
	total_to_edge := 0
	total_both_to_water := 0
	total_both_to_edge := 0
	for th in themes {
		for sd in seeds {
			heights := hydrocheck_make_heights(th, size, sd, o.max_z if o.max_z > 0 else 300)
			if heights == nil {
				hydrocheck_check(fmt.tprintf("make heights theme %d seed %d", th, sd), false, &fail)
				continue
			}
			name := fmt.tprintf("%s/%d", hm.BIOME_TABLE[clamp(th, 0, hm.BIOME_COUNT - 1)].name, sd)
			rp := hm.Hydro_Params{
				rivers = true,
				river_strength = hm.HYDRO_RIVER_STRENGTH_DEFAULT,
				river_width = hm.HYDRO_RIVER_WIDTH_DEFAULT,
				lake_level = hm.HYDRO_LAKE_LEVEL_AUTO,
			}
			row := hydrocheck_run_one(name, heights, size, size, rp, roles, &cs, 0, 1, &fail)
			bp := rp
			bp.lakes = true
			bp.lake_level_pct = hm.HYDRO_LAKE_PCT_DEFAULT
			bname := fmt.tprintf("%s +lakes", name)
			brow := hydrocheck_run_one(bname, heights, size, size, bp, roles, &cs, 0, 1, &fail)
			themes_print := row.name
			fmt.printf(
				"  %-22s rivers %5d chan %5d bank %5d flooded %5d changed %5d sink[w/e] %d/%d both[w/e] %d/%d ok %t\n",
				themes_print,
				row.rivers,
				row.channel,
				row.bank,
				brow.flooded,
				row.changed,
				row.to_water,
				row.to_edge,
				brow.to_water,
				brow.to_edge,
				row.det_ok && row.off_ok && row.river_ok && row.channel_ok && brow.lakes_ok && brow.river_ok && brow.channel_ok,
			)
			all_det &&= row.det_ok && brow.det_ok
			all_off &&= row.off_ok && brow.off_ok
			all_riv &&= row.river_ok && brow.river_ok
			all_channel &&= row.channel_ok && brow.channel_ok
			all_lake &&= brow.lakes_ok
			all_dry &&= brow.dry_ok
			total_rivers += row.rivers
			total_to_water += row.to_water
			total_to_edge += row.to_edge
			total_both_to_water += brow.to_water
			total_both_to_edge += brow.to_edge
			delete(heights)
		}
	}
	hydrocheck_check("sweep: off identity on every map", all_off, &fail)
	hydrocheck_check("sweep: determinism on every map", all_det, &fail)
	hydrocheck_check("sweep: every river reaches a sink with no uphill segment", all_riv, &fail)
	hydrocheck_check("sweep: only channel/lake cells recoloured water; bank/land colours unchanged", all_channel, &fail)
	hydrocheck_check("sweep: flooded basins flat at plane", all_lake, &fail)
	hydrocheck_check("sweep: dry land unchanged (lakes-only)", all_dry, &fail)
	hydrocheck_check("sweep: rivers produced and terminate (water/edge)", total_rivers > 0 && (total_to_water + total_to_edge) == total_rivers, &fail)
	hydrocheck_check("sweep: rivers terminate at lakes when lakes are on", total_both_to_water > 0, &fail)
	fmt.printf(
		"sweep totals: river cells %d, sink paths: water %d, edge %d (with lakes: water %d, edge %d)\n",
		total_rivers,
		total_to_water,
		total_to_edge,
		total_both_to_water,
		total_both_to_edge,
	)

	hydrocheck_combined(themes[:], size, seed, o.max_z if o.max_z > 0 else 300, roles, &fail)

	// Preview == save + structural/duplicate proof.
	pv_ok := hydrocheck_preview_save(cs_path, &cs, &fail)
	hydrocheck_check("preview == save (height + colour on every column) and no duplicate bricks", pv_ok, &fail)
	full_pv_ok := hydrocheck_full_preview_save(cs_path, &fail)
	hydrocheck_check("ModTer Full preview == save brick count with rivers+lakes+playable", full_pv_ok, &fail)
	combo_pv_ok := hydrocheck_preview_lod_combo(cs_path, &fail)
	hydrocheck_check("preview == save with rivers+lakes+playable+LOD/budget+auto-biome", combo_pv_ok, &fail)

	if fail > 0 {
		fmt.printf("hydrocheck: %d check(s) FAILED\n", fail)
		return 1
	}
	fmt.println("hydrocheck: all checks passed")
	return 0
}
