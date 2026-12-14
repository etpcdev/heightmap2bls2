package utils

import "core:math"

// Image brush: stamp a loaded PNG as a height or colour stamp centred on
// the cursor footprint. Pure deterministic kernel, shared with the GUI
// and headless proofs (semantics in heightmap2bls/EDITOR_TOOLS.md):
// - footprint: the longer side spans 2*radius+1 pixels (largest rectangle
//   inside the brush ring), aspect preserved;
// - height samples are bilinear; h16 truth wins when the source carries
//   it, else R/255. Relief adds (g-0.5)*2*strength*sign (Raise +, Lower
//   -); Flat writes g as an absolute height and ignores strength;
// - colour stamps lerp RGB toward the bilinear source pixel by
//   strength/100 * source alpha, leaving destination alpha untouched;
// - mirroring uses the shared orbit rule (utils/mirror.odin).

// image_brush_footprint returns the target footprint dimensions for a
// source image stamped with brush radius r.
image_brush_footprint :: proc(src_w, src_h, r: int) -> (fw, fh: int) {
	if src_w <= 0 || src_h <= 0 {
		return 0, 0
	}
	span := 2 * max(r, 1) + 1
	if src_w >= src_h {
		fw = span
		fh = max(1, int(math.round(f32(src_h) * f32(span) / f32(src_w))))
		if fh % 2 == 0 {
			fh += 1
		}
		fh = min(fh, span)
	} else {
		fh = span
		fw = max(1, int(math.round(f32(src_w) * f32(span) / f32(src_h))))
		if fw % 2 == 0 {
			fw += 1
		}
		fw = min(fw, span)
	}
	return
}

@(private)
_ib_sample_rgba :: proc(src: ^ImageRGBA, sx, sy: f32) -> [4]f32 {
	sw, sh := src.width, src.height
	x := clamp(sx, 0, f32(sw - 1))
	y := clamp(sy, 0, f32(sh - 1))
	x0 := int(math.floor(x))
	y0 := int(math.floor(y))
	x1 := min(x0 + 1, sw - 1)
	y1 := min(y0 + 1, sh - 1)
	fx := x - f32(x0)
	fy := y - f32(y0)
	out: [4]f32
	for ch in 0 ..< 4 {
		a := f32(src.rgba[(y0 * sw + x0) * 4 + ch])
		b := f32(src.rgba[(y0 * sw + x1) * 4 + ch])
		cc := f32(src.rgba[(y1 * sw + x0) * 4 + ch])
		d := f32(src.rgba[(y1 * sw + x1) * 4 + ch])
		out[ch] = a * (1 - fx) * (1 - fy) + b * fx * (1 - fy) + cc * (1 - fx) * fy + d * fx * fy
	}
	return out
}

@(private)
_ib_sample_height :: proc(src: ^ImageRGBA, sx, sy: f32) -> f32 {
	if src.h16 != nil && len(src.h16) == src.width * src.height {
		sw, sh := src.width, src.height
		x := clamp(sx, 0, f32(sw - 1))
		y := clamp(sy, 0, f32(sh - 1))
		x0 := int(math.floor(x))
		y0 := int(math.floor(y))
		x1 := min(x0 + 1, sw - 1)
		y1 := min(y0 + 1, sh - 1)
		fx := x - f32(x0)
		fy := y - f32(y0)
		a := f32(src.h16[y0 * sw + x0])
		b := f32(src.h16[y0 * sw + x1])
		cc := f32(src.h16[y1 * sw + x0])
		d := f32(src.h16[y1 * sw + x1])
		v := a * (1 - fx) * (1 - fy) + b * fx * (1 - fy) + cc * (1 - fx) * fy + d * fx * fy
		return clamp(v / 65535.0, 0, 1)
	}
	c := _ib_sample_rgba(src, sx, sy)
	return clamp(c[0] / 255.0, 0, 1)
}

@(private)
_ib_src_coord :: proc(dst_i, dst_n, src_n: int) -> f32 {
	return (f32(dst_i) + 0.5) * f32(src_n) / f32(dst_n) - 0.5
}

@(private)
_ib_set_h :: proc(img: ^ImageRGBA, idx: int, h: u16) {
	if img.h16 != nil && idx < len(img.h16) {
		img.h16[idx] = h
	}
	g := u8((u32(h) * 255 + 32767) / 65535)
	o := idx * 4
	img.rgba[o] = g
	img.rgba[o + 1] = g
	img.rgba[o + 2] = g
}

@(private)
_ib_write_gray :: proc(img: ^ImageRGBA, idx: int, v: u8) {
	o := idx * 4
	img.rgba[o] = v
	img.rgba[o + 1] = v
	img.rgba[o + 2] = v
}

