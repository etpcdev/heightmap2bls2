package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import hm "../utils"

// Headless proof for the cave/arch slice (ModTer Full only).
//
// Scenarios over synthetic flat plateaus at every granularity:
//   * flat tunnel with two surface portals: walkable end-to-end, solid
//     ceiling, no floating/unreachable bricks, reachable void;
//   * arched-profile tunnel (stepped ceiling) with the same checks;
//   * arch ring on portal-cleared ground (walkable opening, connected ring).
// Every scenario also checks determinism by rebuilding and comparing the
// resulting cave brick lists.

CC_W :: 20
CC_H :: 14

cc_build :: proc(
	ops: []hm.Cave_Op,
	w, h, gran: int,
) -> (
	plan: hm.Modter_Plan,
	vol: hm.Cave_Volume,
	accepted: int,
	clipped: int,
	built: int,
) {
	step := hm.modter_step(gran)
	floor := step
	ceil := floor + hm.CAVE_AUTO_CLEAR
	surf_h := floor + hm.cave_mouth_max_drop(gran)
	surf := make([]int, w*h)
	defer delete(surf)
	for i in 0 ..< len(surf) {
		surf[i] = surf_h
	}
	cols := make([]u8, w*h)
	defer delete(cols)
	// deterministic mild colour pattern so walls/floor use real cell colours
	for i in 0 ..< len(cols) {
		cols[i] = u8(i % 7)
	}
	vol = hm.cave_rasterize(ops, w, h, gran)
	if len(ops) > 0 {
		_ = hm.cave_apply_tunnel_mouths(surf, w, h, gran, ops, &vol)
	}
	_ = hm.cave_apply_portals(surf, w, h, &vol, gran)
	hm.cave_clamp_volume(&vol, surf, w, h, gran)
	hm.mirror_columns(surf, w, h)
	hm.mirror_columns(cols, w, h)
	hm.cave_mirror_columns(&vol)
	mask := hm.cave_shell_mask(&vol)
	tiled, cancelled := hm.modter_tile(surf, cols, w, h, gran, true, nil, mask)
	if mask != nil {
		delete(mask)
	}
	plan = tiled
	if !cancelled {
		built, clipped, accepted = hm.cave_build_plan(&plan, &vol)
	}
	return
}

cc_same_cave :: proc(a, b: ^hm.Modter_Plan) -> bool {
	if a.bricks != b.bricks || len(a.cave_bricks) != len(b.cave_bricks) {
		return false
	}
	for i in 0 ..< len(a.cave_bricks) {
		if a.cave_bricks[i] != b.cave_bricks[i] {
			return false
		}
	}
	return true
}

cc_report :: proc(label: string, c: hm.Cave_Check, extra: string) -> int {
	fails := 0
	ok := hm.cave_check_ok(c)
	if !ok {
		fails += 1
	}
	fmt.printf(
		"%s: %s cave %d void %d portal %d walkable %d reach %d comps %d/%d floors-bad %d ceil-bad %d intrude %d shell-extra %d headroom-bad %d dup %d overlap %d/%d float %d unreachable %d def-bad %d bounds-bad %d mismatch %d %s\n",
		label,
		"ok" if ok else "FAIL",
		c.cave_bricks,
		c.void_cells,
		c.portal_cells,
		c.walkable_void,
		c.reachable_void,
		c.walk_components,
		c.portal_components,
		c.floor_bad,
		c.ceiling_bad,
		c.void_intruded,
		c.shell_extra,
		c.headroom_bad,
		c.duplicates,
		c.overlap_terrain,
		c.overlap_cave,
		c.float_components,
		c.unreachable_cave_bricks,
		c.bad_def,
		c.bad_bounds,
		c.bricks_mismatch,
		extra,
	)
	return fails
}

cc_tunnel_ops :: proc(w, h, gran: int, arch: bool) -> []hm.Cave_Op {
	step := hm.modter_step(gran)
	floor := step
	ceil := floor + hm.CAVE_AUTO_CLEAR
	ops := make([dynamic]hm.Cave_Op, 0)
	y := (7.5) / f32(h)
	x0 := (2.5) / f32(w)
	x1 := (17.5) / f32(w)
	r := 1.5 * f32(gran)
	append(&ops, hm.Cave_Op{
		kind = .Tunnel,
		x0 = x0,
		y0 = y,
		x1 = x1,
		y1 = y,
		radius = r,
		floor = floor,
		ceil = ceil,
		arch = arch,
	})
	// Open surface portals at both ends.
	append(&ops, hm.Cave_Op{kind = .Portal, x0 = x0, y0 = y, radius = r, floor = floor})
	append(&ops, hm.Cave_Op{kind = .Portal, x0 = x1, y0 = y, radius = r, floor = floor})
	return ops[:]
}

