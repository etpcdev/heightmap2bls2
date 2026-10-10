package utils

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"

MAX_PIXELS :: 1024 * 1024 // generation guard: refuse above 1M columns
MAX_BRICKS :: 1000000 // refuse above ~1M emitted bricks (~64MB file)

Generate_Params :: struct {
	hm_path:       string,
	cm_path:       string,
	cs_path:       string,
	out_path:      string,
	target_w:      int, // 0 = native
	target_h:      int, // 0 = native
	max_z:         int, // 0 = no rescale
	step:          int, // <=1 = no clamp
	bl_id:         int,
	do_ground:     bool,
	do_gapfill:    bool,
	do_optimize:   bool,
	preset:        Brick_Preset,
	write_owner:   bool, // emit +-OWNER lines; off = public bricks like real saves
	modter_slopes: bool, // ModTer mode: ramp/steep cells on clean step transitions
	modter_size:   int, // ModTer cell size in studs: 4/8/16/32/64 (px per cell)
}

estimate_bricks :: proc(width, height: int) -> int {
	return width * height
}

generate :: proc(p: Generate_Params) -> (status: string, ok: bool) {
	// --- load heightmap ---
	hm_img, hm_ok := load_image_rgba(p.hm_path, i32(p.target_w), i32(p.target_h))
	if !hm_ok {
		return fmt.tprintf("cannot load heightmap: %s", p.hm_path), false
	}
	defer delete(hm_img.rgba)
	w, h := hm_img.width, hm_img.height
	if w <= 0 || h <= 0 {
		return "heightmap is empty", false
	}
	if w * h > MAX_PIXELS {
		return fmt.tprintf(
			"too big: %dx%d = %d columns (limit %d), set Width/Height to downscale (try 256x256)",
			w,
			h,
			w * h,
			MAX_PIXELS,
		), false
	}

	// --- load colormap at heightmap size ---
	if p.cm_path == "" {
		return "no colormap selected", false
	}
	cm_img, cm_ok := load_image_rgba(p.cm_path, i32(w), i32(h))
	if !cm_ok {
		return fmt.tprintf("cannot load colormap: %s", p.cm_path), false
	}
	defer delete(cm_img.rgba)
	if cm_img.width != w || cm_img.height != h {
		return "colormap size mismatch after resize", false
	}

	// --- load colorset ---
	if p.cs_path == "" {
		return "no colorset selected", false
	}
	cs, cs_ok := load_colorset(p.cs_path)
	if !cs_ok {
		return fmt.tprintf("cannot load colorset: %s", p.cs_path), false
	}
	defer colorset_destroy(&cs)

	// --- map colours (per pixel; modTer samples the cell centre later) ---
	indices_px, map_ok := map_colors(cm_img, cs)
	if !map_ok {
		return "colour mapping failed", false
	}
	// NOTE: no defer here; ownership transfers to `indices` below, and the
	// modTer branch frees the pixel arrays explicitly after resampling.

	// --- heights (per pixel) ---
	heights_px, _ := heights_from_image_rgba(hm_img)
	if p.max_z > 0 {
		resize_z(heights_px, p.max_z)
	}

	is_modter := p.preset == .ModTer
	step := p.step
	do_ground := p.do_ground
	cropped_note := ""
	heights := heights_px
	indices := indices_px
	if is_modter {
		// Resample to brick cells: one cell = size x size pixels (1 px =
		// 1 stud, so world scale is constant across sizes). Cell height =
		// rounded block average, colour = block centre pixel. Remainder
		// pixels are cropped.
		s := modter_valid_size(p.modter_size)
		cw, ch := w / s, h / s
		if cw < 1 || ch < 1 {
			return fmt.tprintf("map %dx%d smaller than one %dx%d cell", w, h, s, s), false
		}
		if cw * s != w || ch * s != h {
			cropped_note = fmt.tprintf(" (cropped to %dx%d cells)", cw, ch)
		}
		cell_h := make([]int, cw * ch)
		for r in 0 ..< ch {
			for c in 0 ..< cw {
				sum := 0
				for dr in 0 ..< s {
					for dc in 0 ..< s {
						sum += heights_px[(r*s+dr)*w + (c*s+dc)]
					}
				}
				cell_h[r*cw+c] = (sum + s * s / 2) / (s * s)
			}
		}
		cell_c := make([]u8, cw * ch)
		for r in 0 ..< ch {
			for c in 0 ..< cw {
				cell_c[r*cw+c] = indices_px[(r*s+s/2)*w + (c*s+s/2)]
			}
		}
		heights, indices = cell_h, cell_c
		delete(heights_px)
		delete(indices_px)
		w, h = cw, ch
		// Heights follow the modTer cube; columns always stand on plate 0.
		small_probe, _, _, _ := modter_set(s)
		step = small_probe.shape_z
		do_ground = true
	}
	defer delete(heights)
	defer delete(indices)
	if step > 1 {
		clamp_step(heights, step)
	}
	if do_ground {
		ground_heights(heights)
	}

	small, large := preset_bricks(p.preset)
	ramp: BrickDef
	steep: BrickDef
	has_steep := false
	if is_modter {
		cube, r, st, hs := modter_set(modter_valid_size(p.modter_size))
		small, large = cube, cube
		ramp, steep, has_steep = r, st, hs
	}

	// World pitch of one cell (= one pixel, or one modTer cell): half the
	// small brick's stud footprint, so same-size bricks tile edge-to-edge.
	pitch_x := f32(small.shape_x) * 0.5
	pitch_y := f32(small.shape_y) * 0.5

	// --- per-column work data ---
	stacks := make([]int, w * h)
	defer delete(stacks)
	for i in 0 ..< len(stacks) {
		stacks[i] = 1
	}
	use_large := make([]bool, w * h)
	defer delete(use_large)
	skip := make([]bool, w * h)
	defer delete(skip)

	// --- gapfill: ceil(gap / small_z) towers where drop exceeds small_z ---
	if p.do_gapfill {
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				hv := heights[idx]
				best := 1
				if row > 0 {
					gap := hv - heights[(row-1)*w+col]
					if gap > small.shape_z {
						n := int(math.ceil(f32(gap) / f32(small.shape_z)))
						if n > best {
							best = n
						}
					}
				}
				if row < h - 1 {
					gap := hv - heights[(row+1)*w+col]
					if gap > small.shape_z {
						n := int(math.ceil(f32(gap) / f32(small.shape_z)))
						if n > best {
							best = n
						}
					}
				}
				if col > 0 {
					gap := hv - heights[row*w+col-1]
					if gap > small.shape_z {
						n := int(math.ceil(f32(gap) / f32(small.shape_z)))
						if n > best {
							best = n
						}
					}
				}
				if col < w - 1 {
					gap := hv - heights[row*w+col+1]
					if gap > small.shape_z {
						n := int(math.ceil(f32(gap) / f32(small.shape_z)))
						if n > best {
							best = n
						}
					}
				}
				stacks[idx] = best
			}
		}
	}

	// --- optimize: merge uniform kx x ky cell blocks into the large brick ---
	// (ModTer has no large brick: merge_ratio is 1x1, so this is skipped.)
	if p.do_optimize && !is_modter {
		kx, ky := merge_ratio(small, large)
		if kx >= 2 && ky >= 2 {
			for row := 0; row + ky <= h; row += ky {
				for col := 0; col + kx <= w; col += kx {
					base := row * w + col
					bh0, bc0 := heights[base], indices[base]
					uniform := true
					max_stack := stacks[base]
					for dr in 0 ..< ky {
						for dc in 0 ..< kx {
							i := (row+dr) * w + (col+dc)
							if heights[i] != bh0 || indices[i] != bc0 {
								uniform = false
								break
							}
							if stacks[i] > max_stack {
								max_stack = stacks[i]
							}
						}
						if !uniform {
							break
						}
					}
					if !uniform {
						continue
					}
					for dr in 0 ..< ky {
						for dc in 0 ..< kx {
							i := (row+dr) * w + (col+dc)
							stacks[i] = max_stack
							if dr == 0 && dc == 0 {
								use_large[i] = true
							} else {
								skip[i] = true
							}
						}
					}
				}
			}
		}
	}

	// --- modTer slopes, pass 1: candidates as a pure function of heights.
	// Exactly one lower cardinal neighbour: one step down -> Full ramp
	// candidate, exactly two steps down -> Steep candidate (8/16/32 only).
	// Flanks (perpendicular to the fall line) must be at least as high.
	cand_ramp := make([]int, w * h)
	defer delete(cand_ramp)
	for i in 0 ..< len(cand_ramp) {
		cand_ramp[i] = -1
	}
	cand_steep := make([]int, w * h)
	defer delete(cand_steep)
	for i in 0 ..< len(cand_steep) {
		cand_steep[i] = -1
	}
	ramp_angle := make([]int, w * h)
	defer delete(ramp_angle)
	for i in 0 ..< len(ramp_angle) {
		ramp_angle[i] = -1
	}
	steep_angle := make([]int, w * h)
	defer delete(steep_angle)
	for i in 0 ..< len(steep_angle) {
		steep_angle[i] = -1
	}
	if is_modter && p.modter_slopes {
		at_least :: proc(hs: []int, w, h, col, row, want: int) -> bool {
			if col < 0 || col >= w || row < 0 || row >= h {
				return false
			}
			return hs[row*w+col] >= want
		}
		lower_at :: proc(hs: []int, w, h, col, row: int) -> (nh: int, present: bool) {
			if col < 0 || col >= w || row < 0 || row >= h {
				return 0, false
			}
			return hs[row*w+col], true
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				hv := heights[idx]
				ldx, ldy, lcount, ldepth := 0, 0, 0, 0
				ndirs := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
				for d in ndirs {
					nh, ok := lower_at(heights, w, h, col + d[0], row + d[1])
					if !ok || nh > hv - step {
						continue
					}
					lcount += 1
					ldx, ldy = d[0], d[1]
					ldepth = hv - nh
				}
				if lcount != 1 {
					continue
				}
				s1x, s1y, s2x, s2y: int
				if ldx != 0 {
					s1x, s1y = col, row - 1
					s2x, s2y = col, row + 1
				} else {
					s1x, s1y = col - 1, row
					s2x, s2y = col + 1, row
				}
				if !at_least(heights, w, h, s1x, s1y, hv) {
					continue
				}
				if !at_least(heights, w, h, s2x, s2y, hv) {
					continue
				}
				if ldepth == step {
					cand_ramp[idx] = modter_slope_angle(ldx, ldy)
				} else if ldepth == 2 * step && has_steep {
					cand_steep[idx] = modter_slope_angle(ldx, ldy)
				}
			}
		}

		// --- pass 2: landing + flank compatibility. A ramp's low edge is
		// uniform across its width, so it seals only against a flat-topped
		// landing or one continuing the same staircase (same fall
		// direction). Flanks must be solid cubes or identical sibling
		// ramps (same height, direction and kind, forming a slope carpet).
		// Rejections only ever replace slopes with cubes, which satisfy
		// every compatibility check, so one refinement pass is enough.
		cand_dir :: proc(cand_r, cand_s: []int, idx: int) -> (dx, dy: int, kind: int) {
			if cand_s[idx] >= 0 {
				dx, dy = slope_lower_dir(cand_s[idx])
				return dx, dy, 2
			}
			if cand_r[idx] >= 0 {
				dx, dy = slope_lower_dir(cand_r[idx])
				return dx, dy, 1
			}
			return 0, 0, 0
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				hv := heights[idx]
				kind := 0
				angle := -1
				if cand_steep[idx] >= 0 {
					kind, angle = 2, cand_steep[idx]
				} else if cand_ramp[idx] >= 0 {
					kind, angle = 1, cand_ramp[idx]
				} else {
					continue
				}
				ldx, ldy := slope_lower_dir(angle)
				// Landing: flat cube, or a slope continuing away from us.
				lx, ly := col + ldx, row + ldy
				if lx < 0 || lx >= w || ly < 0 || ly >= h {
					continue
				}
				// Landing: flat cube, or a slope continuing away from us.
				// Only a same-direction continuation presents a uniform
				// high edge to meet our low edge.
				lidx := ly * w + lx
				ldx2, ldy2, lkind := cand_dir(cand_ramp, cand_steep, lidx)
				if lkind != 0 && (ldx2 != ldx || ldy2 != ldy) {
					continue
				}
				// Flanks: solid cubes at our height or above, or identical
				// sibling slopes (same height, direction and kind).
				s1x, s1y, s2x, s2y: int
				if ldx != 0 {
					s1x, s1y = col, row - 1
					s2x, s2y = col, row + 1
				} else {
					s1x, s1y = col - 1, row
					s2x, s2y = col + 1, row
				}
				ok_flanks := true
				sxs := [2][2]int{{s1x, s1y}, {s2x, s2y}}
				for s in sxs {
					fx, fy := s[0], s[1]
					if fx < 0 || fx >= w || fy < 0 || fy >= h {
						ok_flanks = false
						break
					}
					fidx := fy * w + fx
					if heights[fidx] < hv {
						ok_flanks = false
						break
					}
					fdx, fdy, fkind := cand_dir(cand_ramp, cand_steep, fidx)
					if fkind != 0 && (fkind != kind || heights[fidx] != hv || fdx != ldx || fdy != ldy) {
						ok_flanks = false
						break
					}
				}
				if !ok_flanks {
					continue
				}
				if kind == 2 {
					steep_angle[idx] = angle
				} else {
					ramp_angle[idx] = angle
				}
			}
		}
	}

	// --- brick estimate guard (before the heavy emit) ---
	total_est := 0
	for s in stacks {
		total_est += s
	}
	if total_est > MAX_BRICKS {
		return fmt.tprintf(
			"too many bricks (est. %d, limit %d): shrink Width/Height or Max height",
			total_est,
			MAX_BRICKS,
		), false
	}

	// --- emit bricks ---
	bb := strings.builder_make(context.temp_allocator)
	brick_count := 0
	kx, ky := merge_ratio(small, large)
	for row in 0 ..< h {
		for col in 0 ..< w {
			idx := row * w + col
			if skip[idx] {
				continue
			}
			top := heights[idx]
			count := stacks[idx]
			ci := int(indices[idx])
			bx := cell_center(col, pitch_x, 1)
			by := cell_center(row, pitch_y, 1)
			if steep_angle[idx] >= 0 {
				// Steep ramp spans two bands at top-step; cubes below it.
				for s in 0 ..< count {
					bottom := top - (count - 1 - s) * small.shape_z
					if bottom > top - 2 * step {
						continue
					}
					brick_line(&bb, small.ui_name, bx, by, brick_z(bottom, small.shape_z), 0, ci, p.bl_id, p.write_owner)
					brick_count += 1
				}
				brick_line(&bb, steep.ui_name, bx, by, brick_z(top-step, steep.shape_z), steep_angle[idx], ci, p.bl_id, p.write_owner)
				brick_count += 1
			} else if ramp_angle[idx] >= 0 && !use_large[idx] {
				// Ramp replaces the top band; filler cubes below it.
				for s in 0 ..< count - 1 {
					bottom := top - (count - 1 - s) * small.shape_z
					brick_line(&bb, small.ui_name, bx, by, brick_z(bottom, small.shape_z), 0, ci, p.bl_id, p.write_owner)
					brick_count += 1
				}
				brick_line(&bb, ramp.ui_name, bx, by, brick_z(top, ramp.shape_z), ramp_angle[idx], ci, p.bl_id, p.write_owner)
				brick_count += 1
			} else {
				// Plain tower (merged large brick for optimized blocks).
				def := small
				if use_large[idx] {
					def = large
					bx = cell_center(col, pitch_x, kx)
					by = cell_center(row, pitch_y, ky)
				}
				for s in 0 ..< count {
					bottom := top - (count - 1 - s) * small.shape_z
					brick_line(&bb, def.ui_name, bx, by, brick_z(bottom, def.shape_z), 0, ci, p.bl_id, p.write_owner)
					brick_count += 1
				}
			}
		}
	}

	// --- write file (create parent dir if needed) ---
	if dir := filepath.dir(p.out_path); dir != "" && dir != "." {
		if !os.exists(dir) {
			os.make_directory(dir)
		}
	}
	if !write_bls_file(p.out_path, cs, BLS_DESCRIPTION, strings.to_string(bb), brick_count) {
		return fmt.tprintf("cannot write output: %s", p.out_path), false
	}

	return fmt.tprintf("%d bricks -> %s (%dx%d)%s", brick_count, p.out_path, w, h, cropped_note), true
}
