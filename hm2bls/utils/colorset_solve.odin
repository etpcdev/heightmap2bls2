package utils

import "core:slice"

// ---------------------------------------------------------------------------
// Per-map colourset solver (64 colours minimising RGB mapping error)
// ---------------------------------------------------------------------------
// Deterministic weighted k-means (k = 64) over the grid's colour histogram.
//
// Distance metric: squared Euclidean RGB in 0..255 units (alpha is ignored
// for clustering; emitted palette slots are opaque, a = 1). That matches the
// palette-space metric the generator samples in; the pipeline's mapping uses
// RGBA, and colorset_total_error measures its full squared RGBA distance so
// callers can compare palettes on exactly that mapping cost.
//
// Determinism (same grid -> byte-identical palette):
//   * pixels are visited row-major with the same power-of-two stride as
//     colorset_generate (at most COLORSET_SAMPLE_CAP examined);
//   * histogram bins are stored in fixed numeric key order, never a hash map;
//   * k-means++ seeding uses a fixed xorshift64 constant, scanning bins in
//     key order and accumulating integer D2 * count (u128 for the sum);
//   * Lloyd assignment compares exact rational centroid distances with
//     integer cross-multiplication (i128), ties keep the lower cluster index;
//   * centroid updates are integer channel sums / pixel counts, output is
//     rounded integer 0..255 and sorted by (luminance, r, g, b) so output
//     slot order is a total order independent of cluster labels.
// No floating point is used in the optimisation loop.

COLORSET_SOLVE_ITERS :: 10
COLORSET_SOLVE_SEED  :: u64(0x51BAD5EED1234567)

@(private)
_Solve_Bin :: struct {
	key:   u32,
	count: u32,
	sr:    i64,
	sg:    i64,
	sb:    i64,
}

@(private)
_Solve_Centroid :: struct {
	sr:    i64,
	sg:    i64,
	sb:    i64,
	count: i64,
}

@(private)
_solve_rng_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	state^ = x
	return x * 0x2545F4914F6CDD1D
}

@(private)
_solve_bin_dist2_i64 :: proc(b: _Solve_Bin, c: ^_Solve_Centroid) -> u64 {
	// Integer (rounded-to-nearest) centroid/mean distance for k-means++
	// seeding; exact rational comparisons are used by the Lloyd loop.
	bc := max(i64(b.count), 1)
	br := (b.sr + bc / 2) / bc
	bg := (b.sg + bc / 2) / bc
	bb := (b.sb + bc / 2) / bc
	cc := max(c.count, 1)
	cr := (c.sr + cc / 2) / cc
	cg := (c.sg + cc / 2) / cc
	cb := (c.sb + cc / 2) / cc
	dr := i64(br - cr)
	dg := i64(bg - cg)
	db := i64(bb - cb)
	return u64(dr * dr + dg * dg + db * db)
}

// _solve_nearest finds the cluster whose rational centroid is closest to the
// bin's mean colour. Exact integer comparison:
//   d2(c) = sum_ch (bin_sum*cc - c_sum*bc)^2 / (bc^2 * cc^2)
// bc^2 is common to every cluster, so compare num_i * cc_j^2 vs num_j * cc_i^2.
@(private)
_solve_nearest :: proc(b: _Solve_Bin, cents: []_Solve_Centroid) -> int {
	bc := i64(b.count)
	best := 0
	best_num: i128 = 0
	best_cc: i128 = 0
	for c, ci in cents {
		cc := max(c.count, 1)
		dr := i128(b.sr) * i128(cc) - i128(c.sr) * i128(bc)
		dg := i128(b.sg) * i128(cc) - i128(c.sg) * i128(bc)
		db := i128(b.sb) * i128(cc) - i128(c.sb) * i128(bc)
		num := dr * dr + dg * dg + db * db
		cci := i128(cc)
		if ci == 0 {
			best = 0
			best_num = num
			best_cc = cci
			continue
		}
		// num / cc^2 < best_num / best_cc^2 ?
		if num * best_cc * best_cc < best_num * cci * cci {
			best = ci
			best_num = num
			best_cc = cci
		}
	}
	return best
}

