package utils

import "core:fmt"
import "core:math"
import "core:sync"

// Brick-budget autopilot.
//
// A target brick count (`Generate_Params.budget`, 0 = off) is met by lowering
// the effective resolution: the pipeline searches grid sizes at or below the
// requested size, counting each candidate with the SAME prepare + tile/merge
// code the real generation runs (so the reported estimate is the exact brick
// count of the chosen grid, and the save is guaranteed to match the report).
//
// Search shape (deterministic, no randomness):
//   1. cap the requested grid at the MAX_PIXELS guard;
//   2. count it; already at or under budget -> keep the full resolution;
//   3. otherwise scale both axes by sqrt(budget / count) (area-proportional),
//      re-count, and repeat until under budget (bounded 10 rounds, then 0.95x
//      steps toward the minimum dimension);
//   4. grow back in <=2% steps (bounded 6 rounds) while the count still fits,
//      so the hit lands as close to the target as the grid lattice allows.
//
// Documented tolerance: the chosen count is always <= budget, and the
// grow-back keeps it within ~5% below the target unless the requested
// resolution itself was already under budget (then the full resolution is
// kept and nothing is downscaled; e.g. a 512x512 default map at 120k uses the
// LOD/optimize path at full resolution when it fits). If even the smallest
// allowed grid (BUDGET_MIN_DIM per axis) exceeds the target, the run fails
// with an explanation naming the smallest achievable count.
//
// The budget only changes the effective resolution; the LOD toggle is honoured
// as set (LOD reduces the count at every resolution and its coverage is
// reported). ModTer Full is excluded: its cell grid is the granularity knob,
// which CLI users already have via --gran.

BUDGET_MIN_DIM :: 16

Budget_Choice :: struct {
	w:       int,
	h:       int,
	bricks:  int, // exact emitted brick count at (w, h)
	lod_pct: f32, // share of cells merged into multi-cell bricks (0 when off)
	note:    string,
}

Classic_Counts :: struct {
	total:        int, // exact emitted brick count
	group_bricks: int, // LOD: bricks inside multi-cell groups
	small_bricks: int, // LOD: bricks emitted as single-cell towers
	merged_cells: int, // LOD: cells covered by groups
	columns:      int, // emitted tower columns (one surface brick each = est_top)
	back:         int, // Layered wedge backing cubes (est_back)
}

// classic_count_grid returns the exact brick count the emitter would produce
// for a prepared classic/Layered grid under the current settings (LOD,
// optimize, wedge backing).
classic_count_grid :: proc(p: Generate_Params, cs: ^Colorset, g: ^Cp_Grid) -> (c: Classic_Counts) {
	small, large := preset_bricks(p.preset)
	if p.lod && !preset_is_modter(p.preset) {
		plan := lod_plan_build(
			g.heights,
			g.indices,
			g.stacks,
			g.w,
			g.h,
			small,
			large,
			cs,
			max(p.step, 1),
			LOD_COLOUR_DRIFT,
		)
		c.total = plan.total
		c.group_bricks = plan.group_bricks
		c.small_bricks = plan.small_bricks
		c.merged_cells = plan.merged_cells
		c.columns = len(plan.groups) + (g.w * g.h - plan.merged_cells)
		lod_plan_destroy(&plan)
		return
	}
	if p.do_optimize && !preset_is_modter(p.preset) {
		use_large, skip := classic_optimize(g.heights, g.indices, g.stacks, g.w, g.h, small, large)
		total := 0
		cols := 0
		for i in 0 ..< g.w * g.h {
			if !skip[i] {
				total += g.stacks[i]
				cols += 1
			}
		}
		delete(use_large)
		delete(skip)
		c.total = total
		c.small_bricks = total
		c.columns = cols
		return
	}
	total := 0
	for s in g.stacks {
		total += s
	}
	c.columns = g.w * g.h
	if p.preset == .ModTerLayered && p.modter_wedges {
		wa := modter_layered_wedges(g.heights, g.w, g.h)
		for a, i in wa {
			if a >= 0 && g.stacks[i] < 2 {
				total += 1
				c.back += 1
			}
		}
		delete(wa)
	}
	c.total = total
	c.small_bricks = total
	return
}

