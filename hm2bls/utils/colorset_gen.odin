package utils

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// ---------------------------------------------------------------------------
// Colorset generation (spec: heightmap2bls/COLORSET_GEN.md)
// ---------------------------------------------------------------------------
// One-click Blockland-compatible colourset: 55 curated base colours plus 9
// slots sampled from the live colour grid (biome layer or colormap), written
// as an exactly-64-line file of 0..1 floats with DIV group headers.
//
// Determinism (requirement: same inputs -> byte-identical file):
//   * pixels are visited in row-major order (fixed stride, no RNG);
//   * colours are quantised into a fixed 32^3 RGB histogram whose bins are
//     emitted in numeric index order (no hash-map iteration anywhere);
//   * candidates sort on (frequency desc, bin index asc) — a total order, so
//     the sort result is unique even though core:slice sorts are unstable;
//   * the distinctness filter runs at a fixed threshold that halves on each
//     pass (integer/f32 arithmetic only), and the theme top-up walks the
//     BIOME_TABLE ramp in table order.
// So the only "accumulation" is integer histogram sums: cross-platform
// parity (Linux build vs Windows cross-build) holds by construction.

COLORSET_SLOTS   :: 64
COLORSET_FIXED   :: 55 // curated base palette, slots 0..54
COLORSET_SAMPLED :: COLORSET_SLOTS - COLORSET_FIXED // 9 sampled slots

// Group layout: DIV headers are skipped by load_colorset /
// load_colorset_groups (AGENTS.md §6) and by Blockland's own loader (the
// shipped default colourset uses the same DIV:Group convention), and they
// give the 3D palette overlay its columns (one column per DIV group, see
// gui/preview3d.odin pal_draw). Groups of <= 19 keep the overlay inside a
// normal viewport; a flat 64-line column would be taller than the pane and
// the overlay would skip drawing entirely.
Colorset_Group_Spec :: struct {
	name:  string,
	count: int,
}

COLORSET_GEN_GROUPS := [5]Colorset_Group_Spec{
	{"Nature", 16},
	{"Rock", 12},
	{"Water", 8},
	{"Builds", 19},
	{"Biome", COLORSET_SAMPLED},
}

#assert(16 + 12 + 8 + 19 + COLORSET_SAMPLED == COLORSET_SLOTS)

// COLORSET_FIXED_RGB is the curated 55-colour base palette, in group order
// (Nature 0..15, Rock 16..27, Water 28..35, Builds 36..54). Picked by hand
// after a greedy coverage pass over the default colourset + all biome
// palettes: every ramp a terrain actually needs (soil -> grass -> foliage ->
// dry, dark rock -> pale stone, sand, water -> ice -> snow, ash) and the
// general-build staples (greys, wood, primaries, navy/purple/magenta).
// All opaque; 8-bit source values keep the file readable and the distances
// exact.
COLORSET_FIXED_RGB := [COLORSET_FIXED][3]u8{
	// Nature: soil -> grass -> foliage -> dry grass (16)
	{46, 32, 20},
	{74, 50, 30},
	{104, 72, 44},
	{138, 100, 64},
	{46, 84, 44},
	{62, 110, 52},
	{84, 140, 62},
	{116, 168, 78},
	{152, 190, 106},
	{28, 66, 44},
	{60, 96, 56},
	{98, 118, 58},
	{132, 138, 68},
	{166, 158, 92},
	{128, 108, 74},
	{70, 74, 52},
	// Rock: basalt -> granite -> limestone -> sandstone -> ash (12)
	{34, 34, 36},
	{58, 60, 64},
	{88, 92, 98},
	{118, 120, 124},
	{152, 150, 144},
	{188, 182, 168},
	{104, 96, 88},
	{148, 132, 104},
	{186, 160, 116},
	{214, 190, 140},
	{158, 126, 86},
	{78, 70, 62},
	// Water: deep sea -> shallows -> ice -> snow (8)
	{24, 48, 86},
	{42, 86, 130},
	{70, 126, 160},
	{108, 168, 176},
	{150, 196, 214},
	{196, 224, 236},
	{234, 240, 244},
	{250, 250, 250},
	// Builds: greys, wood, primaries, secondaries (19)
	{16, 16, 18},
	{44, 44, 48},
	{74, 74, 78},
	{108, 108, 112},
	{148, 148, 152},
	{186, 186, 190},
	{228, 228, 230},
	{84, 54, 32},
	{132, 92, 52},
	{190, 32, 32},
	{214, 96, 36},
	{232, 168, 48},
	{236, 214, 88},
	{96, 156, 56},
	{40, 96, 72},
	{40, 92, 176},
	{28, 52, 104},
	{112, 68, 156},
	{196, 76, 144},
}

// Colorset_Gen_Source records where the 9 sampled slots came from.
Colorset_Gen_Source :: enum {
	Grid, // sampled from the pixel grid (painted / generated pixels)
	Theme, // no grid at all: the theme palette table filled them
}

