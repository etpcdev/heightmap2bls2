package utils

import "core:math"

// Height curve: monotone levels/curve remap applied to the height grid.
//
// The curve is defined by 3..7 control points sorted by x (input height in
// 0..1). Endpoints have x fixed to 0 and 1 (their y is editable within 0..1);
// interior x stays strictly inside (0, 1) with a minimum gap. Both x and y
// are clamped to 0..1, and y is forced non-decreasing so the remap is a
// monotone levels curve: raising a control point can never make a higher
// input map lower than a smaller one.
//
// Evaluation is monotone cubic Hermite interpolation (Fritsch-Carlson /
// PCHIP tangents + the circle condition clamp), which is smooth, passes
// exactly through the control points, and is guaranteed non-decreasing on
// every interval. A curve whose control points all lie on y == x (or the
// zero/absent curve from an old preset) is the identity and the apply path
// is an exact no-op: not a single height byte or h16 sample is touched.
//
// Apply preserves h16 precision: 16-bit grids map their u16 truth through a
// full 65536-entry rounding LUT and re-derive the 8-bit display copy with the
// same rounding pair rule as paint_set_h (v = round(h*255/65535)); legacy
// 8-bit grids map R through a 256-entry LUT. Alpha is preserved.

HEIGHT_CURVE_MAX_POINTS :: 7
HEIGHT_CURVE_MIN_POINTS :: 3
HEIGHT_CURVE_MIN_GAP    :: 0.02

Height_Curve :: struct {
	count: int,
	xs:    [HEIGHT_CURVE_MAX_POINTS]f32,
	ys:    [HEIGHT_CURVE_MAX_POINTS]f32,
}

// height_curve_default is the 5-point identity curve (the editor's Reset).
height_curve_default :: proc() -> Height_Curve {
	return Height_Curve {
		count = 5,
		xs = {0, 0.25, 0.5, 0.75, 1, 0, 0},
		ys = {0, 0.25, 0.5, 0.75, 1, 0, 0},
	}
}

// height_curve_normalized returns a safe, monotone copy of c. Invalid point
// counts (including an absent/zero curve from an old preset) become the
// identity. Endpoints x are pinned to 0/1, interior x is clamped with a
// minimum gap (falling back to even spacing if the input is too crowded),
// y is clamped to 0..1 and forced non-decreasing.
height_curve_normalized :: proc(c: Height_Curve) -> Height_Curve {
	n := c.count
	if n < HEIGHT_CURVE_MIN_POINTS || n > HEIGHT_CURVE_MAX_POINTS {
		return height_curve_default()
	}
	out: Height_Curve
	out.count = n
	for i in 0 ..< n {
		out.xs[i] = c.xs[i]
		out.ys[i] = c.ys[i]
	}
	out.xs[0] = 0
	out.xs[n - 1] = 1
	prev := f32(0)
	fallback := false
	for i in 1 ..< n - 1 {
		x := clamp(out.xs[i], 0, 1)
		max_x := 1 - HEIGHT_CURVE_MIN_GAP * f32(n - 1 - i)
		if max_x < prev + HEIGHT_CURVE_MIN_GAP {
			fallback = true
			break
		}
		x = clamp(x, prev + HEIGHT_CURVE_MIN_GAP, max_x)
		out.xs[i] = x
		prev = x
	}
	if fallback {
		for i in 1 ..< n - 1 {
			out.xs[i] = f32(i) / f32(n - 1)
		}
	}
	for i in 0 ..< n {
		out.ys[i] = clamp(out.ys[i], 0, 1)
	}
	for i in 1 ..< n {
		if out.ys[i] < out.ys[i - 1] {
			out.ys[i] = out.ys[i - 1]
		}
	}
	return out
}

// height_curve_is_identity reports whether the curve leaves every height
// unchanged. An absent/zero curve counts as identity.
height_curve_is_identity :: proc(c: Height_Curve) -> bool {
	norm := height_curve_normalized(c)
	n := norm.count
	if norm.ys[0] != 0 || norm.ys[n - 1] != 1 {
		return false
	}
	for i in 1 ..< n - 1 {
		if norm.ys[i] != norm.xs[i] {
			return false
		}
	}
	return true
}

@(private)
Height_Curve_Prep :: struct {
	n: int,
	x: [HEIGHT_CURVE_MAX_POINTS]f32,
	y: [HEIGHT_CURVE_MAX_POINTS]f32,
	m: [HEIGHT_CURVE_MAX_POINTS]f32,
}

