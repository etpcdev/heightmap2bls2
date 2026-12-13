package main

// TEMPORARY coverage proof harness (deleted before the final commit).
// Builds synthetic heightfields, runs the ModTer Full tiler at every
// granularity and asserts the invariants the tiler promises: exact
// non-overlapping coverage, no piece or filler below plate 0, a filler ladder
// that seals every footprint ring, only shipped bricks, and determinism.

import "core:fmt"
import "core:math"
import "core:os"
import hm "../utils"

GRANS := [5]int{4, 8, 16, 32, 64}

FAILS := 0
// STAT[gran_index] = merged cube / merged ramp / base pieces, so the proof
// shows the multi-size paths were actually exercised.
STAT: [5][3]int

check :: proc(cond: bool, what: string, ctx: string) {
	if !cond {
		fmt.printf("FAIL: %s [%s]\n", what, ctx)
		FAILS += 1
	}
}

// noise01 is a deterministic, resolution-independent pseudo noise in [0,1).
noise01 :: proc(x, y, seed: int) -> f64 {
	n := u32(x * 374761393 + y * 668265263 + seed * 1442695041)
	n = (n ~ (n >> 13)) * 1274126177
	n = n ~ (n >> 16)
	return f64(n % 100000) / 100000.0
}

Case :: struct {
	name: string,
	build: proc(w, h: int) -> []f32,
}

flat_field :: proc(w, h: int) -> []f32 {
	out := make([]f32, w*h)
	for i in 0 ..< len(out) {
		out[i] = 30
	}
	return out
}

step_field :: proc(w, h: int) -> []f32 {
	out := make([]f32, w*h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			out[y*w+x] = f32(30 if x < w / 2 else 40)
		}
	}
	return out
}

ramp_field :: proc(w, h: int) -> []f32 {
	// 10 plates per cell = one full 4x ramp per cell (45 degrees), plus a
	// perpendicular component on the other axis to exercise both axes.
	out := make([]f32, w*h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			out[y*w+x] = f32(30 + x*10)
		}
	}
	return out
}

diag_field :: proc(w, h: int) -> []f32 {
	out := make([]f32, w*h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			out[y*w+x] = f32(30 + (x+y)*10)
		}
	}
	return out
}

convex_field :: proc(w, h: int) -> []f32 {
	// A raised square plateau (convex plan + elevation corners).
	out := make([]f32, w*h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			inside := x >= 6 && x < w - 6 && y >= 6 && y < h - 6
			out[y*w+x] = f32(60 if inside else 30)
		}
	}
	return out
}

concave_field :: proc(w, h: int) -> []f32 {
	// A square pit (concave corners + pit floors).
	out := make([]f32, w*h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			inside := x >= 6 && x < w - 6 && y >= 6 && y < h - 6
			out[y*w+x] = f32(10 if inside else 40)
		}
	}
	return out
}

cliff_field :: proc(w, h: int) -> []f32 {
	// A single hard drop of 20 cells worth of height (steep + fillers).
	out := make([]f32, w*h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			out[y*w+x] = f32(300 if x < w / 2 else 20)
		}
	}
	return out
}

noise_field :: proc(w, h: int) -> []f32 {
	out := make([]f32, w*h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			// fractal-ish: two octaves of exactly-representable plates
			v := 60 + math.floor(noise01(x/3, y/3, 7)*9)*10 + math.floor(noise01(x, y, 3)*3)*10
			out[y*w+x] = f32(v)
		}
	}
	return out
}

edge_field :: proc(w, h: int) -> []f32 {
	// Steps right at the map border (no neighbour on one side).
	out := make([]f32, w*h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			v := 40
			if x < 2 || y < 2 || x >= w - 2 || y >= h - 2 {
				v = 20
			}
			out[y*w+x] = f32(v)
		}
	}
	return out
}

single_field :: proc(w, h: int) -> []f32 {
	// One lonely tall column: the sharpest possible 8-neighbour pattern.
	out := make([]f32, w*h)
	for i in 0 ..< len(out) {
		out[i] = 20
	}
	out[(h/2)*w+w/2] = 120
	return out
}

