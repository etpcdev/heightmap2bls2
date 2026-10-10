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
	modter_slopes: bool, // ModTer mode: ramp cells descending one step toward lower neighbour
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

	// --- map colours ---
	indices, map_ok := map_colors(cm_img, cs)
	if !map_ok {
		return "colour mapping failed", false
	}
	defer delete(indices)

	// --- heights ---
	heights, _ := heights_from_image_rgba(hm_img)
	defer delete(heights)
	if p.max_z > 0 {
		resize_z(heights, p.max_z)
	}
	is_modter := p.preset == .ModTer
	step := p.step
	do_ground := p.do_ground
	if is_modter {
		// Heights follow the modTer cube: 10 plates per step, no manual
		// step; columns always stand on plate 0 (solid terrain).
		step = 10
		do_ground = true
	}
	if step > 1 {
		clamp_step(heights, step)
	}
	if do_ground {
		ground_heights(heights)
	}

	small, large := preset_bricks(p.preset)

	// World pitch of one cell (= one pixel = one small brick): half the
	// small brick's stud footprint, so same-size bricks tile edge-to-edge.
	pitch_x := f32(small.shape_x) * 0.5
	pitch_y := f32(small.shape_y) * 0.5

	// --- per-column work data (tower modes only; modTer builds full columns) ---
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
	// (skipped for modTer: full columns already reach plate 0.)
	if p.do_gapfill && !is_modter {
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

	// --- modTer slopes: a cell with exactly one lower cardinal neighbour,
	// whose two side neighbours (perpendicular to the fall line) are at
	// least as high, gets a ramp descending toward the lower neighbour.
	// Everything else stays a cube. Side rule keeps ramp flanks backed by
	// solid columns, so no triangular holes open up.
	ramp_angle := make([]int, w * h)
	defer delete(ramp_angle)
	for i in 0 ..< len(ramp_angle) {
		ramp_angle[i] = -1
	}
	if is_modter && p.modter_slopes {
		at_least :: proc(hs: []int, w, h, col, row, want: int) -> bool {
			if col < 0 || col >= w || row < 0 || row >= h {
				return false
			}
			return hs[row*w+col] >= want
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				hv := heights[idx]
				ldx, ldy, lcount := 0, 0, 0
				if col + 1 < w && heights[idx+1] <= hv - step {
					ldx, ldy, lcount = 1, 0, lcount + 1
				}
				if col > 0 && heights[idx-1] <= hv - step {
					ldx, ldy, lcount = -1, 0, lcount + 1
				}
				if row + 1 < h && heights[idx+w] <= hv - step {
					ldx, ldy, lcount = 0, 1, lcount + 1
				}
				if row > 0 && heights[idx-w] <= hv - step {
					ldx, ldy, lcount = 0, -1, lcount + 1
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
				ramp_angle[idx] = modter_slope_angle(ldx, ldy)
			}
		}
	}

	// --- brick estimate guard (before the heavy emit) ---
	total_est := 0
	if is_modter {
		for v in heights {
			total_est += v / step + 1
		}
	} else {
		for s in stacks {
			total_est += s
		}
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
	ramp := modter_ramp_def()
	for row in 0 ..< h {
		for col in 0 ..< w {
			idx := row * w + col
			if skip[idx] {
				continue
			}
			top := heights[idx]
			ci := int(indices[idx])
			bx := cell_center(col, pitch_x, 1)
			by := cell_center(row, pitch_y, 1)
			if is_modter {
				// Solid column: cubes from plate 0, ramp (or cube) on top.
				n := top / step + 1
				angle := ramp_angle[idx]
				for s in 0 ..< n - 1 {
					brick_line(&bb, small.ui_name, bx, by, brick_z(s*step, small.shape_z), 0, ci, p.bl_id, p.write_owner)
					brick_count += 1
				}
				if angle >= 0 {
					brick_line(&bb, ramp.ui_name, bx, by, brick_z(top, ramp.shape_z), angle, ci, p.bl_id, p.write_owner)
				} else {
					brick_line(&bb, small.ui_name, bx, by, brick_z(top, small.shape_z), 0, ci, p.bl_id, p.write_owner)
				}
				brick_count += 1
			} else if use_large[idx] {
				bx := cell_center(col, pitch_x, kx)
				by := cell_center(row, pitch_y, ky)
				count := stacks[idx]
				for s in 0 ..< count {
					bottom := top - (count - 1 - s) * small.shape_z
					brick_line(&bb, large.ui_name, bx, by, brick_z(bottom, large.shape_z), 0, ci, p.bl_id, p.write_owner)
					brick_count += 1
				}
			} else {
				count := stacks[idx]
				for s in 0 ..< count {
					bottom := top - (count - 1 - s) * small.shape_z
					brick_line(&bb, small.ui_name, bx, by, brick_z(bottom, small.shape_z), 0, ci, p.bl_id, p.write_owner)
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

	return fmt.tprintf("%d bricks -> %s (%dx%d)", brick_count, p.out_path, w, h), true
}