cc_run_tunnel :: proc(label: string, arch: bool) -> int {
	fails := 0
	for gran in hm.ModTer_Sizes {
		ops := cc_tunnel_ops(CC_W, CC_H, gran, arch)
		plan, vol, accepted, clipped, built := cc_build(ops, CC_W, CC_H, gran)
		check := hm.cave_check_plan(&plan, &vol)
		extra := fmt.tprintf("(built %d accepted %d clipped %d)", built, accepted, clipped)
		fails += cc_report(fmt.tprintf("%s gran %2d", label, gran), check, extra)
		if check.walk_components != 1 || check.portal_components != 1 {
			fmt.printf("  FAIL %s gran %d: expected one connected walkable tunnel (got %d components, %d portal components)\n",
				label, gran, check.walk_components, check.portal_components)
			fails += 1
		}
		if check.void_cells == 0 || check.walkable_void == 0 || check.cave_bricks == 0 || built == 0 {
			fmt.printf("  FAIL %s gran %d: empty cave/tunnel build\n", label, gran)
			fails += 1
		}
		if clipped != 0 {
			fmt.printf("  FAIL %s gran %d: %d clipped cave cells\n", label, gran, clipped)
			fails += 1
		}
		if arch {
			// An arched tunnel must vary the ceiling across the width: at
			// least one void cell must be lower than the centre cells.
			// Check via actual brick ceiling bottoms in valid void columns.
			low_ceiling := false
			w, h := CC_W, CC_H
			for row in 0 ..< h {
				for col in 0 ..< w {
					i := row*w + col
					if vol.portal[i] >= 0 {
						continue
					}
					first := -1
					last := -1
					for l in 0 ..< vol.layers {
						if hm.cave_vol_get(&vol, col, row, l) {
							if first < 0 {
								first = l
							}
							last = l
						}
					}
					if first < 0 {
						continue
					}
					lo := first * hm.CAVE_QUANT
					hi := (last + 1) * hm.CAVE_QUANT
					if hi - lo < hm.CAVE_AUTO_CLEAR {
						low_ceiling = true
					}
				}
			}
			if !low_ceiling {
				fmt.printf("  FAIL %s gran %d: arched profile has no lowered edge ceiling\n", label, gran)
				fails += 1
			}
		}
		// determinism: rebuild identical ops
		plan2, vol2, _, _, _ := cc_build(ops, CC_W, CC_H, gran)
		if !cc_same_cave(&plan, &plan2) {
			fmt.printf("  FAIL %s gran %d: rerun cave bricks differ\n", label, gran)
			fails += 1
		}
		hm.modter_plan_destroy(&plan)
		hm.modter_plan_destroy(&plan2)
		hm.cave_volume_destroy(&vol)
		hm.cave_volume_destroy(&vol2)
	}
	return fails
}