// Colorset_Gen_Info is the slot-usage report both the GUI status line and
// the CLI print.
Colorset_Gen_Info :: struct {
	source:     Colorset_Gen_Source,
	theme:      int,
	sampled:    int, // slots filled by the grid histogram (0..9)
	from_theme: int, // grid shortfall topped up from the theme palette
	width:      int, // source grid size (0 = no grid)
	height:     int,
	pixels:     int, // pixels examined (after the sampling stride)
	stride:     int,
}

// Sampler tuning. 5 bits per channel = 32^3 bins: fine enough to keep e.g.
// grass green and pine green apart after mean-averaging, coarse enough that
// a smooth gradient collapses into a handful of representative colours.
COLORSET_BIN_BITS   :: 5
COLORSET_BIN_LEVELS :: 1 << COLORSET_BIN_BITS
COLORSET_BIN_COUNT  :: COLORSET_BIN_LEVELS * COLORSET_BIN_LEVELS * COLORSET_BIN_LEVELS
COLORSET_SAMPLE_CAP :: 262_144 // max pixels examined; the stride keeps 16M-px maps cheap
COLORSET_DIST_START :: f32(30) // distinctness threshold in 0..255 RGB units
COLORSET_DIST_FLOOR :: f32(6) // halving stops here: below it a pick is a near-duplicate
COLORSET_THEME_DIST :: f32(8) // theme top-up distinctness threshold

Colorset_Bin :: struct {
	freq: u32,
	key:  int, // bin index: the deterministic tie-break
	r:    f32, // bin mean (integer sum / count -> exact, order independent)
	g:    f32,
	b:    f32,
	a:    f32,
}

// colorset_dist2 is the squared Euclidean RGB distance in 0..255 units
// (matches the pipeline's RGBA distance metric minus alpha: sampling picks
// visible RGB, alpha is carried through from the source pixels).
colorset_dist2 :: proc(a, b: [3]f32) -> f32 {
	dr := a[0] - b[0]
	dg := a[1] - b[1]
	db := a[2] - b[2]
	return dr * dr + dg * dg + db * db
}

// colorset_near reports whether col is within thr of any colour in set.
colorset_near :: proc(col: [3]f32, set: [][3]f32, thr: f32) -> bool {
	t2 := thr * thr
	for s in set {
		if colorset_dist2(col, s) < t2 {
			return true
		}
	}
	return false
}

// colorset_fill_theme tops up sampled slots from BIOME_TABLE[theme]: the
// weighted ramp in table order, then the dominant (solid) colour. Pass 0
// skips colours near the fixed base or an earlier pick, pass 1 skips only
// near-duplicates of the picks (so a palette colour that happens to sit on a
// base colour still earns a slot), pass 2+ allows exact duplicates — a
// single-colour grid must always produce 64 valid slots.
colorset_fill_theme :: proc(
	picked: [][3]f32,
	npicked: int,
	theme: int,
	base: [][3]f32,
) -> int {
	e := BIOME_TABLE[clamp(theme, 0, BIOME_COUNT - 1)]
	n := npicked
	cand: [7][3]f32
	for i in 0 ..< e.n {
		cand[i] = {f32(e.r[i]), f32(e.g[i]), f32(e.b[i])}
	}
	cand[e.n] = {f32(e.sr), f32(e.sg), f32(e.sb)}
	nc := e.n + 1
	for pass in 0 ..< 4 {
		for i in 0 ..< nc {
			if n >= COLORSET_SAMPLED {
				return n
			}
			if pass == 0 && colorset_near(cand[i], base, COLORSET_THEME_DIST) {
				continue
			}
			if pass <= 1 && colorset_near(cand[i], picked[:n], COLORSET_THEME_DIST) {
				continue
			}
			picked[n] = cand[i]
			n += 1
		}
	}
	return n
}