budget_count_at :: proc(
	p: Generate_Params,
	cs: ^Colorset,
	w, h: int,
	play_out: ^Play_Report = nil,
) -> (c: Classic_Counts, lod_pct: f32, err: string, ok: bool) {
	if gen_cancelled(p) {
		return {}, 0, "cancelled", false
	}
	hm_img, herr, hok := load_hm_at(p, w, h)
	if !hok {
		return {}, 0, herr, false
	}
	defer delete(hm_img.rgba)
	defer delete(hm_img.h16)
	if hm_img.width <= 0 || hm_img.height <= 0 {
		return {}, 0, "heightmap is empty", false
	}
	if hm_img.width * hm_img.height > MAX_PIXELS {
		return {}, 0, "budget candidate exceeds the column limit", false
	}
	// Auto colour sources synthesise their grid from the heights inside
	// classic_prepare, so only the File source needs a colormap load here.
	// Function-scope cleanup: the grid is still read by classic_prepare below
	// (a defer inside the if-block would free it at the end of that block).
	cm_img: ImageRGBA
	defer {
		if cm_img.rgba != nil {
			delete(cm_img.rgba)
		}
		if cm_img.h16 != nil {
			delete(cm_img.h16)
		}
	}
	if p.colour_source == .File {
		ci, cerr, cok := load_cm_at(p, hm_img.width, hm_img.height)
		cm_img = ci
		if !cok {
			return {}, 0, cerr, false
		}
		if cm_img.width != hm_img.width || cm_img.height != hm_img.height {
			return {}, 0, "colormap size mismatch after resize", false
		}
	}
	if gen_cancelled(p) {
		return {}, 0, "cancelled", false
	}
	g, gerr, gok := classic_prepare(p, cs^, hm_img, cm_img)
	if !gok {
		return {}, 0, gerr, false
	}
	defer cp_grid_destroy(&g)
	if gen_cancelled(p) {
		return {}, 0, "cancelled", false
	}
	if play_out != nil {
		play_out^ = g.play
	}
	c = classic_count_grid(p, cs, &g)
	return c, 100 * f32(c.merged_cells) / f32(g.w * g.h), "", true
}

// classic_exact_count is the shared "this grid would emit exactly this many
// bricks" query used by the budget search and the LOD/budget preview mirror.
// It honours the optional cancel flag between phases.
classic_exact_count :: proc(
	p: Generate_Params,
	cs: ^Colorset,
	w, h: int,
	cancel: ^bool = nil,
	play_out: ^Play_Report = nil,
) -> (c: Classic_Counts, lod_pct: f32, err: string, ok: bool) {
	if cancel != nil && sync.atomic_load(cancel) {
		return {}, 0, "cancelled", false
	}
	return budget_count_at(p, cs, w, h, play_out)
}

// budget_fit_dims scales (w, h) down so w*h <= MAX_PIXELS, aspect preserved.
budget_fit_dims :: proc(w, h: int) -> (int, int) {
	if w * h <= MAX_PIXELS {
		return w, h
	}
	f := max(f32(0.01), math.sqrt(f32(MAX_PIXELS) / f32(w * h)))
	nw := max(BUDGET_MIN_DIM, int(f32(w) * f))
	nh := max(BUDGET_MIN_DIM, int(f32(h) * f))
	for nw * nh > MAX_PIXELS && (nw > BUDGET_MIN_DIM || nh > BUDGET_MIN_DIM) {
		if nw >= nh && nw > BUDGET_MIN_DIM {
			nw -= 1
		} else if nh > BUDGET_MIN_DIM {
			nh -= 1
		} else {
			break
		}
	}
	return nw, nh
}