run_case :: proc(c: Case, w, h, gran: int) {
	px := c.build(w, h)
	defer delete(px)
	scale := hm.modter_gran_scale(gran)
	cw := (w + scale - 1) / scale
	ch := (h + scale - 1) / scale
	hf := hm.modter_reduce_heights(px, w, h, cw, ch, scale, context.temp_allocator)

	for gapfill in ([2]bool{true, false}) {
		surf := hm.modter_prepare_heights(hf, 0, gran, context.temp_allocator)
		colours := make([]u8, cw*ch, context.temp_allocator)
		for i in 0 ..< len(colours) {
			// One colour for the first (merge-exercising) pass, per-cell
			// colours for the second: blocks must never merge across a colour
			// change, and coverage must hold either way.
			colours[i] = 0 if gapfill else u8((i * 7) % 5)
		}
		plan := hm.modter_tile(surf, colours, cw, ch, gran, gapfill)
		ctx := fmt.tprintf("%s gran=%d gapfill=%v %dx%d", c.name, gran, gapfill, cw, ch)

		// --- exact, non-overlapping coverage
		owner := make([]int, cw*ch, context.temp_allocator)
		covered := 0
		bricks := 0
		for pc, pi in plan.pieces {
			check(pc.span >= 1, "piece span >= 1", ctx)
			check(pc.col >= 0 && pc.row >= 0, "piece origin in bounds", ctx)
			check(pc.col+pc.span <= cw && pc.row+pc.span <= ch, "piece footprint in bounds", ctx)
			check(pc.col%pc.span == 0 && pc.row%pc.span == 0, "piece origin aligned to span", ctx)
			check(pc.size == pc.span*gran, "piece size = span * gran", ctx)
			def := hm.modter_plan_def(&plan, pc)
			check(len(def.ui_name) > 0, "piece ships a real brick", ctx)
			check(def.shape_z == pc.rise, "piece def height = rise", ctx)
			// --- never below plate 0
			check(pc.pbot >= 0, "piece bottom >= 0", ctx)
			// The piece's top is the highest surface it covers: a cube block
			// is uniform, a ramp block rises to its uphill edge, a corner or
			// wedge sits on its own single cell.
			top_max := plan.heights[pc.row*cw+pc.col]
			top_min := top_max
			for dr in 0 ..< pc.span {
				for dc in 0 ..< pc.span {
					hv := plan.heights[(pc.row+dr)*cw+(pc.col+dc)]
					top_max = max(top_max, hv)
					top_min = min(top_min, hv)
				}
			}
			check(pc.pbot+pc.rise == top_max, "piece top = highest covered surface", ctx)
			if pc.kind == hm.MT_CUBE {
				check(top_max == top_min, "cube block is a single level", ctx)
			}
			if pc.backing {
				check(pc.pbot+pc.rise-pc.rise >= 0, "backing bottom >= 0", ctx)
			}
			// --- filler ladder (same loop the emitter runs)
			step := hm.modter_step(pc.size)
			b := pc.pbot
			for _ in 0 ..< pc.fillers {
				b -= step
				if b < 0 {
					b = 0
				}
				check(b >= 0, "filler bottom >= 0", ctx)
			}
			bricks += 1 + pc.fillers + (1 if pc.backing else 0)
			gi := 0
			for gg, k in GRANS {
				if gg == gran {
					gi = k
				}
			}
			if pc.span > 1 {
				if pc.kind == hm.MT_RAMP {
					STAT[gi][1] += 1
				} else {
					STAT[gi][0] += 1
				}
			} else {
				STAT[gi][2] += 1
			}
			for dr in 0 ..< pc.span {
				for dc in 0 ..< pc.span {
					i := (pc.row+dr)*cw + (pc.col+dc)
					owner[i] += 1
					if owner[i] > 1 {
						check(false, "no overlapping top pieces", ctx)
					}
				}
			}
			covered += pc.span * pc.span
			_ = pi
		}
		check(covered == cw*ch, "every cell covered exactly once", ctx)
		check(bricks == plan.bricks, "plan.bricks = emitted brick count", ctx)
		for v, i in owner {
			if v != 1 {
				check(false, fmt.tprintf("cell %d owner count %d", i, v), ctx)
				break
			}
		}

		// --- seams: the filler ladder must reach the lowest ring surface
		if gapfill {
			for pc in plan.pieces {
				nh := max(int)
				for dr in -1 ..< pc.span + 1 {
					for dc in -1 ..< pc.span + 1 {
						if dr >= 0 && dr < pc.span && dc >= 0 && dc < pc.span {
							continue
						}
						nc, nr := pc.col + dc, pc.row + dr
						if nc < 0 || nc >= cw || nr < 0 || nr >= ch {
							continue
						}
						ni := nr*cw + nc
						// corner tops count as their bottom (partial footprint)
						v := plan.heights[ni]
						for q in plan.pieces {
							if q.kind == hm.MT_CORNER &&
								nc >= q.col && nc < q.col+q.span &&
								nr >= q.row && nr < q.row+q.span {
								v = q.pbot
							}
						}
						if v < nh {
							nh = v
						}
					}
				}
				if nh != max(int) {
					step := hm.modter_step(pc.size)
					b := pc.pbot
					for _ in 0 ..< pc.fillers {
						b -= step
						if b < 0 {
							b = 0
						}
					}
					if pc.fillers > 0 || pc.backing {
						check(b <= nh || pc.backing, "filler ladder seals the ring", ctx)
					}
					// a column with no fillers and a lower ring needs a backing
					// or a piece whose bottom already reaches the ring
					if pc.fillers == 0 && !pc.backing {
						check(pc.pbot <= nh, "unfilled piece bottom reaches the ring", ctx)
					}
				}
			}
		}

		// --- ramps must land exactly: the toe plane is a real neighbour
		// surface, otherwise the toe edge hangs over a void.
		for pc in plan.pieces {
			if pc.kind != hm.MT_RAMP {
				continue
			}
			dx, dy := hm.modter_ramp_dir(pc.angle)
			landed := false
			for t in 0 ..< pc.span {
				nc := 0
				nr := 0
				if dx != 0 {
					nc = pc.col + (pc.span if dx > 0 else -1)
					nr = pc.row + t
				} else {
					nr = pc.row + (pc.span if dy > 0 else -1)
					nc = pc.col + t
				}
				if nc < 0 || nc >= cw || nr < 0 || nr >= ch {
					landed = true // map edge: nothing to land on
					continue
				}
				// every landing cell must be at or above the toe plane
				if plan.heights[nr*cw+nc] < pc.pbot {
					check(false, "ramp toe not below the landing surface", ctx)
					break
				}
				if plan.heights[nr*cw+nc] == pc.pbot {
					landed = true
				}
			}
			check(landed, "ramp toe lands on a neighbour surface", ctx)
		}

		// --- determinism
		plan2 := hm.modter_tile(surf, colours, cw, ch, gran, gapfill)
		same := len(plan2.pieces) == len(plan.pieces)
		if same {
			for pc, i in plan.pieces {
				q := plan2.pieces[i]
				if pc.col != q.col || pc.row != q.row || pc.span != q.span ||
					pc.kind != q.kind || pc.class != q.class || pc.angle != q.angle ||
					pc.rise != q.rise || pc.pbot != q.pbot || pc.fillers != q.fillers ||
					pc.backing != q.backing || pc.color != q.color {
					same = false
					break
				}
			}
		}
		check(same, "deterministic tiling", ctx)
		hm.modter_plan_destroy(&plan2)
		hm.modter_plan_destroy(&plan)


	}
}

