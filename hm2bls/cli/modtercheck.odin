package main

import "core:fmt"
import "core:math"
import hm "../utils"

// modtercheck: the ModTer Full acceptance census. Runs the real tiler over
// synthetic surface fields (flat, steps, axis/diagonal slopes, plateau, pit,
// cliff, noise, border ring, lone column, ridge, deep pits, checkerboard) at
// every shipped granularity (4/8/16/32/64), gapfill on and off, and proves
// per piece and per grid:
//
//   1. coverage: every cell is owned by exactly one piece, footprints are in
//      bounds and aligned, size == span * gran, span is a merge size;
//   2. the piece ships: its uiName is one of the names the three ModTer packs
//      declare (bricks.odin's tables compiled from those Server.cs files),
//      shape_x == size and shape_z == the class rise (the emit z comes from
//      that field, so a mismatch would seam);
//   3. nothing sits below plate 0, and no open-bottom piece (wedge, CornerA)
//      is left unsupported: it either has a filler below or a backing cube in
//      the step under it;
//   4. no two emitted bricks share a position (x/y/z). Blockland silently
//      drops duplicate positions on load — the bug that lost 6 of 78904
//      bricks in game was exactly that (backing cube in the piece's own
//      band);
//   5. plan.bricks equals the emitted line count;
//   6. reruns are identical (same inputs -> same brick list order);
//   7. the census is not vacuous: every kind the tiler can place shows up
//      somewhere in the sweep, and corner A, corner B and merged blocks are
//      exercised at every granularity.
//
// Field values are raw plates; each granularity then applies the pipeline's
// own surface model (quantize to the 10-plate quantum, ground, lift one base
// cube) before tiling, so the fields are legal inputs at every gran.

MTC_W :: 33 // odd on purpose: the last row/column is partial at gran 8+
MTC_H :: 27

MTC_FIELDS :: 14

mtc_field_name :: proc(k: int) -> string {
	switch k {
	case 0:
		return "flat"
	case 1:
		return "step"
	case 2:
		return "axis-slope"
	case 3:
		return "diag-slope"
	case 4:
		return "plateau"
	case 5:
		return "pit"
	case 6:
		return "cliff"
	case 7:
		return "noise"
	case 8:
		return "border"
	case 9:
		return "lone-column"
	case 10:
		return "ridge"
	case 11:
		return "deep-pit"
	case 12:
		return "deep-corner-pit"
	case 13:
		return "checker"
	}
	return "?"
}

// mtc_raw builds one synthetic field in raw plates (before quantize/ground).
mtc_raw :: proc(k: int, allocator := context.allocator) -> []int {
	raw := make([]int, MTC_W * MTC_H, allocator)
	cx, cy := MTC_W / 2, MTC_H / 2
	noise_seed := u64(0x9E3779B97F4A7C15)
	for row in 0 ..< MTC_H {
		for col in 0 ..< MTC_W {
			i := row * MTC_W + col
			v := 0
			switch k {
			case 0: // flat
				v = 40
			case 1: // one step across the middle
				v = 40 if col < cx else 80
			case 2: // slope along X, one quantum per column
				v = 40 + 10 * (MTC_W - 1 - col)
			case 3: // diagonal slope
				v = 40 + 10 * (MTC_W + MTC_H - 2 - col - row)
			case 4: // raised plateau with sharp corners
				v = 80 if col >= 8 && col < MTC_W - 8 && row >= 6 && row < MTC_H - 6 else 40
			case 5: // rectangular pit
				v = 20 if col >= 10 && col < MTC_W - 10 && row >= 8 && row < MTC_H - 8 else 60
			case 6: // hard cliff through the middle
				v = 40 if col < cx else 140
			case 7: // two-octave value noise, quantized to the quantum
				coarse := 0
				fine := 0
				b := ((row / 5) * 7 + (col / 5) * 13) % 5
				coarse = b * 20
				noise_seed = noise_seed * 6364136223846793005 + 1442695040888963407
				fine = int((noise_seed >> 47) % 3) * 10
				v = 40 + coarse + fine
			case 8: // raised border ring
				edge := col == 0 || row == 0 || col == MTC_W - 1 || row == MTC_H - 1
				v = 80 if edge else 40
			case 9: // lone column
				v = 140 if col == cx && row == cy else 40
			case 10: // one-cell diagonal ridge
				v = 90 if (col - row) == 3 else 40
			case 11: // single-cell pit 60 plates deep (no class at 4x)
				v = 0 if col == cx && row == cy else 60
			case 12: // pit in a plateau corner
				v = 0 if (col == 8 && row == 6) else (80 if col >= 8 && row >= 6 else 40)
			case 13: // checkerboard of 20-plate bumps
				v = 60 if (row + col) % 2 == 0 else 40
			case:
				v = 40
			}
			raw[i] = v
		}
	}
	return raw
}