// budget_choose picks the effective grid size for p.budget against the
// requested dims (the probe grid generate already loaded). Note strings are
// temp-allocated like the rest of the status line.
budget_choose :: proc(p: Generate_Params, cs: ^Colorset, req_w, req_h: int) -> (choice: Budget_Choice, err: string) {
	target := p.budget
	if target > MAX_BRICKS {
		target = MAX_BRICKS
	}
	if target < 1 {
		return {}, "budget must be positive"
	}
	// 1. requested grid, capped at the column guard.
	w, h := budget_fit_dims(req_w, req_h)
	c, pct, cerr, cok := budget_count_at(p, cs, w, h)
	if !cok {
		return {}, cerr
	}
	if c.total <= target {
		choice = Budget_Choice{
			w = w,
			h = h,
			bricks = c.total,
			lod_pct = pct,
			note = fmt.tprintf(", budget %d: chosen %dx%d est %d bricks%s", p.budget, w, h, c.total, budget_lod_suffix(pct)),
		}
		return choice, ""
	}

	// 2. proportional shrink until under the target.
	min_w := min(BUDGET_MIN_DIM, w)
	min_h := min(BUDGET_MIN_DIM, h)
	best_w, best_h := 0, 0
	best_c := Classic_Counts{}
	best_pct := f32(0)
	cur_w, cur_h := w, h
	for _ in 0 ..< 10 {
		f := math.sqrt(f32(target) / f32(c.total))
		if f >= 1 {
			f = 0.98
		}
		nw := int(f32(cur_w) * f)
		nh := int(f32(cur_h) * f)
		nw = clamp(nw, min_w, w)
		nh = clamp(nh, min_h, h)
		if nw == cur_w && nh == cur_h {
			// Lattice stall: step one axis down so the loop progresses.
			if nw > min_w {
				nw -= 1
			} else if nh > min_h {
				nh -= 1
			} else {
				break
			}
		}
		cur_w, cur_h = nw, nh
		c, pct, cerr, cok = budget_count_at(p, cs, cur_w, cur_h)
		if !cok {
			return {}, cerr
		}
		if c.total <= target {
			best_w, best_h, best_c, best_pct = cur_w, cur_h, c, pct
			break
		}
	}
	// 3. still over: 0.95x steps down to the minimum dimensions.
	for best_w == 0 && c.total > target {
		if cur_w == min_w && cur_h == min_h {
			break
		}
		nw := max(min_w, int(f32(cur_w) * 0.95))
		nh := max(min_h, int(f32(cur_h) * 0.95))
		if nw == cur_w {
			nw = max(min_w, cur_w - 1)
		}
		if nh == cur_h {
			nh = max(min_h, cur_h - 1)
		}
		cur_w, cur_h = nw, nh
		c, pct, cerr, cok = budget_count_at(p, cs, cur_w, cur_h)
		if !cok {
			return {}, cerr
		}
		if c.total <= target {
			best_w, best_h, best_c, best_pct = cur_w, cur_h, c, pct
		}
	}
	if best_w == 0 {
		return {}, fmt.tprintf(
			"budget %d too small: even %dx%d needs %d bricks (raise the budget or use a ModTer preset)",
			p.budget,
			cur_w,
			cur_h,
			c.total,
		)
	}
	// 4. grow back in <=2% steps while the count still fits.
	for _ in 0 ..< 6 {
		nw := min(w, int(f32(best_w) * 1.02) + 1)
		nh := min(h, int(f32(best_h) * 1.02) + 1)
		if nw == best_w && nh == best_h {
			break
		}
		gc, gp, gerr, gok2 := budget_count_at(p, cs, nw, nh)
		if !gok2 {
			break
		}
		if gc.total <= target {
			best_w, best_h, best_c, best_pct = nw, nh, gc, gp
		} else {
			break
		}
	}
	choice = Budget_Choice{
		w = best_w,
		h = best_h,
		bricks = best_c.total,
		lod_pct = best_pct,
		note = fmt.tprintf(", budget %d: chosen %dx%d est %d bricks%s", p.budget, best_w, best_h, best_c.total, budget_lod_suffix(best_pct)),
	}
	return choice, ""
}

budget_lod_suffix :: proc(pct: f32) -> string {
	if pct <= 0 {
		return ""
	}
	return fmt.tprintf(", LOD %.0f%%", pct)
}