@(private)
_Solve_Out :: struct {
	r:   u8,
	g:   u8,
	b:   u8,
	key: int,
}

// colorset_solve computes COLORSET_SLOTS colours minimising mapping error for
// img. Fully transparent pixels are skipped (no colour to sample); a grid
// with no opaque pixels (or nil) returns ok = false.
colorset_solve :: proc(img: ImageRGBA, allocator := context.allocator) -> (out: [COLORSET_SLOTS]ColorF, ok: bool) {
	n := img.width * img.height
	if img.rgba == nil || n <= 0 || len(img.rgba) < n * 4 {
		return out, false
	}
	stride := 1
	for n / stride > COLORSET_SAMPLE_CAP {
		stride *= 2
	}
	counts := make([]u32, COLORSET_BIN_COUNT, allocator)
	defer delete(counts, allocator)
	sums := make([][4]u32, COLORSET_BIN_COUNT, allocator)
	defer delete(sums, allocator)

	examined := 0
	for p := 0; p < n; p += stride {
		o := p * 4
		a := img.rgba[o + 3]
		if a == 0 {
			continue
		}
		r := img.rgba[o]
		g := img.rgba[o + 1]
		b := img.rgba[o + 2]
		bin :=
			(int(r) >> (8 - COLORSET_BIN_BITS)) << (2 * COLORSET_BIN_BITS) |
			(int(g) >> (8 - COLORSET_BIN_BITS)) << COLORSET_BIN_BITS |
			(int(b) >> (8 - COLORSET_BIN_BITS))
		counts[bin] += 1
		sums[bin][0] += u32(r)
		sums[bin][1] += u32(g)
		sums[bin][2] += u32(b)
		examined += 1
	}
	if examined == 0 {
		return out, false
	}

	bins := make([dynamic]_Solve_Bin, 0, 4096, allocator)
	defer delete(bins)
	for bin in 0 ..< COLORSET_BIN_COUNT {
		c := counts[bin]
		if c == 0 {
			continue
		}
		append(&bins, _Solve_Bin{
			key = u32(bin),
			count = c,
			sr = i64(sums[bin][0]),
			sg = i64(sums[bin][1]),
			sb = i64(sums[bin][2]),
		})
	}

	// k-means++ seeding (deterministic xorshift; bins already key-ascending).
	cents: [COLORSET_SLOTS]_Solve_Centroid
	chosen: [COLORSET_SLOTS]int
	nchosen := 0

	first := 0
	for bi in 1 ..< len(bins) {
		if bins[bi].count > bins[first].count {
			first = bi
		}
	}
	cents[0] = _Solve_Centroid{sr = bins[first].sr, sg = bins[first].sg, sb = bins[first].sb, count = i64(bins[first].count)}
	chosen[0] = first
	nchosen = 1

	rng := COLORSET_SOLVE_SEED
	for nchosen < COLORSET_SLOTS {
		total: u128 = 0
		for b, bi in bins {
			dmin: u64 = max(u64)
			for ci in 0 ..< nchosen {
				d := _solve_bin_dist2_i64(b, &cents[ci])
				if d < dmin {
					dmin = d
				}
			}
			total += u128(dmin) * u128(b.count)
		}
		pick := 0
		if total == 0 {
			// Fewer distinct bins than slots: duplicate a deterministic bin
			// so all 64 slots stay valid colours.
			pick = nchosen % len(bins)
		} else {
			target := u128(_solve_rng_next(&rng)) % total
			acc: u128 = 0
			for b, bi in bins {
				dmin: u64 = max(u64)
				for ci in 0 ..< nchosen {
					d := _solve_bin_dist2_i64(b, &cents[ci])
					if d < dmin {
						dmin = d
					}
				}
				acc += u128(dmin) * u128(b.count)
				if acc > target {
					pick = bi
					break
				}
			}
		}
		cents[nchosen] = _Solve_Centroid{sr = bins[pick].sr, sg = bins[pick].sg, sb = bins[pick].sb, count = i64(bins[pick].count)}
		chosen[nchosen] = pick
		nchosen += 1
	}

	// Lloyd iterations with exact rational assignment.
	assign := make([]u8, len(bins), allocator)
	defer delete(assign, allocator)
	for iter in 0 ..< COLORSET_SOLVE_ITERS {
		for b, bi in bins {
			assign[bi] = u8(_solve_nearest(b, cents[:]))
		}
		next: [COLORSET_SLOTS]_Solve_Centroid
		for b, bi in bins {
			c := &next[assign[bi]]
			c.sr += b.sr
			c.sg += b.sg
			c.sb += b.sb
			c.count += i64(b.count)
		}
		changed := false
		for ci in 0 ..< COLORSET_SLOTS {
			if next[ci].count == 0 {
				next[ci] = cents[ci] // keep previous centroid, never empty
			}
			if next[ci] != cents[ci] {
				changed = true
			}
			cents[ci] = next[ci]
		}
		if !changed {
			break
		}
	}

	// Emit rounded centroids and sort into a deterministic ramp-ish order.
	outs: [COLORSET_SLOTS]_Solve_Out
	for ci in 0 ..< COLORSET_SLOTS {
		c := cents[ci]
		cc := max(c.count, 1)
		r := clamp((c.sr + cc / 2) / cc, 0, 255)
		g := clamp((c.sg + cc / 2) / cc, 0, 255)
		b := clamp((c.sb + cc / 2) / cc, 0, 255)
		outs[ci] = _Solve_Out{r = u8(r), g = u8(g), b = u8(b), key = int(r) * 3 + int(g) * 6 + int(b)}
	}
	slice.sort_by(outs[:], proc(a, b: _Solve_Out) -> bool {
		if a.key != b.key {
			return a.key < b.key
		}
		if a.r != b.r {
			return a.r < b.r
		}
		if a.g != b.g {
			return a.g < b.g
		}
		return a.b < b.b
	})
	for o, i in outs {
		out[i] = ColorF{r = f32(o.r) / 255, g = f32(o.g) / 255, b = f32(o.b) / 255, a = 1}
	}
	return out, true
}