cc_run_ring :: proc() -> int {
	fails := 0
	for gran in hm.ModTer_Sizes {
		step := hm.modter_step(gran)
		floor := step
		ring_h := hm.CAVE_AUTO_CLEAR
		ring := hm.Cave_Op{
			kind = .Arch_Ring,
			x0 = 8.5 / f32(CC_W),
			y0 = 4.5 / f32(CC_H),
			x1 = 8.5 / f32(CC_W),
			y1 = 4.5 / f32(CC_H),
			radius = 1.5 * f32(gran),
			floor = floor,
			ceil = floor + ring_h,
		}
		ops := [1]hm.Cave_Op{ring}
		plan, vol, accepted, clipped, built := cc_build(ops[:], CC_W, CC_H, gran)
		check := hm.cave_check_plan(&plan, &vol)
		extra := fmt.tprintf("(built %d accepted %d clipped %d)", built, accepted, clipped)
		fails += cc_report(fmt.tprintf("arch-ring gran %2d", gran), check, extra)
		if built == 0 || check.cave_bricks == 0 {
			fmt.printf("  FAIL arch-ring gran %d: no ring bricks\n", gran)
			fails += 1
		}
		if check.portal_cells == 0 || check.walk_nodes == 0 {
			fmt.printf("  FAIL arch-ring gran %d: no walkable opening\n", gran)
			fails += 1
		}
		if check.float_components != 0 || check.unreachable_cave_bricks != 0 {
			fmt.printf("  FAIL arch-ring gran %d: floating ring bricks\n", gran)
			fails += 1
		}
		if clipped != 0 {
			fmt.printf("  FAIL arch-ring gran %d: %d clipped ring cells\n", gran, clipped)
			fails += 1
		}
		plan2, vol2, _, _, _ := cc_build(ops[:], CC_W, CC_H, gran)
		if !cc_same_cave(&plan, &plan2) {
			fmt.printf("  FAIL arch-ring gran %d: rerun cave bricks differ\n", gran)
			fails += 1
		}
		hm.modter_plan_destroy(&plan)
		hm.modter_plan_destroy(&plan2)
		hm.cave_volume_destroy(&vol)
		hm.cave_volume_destroy(&vol2)
	}
	return fails
}


// --- auto caves ----------------------------------------------------------

CC_AUTO_W :: 32
CC_AUTO_H :: 24

// cc_auto_surf builds a deterministic synthetic hill field whose plate
// heights are sized for the granularity's shell/cover constants so auto
// caves have enough rock at every gran 4..64. `shape` picks the terrain
// pattern: 0 = one broad hill, 1 = twin ridge/hills, 2 = broad hill + spur.
cc_auto_surf :: proc(
	w, h, gran, shape: int,
) -> []int {
	lift := hm.modter_gran_lift(gran)
	step := hm.modter_step(gran)
	shell := hm.cave_shell_rise(gran)
	clear := hm.CAVE_AUTO_CLEAR
	mouth := hm.cave_mouth_max_drop(gran)
	extra := hm.CAVE_AUTO_DEPTH_DEF
	peak_from_lift := clear + step + shell + extra + 3 * mouth
	out := make([]int, w * h)
	bumps := [3][4]f32{}
	nb := 0
	switch shape {
	case 0:
		bumps[0] = {f32(w) * 0.5, f32(h) * 0.5, f32(min(w, h)) * 0.38, 1.0}
		nb = 1
	case 1:
		bumps[0] = {f32(w) * 0.32, f32(h) * 0.45, f32(min(w, h)) * 0.30, 0.92}
		bumps[1] = {f32(w) * 0.68, f32(h) * 0.55, f32(min(w, h)) * 0.30, 0.92}
		nb = 2
	case:
		bumps[0] = {f32(w) * 0.45, f32(h) * 0.48, f32(min(w, h)) * 0.34, 1.0}
		bumps[1] = {f32(w) * 0.68, f32(h) * 0.35, f32(min(w, h)) * 0.22, 0.76}
		nb = 2
	}
	for row in 0 ..< h {
		for col in 0 ..< w {
			best := f32(0)
			for b in 0 ..< nb {
				dx := f32(col) - bumps[b][0]
				dy := f32(row) - bumps[b][1]
				r := bumps[b][2]
				d2 := (dx * dx + dy * dy) / (r * r)
				if d2 < 1 {
					v := f32(1 - d2)
					v = v * v * bumps[b][3]
					best = max(best, v)
				}
			}
			hv := lift + int(math.round(f64(f32(peak_from_lift) * best / 10.0))) * 10
			if hv < lift {
				hv = lift
			}
			out[row*w+col] = hv
		}
	}
	return out
}

cc_auto_build_from_surf :: proc(
	surf_in: []int,
	w, h, gran: int,
	cfg: hm.Cave_Auto,
) -> (
	plan: hm.Modter_Plan,
	vol: hm.Cave_Volume,
	accepted: int,
	clipped: int,
	built: int,
	surf_out: []int,
) {
	surf := make([]int, len(surf_in))
	copy(surf, surf_in)
	surf_out = surf
	cols := make([]u8, w*h)
	for i in 0 ..< len(cols) {
		cols[i] = u8(i % 7)
	}
	vol = hm.cave_auto_build(surf, w, h, gran, cfg)
	_ = hm.cave_apply_portals(surf, w, h, &vol, gran)
	hm.cave_clamp_volume(&vol, surf, w, h, gran)
	hm.mirror_columns(surf, w, h)
	hm.mirror_columns(cols, w, h)
	hm.cave_mirror_columns(&vol)
	mask := hm.cave_shell_mask(&vol)
	tiled, cancelled := hm.modter_tile(surf, cols, w, h, gran, true, nil, mask)
	if mask != nil {
		delete(mask)
	}
	delete(cols)
	plan = tiled
	if !cancelled {
		built, clipped, accepted = hm.cave_build_plan(&plan, &vol)
	}
	return
}