// image_brush_stamp_height stamps a source image onto a height grid at
// (cx, cy) with footprint radius r. Deterministic for the same source,
// cursor, radius and parameters; mirror-aware. Returns changed writes.
image_brush_stamp_height :: proc(
	dst: ^ImageRGBA,
	src: ^ImageRGBA,
	cx, cy, r, strength: int,
	sign: f32,
	absolute: bool,
	mirror := false,
	axis := Mirror_Axis.Vertical,
) -> int {
	if dst.rgba == nil || src.rgba == nil || dst.width <= 0 || dst.height <= 0 || src.width <= 0 || src.height <= 0 {
		return 0
	}
	rad := max(r, 1)
	fw, fh := image_brush_footprint(src.width, src.height, rad)
	if fw <= 0 || fh <= 0 {
		return 0
	}
	x0 := cx - fw / 2
	y0 := cy - fh / 2
	use16 := dst.h16 != nil && len(dst.h16) == dst.width * dst.height
	str := clamp(strength, 0, 100)
	if !absolute && str == 0 {
		return 0
	}
	touched := 0
	for ty in 0 ..< fh {
		wy := y0 + ty
		for tx in 0 ..< fw {
			wx := x0 + tx
			if wx < 0 || wy < 0 || wx >= dst.width || wy >= dst.height {
				continue
			}
			sx := _ib_src_coord(tx, fw, src.width)
			sy := _ib_src_coord(ty, fh, src.height)
			g := _ib_sample_height(src, sx, sy)
			pts, np := mirror_orbit(dst.width, dst.height, wx, wy, axis, mirror)
			if absolute {
				v8 := u8(clamp(math.round(g * 255.0), 0, 255))
				v16 := u16(clamp(math.round(g * 65535.0), 0, 65535))
				for k in 0 ..< np {
					idx := pts[k].y * dst.width + pts[k].x
					if use16 {
						if dst.h16[idx] != v16 {
							_ib_set_h(dst, idx, v16)
							touched += 1
						}
					} else if dst.rgba[idx * 4] != v8 {
						_ib_write_gray(dst, idx, v8)
						touched += 1
					}
				}
				continue
			}
			amp := (g - 0.5) * 2 * sign * f32(str)
			if use16 {
				d16 := int(math.round(amp * 257.0))
				if d16 == 0 {
					continue
				}
				for k in 0 ..< np {
					idx := pts[k].y * dst.width + pts[k].x
					old := int(dst.h16[idx])
					nv := clamp(old + d16, 0, 65535)
					if nv != old {
						_ib_set_h(dst, idx, u16(nv))
						touched += 1
					}
				}
				continue
			}
			d8 := int(math.round(amp))
			if d8 == 0 {
				continue
			}
			for k in 0 ..< np {
				idx := pts[k].y * dst.width + pts[k].x
				old := int(dst.rgba[idx * 4])
				nv := clamp(old + d8, 0, 255)
				if nv != old {
					_ib_write_gray(dst, idx, u8(nv))
					touched += 1
				}
			}
		}
	}
	return touched
}

// image_brush_stamp_colour stamps a source image's RGB onto a colour grid
// at (cx, cy) with footprint radius r. Each destination pixel lerps toward
// the bilinear source RGB by (strength/100) * source alpha; destination
// alpha is left untouched. Deterministic; mirror-aware. Returns writes.
image_brush_stamp_colour :: proc(
	dst: ^ImageRGBA,
	src: ^ImageRGBA,
	cx, cy, r, strength: int,
	mirror := false,
	axis := Mirror_Axis.Vertical,
) -> int {
	if dst.rgba == nil || src.rgba == nil || dst.width <= 0 || dst.height <= 0 || src.width <= 0 || src.height <= 0 {
		return 0
	}
	str := f32(clamp(strength, 0, 100)) / 100.0
	if str <= 0 {
		return 0
	}
	rad := max(r, 1)
	fw, fh := image_brush_footprint(src.width, src.height, rad)
	if fw <= 0 || fh <= 0 {
		return 0
	}
	x0 := cx - fw / 2
	y0 := cy - fh / 2
	touched := 0
	for ty in 0 ..< fh {
		wy := y0 + ty
		for tx in 0 ..< fw {
			wx := x0 + tx
			if wx < 0 || wy < 0 || wx >= dst.width || wy >= dst.height {
				continue
			}
			sx := _ib_src_coord(tx, fw, src.width)
			sy := _ib_src_coord(ty, fh, src.height)
			c := _ib_sample_rgba(src, sx, sy)
			w := str * clamp(c[3] / 255.0, 0, 1)
			if w <= 0 {
				continue
			}
			pts, np := mirror_orbit(dst.width, dst.height, wx, wy, axis, mirror)
			for k in 0 ..< np {
				idx := pts[k].y * dst.width + pts[k].x
				o := idx * 4
				nr := u8(clamp(math.round(f32(dst.rgba[o]) + (c[0] - f32(dst.rgba[o])) * w), 0, 255))
				ng := u8(clamp(math.round(f32(dst.rgba[o+1]) + (c[1] - f32(dst.rgba[o+1])) * w), 0, 255))
				nb := u8(clamp(math.round(f32(dst.rgba[o+2]) + (c[2] - f32(dst.rgba[o+2])) * w), 0, 255))
				if nr != dst.rgba[o] || ng != dst.rgba[o+1] || nb != dst.rgba[o+2] {
					dst.rgba[o] = nr
					dst.rgba[o+1] = ng
					dst.rgba[o+2] = nb
					touched += 1
				}
			}
		}
	}
	return touched
}
