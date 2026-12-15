package utils

import "core:math"
import "core:strings"

// Auto thumbnail (optional, default off): a deterministic PNG preview written
// next to the generated save (map.bls -> map.png). Pixels are the mapped
// colorset slot of each generation cell with a simple NW relief shade derived
// from the final height grid; large maps are downsampled to at most
// THUMB_MAX on the long edge (nearest sample per output pixel, centre of the
// covered cell block). No timestamps / metadata, same grid -> same PNG bytes.

THUMB_MAX :: 256

// thumbnail_path derives the thumbnail path from the save path: the save's
// extension is replaced with .png (map.bls -> map.png). Caller owns result.
thumbnail_path :: proc(out_path: string, allocator := context.allocator) -> string {
	base := out_path
	if i := strings.last_index_byte(base, '.'); i > 0 {
		slash := strings.last_index_byte(base, '/')
		bslash := strings.last_index_byte(base, '\\')
		if i > slash && i > bslash {
			base = base[:i]
		}
	}
	return strings.concatenate({base, ".png"}, allocator)
}

// thumbnail_write renders the preview image and writes it as RGBA PNG.
thumbnail_write :: proc(
	path: string,
	cs: ^Colorset,
	heights: []int,
	indices: []u8,
	w, h: int,
) -> bool {
	if w <= 0 || h <= 0 || len(heights) < w * h || len(indices) < w * h {
		return false
	}
	ow, oh := w, h
	long := max(w, h)
	if long > THUMB_MAX {
		ow = max(1, w * THUMB_MAX / long)
		oh = max(1, h * THUMB_MAX / long)
	}
	img := ImageRGBA {
		width = ow,
		height = oh,
		pixel_bytes = 4,
		rgba = make([]u8, ow * oh * 4),
	}
	defer delete(img.rgba)

	// normalize height gradient over the map's own relief
	hmin, hmax := heights[0], heights[0]
	for v in heights[:w * h] {
		if v < hmin {
			hmin = v
		}
		if v > hmax {
			hmax = v
		}
	}
	span := max(hmax - hmin, 1)

	for oy in 0 ..< oh {
		sy := int((f64(oy) + 0.5) * f64(h) / f64(oh))
		sy = clamp(sy, 0, h - 1)
		for ox in 0 ..< ow {
			sx := int((f64(ox) + 0.5) * f64(w) / f64(ow))
			sx = clamp(sx, 0, w - 1)
			idx := sy * w + sx
			ci := int(indices[idx])
			r, g, b: u8 = 128, 128, 128
			if cs != nil && cs.count > 0 {
				slot := cs.colors[clamp(ci, 0, min(cs.count, 64) - 1)]
				r = u8(clamp(math.round(slot.r * 255.0), 0, 255))
				g = u8(clamp(math.round(slot.g * 255.0), 0, 255))
				b = u8(clamp(math.round(slot.b * 255.0), 0, 255))
			}
			// NW relief shade: brighter when the terrain rises to the NW
			hl := heights[sy * w + max(sx - 1, 0)]
			hr := heights[sy * w + min(sx + 1, w - 1)]
			hu := heights[max(sy - 1, 0) * w + sx]
			hd := heights[min(sy + 1, h - 1) * w + sx]
			rise := f32((hl + hu) - (hr + hd)) / f32(span)
			shade := clamp(f32(1.0) + rise * 1.2, f32(0.55), f32(1.35))
			o := (oy * ow + ox) * 4
			img.rgba[o] = u8(clamp(math.round(f32(r) * shade), 0, 255))
			img.rgba[o + 1] = u8(clamp(math.round(f32(g) * shade), 0, 255))
			img.rgba[o + 2] = u8(clamp(math.round(f32(b) * shade), 0, 255))
			img.rgba[o + 3] = 255
		}
	}
	return save_image_png(path, img)
}