// colorset_generate builds exactly 64 colours: COLORSET_FIXED curated base
// colours, then COLORSET_SAMPLED slots sampled from `img` (an RGBA colour
// grid: the biome layer when present, else the loaded colormap). Nil or
// empty img means "no grid", and the 9 slots come from the theme palette.
//
// Sampling method: quantise every (strided) pixel into a 32^3 RGB histogram,
// give each non-empty bin its pixel-count and mean colour, sort bins by
// (count desc, index asc), then greedily accept bins that are at least
// COLORSET_DIST_START away from the fixed base and from earlier picks. If
// that yields fewer than 9 (flat or near-monochrome grids), the threshold
// halves and the pass repeats down to COLORSET_DIST_FLOOR (below it a pick
// would only duplicate a colour the base already carries), then the theme
// top-up fills the rest. Fully transparent pixels are skipped: they carry no
// colour to sample.
colorset_generate :: proc(img: ImageRGBA, theme: int) -> ([COLORSET_SLOTS]ColorF, Colorset_Gen_Info) {
	out: [COLORSET_SLOTS]ColorF
	info := Colorset_Gen_Info{source = .Theme, theme = clamp(theme, 0, BIOME_COUNT - 1)}

	fixed_rgb: [COLORSET_FIXED][3]f32
	for c, i in COLORSET_FIXED_RGB {
		out[i] = ColorF{r = f32(c[0]) / 255, g = f32(c[1]) / 255, b = f32(c[2]) / 255, a = 1}
		fixed_rgb[i] = {f32(c[0]), f32(c[1]), f32(c[2])}
	}

	picked: [COLORSET_SAMPLED][3]f32
	alpha: [COLORSET_SAMPLED]f32
	npicked := 0

	n := img.width * img.height
	if img.rgba != nil && n > 0 && len(img.rgba) >= n * 4 {
		stride := 1
		for n / stride > COLORSET_SAMPLE_CAP {
			stride *= 2
		}
		counts := make([]u32, COLORSET_BIN_COUNT)
		sums := make([][4]u32, COLORSET_BIN_COUNT)
		defer delete(counts)
		defer delete(sums)

		examined := 0
		for p := 0; p < n; p += stride {
			o := p * 4
			a := img.rgba[o + 3]
			if a == 0 {
				continue // fully transparent: no colour to sample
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
			sums[bin][3] += u32(a)
			examined += 1
		}
		info.source = .Grid
		info.width = img.width
		info.height = img.height
		info.pixels = examined
		info.stride = stride

		cands := make([dynamic]Colorset_Bin, 0, 4096)
		defer delete(cands)
		for bin in 0 ..< COLORSET_BIN_COUNT {
			c := counts[bin]
			if c == 0 {
				continue
			}
			append(
				&cands,
				Colorset_Bin {
					freq = c,
					key = bin,
					r = f32(sums[bin][0]) / f32(c),
					g = f32(sums[bin][1]) / f32(c),
					b = f32(sums[bin][2]) / f32(c),
					a = f32(sums[bin][3]) / f32(c),
				},
			)
		}
		slice.sort_by(
			cands[:],
			proc(a, b: Colorset_Bin) -> bool {
				if a.freq != b.freq {
					return a.freq > b.freq
				}
				return a.key < b.key
			},
		)

		taken := make([]bool, len(cands))
		defer delete(taken)
		thr := COLORSET_DIST_START
		for thr >= COLORSET_DIST_FLOOR && npicked < COLORSET_SAMPLED {
			for ci in 0 ..< len(cands) {
				if npicked >= COLORSET_SAMPLED {
					break
				}
				if taken[ci] {
					continue
				}
				cb := cands[ci]
				col := [3]f32{cb.r, cb.g, cb.b}
				if colorset_near(col, fixed_rgb[:], thr) {
					continue
				}
				if colorset_near(col, picked[:npicked], thr) {
					continue
				}
				picked[npicked] = col
				alpha[npicked] = cb.a
				taken[ci] = true
				npicked += 1
			}
			thr /= 2
		}
	}

	info.sampled = npicked
	if npicked < COLORSET_SAMPLED {
		npicked = colorset_fill_theme(picked[:], npicked, info.theme, fixed_rgb[:])
		for i in info.sampled ..< npicked {
			alpha[i] = 255
		}
		info.from_theme = npicked - info.sampled
	}

	// Last resort (unreachable in practice: the theme table has >= 6 entries):
	// repeat the first pick so all 64 slots are valid colours.
	if npicked == 0 {
		return out, info
	}
	for i in 0 ..< COLORSET_SAMPLED {
		src := i if i < npicked else 0
		c := picked[src]
		a := alpha[src] if src < npicked else alpha[0]
		out[COLORSET_FIXED + i] = ColorF{r = c[0] / 255, g = c[1] / 255, b = c[2] / 255, a = a / 255}
	}
	return out, info
}

// colorset_write writes exactly COLORSET_SLOTS colour lines as 0..1 floats
// (6 decimals, the format the shipped default colourset mixes in) with a
// DIV header before each group. Every value is clamped to 0..1 so the file
// always loads (Blockland, load_colorset, load_colorset_groups). Colours
// beyond the supplied slice are padded with the magenta/clear filler slot
// from AGENTS.md §4. Returns false on I/O failure.
colorset_write :: proc(path: string, colors: []ColorF) -> bool {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)

	slot := 0
	for g in COLORSET_GEN_GROUPS {
		fmt.sbprintf(&b, "DIV:%s\n", g.name)
		for _ in 0 ..< g.count {
			c := ColorF{r = 1, g = 0, b = 1, a = 0} if slot >= len(colors) else colors[slot]
			fmt.sbprintf(
				&b,
				"%.6f %.6f %.6f %.6f\n",
				clamp(c.r, 0, 1),
				clamp(c.g, 0, 1),
				clamp(c.b, 0, 1),
				clamp(c.a, 0, 1),
			)
			slot += 1
		}
	}
	return os.write_entire_file(path, b.buf[:]) == nil
}
