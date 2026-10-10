package utils

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"

MAX_PIXELS :: 1024 * 1024 // generation guard: refuse above 1M columns (~64MB save)

Generate_Params :: struct {
	hm_path:     string,
	cm_path:     string,
	cs_path:     string,
	out_path:    string,
	target_w:    int, // 0 = native
	target_h:    int, // 0 = native
	max_z:       int, // 0 = no rescale
	step:        int, // <=1 = no clamp
	bl_id:       int,
	do_ground:   bool,
	do_gapfill:  bool,
	do_optimize: bool,
	preset:      Brick_Preset,
	write_owner: bool, // emit +-OWNER lines; off = public bricks like real saves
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
	if p.step > 1 {
		clamp_step(heights, p.step)
	}
	if p.do_ground {
		ground_heights(heights)
	}

	small, large := preset_bricks(p.preset)

	// World pitch of one cell (= one pixel = one small brick): half the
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
	if p.do_optimize {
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
			if use_large[idx] {
				bx := cell_center(col, pitch_x, kx)
				by := cell_center(row, pitch_y, ky)
				for s in 0 ..< count {
					bottom := top - (count - 1 - s) * small.shape_z
					brick_line(&bb, large.ui_name, bx, by, brick_z(bottom, large.shape_z), ci, p.bl_id, p.write_owner)
					brick_count += 1
				}
			} else {
				bx := cell_center(col, pitch_x, 1)
				by := cell_center(row, pitch_y, 1)
				for s in 0 ..< count {
					bottom := top - (count - 1 - s) * small.shape_z
					brick_line(&bb, small.ui_name, bx, by, brick_z(bottom, small.shape_z), ci, p.bl_id, p.write_owner)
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