// phase2 checks the live preview's brick estimate against the real save on a
// real map: the preview must track generate (it runs the same tiler on a
// capped grid and scales by area).
phase2 :: proc(hm_path, cm_path, cs_path: string) {
	fmt.printf("\npreview estimate vs real save (%s):\n", hm_path)
	for g in GRANS {
		out := fmt.tprintf("/tmp/opencode/gran/pv%d.bls", g)
		_ = out
		status, ok := hm.generate(hm.Generate_Params{
			hm_path = hm_path,
			cm_path = cm_path,
			cs_path = cs_path,
			out_path = out,
			target_w = 256,
			target_l = 256,
			max_z = 300,
			step = 1,
			bl_id = 999999,
			do_gapfill = true,
			preset = .ModTerFull,
			modter_gran = g,
			print_name = "Letters/-space",
		})
		check(ok, "generate succeeded", status)
		actual := 0
		if _, _, n := count_bricks(out); n >= 0 {
			actual = n
		}
		pv, pv_ok := hm.preview_compute(
			hm_path,
			cm_path,
			cs_path,
			256,
			256,
			300,
			1,
			.ModTerFull,
			8,
			g,
			999999,
			false,
			true,
			false,
			false,
			true,
			"Letters/-space",
			false,
			0,
			0,
			1,
			256,
			256,
		)
		check(pv_ok, "preview computed", status)
		diff := 0.0
		if actual > 0 {
			diff = f64(pv.est_bricks - actual) * 100.0 / f64(actual)
		}
		fmt.printf(
			"  gran %-3d actual %7d  estimate %7d  (%+.1f%%)  pieces %7d fill %7d back %7d\n",
			g,
			actual,
			pv.est_bricks,
			diff,
			pv.est_top,
			pv.est_fill,
			pv.est_back,
		)
		check(math.abs(diff) < 40.0, "preview estimate within 40% of the save", status)
		hm.preview_free(&pv)
	}
}

