package gui

import "core:math"
import hm "../utils"

// Mirror/symmetry-aware brush dabs. Every pixel in the active footprint
// computes its delta/colour once and is applied to every orbit cell from
// hm.mirror_orbit (original + reflected across the chosen axis/axes), so
// from a symmetric grid the result stays mirror-identical within one
// quantisation step for every tool and brush shape. These paths only run
// while app.mirror_on is true; the mirror-off dispatch in paint.odin is
// untouched (byte-identical old behaviour).

// _mirror_hash_u32 is a deterministic integer hash for mirror noise /
// scatter so mirrored cells receive the same random choice on every
// replay (no shared RNG order dependence).
_mirror_hash_u32 :: proc(a, b, seed: int) -> u32 {
	h := u32(a * 374761393 + b * 668265263 + seed * 974711)
	h = (h ~ (h >> 13)) * 1274126177
	h = h ~ (h >> 16)
	return h
}

_mirror_mix :: proc(old, target: f32, w: f32) -> u8 {
	return u8(clamp(math.round(old + (target - old) * w), 0, 255))
}

paint_dab_mirror :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	d := app.paint_strength
	if d < PAINT_STR_MIN || d > PAINT_STR_MAX {
		return
	}
	if app.paint_mode == .Lower {
		d = -d
	}
	use16 := img.h16 != nil && len(img.h16) == img.width * img.height
	r2 := r * r
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			w := brush_weight(app, dx, dy, r)
			if w <= 0 {
				continue
			}
			pts, np := hm.mirror_orbit(img.width, img.height, x, y, app.mirror_axis, true)
			if use16 {
				d16 := int(math.round(f32(d) * w * 257.0))
				if d16 == 0 {
					continue
				}
				for k in 0 ..< np {
					idx := pts[k].y * img.width + pts[k].x
					nv := clamp(int(img.h16[idx]) + d16, 0, 65535)
					paint_set_h(img, idx, u16(nv))
				}
				continue
			}
			d8 := int(math.round(f32(d) * w))
			if d8 == 0 {
				continue
			}
			for k in 0 ..< np {
				idx := pts[k].y * img.width + pts[k].x
				nv := clamp(int(img.rgba[idx * 4]) + d8, 0, 255)
				o := idx * 4
				img.rgba[o] = u8(nv)
				img.rgba[o + 1] = u8(nv)
				img.rgba[o + 2] = u8(nv)
			}
		}
	}
}

flat_dab_mirror :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	v := u8(clamp(app.paint_flat, PAINT_FLAT_MIN, PAINT_FLAT_MAX))
	use16 := img.h16 != nil && len(img.h16) == img.width * img.height
	h := u16(v) * 257
	r2 := r * r
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			pts, np := hm.mirror_orbit(img.width, img.height, x, y, app.mirror_axis, true)
			for k in 0 ..< np {
				idx := pts[k].y * img.width + pts[k].x
				if use16 {
					paint_set_h(img, idx, h)
					continue
				}
				o := idx * 4
				img.rgba[o] = v
				img.rgba[o + 1] = v
				img.rgba[o + 2] = v
			}
		}
	}
}

noise_dab_mirror :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	d := clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)
	use16 := img.h16 != nil && len(img.h16) == img.width * img.height
	r2 := r * r
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			w := brush_weight(app, dx, dy, r)
			if w <= 0 {
				continue
			}
			hv := _mirror_hash_u32(dx, dy, app.paint_stroke_seed)
			t := f32(hv & 0xffff) / 65535.0
			off := int(math.round((t * 2 - 1) * f32(d) * w))
			if off == 0 {
				continue
			}
			pts, np := hm.mirror_orbit(img.width, img.height, x, y, app.mirror_axis, true)
			for k in 0 ..< np {
				idx := pts[k].y * img.width + pts[k].x
				if use16 {
					nv := clamp(int(img.h16[idx]) + off * 257, 0, 65535)
					paint_set_h(img, idx, u16(nv))
					continue
				}
				nv := clamp(int(img.rgba[idx * 4]) + off, 0, 255)
				o := idx * 4
				img.rgba[o] = u8(nv)
				img.rgba[o + 1] = u8(nv)
				img.rgba[o + 2] = u8(nv)
			}
		}
	}
}