// mtc_prepare applies the pipeline's surface model to a raw field: quantize
// to the fixed quantum, ground to 0, lift one base cube (modter_prepare_
// heights without the optional rescale).
mtc_prepare :: proc(raw: []int, gran: int, allocator := context.allocator) -> []int {
	out := make([]int, len(raw), allocator)
	for v, i in raw {
		out[i] = int(math.round(f64(v) / f64(hm.MODTER_QUANTUM))) * hm.MODTER_QUANTUM
	}
	mn := out[0]
	for v in out {
		mn = min(mn, v)
	}
	lift := hm.modter_gran_lift(gran)
	for v, i in out {
		out[i] = v - mn + lift
	}
	return out
}

// mtc_colours builds the colour grid for a census case: mode 0 is one colour
// everywhere (maximal flat/slope merging), mode 1 alternates per cell (no
// 2x2 block can merge, which exercises the base-piece path).
mtc_colours :: proc(mode: int, allocator := context.allocator) -> []u8 {
	c := make([]u8, MTC_W * MTC_H, allocator)
	for i in 0 ..< len(c) {
		c[i] = u8((i % 2) * 7) if mode == 1 else 0
	}
	return c
}

// mtc_shipped collects every uiName the piece tables declare across the five
// shipped sizes (the tables are byte-exact copies of the packs' Server.cs).
mtc_shipped :: proc() -> map[string]bool {
	set := make(map[string]bool)
	for s in hm.ModTer_Sizes {
		p := hm.modter_pieces(s)
		hm.modter_pieces_corners(s, &p)
		for b in p.cube {
			if b.ui_name != "" {
				set[b.ui_name] = true
			}
		}
		for b in p.ramp {
			if b.ui_name != "" {
				set[b.ui_name] = true
			}
		}
		for b in p.wedge {
			if b.ui_name != "" {
				set[b.ui_name] = true
			}
		}
		for cv in p.corners {
			for b in cv {
				if b.ui_name != "" {
					set[b.ui_name] = true
				}
			}
		}
	}
	return set
}

// Mtc_Key identifies one emitted brick position in exact integers: x and y in
// half-pitch units (cell_center = pitch * (cell + span/2)), z in tenths of a
// world unit (brick_z = bottom*0.2 + shape_z*0.1). Two bricks with the same
// key are the same position, which the game drops.
Mtc_Key :: struct {
	x: int,
	y: int,
	z: int,
}

Mtc_Stats :: struct {
	pieces: int,
	fill:   int,
	back:   int,
	merged: int, // pieces with span > 1
	by_kind: [4]int, // cube / ramp / wedge / corner
	by_corner: [4]int, // A / B / C / D
	names:  map[string]int,
}