// height_curve_prepare builds the PCHIP tangents. Input must be normalized
// (count 3..7, x strictly increasing, y non-decreasing).
@(private)
height_curve_prepare :: proc(c: Height_Curve) -> Height_Curve_Prep {
	p: Height_Curve_Prep
	p.n = c.count
	n := c.count
	for i in 0 ..< n {
		p.x[i] = c.xs[i]
		p.y[i] = c.ys[i]
	}
	if n < 2 {
		return p
	}
	d: [HEIGHT_CURVE_MAX_POINTS - 1]f32
	for i in 0 ..< n - 1 {
		dx := p.x[i + 1] - p.x[i]
		if dx <= 0 {
			dx = 1e-6
		}
		d[i] = (p.y[i + 1] - p.y[i]) / dx
	}
	p.m[0] = d[0]
	p.m[n - 1] = d[n - 2]
	// Interior weighted harmonic means: keeps each tangent between 0 and
	// the neighbouring secant slopes (no overshoot at extrema / flats).
	for i in 1 ..< n - 1 {
		if d[i - 1] * d[i] <= 0 {
			p.m[i] = 0
		} else {
			h0 := p.x[i] - p.x[i - 1]
			h1 := p.x[i + 1] - p.x[i]
			w1 := 2 * h1 + h0
			w2 := h1 + 2 * h0
			p.m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])
		}
	}
	// Fritsch-Carlson circle condition on every interval: a^2 + b^2 <= 9
	// guarantees the cubic is monotone on that interval.
	for i in 0 ..< n - 1 {
		if d[i] == 0 {
			p.m[i] = 0
			p.m[i + 1] = 0
			continue
		}
		a := p.m[i] / d[i]
		b := p.m[i + 1] / d[i]
		if a < 0 {
			a = 0
		}
		if b < 0 {
			b = 0
		}
		if a > 3 {
			a = 3
		}
		if b > 3 {
			b = 3
		}
		s := a * a + b * b
		if s > 9 {
			t := 3 / math.sqrt(s)
			a *= t
			b *= t
		}
		p.m[i] = a * d[i]
		p.m[i + 1] = b * d[i]
	}
	return p
}

@(private)
height_curve_eval_prepared :: proc(p: Height_Curve_Prep, x_in: f32) -> f32 {
	n := p.n
	if n <= 0 {
		return x_in
	}
	if n == 1 {
		return p.y[0]
	}
	if x_in <= p.x[0] {
		return p.y[0]
	}
	if x_in >= p.x[n - 1] {
		return p.y[n - 1]
	}
	i := 0
	for i < n - 2 && x_in > p.x[i + 1] {
		i += 1
	}
	h := p.x[i + 1] - p.x[i]
	if h <= 0 {
		return p.y[i]
	}
	t := (x_in - p.x[i]) / h
	t2 := t * t
	t3 := t2 * t
	h00 := 2 * t3 - 3 * t2 + 1
	h10 := t3 - 2 * t2 + t
	h01 := -2 * t3 + 3 * t2
	h11 := t3 - t2
	y := h00 * p.y[i] + h10 * h * p.m[i] + h01 * p.y[i + 1] + h11 * h * p.m[i + 1]
	return clamp(y, 0, 1)
}

// height_curve_map_f32 maps one 0..1 height through the curve. Identity
// curves return x bit-identically.
height_curve_map_f32 :: proc(c: Height_Curve, x: f32) -> f32 {
	norm := height_curve_normalized(c)
	if height_curve_is_identity(norm) {
		return x
	}
	p := height_curve_prepare(norm)
	return height_curve_eval_prepared(p, clamp(x, 0, 1))
}

// height_curve_map_h16 maps one 16-bit height through the curve (identity
// returns h unchanged). Useful for tests and LUT proofs.
height_curve_map_h16 :: proc(c: Height_Curve, h: u16) -> u16 {
	norm := height_curve_normalized(c)
	if height_curve_is_identity(norm) {
		return h
	}
	p := height_curve_prepare(norm)
	v := height_curve_eval_prepared(p, f32(h) / 65535.0)
	return u16(clamp(int(math.round(f64(v) * 65535.0)), 0, 65535))
}

