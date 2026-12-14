package main

import "core:fmt"
import "core:math"
import "core:strings"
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

MTC_FIELDS :: 25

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
	case 14:
		return "real-map"
	case 15:
		return "real-map-smoothed"
	case 16:
		return "axis-w"
	case 17:
		return "axis-n"
	case 18:
		return "axis-s"
	case 19:
		return "diag-sw"
	case 20:
		return "diag-nw"
	case 21:
		return "diag-se"
	case 22:
		return "skew-x" // 2:1 slope: one cardinal drops twice as fast
	case 23:
		return "skew-y"
	case 24:
		return "axis-steep" // 20 plates/cell: the 63-degree step the 8x Steep ramp serves
	}
	return "?"
}

// mtc_raw builds one synthetic field in raw plates (before quantize/ground).
mtc_raw :: proc(k: int, allocator := context.allocator) -> []int {
	raw := make([]int, MTC_W * MTC_H, allocator)
	if k == 14 || k == 15 {
		// a real procedural map (the Make tab's Grasslands recipe through
		// procgen_heights), at smoothing 0 (k == 14) and 12 (k == 15). The
		// pipeline smooths the CONTINUOUS field and quantizes afterwards;
		// here the plates are smoothed then quantized by mtc_prepare, which
		// is the same shape of field (a smoothed hillside) and exercises the
		// same tiler paths — the structural proof does not depend on which
		// side of the quantum the average lands.
		n := max(MTC_W, MTC_H)
		hs := hm.procgen_heights(n, 7, 4, 5)
		defer delete(hs)
		pf := make([]f32, MTC_W * MTC_H)
		defer delete(pf)
		for row in 0 ..< MTC_H {
			for col in 0 ..< MTC_W {
				pf[row*MTC_W+col] = hs[row*n+col] * 255.0
			}
		}
		if k == 15 {
			hm.modter_smooth_heights(pf, MTC_W, MTC_H, 12)
		}
		for v, i in pf {
			raw[i] = int(math.round(f64(v)))
		}
		return raw
	}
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
			// the four axis-slope orientations and the four diagonal ones. A
			// piece angle that is wrong by 90/180 degrees still produces a
			// perfectly plausible plan, so the only way to catch it is to
			// sweep every direction through the seam proof (the piece's
			// surface would no longer meet its neighbours').
			case 16: // axis, descending -X
				v = 40 + 10 * col
			case 17: // axis, descending -Y
				v = 40 + 10 * row
			case 18: // axis, descending +Y
				v = 40 + 10 * (MTC_H - 1 - row)
			case 19: // diagonal, descending -X-Y
				v = 40 + 10 * (col + row)
			case 20: // diagonal, descending -X+Y
				v = 40 + 10 * (col + MTC_H - 1 - row)
			case 21: // diagonal, descending +X-Y
				v = 40 + 10 * (MTC_W - 1 - col + row)
			// SKEWED slopes: one axis drops twice as fast, so every cell's two
			// lower cardinals sit at DIFFERENT levels (10 and 20 plated) — the
			// pattern that stayed a plain cube until CornerB took it, and the
			// one the in-game "three cube tops where the chamfer should be"
			// report was about.
			case 22:
				v = 40 + 10 * (2 * col + row)
			case 23:
				v = 40 + 10 * (col + 2 * row)
			// A 20-plate-per-cell axis slope: no base-size class expresses it at
			// gran 4, so the only shipped piece is a size-8+ ramp with the Steep
			// class (rise 40 over two cells). This is the field that keeps that
			// path covered — the in-game "steep 2:1 step wants a steep ramp"
			// note.
			case 24:
				v = 40 + 20 * col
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
	seams:  int, // sampled vertical slots between adjacent columns
	steep:  int, // pieces taller than the drop they face
	seam_max: f32,
	merged: int, // pieces with span > 1
	by_kind: [4]int, // cube / ramp / wedge / corner
	by_corner: [4]int, // A / B / C / D
	names:  map[string]int,
	// orientation census: corner variant x angle, and ramp angle, so the sweep
	// proves every rotation every trigger can produce is exercised
	corner_angle: [4][4]int,
	ramp_angle:   [4]int,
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
				fmt.printf("  FAIL %s: full filler rung below plate 0\n", label)
				fails += 1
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
		if pc.fill_last >= 0 {
			// the partial class cube closing a sub-step band: its own rise, not
			// the piece's step, so the key and the "above plate 0" test are exact
			lh := hm.modter_corner_rise(pc.size, pc.fill_last)
			if lh <= 0 || lh > 2*step {
				fmt.printf("  FAIL %s: partial filler of %d plates (step %d)\n", label, lh, step)
				fails += 1
			}
			k := Mtc_Key{2*pc.col + pc.span, 2*pc.row + pc.span, 2*(b - lh) + lh}
			if seen[k] {
				fmt.printf("  FAIL %s: duplicate position %v (partial filler)\n", label, k)
				fails += 1
			}
			seen[k] = true
			emitted += 1
			b -= lh
		}
		_ = b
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
		if open_bottom && pc.fillers == 0 && pc.fill_last < 0 && !pc.backing {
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
			stats.corner_angle[int(pc.variant)][(pc.angle % 4 + 4) % 4] += 1
		}
		if pc.kind == hm.MT_RAMP {
			stats.ramp_angle[(pc.angle % 4 + 4) % 4] += 1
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

// mtc_selftest proves the hole/seam proof is not vacuous: it takes a plan the
// proof accepts, damages it in the two ways the in-game reports described, and
// requires the proof to FAIL.
//
//   * strip a filler from a piece that has one -> its column stops short of the
//     neighbour's body, leaving the vertical slot that showed as an exposed
//     underside (the "red quad", "base too low" report);
//   * sink a ramp's bottom below the surface it lands on -> the too-steep
//     invariant ("the brick is too steep").
//
// A proof that passes both damaged plans would be measuring nothing.
mtc_selftest :: proc() -> (ok: bool) {
	raw := mtc_raw(7, context.temp_allocator)
	surf := mtc_prepare(raw, hm.MODTER_GRAN_MIN, context.temp_allocator)
	cols := mtc_colours(0, context.temp_allocator)
	plan, _ := hm.modter_tile(surf, cols, MTC_W, MTC_H, hm.MODTER_GRAN_MIN, true)
	defer hm.modter_plan_destroy(&plan)
	clean := hm.modter_check_seams(&plan, true)
	if clean.gaps > 0 || clean.too_steep > 0 || clean.filler_bad > 0 {
		fmt.printf("  FAIL selftest: the proof rejects an undamaged plan\n")
		return false
	}
	// 1. drop the filler ladder under one piece
	damaged, _ := hm.modter_tile(surf, cols, MTC_W, MTC_H, hm.MODTER_GRAN_MIN, true)
	defer hm.modter_plan_destroy(&damaged)
	hit := -1
	for pc, i in damaged.pieces {
		if pc.fillers > 0 {
			hit = i
			break
		}
	}
	if hit < 0 {
		fmt.printf("  FAIL selftest: no piece has a filler to strip\n")
		return false
	}
	damaged.pieces[hit].fillers = 0
	mut := hm.modter_check_seams(&damaged, true)
	if mut.gaps == 0 {
		fmt.printf(
			"  FAIL selftest: stripping the fillers of piece %d (%v) did not trip the seam proof\n",
			hit, damaged.pieces[hit],
		)
		return false
	}
	// 2. sink a ramp below the surface it lands on
	damaged2, _ := hm.modter_tile(surf, cols, MTC_W, MTC_H, hm.MODTER_GRAN_MIN, true)
	defer hm.modter_plan_destroy(&damaged2)
	rhit := -1
	for pc, i in damaged2.pieces {
		if pc.kind == hm.MT_RAMP && pc.span == 1 {
			rhit = i
			break
		}
	}
	if rhit < 0 {
		fmt.printf("  FAIL selftest: no ramp to sink\n")
		return false
	}
	damaged2.pieces[rhit].rise += 2 * hm.MODTER_QUANTUM
	mut2 := hm.modter_check_seams(&damaged2, true)
	if mut2.too_steep == 0 {
		fmt.printf("  FAIL selftest: an over-tall ramp was not reported\n")
		return false
	}
	// 3. rotate a sloped piece by 180 degrees: the piece still exists and is a
	// legal uiName, so only the geometry proof can notice — this is what makes
	// the four-orientation sweep meaningful.
	damaged3, _ := hm.modter_tile(surf, cols, MTC_W, MTC_H, hm.MODTER_GRAN_MIN, true)
	defer hm.modter_plan_destroy(&damaged3)
	ahit := -1
	for pc, i in damaged3.pieces {
		if pc.kind == hm.MT_RAMP || pc.kind == hm.MT_CORNER {
			ahit = i
			break
		}
	}
	if ahit < 0 {
		fmt.printf("  FAIL selftest: no sloped piece to rotate\n")
		return false
	}
	damaged3.pieces[ahit].angle = (damaged3.pieces[ahit].angle + 2) % 4
	mut3 := hm.modter_check_seams(&damaged3, true)
	if mut3.gaps + mut3.diag_gaps + mut3.too_steep == 0 {
		fmt.printf("  FAIL selftest: a 180-degree rotation was not reported\n")
		return false
	}
	fmt.printf(
		"detector self-test: stripped filler -> %d seam samples (+%d corner-line), sunk ramp -> %d too-steep, flipped angle -> %d seam + %d too-steep (all > 0, so the proof bites)\n",
		mut.gaps,
		mut.diag_gaps,
		mut2.too_steep,
		mut3.gaps + mut3.diag_gaps,
		mut3.too_steep,
	)
	return true
}

// mtc_cell_pattern describes a cell's local height pattern as a short
// signature: how many cardinals are lower, whether they
// share a level, how many diagonals are lower, and how the shallowest diagonal
// drop compares with the shallowest cardinal drop. Drops are in quanta.
//
// This is the instrument for "which diagonal patterns still fall back to a
// cube": the population with nd > 0 is exactly what a CornerB trigger is
// supposed to cover, and the signature names the shape to add.
mtc_cell_pattern :: proc(
	heights: []int, w, h, gran, col, row: int,
	allocator := context.allocator,
) -> string {
	if col <= 0 || row <= 0 || col >= w - 1 || row >= h - 1 {
		return "border"
	}
	idx := row * w + col
	hv := heights[idx]
	nc, nd := 0, 0
	cmin, cmax := 0, 0
	dmin := 0
	for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
		dx, dy := d[0], d[1]
		v := heights[(row+dy)*w+(col+dx)]
		if v < hv {
			d := hv - v
			if nc == 0 {
				cmin, cmax = d, d
			}
			cmin = min(cmin, d)
			cmax = max(cmax, d)
			nc += 1
		}
	}
	for d in ([4][2]int{{1, 1}, {1, -1}, {-1, 1}, {-1, -1}}) {
		dx, dy := d[0], d[1]
		v := heights[(row+dy)*w+(col+dx)]
		if v < hv {
			d := hv - v
			dmin = d if nd == 0 else min(dmin, d)
			nd += 1
		}
	}
	q := 10
	if nc == 0 && nd == 0 {
		return "flat"
	}
	b := strings.builder_make(allocator)
	fmt.sbprintf(&b, "%dc", nc)
	if nc >= 2 {
		if cmin == cmax {
			fmt.sbprintf(&b, "=%d", cmin/q)
		} else {
			fmt.sbprintf(&b, "skew(%d..%d)", cmin/q, cmax/q)
		}
	} else if nc == 1 {
		fmt.sbprintf(&b, "=%d", cmin/q)
	}
	fmt.sbprintf(&b, " d%d", nd)
	if nd >= 1 {
		fmt.sbprintf(&b, "=%d", dmin/q)
		if nc >= 1 {
			// named by where the diagonal CELL sits relative to the cardinals
			switch {
			case dmin < cmin:
				strings.write_string(&b, " diag-hi")
			case dmin == cmin:
				strings.write_string(&b, " diag-level")
			case:
				strings.write_string(&b, " diag-lo")
			}
		}
	}
	return strings.to_string(b)
}

run_modtercheck :: proc() -> int {
	shipped := mtc_shipped()
	defer delete(shipped)
	total_fails := 0
	if !mtc_selftest() {
		total_fails += 1
	}
	totals := Mtc_Stats{}
	totals.names = make(map[string]int)
	defer delete(totals.names)
	// cube-cell pattern census (colour 0 = merging on, gapfill on: the product
	// path), so "which diagonal patterns still stay cubes" is answerable.
	// `cube_diag` counts the actionable population: a plain cube with at least
	// one LOWER diagonal and not on the map border.
	cube_pat := make(map[string]int)
	defer delete(cube_pat)
	cube_diag_pat := make(map[string]int)
	defer delete(cube_diag_pat)
	cube_diag := 0
	// what each local pattern actually GETS (base-size pieces, colour 0,
	// gapfill on) — the mapping the tiler's trigger set encodes
	pat_piece := make(map[string]int)
	defer delete(pat_piece)

	for gran in hm.ModTer_Sizes {
		corner_seen := [4]int{}
		merged := 0
		grid_fails := 0
		seam_gaps := 0
		seam_steep := 0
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
					if mode == 0 && gapfill == 1 {
						for pc in plan.pieces {
							if pc.kind != hm.MT_CUBE || pc.span != 1 {
								continue
							}
							pat := mtc_cell_pattern(surf, MTC_W, MTC_H, gran, pc.col, pc.row)
							cube_pat[fmt.aprintf("gran %2d %s", gran, pat)] += 1
							if pat == "border" || pat == "flat" || strings.has_suffix(pat, " d0") {
								continue
							}
							cube_diag += 1
							cube_diag_pat[fmt.aprintf("gran %2d %s", gran, pat)] += 1
						}
						for pc in plan.pieces {
							if pc.span != 1 {
								continue
							}
							pat := mtc_cell_pattern(surf, MTC_W, MTC_H, gran, pc.col, pc.row)
							kind := "cube"
							switch pc.kind {
							case hm.MT_RAMP:
								kind = "ramp"
							case hm.MT_WEDGE:
								kind = "wedge"
							case hm.MT_CORNER:
								letters := [4]string{"A", "B", "C", "D"}
								kind = letters[pc.variant]
							}
							pat_piece[fmt.aprintf("gran %2d %-36s -> %s", gran, pat, kind)] += 1
						}
					}
					// hole/seam + too-steep proof over the piece solids
					seam := hm.modter_check_seams(&plan, gapfill == 1)
					defer hm.modter_seam_report_destroy(&seam)
					stats.seams = seam.gaps + seam.diag_gaps
					stats.steep = seam.too_steep
					stats.seam_max = seam.max_gap
					if seam.gaps > 0 || seam.too_steep > 0 || seam.filler_bad > 0 {
						fmt.printf(
							"  FAIL %s: seams %d (max %.1f plates) too-steep %d filler-mismatch %d\n",
							label, seam.gaps, seam.max_gap, seam.too_steep, seam.filler_bad,
						)
						for ex in seam.examples[:seam.nex] do if ex.along > 0 {
							fmt.printf(
								"    gap %v..%v plates between cells (%d,%d)/(%d,%d) at %.2f along the edge, piece %v\n",
								ex.lo, ex.hi, ex.col, ex.row, ex.ncol, ex.nrow, ex.along, plan.pieces[ex.piece],
							)
						} else {
							fmt.printf(
								"    too steep: piece %v at (%d,%d) rises %d above the %v it faces\n",
								plan.pieces[ex.piece], ex.col, ex.row, plan.pieces[ex.piece].rise, ex.lo,
							)
						}
						grid_fails += 1
					}
					totals.seams += stats.seams
					totals.steep += stats.steep
					seam_gaps += stats.seams
					seam_steep += stats.steep
					for cv in 0 ..< 4 {
						corner_seen[cv] += stats.by_corner[cv]
						totals.by_corner[cv] += stats.by_corner[cv]
						for an in 0 ..< 4 {
							totals.corner_angle[cv][an] += stats.corner_angle[cv][an]
						}
					}
					for an in 0 ..< 4 {
						totals.ramp_angle[an] += stats.ramp_angle[an]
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
			"gran %2d: cornerA %5d cornerB %5d cornerC %5d merged %5d seams %4d too-steep %3d %s\n",
			gran,
			corner_seen[hm.MT_CA],
			corner_seen[hm.MT_CB],
			corner_seen[hm.MT_CC],
			merged,
			seam_gaps,
			seam_steep,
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
	fmt.printf(
		"orientation census (angle 0..3, corner variant x angle):\n",
	)
	for cv in 0 ..< 4 {
		letters := [4]string{"A", "B", "C", "D"}
		fmt.printf(
			"  corner%s %6d %6d %6d %6d\n",
			letters[cv],
			totals.corner_angle[cv][0],
			totals.corner_angle[cv][1],
			totals.corner_angle[cv][2],
			totals.corner_angle[cv][3],
		)
	}
	fmt.printf(
		"  ramp    %6d %6d %6d %6d\n",
		totals.ramp_angle[0],
		totals.ramp_angle[1],
		totals.ramp_angle[2],
		totals.ramp_angle[3],
	)
	fmt.printf(
		"cube cells with a lower diagonal (colour 0, gapfill on): %d of the sweep\n",
		cube_diag,
	)
	fmt.printf("cube cells WITH a lower diagonal, by pattern (all of them):\n")
	dkeys := make([dynamic]string, context.temp_allocator)
	for k in cube_diag_pat {
		append(&dkeys, k)
	}
	for i in 1 ..< len(dkeys) {
		j := i
		for j > 0 && cube_diag_pat[dkeys[j]] > cube_diag_pat[dkeys[j - 1]] {
			dkeys[j], dkeys[j - 1] = dkeys[j - 1], dkeys[j]
			j -= 1
		}
	}
	for k in dkeys[:min(24, len(dkeys))] {
		fmt.printf("  %6d  %s\n", cube_diag_pat[k], k)
	}
	fmt.printf("pattern -> piece (base-size pieces, colour 0, gapfill on; every row):\n")
	pkeys := make([dynamic]string, context.temp_allocator)
	for k in pat_piece {
		append(&pkeys, k)
	}
	for i in 1 ..< len(pkeys) {
		j := i
		for j > 0 && pat_piece[pkeys[j]] > pat_piece[pkeys[j - 1]] {
			pkeys[j], pkeys[j - 1] = pkeys[j - 1], pkeys[j]
			j -= 1
		}
	}
	for k in pkeys[:min(160, len(pkeys))] {
		fmt.printf("  %6d  %s\n", pat_piece[k], k)
	}
	fmt.printf("cube-cell patterns (top 8 by count, for context):\n")
	keys := make([dynamic]string, context.temp_allocator)
	for k in cube_pat {
		append(&keys, k)
	}
	for i in 1 ..< len(keys) {
		j := i
		for j > 0 && cube_pat[keys[j]] > cube_pat[keys[j - 1]] {
			keys[j], keys[j - 1] = keys[j - 1], keys[j]
			j -= 1
		}
	}
	for k in keys[:min(8, len(keys))] {
		fmt.printf("  %6d  %s\n", cube_pat[k], k)
	}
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