cc_run_auto :: proc() -> int {
	fails := 0
	shapes := [3]string{"hill", "ridge", "hill+spur"}
	for shape in 0 ..< 3 {
		for gran in hm.ModTer_Sizes {
			w, h := CC_AUTO_W, CC_AUTO_H
			base_surf := cc_auto_surf(w, h, gran, shape)
			cfg := hm.Cave_Auto{
				enabled = true,
				count = 2,
				depth = hm.CAVE_AUTO_DEPTH_DEF,
				seed = hm.CAVE_AUTO_SEED_DEF + u64(shape) * 17 + u64(gran),
			}
			plan, vol, accepted, clipped, built, surf_used := cc_auto_build_from_surf(base_surf, w, h, gran, cfg)
			check := hm.cave_check_plan(&plan, &vol)
			extra := fmt.tprintf("(built %d accepted %d clipped %d)", built, accepted, clipped)
			label := fmt.tprintf("auto-%s gran %2d", shapes[shape], gran)
			fails += cc_report(label, check, extra)
			if built == 0 || check.cave_bricks == 0 || check.void_cells == 0 || check.portal_cells == 0 || check.walkable_void == 0 {
				fmt.printf("  FAIL %s: no auto cave placed\n", label)
				fails += 1
			}
			if check.reachable_void != check.walkable_void {
				fmt.printf("  FAIL %s: unreachable walkable void %d/%d\n", label, check.reachable_void, check.walkable_void)
				fails += 1
			}
			if check.shell_extra != 0 {
				fmt.printf("  FAIL %s: cave shell is a solid mass (%d extra bricks)\n", label, check.shell_extra)
				fails += 1
			}
			// Heightmap awareness: no void above the (pre-portal) terrain, floor
			// >= Full lift, every void cell at least 10 plates clear.
			bad_void := 0
			for row in 0 ..< h {
				for col in 0 ..< w {
					i := row*w + col
					if vol.portal[i] >= 0 || !hm.cave_vol_has_any(&vol, col, row) {
						continue
					}
					first, last := -1, -1
					for l in 0 ..< vol.layers {
						if hm.cave_vol_get(&vol, col, row, l) {
							if first < 0 {
								first = l
							}
							last = l
						}
					}
					lo := first * hm.CAVE_QUANT
					hi := (last + 1) * hm.CAVE_QUANT
					if lo < hm.modter_gran_lift(gran) || hi - lo < hm.CAVE_MIN_CLEAR ||
						hi > surf_used[i] {
						bad_void += 1
					}
				}
			}
			if bad_void > 0 {
				fmt.printf("  FAIL %s: %d void cells above terrain / below lift / under min clear\n", label, bad_void)
				fails += 1
			}
			// Determinism: rebuild from the same input heights + config.
			plan2, vol2, _, _, _, surf2 := cc_auto_build_from_surf(base_surf, w, h, gran, cfg)
			if !cc_same_cave(&plan, &plan2) {
				fmt.printf("  FAIL %s: rerun cave bricks differ\n", label)
				fails += 1
			}
			if len(surf_used) != len(surf2) {
				fails += 1
			} else {
				for v, i in surf_used {
					if v != surf2[i] {
						fmt.printf("  FAIL %s: rerun portal cut heights differ\n", label)
						fails += 2
						break
					}
				}
			}
			hm.modter_plan_destroy(&plan)
			hm.modter_plan_destroy(&plan2)
			hm.cave_volume_destroy(&vol)
			hm.cave_volume_destroy(&vol2)
			delete(surf_used)
			delete(surf2)
			delete(base_surf)
		}
	}
	return fails
}


// --- preview == save counts -----------------------------------------------