// height_curve_apply_image remaps img's heights in place through c. Returns
// false (and touches nothing) when the curve is identity or the image is
// empty. 16-bit grids update h16 and the derived 8-bit display pair with
// paint_set_h's rounding; legacy grids map the R byte only. Alpha is kept.
height_curve_apply_image :: proc(img: ^ImageRGBA, c: Height_Curve) -> bool {
	if img == nil {
		return false
	}
	norm := height_curve_normalized(c)
	if height_curve_is_identity(norm) {
		return false
	}
	n := img.width * img.height
	if n <= 0 || len(img.rgba) < n * 4 {
		return false
	}
	p := height_curve_prepare(norm)
	if img.h16 != nil && len(img.h16) == n {
		lut := make([]u16, 65536)
		defer delete(lut)
		for i in 0 ..< 65536 {
			v := height_curve_eval_prepared(p, f32(i) / 65535.0)
			lut[i] = u16(clamp(int(math.round(f64(v) * 65535.0)), 0, 65535))
		}
		for i in 0 ..< n {
			hv := lut[img.h16[i]]
			img.h16[i] = hv
			g := u8((u32(hv) * 255 + 32767) / 65535)
			o := i * 4
			img.rgba[o] = g
			img.rgba[o + 1] = g
			img.rgba[o + 2] = g
		}
		return true
	}
	lut: [256]u8
	for i in 0 ..< 256 {
		v := height_curve_eval_prepared(p, f32(i) / 255.0)
		lut[i] = u8(clamp(int(math.round(f64(v) * 255.0)), 0, 255))
	}
	for i in 0 ..< n {
		o := i * 4
		g := lut[img.rgba[o]]
		img.rgba[o] = g
		img.rgba[o + 1] = g
		img.rgba[o + 2] = g
	}
	return true
}

// height_curve_add_point inserts a control point at x on the current curve.
// Fails at max points or when x is too close to an endpoint/existing point.
height_curve_add_point :: proc(c: Height_Curve, x: f32) -> (out: Height_Curve, ok: bool) {
	norm := height_curve_normalized(c)
	if norm.count >= HEIGHT_CURVE_MAX_POINTS {
		return norm, false
	}
	if x <= HEIGHT_CURVE_MIN_GAP || x >= 1 - HEIGHT_CURVE_MIN_GAP {
		return norm, false
	}
	idx := norm.count - 1
	for i in 1 ..< norm.count {
		if math.abs(x - norm.xs[i]) < HEIGHT_CURVE_MIN_GAP {
			return norm, false
		}
		if x < norm.xs[i] {
			idx = i
			break
		}
	}
	y := height_curve_map_f32(norm, x)
	out = norm
	for i := norm.count - 1; i >= idx; i -= 1 {
		out.xs[i + 1] = norm.xs[i]
		out.ys[i + 1] = norm.ys[i]
	}
	out.xs[idx] = x
	out.ys[idx] = y
	out.count = norm.count + 1
	out = height_curve_normalized(out)
	return out, true
}

// height_curve_remove_point drops interior point idx (endpoints and the
// 3-point floor are protected).
height_curve_remove_point :: proc(c: Height_Curve, idx: int) -> (out: Height_Curve, ok: bool) {
	norm := height_curve_normalized(c)
	if norm.count <= HEIGHT_CURVE_MIN_POINTS || idx <= 0 || idx >= norm.count - 1 {
		return norm, false
	}
	out.count = norm.count - 1
	for i in 0 ..< out.count {
		src := i if i < idx else i + 1
		out.xs[i] = norm.xs[src]
		out.ys[i] = norm.ys[src]
	}
	out = height_curve_normalized(out)
	return out, true
}

// height_curve_set_point moves point idx to (x, y) while preserving the
// curve invariants: endpoints keep x fixed at 0/1, interior x stays between
// its neighbours (with the minimum gap), and y stays between neighbour y
// values so the curve remains monotone.
height_curve_set_point :: proc(c: Height_Curve, idx: int, x, y: f32) -> Height_Curve {
	norm := height_curve_normalized(c)
	n := norm.count
	if idx < 0 || idx >= n {
		return norm
	}
	out := norm
	if idx == 0 {
		out.xs[0] = 0
		out.ys[0] = clamp(y, 0, out.ys[1])
	} else if idx == n - 1 {
		out.xs[n - 1] = 1
		out.ys[n - 1] = clamp(y, out.ys[n - 2], 1)
	} else {
		lo_x := out.xs[idx - 1] + HEIGHT_CURVE_MIN_GAP
		hi_x := out.xs[idx + 1] - HEIGHT_CURVE_MIN_GAP
		if hi_x >= lo_x {
			out.xs[idx] = clamp(x, lo_x, hi_x)
		}
		out.ys[idx] = clamp(y, out.ys[idx - 1], out.ys[idx + 1])
	}
	return out
}
