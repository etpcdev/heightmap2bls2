package utils

import "core:math"

// Terrain brush stamps: crater, ridge, cliff, plateau and archipelago.
// Each stamp is a deterministic signed height field inside the brush
// disc (radius = brush size), scaled by strength (8-bit units; x257 in
// u16 units on h16 grids) and added to the height grid. Colour grids are
// untouched (Auto-biome/Make derive colours from the edited heights).
// Mirroring uses the shared orbit rule (utils/mirror.odin).

Stamp_Shape :: enum {
	Crater,
	Ridge,
	Cliff,
	Plateau,
	Archipelago,
}

// stamp_height_at returns the signed normalized shape value at offset
// (dx, dy) from the stamp centre for brush radius r. 0 outside the disc
// (dx^2+dy^2 > r^2); inside values live in [-1, 1]. Deterministic: no
// random state, same shape/offset/radius always gives the same value.
stamp_height_at :: proc(shape: Stamp_Shape, dx, dy, r: int) -> f32 {
	rf := f32(max(r, 1))
	if f32(dx * dx + dy * dy) > rf * rf {
		return 0
	}
	dist := math.sqrt(f32(dx * dx + dy * dy))
	t := clamp(dist / rf, 0, 1)
	edge := 0.5 + 0.5 * math.cos(math.PI * t)
	switch shape {
	case .Crater:
		if t < 0.58 {
			inner := t / 0.58
			return -0.85 * (1 - inner * inner)
		}
		rim := (t - 0.58) / 0.42
		return 0.75 * math.sin(math.PI * rim)
	case .Ridge:
		// Horizontal ridge along X (deterministic orientation).
		ax := abs(f32(dx)) / rf
		ay := abs(f32(dy)) / (0.32 * rf + 1)
		v := math.exp(-ay * ay) * (1 - ax * ax)
		return clamp(v, 0, 1) * edge
	case .Cliff:
		// Vertical escarpment: left side lowered, right side raised.
		w := max(f32(1), 0.15 * rf)
		tt := clamp((f32(dx) + w) / (2 * w), 0, 1)
		ss := tt * tt * (3 - 2 * tt)
		return (2 * ss - 1) * edge
	case .Plateau:
		if t <= 0.68 {
			return 1
		}
		rim := (t - 0.68) / 0.32
		return 0.5 + 0.5 * math.cos(math.PI * rim)
	case .Archipelago:
		// Four fixed islands inside the disc (deterministic layout).
		islands := [4][3]f32{
			{-0.30, -0.18, 0.30},
			{0.22, -0.28, 0.26},
			{-0.05, 0.28, 0.28},
			{0.38, 0.22, 0.20},
		}
		best := f32(0)
		for isl in islands {
			ix := (f32(dx) - isl[0] * rf) / (isl[2] * rf)
			iy := (f32(dy) - isl[1] * rf) / (isl[2] * rf)
			d := math.sqrt(ix * ix + iy * iy)
			if d < 1 {
				h := 0.5 + 0.5 * math.cos(math.PI * d)
				best = max(best, h)
			}
		}
		return best
	}
	return 0
}

@(private)
_st_set_h :: proc(img: ^ImageRGBA, idx: int, h: u16) {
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
_st_write_gray :: proc(img: ^ImageRGBA, idx: int, v: u8) {
	o := idx * 4
	img.rgba[o] = v
	img.rgba[o + 1] = v
	img.rgba[o + 2] = v
}

// stamp_apply_height applies one terrain stamp to a height grid centred
// at (cx, cy) inside the brush disc of radius r. Returns the number of
// changed pixel writes (orbit cells included).
stamp_apply_height :: proc(
	img: ^ImageRGBA,
	shape: Stamp_Shape,
	cx, cy, r, strength: int,
	mirror := false,
	axis := Mirror_Axis.Vertical,
) -> int {
	if img.rgba == nil || img.width <= 0 || img.height <= 0 {
		return 0
	}
	rad := max(r, 1)
	str := max(strength, 0)
	if str == 0 {
		return 0
	}
	use16 := img.h16 != nil && len(img.h16) == img.width * img.height
	r2 := rad * rad
	touched := 0
	for y := max(0, cy - rad); y <= min(img.height - 1, cy + rad); y += 1 {
		for x := max(0, cx - rad); x <= min(img.width - 1, cx + rad); x += 1 {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			v := stamp_height_at(shape, dx, dy, rad)
			if v == 0 {
				continue
			}
			pts, np := mirror_orbit(img.width, img.height, x, y, axis, mirror)
			if use16 {
				d16 := int(math.round(v * f32(str) * 257.0))
				if d16 == 0 {
					continue
				}
				for k in 0 ..< np {
					idx := pts[k].y * img.width + pts[k].x
					old := int(img.h16[idx])
					nv := clamp(old + d16, 0, 65535)
					if nv != old {
						_st_set_h(img, idx, u16(nv))
						touched += 1
					}
				}
				continue
			}
			d8 := int(math.round(v * f32(str)))
			if d8 == 0 {
				continue
			}
			for k in 0 ..< np {
				idx := pts[k].y * img.width + pts[k].x
				old := int(img.rgba[idx * 4])
				nv := clamp(old + d8, 0, 255)
				if nv != old {
					_st_write_gray(img, idx, u8(nv))
					touched += 1
				}
			}
		}
	}
	return touched
}