cc_make_test_image :: proc(size: int) -> hm.ImageRGBA {
	img := hm.ImageRGBA{
		width = size,
		height = size,
		pixel_bytes = 4,
		rgba = make([]u8, size * size * 4),
	}
	for row in 0 ..< size {
		for col in 0 ..< size {
			best := f32(0)
			// two broad hills so both auto count and manual tunnel find rock
			bumps := [2][4]f32{
				{f32(size) * 0.42, f32(size) * 0.50, f32(size) * 0.36, 1.0},
				{f32(size) * 0.68, f32(size) * 0.42, f32(size) * 0.24, 0.92},
			}
			for b in bumps {
				dx := f32(col) - b[0]
				dy := f32(row) - b[1]
				d2 := (dx * dx + dy * dy) / (b[2] * b[2])
				if d2 < 1 {
					v := f32(1 - d2)
					v = v * v * b[3]
					best = max(best, v)
				}
			}
			val := u8(clamp(int(math.round(f64(best * 255))), 0, 255))
			off := (row*size + col) * 4
			img.rgba[off] = val
			img.rgba[off+1] = val
			img.rgba[off+2] = val
			img.rgba[off+3] = 255
		}
	}
	return img
}

cc_save_brick_count :: proc(path: string) -> (n: int, ok: bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		return 0, false
	}
	text := string(data)
	idx := strings.index(text, "Linecount ")
	if idx < 0 {
		return 0, false
	}
	rest := text[idx+len("Linecount "):]
	end := strings.index_byte(rest, '\r')
	if end < 0 {
		end = strings.index_byte(rest, '\n')
	}
	if end < 0 {
		return 0, false
	}
	v, vok := strconv.parse_int(rest[:end])
	return v, vok
}

cc_preview_params :: proc(
	img: hm.ImageRGBA,
	cs_path, out_path: string,
	cave_ops: []hm.Cave_Op,
	cave_auto: hm.Cave_Auto,
) -> hm.Generate_Params {
	return hm.Generate_Params{
		cs_path = cs_path,
		out_path = out_path,
		target_w = img.width,
		target_l = img.height,
		max_z = 300,
		step = 1,
		bl_id = 999999,
		do_gapfill = true,
		preset = .ModTerFull,
		modter_size = 8,
		modter_gran = 4,
		modter_smooth = 0,
		print_name = "Letters/-space",
		write_owner = false,
		hm_override = img,
		use_hm_override = true,
		colour_source = .Auto_Material,
		cave_ops = cave_ops,
		cave_auto = cave_auto,
	}
}

cc_run_preview_parity :: proc() -> int {
	fails := 0
	cs_path := "hm2bls/resources/colorset_default.txt"
	if _, rerr := os.read_entire_file(cs_path, context.temp_allocator); rerr != nil {
		fmt.println("FAIL preview-parity: colorset_default.txt not found (run from project root)")
		return 1
	}
	size := 64
	img := cc_make_test_image(size)
	defer delete(img.rgba)
	cases := [2]struct {
		name: string,
		auto: hm.Cave_Auto,
		ops:  []hm.Cave_Op,
	}{
		{"auto", hm.Cave_Auto{enabled = true, count = 1, depth = hm.CAVE_AUTO_DEPTH_DEF, seed = 77}, nil},
		{"manual", {}, []hm.Cave_Op{{
			kind = .Tunnel,
			x0 = 0.35, y0 = 0.5, x1 = 0.62, y1 = 0.46,
			radius = 8, floor = 100, ceil = 120,
		}}},
	}
	for tc in cases {
		out_path := "/tmp/opencode/cavecheck_parity.bls"
		p := cc_preview_params(img, cs_path, out_path, tc.ops, tc.auto)
		status, gok := hm.generate(p)
		if !gok {
			fmt.printf("FAIL preview-parity %s: generate failed: %s\n", tc.name, status)
			fails += 1
			continue
		}
		actual, cok := cc_save_brick_count(out_path)
		if !cok {
			fmt.printf("FAIL preview-parity %s: cannot read Linecount\n", tc.name)
			fails += 1
			continue
		}
		pv, pok := hm.preview_compute(
			"", "", cs_path,
			size, size, 300, 1,
			.ModTerFull, 8, 4, 0, 999999,
			false, true, false, false, true,
			"Letters/-space",
			false, 0, 0, 1,
			size, size,
			img, true,
			hm.ImageRGBA{}, false,
			nil, false, false,
			.Auto_Material, 0,
			context.allocator,
			false, 0,
			false, 0,
			tc.ops, 0,
			false, 0, 0, false, -1, 0,
			tc.auto,
		)
		if !pok {
			fmt.printf("FAIL preview-parity %s: preview failed\n", tc.name)
			fails += 1
			continue
		}
		if pv.est_bricks != actual {
			fmt.printf("FAIL preview-parity %s: preview %d != save %d\n", tc.name, pv.est_bricks, actual)
			fails += 1
		} else {
			fmt.printf("ok: preview-parity %s: %d bricks == %d (cave %d)\n", tc.name, pv.est_bricks, actual, pv.est_cave)
		}
		if tc.name == "auto" && pv.est_cave <= 0 {
			fmt.printf("FAIL preview-parity auto: no auto cave bricks\n")
			fails += 1
		}
		hm.preview_free(&pv)
	}
	return fails
}

