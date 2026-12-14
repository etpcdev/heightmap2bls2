package main

import "core:fmt"
import "core:math"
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
	th := max(2 * step, 40)
	ceil := floor + th
	surf_h := ceil + 2*step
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
	_ = hm.cave_apply_portals(surf, w, h, &vol)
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
		"%s: %s cave %d void %d portal %d walkable %d reach %d comps %d/%d floors-bad %d ceil-bad %d intrude %d headroom-bad %d dup %d overlap %d/%d float %d unreachable %d %s\n",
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
		c.headroom_bad,
		c.duplicates,
		c.overlap_terrain,
		c.overlap_cave,
		c.float_components,
		c.unreachable_cave_bricks,
		extra,
	)
	return fails
}

cc_tunnel_ops :: proc(w, h, gran: int, arch: bool) -> []hm.Cave_Op {
	step := hm.modter_step(gran)
	floor := step
	th := max(2 * step, 40)
	ceil := floor + th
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
					if hi - lo < max(2*hm.modter_step(gran), 40) {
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
		ring_h := max(2 * step, 20)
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
	if fails > 0 {
		fmt.printf("cavecheck: %d FAILED check(s)\n", fails)
		return 1
	}
	fmt.println("cavecheck: PASSED")
	return 0
}
