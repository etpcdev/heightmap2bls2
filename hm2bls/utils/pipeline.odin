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
	target_l:      int, // 0 = native
	max_z:         int, // 0 = no rescale
	step:          int, // <=1 = no clamp
	bl_id:         int,
	do_ground:     bool,
	do_gapfill:    bool,
	do_optimize:   bool,
	preset:        Brick_Preset,
	write_owner:   bool, // emit +-OWNER lines; off = public bricks like real saves
	modter_wedges: bool, // ModTer mode: wedge caps on convex layer corners
	modter_size:   int, // ModTer cell size in studs: 4/8/16/32/64 (px per cell)
}

estimate_bricks :: proc(width, height: int) -> int {
	return width * height
}

generate :: proc(p: Generate_Params) -> (status: string, ok: bool) {
	// --- load heightmap ---
	hm_img, hm_ok := load_image_rgba(p.hm_path, i32(p.target_w), i32(p.target_l))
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
	heights := heights_px
	indices := indices_px
	if is_modter {
		// One pixel = one brick cell. The cell size only sets brick
		// dimensions (footprint, cube step) and world scale: W x H always
		// means W x H bricks on the horizontal plane, for every preset.
		s := modter_valid_size(p.modter_size)
		small_probe, _ := modter_set(s)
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
	wedge: BrickDef
	if is_modter {
		cube, w := modter_set(modter_valid_size(p.modter_size))
		small, large = cube, cube
		wedge = w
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

	// --- gapfill: ceil(gap / small_z) towers where drop exceeds small_z.
	// modTer also compares the four diagonal neighbours: at large cell
	// sizes a diagonal drop leaves under-tower bands visible at grazing
	// angles (diagonal point-contacts are not faces, so nothing else seals
	// them). 1x1-scale presets keep cardinal-only behaviour.
	if p.do_gapfill {
		diag := is_modter
		fill_from :: proc(hv, nh, brick_h: int) -> int {
			gap := hv - nh
			if gap > brick_h {
				return int(math.ceil(f32(gap) / f32(brick_h)))
			}
			return 1
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				hv := heights[idx]
				best := 1
				if row > 0 {
					n := fill_from(hv, heights[(row-1)*w+col], small.shape_z)
					if n > best {
						best = n
					}
				}
				if row < h - 1 {
					n := fill_from(hv, heights[(row+1)*w+col], small.shape_z)
					if n > best {
						best = n
					}
				}
				if col > 0 {
					n := fill_from(hv, heights[row*w+col-1], small.shape_z)
					if n > best {
						best = n
					}
				}
				if col < w - 1 {
					n := fill_from(hv, heights[row*w+col+1], small.shape_z)
					if n > best {
						best = n
					}
				}
				if diag {
					if row > 0 && col > 0 {
						n := fill_from(hv, heights[(row-1)*w+col-1], small.shape_z)
						if n > best {
							best = n
						}
					}
					if row > 0 && col < w - 1 {
						n := fill_from(hv, heights[(row-1)*w+col+1], small.shape_z)
						if n > best {
							best = n
						}
					}
					if row < h - 1 && col > 0 {
						n := fill_from(hv, heights[(row+1)*w+col-1], small.shape_z)
						if n > best {
							best = n
						}
					}
					if row < h - 1 && col < w - 1 {
						n := fill_from(hv, heights[(row+1)*w+col+1], small.shape_z)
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

	// --- modTer wedge caps: one pass, pure function of heights. A cell
	// whose two perpendicular cardinal neighbours plus the diagonal between
	// them are all lower, while the other two cardinals continue the plateau
	// (or touch map air), is a convex outer corner: its top band becomes a
	// wedge sloping down toward that outside diagonal. Straight edges,
	// concave notches and pillars stay plain cubes. At least one outside
	// face must be real in-bounds lower terrain (so flat ground at the map
	// corners never wedges); map-corner cells are therefore always cubes.
	// At most one diagonal can qualify per cell (any two share a cardinal
	// they demand opposite states of), so no priority rule is needed. The wedge fills its cell box
	// exactly like the cube it replaces: no mating, no cascade, and the
	// brick count is unchanged. Out-of-bounds counts as lower (air).
	wedge_angle := make([]int, w * h)
	defer delete(wedge_angle)
	for i in 0 ..< len(wedge_angle) {
		wedge_angle[i] = -1
	}
	if is_modter && p.modter_wedges {
		lower :: proc(hs: []int, w, h, col, row, hv: int) -> bool {
			if col < 0 || col >= w || row < 0 || row >= h {
				return true
			}
			return hs[row*w+col] < hv
		}
		high :: proc(hs: []int, w, h, col, row, hv: int) -> bool {
			if col < 0 || col >= w || row < 0 || row >= h {
				return true
			}
			return hs[row*w+col] >= hv
		}
		for row in 0 ..< h {
			for col in 0 ..< w {
				idx := row * w + col
				hv := heights[idx]
				// Diagonals (dx, dy); the two adjacent cardinals are the
				// outside faces, the other two continue the plateau.
				// At least one outside face must be real, in-bounds, lower
				// terrain: otherwise flat ground (or a lone plateau) meeting
				// map void at the map corners would bevel into nothing.
				diags := [4][2]int{{1, 1}, {1, -1}, {-1, 1}, {-1, -1}}
				for d in diags {
					dx, dy := d[0], d[1]
					real_drop := false
					if col+dx >= 0 && col+dx < w && heights[row*w+col+dx] < hv {
						real_drop = true
					}
					if row+dy >= 0 && row+dy < h && heights[(row+dy)*w+col] < hv {
						real_drop = true
					}
					if col+dx >= 0 && col+dx < w && row+dy >= 0 && row+dy < h &&
						heights[(row+dy)*w+col+dx] < hv {
						real_drop = true
					}
					if !real_drop {
						continue
					}
					if !lower(heights, w, h, col+dx, row, hv) {
						continue
					}
					if !lower(heights, w, h, col, row+dy, hv) {
						continue
					}
					if !lower(heights, w, h, col+dx, row+dy, hv) {
						continue
					}
					if !high(heights, w, h, col-dx, row, hv) {
						continue
					}
					if !high(heights, w, h, col, row-dy, hv) {
						continue
					}
					wedge_angle[idx] = modter_wedge_angle(dx, dy)
				}
			}
		}
	}

	// --- brick estimate guard (before the heavy emit) ---
	total_est := 0
	for s, i in stacks {
		total_est += s
		// Wedge backing cubes (one per unstacked wedge column) are not in stacks.
		if wedge_angle[i] >= 0 && s < 2 {
			total_est += 1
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
			if wedge_angle[idx] >= 0 {
				// Wedge replaces the top band. Its open half-bottom (and the
				// hollow under its slope face) must sit on a solid cube top:
				// count >= 2 guarantees filler cubes below, otherwise emit
				// one backing cube in the band directly under the wedge
				// (its bottom is top-step >= 0, so for a bottom-layer wedge
				// it sits exactly on the ground — never below it).
				if count < 2 {
					bbottom := top - small.shape_z
					brick_line(&bb, small.ui_name, bx, by, brick_z(bbottom, small.shape_z), 0, ci, p.bl_id, p.write_owner)
					brick_count += 1
				}
				for s in 0 ..< count - 1 {
					bottom := top - (count - 1 - s) * small.shape_z
					brick_line(&bb, small.ui_name, bx, by, brick_z(bottom, small.shape_z), 0, ci, p.bl_id, p.write_owner)
					brick_count += 1
				}
				brick_line(&bb, wedge.ui_name, bx, by, brick_z(top, wedge.shape_z), wedge_angle[idx], ci, p.bl_id, p.write_owner)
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

	return fmt.tprintf("%d bricks -> %s (%dx%d)", brick_count, p.out_path, w, h), true
}