// parse_cave_op_flag parses one CLI op flag value into an op:
//
//	--cave-tunnel X0,Y0,X1,Y1,RADIUS,FLOOR,CEIL[,ARCH]
//	--cave-portal X,Y,RADIUS,FLOOR
//	--cave-ring   X,Y,RADIUS,FLOOR,CEIL
//
// Coordinates are normalised 0..1, radius in studs, floor/ceil in plates.
parse_cave_op_flag :: proc(name, val: string) -> (op: hm.Cave_Op, ok: bool) {
	parts := strings.split(val, ",", context.temp_allocator)
	f32_at :: proc(s: string) -> (f32, bool) {
		v, ok := strconv.parse_f32(s)
		return v, ok
	}
	int_at :: proc(s: string) -> (int, bool) {
		v, ok := strconv.parse_int(s)
		return v, ok
	}
	switch name {
	case "--cave-tunnel":
		if len(parts) < 7 || len(parts) > 8 {
			return {}, false
		}
		x0, ok0 := f32_at(parts[0])
		y0, ok1 := f32_at(parts[1])
		x1, ok2 := f32_at(parts[2])
		y1, ok3 := f32_at(parts[3])
		r, ok4 := f32_at(parts[4])
		fl, ok5 := int_at(parts[5])
		ce, ok6 := int_at(parts[6])
		if !(ok0 && ok1 && ok2 && ok3 && ok4 && ok5 && ok6) {
			return {}, false
		}
		arch := false
		if len(parts) == 8 {
			a, ook := int_at(parts[7])
			if !ook {
				return {}, false
			}
			arch = a != 0
		}
		return hm.Cave_Op{kind = .Tunnel, x0 = x0, y0 = y0, x1 = x1, y1 = y1, radius = r, floor = fl, ceil = ce, arch = arch}, true
	case "--cave-portal":
		if len(parts) != 4 {
			return {}, false
		}
		x, ok0 := f32_at(parts[0])
		y, ok1 := f32_at(parts[1])
		r, ok2 := f32_at(parts[2])
		fl, ok3 := int_at(parts[3])
		if !(ok0 && ok1 && ok2 && ok3) {
			return {}, false
		}
		return hm.Cave_Op{kind = .Portal, x0 = x, y0 = y, radius = r, floor = fl}, true
	case "--cave-ring":
		if len(parts) != 5 {
			return {}, false
		}
		x, ok0 := f32_at(parts[0])
		y, ok1 := f32_at(parts[1])
		r, ok2 := f32_at(parts[2])
		fl, ok3 := int_at(parts[3])
		ce, ok4 := int_at(parts[4])
		if !(ok0 && ok1 && ok2 && ok3 && ok4) {
			return {}, false
		}
		return hm.Cave_Op{kind = .Arch_Ring, x0 = x, y0 = y, radius = r, floor = fl, ceil = ce}, true
	}
	return {}, false
}

run_cavecheck :: proc() -> int {
	fails := 0
	fails += cc_run_tunnel("tunnel", false)
	fails += cc_run_tunnel("arch-tunnel", true)
	fails += cc_run_ring()
	fails += cc_run_auto()
	fails += cc_run_preview_parity()
	if fails > 0 {
		fmt.printf("cavecheck: %d FAILED check(s)\n", fails)
		return 1
	}
	fmt.println("cavecheck: PASSED")
	return 0
}