smudge_dab_mirror :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	t := f32(clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)) / 100.0
	k := clamp(r / 6, 1, 5)
	slo_x := max(0, cx - r - k)
	shi_x := min(img.width - 1, cx + r + k)
	slo_y := max(0, cy - r - k)
	shi_y := min(img.height - 1, cy + r + k)
	sw := shi_x - slo_x + 1
	if img.h16 != nil && len(img.h16) == img.width * img.height {
		smudge_dab_mirror_h16(app, cx, cy, r, t, k, slo_x, shi_x, slo_y, shi_y, sw)
		return
	}
	snap := make([]u8, (shi_y - slo_y + 1) * sw)
	defer delete(snap)
	for y in slo_y ..= shi_y {
		for x in slo_x ..= shi_x {
			snap[(y - slo_y) * sw + (x - slo_x)] = img.rgba[(y * img.width + x) * 4]
		}
	}
	hsum := make([]u16, len(snap))
	defer delete(hsum)
	hcnt := make([]int, sw)
	for x in slo_x ..= shi_x {
		hcnt[x - slo_x] = min(shi_x, x + k) - max(slo_x, x - k) + 1
	}
	for y in slo_y ..= shi_y {
		acc := 0
		lo_prev := slo_x
		hi_prev := slo_x - 1
		base := (y - slo_y) * sw
		for x in slo_x ..= shi_x {
			lo := max(slo_x, x - k)
			hi := min(shi_x, x + k)
			for i := hi_prev + 1; i <= hi; i += 1 {
				acc += int(snap[base + (i - slo_x)])
			}
			for i := lo_prev; i < lo; i += 1 {
				acc -= int(snap[base + (i - slo_x)])
			}
			lo_prev, hi_prev = lo, hi
			hsum[base + (x - slo_x)] = u16(acc)
		}
	}
	r2 := r * r
	den := f32(r + 1)
	lo_x := max(0, cx - r)
	hi_x := min(img.width - 1, cx + r)
	lo_y := max(0, cy - r)
	hi_y := min(img.height - 1, cy + r)
	vsum := make([]int, sw)
	defer delete(vsum)
	vlo_prev := slo_y
	vhi_prev := slo_y - 1
	for y in lo_y ..= hi_y {
		vlo := max(slo_y, y - k)
		vhi := min(shi_y, y + k)
		for yy := vhi_prev + 1; yy <= vhi; yy += 1 {
			row := (yy - slo_y) * sw
			for i in 0 ..< sw {
				vsum[i] += int(hsum[row + i])
			}
		}
		for yy := vlo_prev; yy < vlo; yy += 1 {
			row := (yy - slo_y) * sw
			for i in 0 ..< sw {
				vsum[i] -= int(hsum[row + i])
			}
		}
		vlo_prev, vhi_prev = vlo, vhi
		vcnt := vhi - vlo + 1
		for x in lo_x ..= hi_x {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			avg := vsum[x - slo_x] / (hcnt[x - slo_x] * vcnt)
			old := int(snap[(y - slo_y) * sw + (x - slo_x)])
			w := 0.5 + 0.5 * math.cos(math.PI*f32(math.sqrt(f64(dx*dx+dy*dy))) / den)
			v := old + int(math.round(f32(avg - old) * t * w))
			nv := u8(clamp(v, 0, 255))
			pts, np := hm.mirror_orbit(img.width, img.height, x, y, app.mirror_axis, true)
			for j in 0 ..< np {
				idx := pts[j].y * img.width + pts[j].x
				o := idx * 4
				img.rgba[o] = nv
				img.rgba[o + 1] = nv
				img.rgba[o + 2] = nv
			}
		}
	}
}