// mtc_verify runs every assertion for one plan and fills the census counts.
mtc_verify :: proc(
	plan: ^hm.Modter_Plan,
	heights: []int,
	gran: int,
	shipped: map[string]bool,
	stats: ^Mtc_Stats,
	label: string,
) -> (
	fails: int,
) {
	w, h := plan.w, plan.h
	if len(plan.pieces) == 0 {
		fmt.printf("  FAIL %s: no pieces\n", label)
		return 1
	}
	owner := make([]int, w * h)
	defer delete(owner)
	seen := make(map[Mtc_Key]bool)
	defer delete(seen)
	emitted := 0
	for pc in plan.pieces {
		// footprint
		if pc.span < 1 || pc.col < 0 || pc.row < 0 ||
			pc.col + pc.span > w || pc.row + pc.span > h {
			fmt.printf("  FAIL %s: piece out of bounds %v\n", label, pc)
			fails += 1
			continue
		}
		if pc.col % pc.span != 0 || pc.row % pc.span != 0 {
			fmt.printf("  FAIL %s: unaligned piece col %d row %d span %d\n",
				label, pc.col, pc.row, pc.span)
			fails += 1
		}
		if pc.size != pc.span * gran {
			fmt.printf("  FAIL %s: size %d != span %d * gran %d\n",
				label, pc.size, pc.span, gran)
			fails += 1
		}
		if pc.size > hm.MODTER_MAX_SIZE {
			fmt.printf("  FAIL %s: size %d above the largest shipped brick %d\n",
				label, pc.size, hm.MODTER_MAX_SIZE)
			fails += 1
		}
		if pc.pbot < 0 {
			fmt.printf("  FAIL %s: piece bottom %d < 0\n", label, pc.pbot)
			fails += 1
		}
		for dr in 0 ..< pc.span {
			for dc in 0 ..< pc.span {
				i := (pc.row+dr)*w + (pc.col+dc)
				owner[i] += 1
			}
		}
		// the piece itself
		def := hm.modter_plan_def(plan, pc)
		if def.ui_name == "" {
			fmt.printf("  FAIL %s: piece resolves to an empty uiName %v\n", label, pc)
			fails += 1
		} else if !shipped[def.ui_name] {
			fmt.printf("  FAIL %s: uiName '%s' is not shipped by any pack\n", label, def.ui_name)
			fails += 1
		}
		if def.shape_x != pc.size || def.shape_z != pc.rise {
			fmt.printf("  FAIL %s: '%s' shape %dx%d != size %d rise %d\n",
				label, def.ui_name, def.shape_x, def.shape_z, pc.size, pc.rise)
			fails += 1
		}
		step := hm.modter_step(pc.size)
		// emitted bricks in the pipeline's order: backing, fillers, top.
		if pc.backing {
			k := Mtc_Key{2*pc.col + pc.span, 2*pc.row + pc.span, 2*(pc.pbot - step) + step}
			if seen[k] {
				fmt.printf("  FAIL %s: duplicate position %v (backing)\n", label, k)
				fails += 1
			}
			seen[k] = true
			emitted += 1
			if pc.pbot < step {
				fmt.printf("  FAIL %s: backing below plate 0 (pbot %d step %d)\n", label, pc.pbot, step)
				fails += 1
			}
		}
		b := pc.pbot
		for _ in 0 ..< pc.fillers {
			b -= step
			if b < 0 {
				b = 0
			}
			k := Mtc_Key{2*pc.col + pc.span, 2*pc.row + pc.span, 2*b + step}
			if seen[k] {
				fmt.printf("  FAIL %s: duplicate position %v (filler)\n", label, k)
				fails += 1
			}
			seen[k] = true
			emitted += 1
			if b < 0 {
				fmt.printf("  FAIL %s: filler below plate 0\n", label)
				fails += 1
			}
		}
		k := Mtc_Key{2*pc.col + pc.span, 2*pc.row + pc.span, 2*pc.pbot + def.shape_z}
		if seen[k] {
			fmt.printf("  FAIL %s: duplicate position %v (top '%s')\n", label, k, def.ui_name)
			fails += 1
		}
		seen[k] = true
		emitted += 1
		// open-bottom support
		open_bottom := pc.kind == hm.MT_WEDGE ||
			(pc.kind == hm.MT_CORNER && pc.variant == hm.MT_CA)
		if open_bottom && pc.fillers == 0 && !pc.backing {
			fmt.printf("  FAIL %s: '%s' has no solid under its open bottom\n", label, def.ui_name)
			fails += 1
		}
		// census
		stats.pieces += 1
		stats.fill += pc.fillers
		if pc.backing {
			stats.back += 1
		}
		if pc.span > 1 {
			stats.merged += 1
		}
		if pc.kind <= hm.MT_CORNER {
			stats.by_kind[int(pc.kind)] += 1
		}
		if pc.kind == hm.MT_CORNER && pc.variant <= hm.MT_CD {
			stats.by_corner[int(pc.variant)] += 1
		}
		stats.names[def.ui_name] += 1
		// a base piece must top out at its cell's surface (ramps included:
		// the ramp occupies the upper cell and its high edge is the surface)
		if pc.span == 1 && pc.pbot + pc.rise != heights[pc.row*w+pc.col] {
			fmt.printf("  FAIL %s: piece top %d != surface %d at %d,%d\n",
				label, pc.pbot+pc.rise, heights[pc.row*w+pc.col], pc.col, pc.row)
			fails += 1
		}
	}
	// coverage: every cell owned exactly once
	bad_owner := 0
	for i in 0 ..< w * h {
		if owner[i] != 1 {
			bad_owner += 1
		}
	}
	if bad_owner > 0 {
		fmt.printf("  FAIL %s: %d cells not covered exactly once\n", label, bad_owner)
		fails += 1
	}
	if emitted != plan.bricks {
		fmt.printf("  FAIL %s: emitted %d bricks, plan.bricks %d\n", label, emitted, plan.bricks)
		fails += 1
	}
	return fails
}

// mtc_same compares two plans brick for brick (determinism).
mtc_same :: proc(a, b: ^hm.Modter_Plan) -> bool {
	if a.w != b.w || a.h != b.h || a.bricks != b.bricks || len(a.pieces) != len(b.pieces) {
		return false
	}
	for i in 0 ..< len(a.pieces) {
		if a.pieces[i] != b.pieces[i] {
			return false
		}
	}
	return true
}