// colorset_total_error sums the squared RGBA mapping distance (0..255 units,
// the same nearest-colour metric the pipeline uses) of every sampled pixel
// to its nearest palette colour. Same power-of-two stride policy as the
// sampler (at most COLORSET_SAMPLE_CAP pixels). Returns (total, pixels).
colorset_total_error :: proc(img: ImageRGBA, colors: []ColorF) -> (total: f64, pixels: int) {
	n := img.width * img.height
	if img.rgba == nil || n <= 0 || len(colors) == 0 || len(img.rgba) < n * 4 {
		return 0, 0
	}
	stride := 1
	for n / stride > COLORSET_SAMPLE_CAP {
		stride *= 2
	}
	pal: [256][4]f64
	nc := min(len(colors), len(pal))
	for c, i in colors[:nc] {
		pal[i] = {f64(c.r) * 255, f64(c.g) * 255, f64(c.b) * 255, f64(c.a) * 255}
	}
	for p := 0; p < n; p += stride {
		o := p * 4
		pr := f64(img.rgba[o])
		pg := f64(img.rgba[o + 1])
		pb := f64(img.rgba[o + 2])
		pa := f64(img.rgba[o + 3])
		best := f64(1e300)
		for i in 0 ..< nc {
			dr := pr - pal[i][0]
			dg := pg - pal[i][1]
			db := pb - pal[i][2]
			da := pa - pal[i][3]
			d := dr * dr + dg * dg + db * db + da * da
			if d < best {
				best = d
			}
		}
		total += best
		pixels += 1
	}
	return total, pixels
}