smudge_dab_mirror_h16 :: proc(app: ^App, cx, cy, r: int, t: f32, k, slo_x, shi_x, slo_y, shi_y, sw: int) {
	img := &app.hm_img
	snap := make([]u16, (shi_y - slo_y + 1) * sw)
	defer delete(snap)
	for y in slo_y ..= shi_y {
		for x in slo_x ..= shi_x {
			snap[(y - slo_y) * sw + (x - slo_x)] = img.h16[y * img.width + x]
		}
	}
	hsum := make([]u32, len(snap))
	defer delete(hsum)
	hcnt := make([]int, sw)
	for x in slo_x ..= shi_x {
		hcnt[x - slo_x] = min(shi_x, x + k) - max(slo_x, x - k) + 1
	}
	for y in slo_y ..= shi_y {
		acc := 0
		lo_prev := slo_x
		hi_prev := slo_x - 1
		base := (y - slo_y) * sw
		for x in slo_x ..= shi_x {
			lo := max(slo_x, x - k)
			hi := min(shi_x, x + k)
			for i := hi_prev + 1; i <= hi; i += 1 {
				acc += int(snap[base + (i - slo_x)])
			}
			for i := lo_prev; i < lo; i += 1 {
				acc -= int(snap[base + (i - slo_x)])
			}
			lo_prev, hi_prev = lo, hi
			hsum[base + (x - slo_x)] = u32(acc)
		}
	}
	r2 := r * r
	den := f32(r + 1)
	lo_x := max(0, cx - r)
	hi_x := min(img.width - 1, cx + r)
	lo_y := max(0, cy - r)
	hi_y := min(img.height - 1, cy + r)
	vsum := make([]int, sw)
	defer delete(vsum)
	vlo_prev := slo_y
	vhi_prev := slo_y - 1
	for y in lo_y ..= hi_y {
		vlo := max(slo_y, y - k)
		vhi := min(shi_y, y + k)
		for yy := vhi_prev + 1; yy <= vhi; yy += 1 {
			row := (yy - slo_y) * sw
			for i in 0 ..< sw {
				vsum[i] += int(hsum[row + i])
			}
		}
		for yy := vlo_prev; yy < vlo; yy += 1 {
			row := (yy - slo_y) * sw
			for i in 0 ..< sw {
				vsum[i] -= int(hsum[row + i])
			}
		}
		vlo_prev, vhi_prev = vlo, vhi
		vcnt := vhi - vlo + 1
		for x in lo_x ..= hi_x {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			avg := vsum[x - slo_x] / (hcnt[x - slo_x] * vcnt)
			old := int(snap[(y - slo_y) * sw + (x - slo_x)])
			w := 0.5 + 0.5 * math.cos(math.PI*f32(math.sqrt(f64(dx*dx+dy*dy))) / den)
			v := clamp(old + int(math.round(f32(avg - old) * t * w)), 0, 65535)
			pts, np := hm.mirror_orbit(img.width, img.height, x, y, app.mirror_axis, true)
			for j in 0 ..< np {
				idx := pts[j].y * img.width + pts[j].x
				paint_set_h(img, idx, u16(v))
			}
		}
	}
}

paint_stamp_mirror :: proc(app: ^App, cx, cy: int) {
	switch app.paint_mode {
	case .Smudge:
		smudge_dab_mirror(app, cx, cy)
	case .Noise:
		noise_dab_mirror(app, cx, cy)
	case .Flat:
		flat_dab_mirror(app, cx, cy)
	case .Raise, .Lower:
		paint_dab_mirror(app, cx, cy)
	}
}

// --- Colour-grid (File colormap) mirror dabs -----------------------------

biome_solid_dab_mirror :: proc(app: ^App, cx, cy: int) {
	img := &app.cm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	t := f32(clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)) / 100.0
	bi := clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)
	e := hm.BIOME_TABLE[bi]
	r2 := r * r
	den := f32(r + 1)
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			w := (0.5 + 0.5 * math.cos(math.PI*f32(math.sqrt(f64(dx*dx+dy*dy))) / den)) * t
			if w <= 0 {
				continue
			}
			pts, np := hm.mirror_orbit(img.width, img.height, x, y, app.mirror_axis, true)
			for k in 0 ..< np {
				o := (pts[k].y * img.width + pts[k].x) * 4
				img.rgba[o] = _mirror_mix(f32(img.rgba[o]), f32(e.sr), w)
				img.rgba[o + 1] = _mirror_mix(f32(img.rgba[o + 1]), f32(e.sg), w)
				img.rgba[o + 2] = _mirror_mix(f32(img.rgba[o + 2]), f32(e.sb), w)
			}
		}
	}
}

biome_scatter_dab_mirror :: proc(app: ^App, cx, cy: int) {
	img := &app.cm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	t := f32(clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)) / 100.0
	bi := clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)
	r2 := r * r
	den := f32(r + 1)
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			w := 0.5 + 0.5 * math.cos(math.PI*f32(math.sqrt(f64(dx*dx+dy*dy))) / den)
			hv := _mirror_hash_u32(dx, dy, app.paint_stroke_seed + 17)
			if f32(hv & 0xffff) / 65535.0 > w * t {
				continue
			}
			hp := _mirror_hash_u32(dx + 31, dy + 57, app.paint_stroke_seed + 91)
			pr, pg, pb := hm.biome_pick(bi, int(hp % 100))
			pts, np := hm.mirror_orbit(img.width, img.height, x, y, app.mirror_axis, true)
			for k in 0 ..< np {
				o := (pts[k].y * img.width + pts[k].x) * 4
				img.rgba[o] = pr
				img.rgba[o + 1] = pg
				img.rgba[o + 2] = pb
			}
		}
	}
}

biome_stamp_mirror :: proc(app: ^App, cx, cy: int) {
	if app.biome_mode == .Solid {
		biome_solid_dab_mirror(app, cx, cy)
	} else {
		biome_scatter_dab_mirror(app, cx, cy)
	}
}