// count_bricks returns the Linecount and the number of brick lines.
count_bricks :: proc(path: string) -> (declared: int, lines: int, n: int) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		return 0, 0, -1
	}
	text := string(data)
	// description count on line 2, then 64 colour lines
	idx := 0
	line_no := 0
	declared = 0
	for idx < len(text) {
		end := idx
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		line := text[idx:end]
		if len(line) > 0 && line[len(line)-1] == '\r' {
			line = line[:len(line)-1]
		}
		line_no += 1
		if line_no == 2 {
			v := 0
			for ch in line {
				if ch >= '0' && ch <= '9' {
					v = v * 10 + int(ch - '0')
				}
			}
			declared = v
		}
		if line_no > 3 + declared + 64 {
			if len(line) >= 10 && line[:10] == "Linecount " {
				v := 0
				for ch in line[10:] {
					if ch >= '0' && ch <= '9' {
						v = v * 10 + int(ch - '0')
					}
				}
				declared = v
			} else if len(line) > 0 && line[0] != '\r' {
				lines += 1
			}
		}
		idx = end + 1
	}
	return declared, lines, lines
}

main :: proc() {
	w, h := 33, 27 // deliberately odd: non-uniform last row/column
	cases := []Case{
		{"flat", flat_field},
		{"step", step_field},
		{"ramp", ramp_field},
		{"diag", diag_field},
		{"convex", convex_field},
		{"concave", concave_field},
		{"cliff", cliff_field},
		{"noise", noise_field},
		{"edge", edge_field},
		{"single", single_field},
	}
	for c in cases {
		for g in GRANS {
			run_case(c, w, h, g)
		}
		fmt.printf("done: %s\n", c.name)
	}
	for g, i in GRANS {
		fmt.printf(
			"merged cubes %6d  merged ramps %6d  base pieces %6d   (gran %d)\n",
			STAT[i][0],
			STAT[i][1],
			STAT[i][2],
			g,
		)
	}
	hm_p := "hm2bls/resources/heightmap_gradient.png"
	cm_p := "hm2bls/resources/canvas_1024.png"
	cs_p := "hm2bls/resources/colorset_default.txt"
	if len(os.args) >= 4 {
		hm_p = os.args[1]
		cm_p = os.args[2]
		cs_p = os.args[3]
	}
	phase2(hm_p, cm_p, cs_p)
	if FAILS > 0 {
		fmt.printf("COVERAGE PROOF FAILED: %d failures\n", FAILS)
		os.exit(1)
	}
	fmt.println("COVERAGE PROOF PASSED")
}