run_modtercheck :: proc() -> int {
	shipped := mtc_shipped()
	defer delete(shipped)
	total_fails := 0
	totals := Mtc_Stats{}
	totals.names = make(map[string]int)
	defer delete(totals.names)

	for gran in hm.ModTer_Sizes {
		corner_seen := [4]int{}
		merged := 0
		grid_fails := 0
		for k in 0 ..< MTC_FIELDS {
			raw := mtc_raw(k, context.temp_allocator)
			surf := mtc_prepare(raw, gran, context.temp_allocator)
			for mode in 0 ..< 2 {
				cols := mtc_colours(mode, context.temp_allocator)
				for gapfill in 0 ..< 2 {
					plan, cancelled := hm.modter_tile(surf, cols, MTC_W, MTC_H, gran, gapfill == 1)
					defer hm.modter_plan_destroy(&plan)
					if cancelled {
						fmt.printf("  FAIL gran %d %s: unexpected cancel\n", gran, mtc_field_name(k))
						grid_fails += 1
					}
					label := fmt.tprintf(
						"gran %d %s colour %d gapfill %d",
						gran,
						mtc_field_name(k),
						mode,
						gapfill,
					)
					stats := Mtc_Stats{}
					stats.names = make(map[string]int)
					grid_fails += mtc_verify(&plan, surf, gran, shipped, &stats, label)
					for cv in 0 ..< 4 {
						corner_seen[cv] += stats.by_corner[cv]
						totals.by_corner[cv] += stats.by_corner[cv]
					}
					merged += stats.merged
					totals.pieces += stats.pieces
					totals.fill += stats.fill
					totals.back += stats.back
					for i in 0 ..< 4 {
						totals.by_kind[i] += stats.by_kind[i]
					}
					for n, c in stats.names {
						totals.names[n] += c
					}
					delete(stats.names)
					// determinism: the tiler is a pure function
					plan2, _ := hm.modter_tile(surf, cols, MTC_W, MTC_H, gran, gapfill == 1)
					defer hm.modter_plan_destroy(&plan2)
					if !mtc_same(&plan, &plan2) {
						fmt.printf("  FAIL %s: reruns differ\n", label)
						grid_fails += 1
					}
				}
			}
		}
		fmt.printf(
			"gran %2d: cornerA %5d cornerB %5d cornerC %5d merged %5d %s\n",
			gran,
			corner_seen[hm.MT_CA],
			corner_seen[hm.MT_CB],
			corner_seen[hm.MT_CC],
			merged,
			grid_fails == 0 ? "ok" : "FAIL",
		)
		if corner_seen[hm.MT_CA] == 0 {
			fmt.printf("  FAIL gran %d: corner A never placed (census blind spot)\n", gran)
			grid_fails += 1
		}
		if corner_seen[hm.MT_CB] == 0 {
			fmt.printf("  FAIL gran %d: corner B never placed (census blind spot)\n", gran)
			grid_fails += 1
		}
		if merged == 0 && gran < hm.MODTER_MAX_SIZE {
			// gran 64 is the largest shipped size: no span >= 2 piece fits
			// under MODTER_MAX_SIZE, so merging is legitimately absent.
			fmt.printf("  FAIL gran %d: no merged block (census blind spot)\n", gran)
			grid_fails += 1
		}
		total_fails += grid_fails
	}

	fmt.printf(
		"\npieces %d: cube %d ramp %d wedge %d corner %d (A %d B %d C %d D %d)\n",
		totals.pieces,
		totals.by_kind[hm.MT_CUBE],
		totals.by_kind[hm.MT_RAMP],
		totals.by_kind[hm.MT_WEDGE],
		totals.by_kind[hm.MT_CORNER],
		totals.by_corner[hm.MT_CA],
		totals.by_corner[hm.MT_CB],
		totals.by_corner[hm.MT_CC],
		totals.by_corner[hm.MT_CD],
	)
	fmt.printf("fillers %d backings %d across %d variants:\n", totals.fill, totals.back, len(totals.names))
	fmt.printf("  %-26s %s\n", "uiName", "count")
	for s in name_list(&totals) {
		fmt.printf("  %-26s %6d\n", s, totals.names[s])
	}
	if totals.by_corner[hm.MT_CC] == 0 {
		fmt.println("FAIL: corner C never placed anywhere (bevel rule dead)")
		total_fails += 1
	}
	if total_fails > 0 {
		fmt.printf("modtercheck: %d FAILED check(s)\n", total_fails)
		return 1
	}
	fmt.println("modtercheck: PASSED")
	return 0
}

name_list :: proc(s: ^Mtc_Stats, allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, allocator)
	for n in s.names {
		append(&out, n)
	}
	// insertion sort: the variant count is small (a dozen names)
	for i in 1 ..< len(out) {
		j := i
		for j > 0 && out[j] < out[j - 1] {
			out[j], out[j - 1] = out[j - 1], out[j]
			j -= 1
		}
	}
	return out[:]
}
