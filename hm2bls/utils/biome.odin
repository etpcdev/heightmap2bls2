package utils

import "core:math"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"

// Paint_Times splits a biome paint run into stage seconds
// (norms/moisture/main) for the CLI breakdown. biome_paint fills it
// when the sink != nil; untouched fields stay 0 on early cancel.
Paint_Times :: struct {
	norms:    f64, // strided norm prepass + sea percentile
	moisture: f64, // half-res downhill relaxation grid
	main:     f64, // per-pixel paint loop
}

// Biome painting palettes: real-world RGB values go in, the pipeline's
// colorset nearest-match sorts out what the save actually gets. Each biome
// is a weighted pick list (weights sum to 100, enforced by convention) plus
// a dominant colour for Solid base-coat mode.

Biome_Entry :: struct {
	name:   string,
	exotic: bool,
	n:      int,
	r:      [6]u8,
	g:      [6]u8,
	b:      [6]u8,
	w:      [6]int,
	sr:     u8,
	sg:     u8,
	sb:     u8,
	// Auto-biome companions: the selected biome paints the base, these
	// cover peaks (hi), cliffs (st) and shores (lo) for that theme.
	// Slice-5 roles: ridge/valley steer the curvature character,
	// flat tones mid-band flats, shore rings the water, snow caps the
	// snowline. Parity pass (feat/biome-parity): all 16 naturals +
	// Mars/Ash/Lava hand-tuned (shores to Beach sand, caps to white —
	// fire themes cap dark instead; Dunes crests self-sand; Lava lava-low
	// with dark summits, snowline invisible by construction). Remaining
	// exotics verified coherent as-is (their fallback mappings already
	// read theme-appropriate; alien weirdness deliberate).
	hi:     int,
	st:     int,
	lo:     int,
	ridge:  int,
	valley: int,
	flat:   int,
	shore:  int,
	snow:   int,
}

BIOME_COUNT :: 38

// Naturals 0-15, exotics 16-27, new worlds 28-37. Auto-biome only draws from the naturals.
BIOME_GRASS     :: 0
BIOME_MEADOW    :: 1
BIOME_TEMPERATE :: 2
BIOME_PINE      :: 3
BIOME_JUNGLE    :: 4
BIOME_SAVANNA   :: 5
BIOME_BEACH     :: 6
BIOME_DUNES     :: 7
BIOME_TUNDRA    :: 8
BIOME_SNOW      :: 9
BIOME_SWAMP     :: 10
BIOME_VOLCANIC  :: 11
BIOME_SCREE     :: 12
BIOME_CANYON    :: 13
BIOME_MOOR      :: 14
BIOME_RIVERBANK :: 15
BIOME_GAS      :: 28
BIOME_MOON     :: 29
BIOME_ATOLL    :: 30
BIOME_MUSHROOM :: 31
BIOME_SHATTER  :: 32
BIOME_GLASS    :: 33
BIOME_STORM    :: 34
BIOME_EMBER    :: 35
BIOME_CREVASSE :: 36
BIOME_PILLAR   :: 37

BIOME_TABLE := [BIOME_COUNT]Biome_Entry{
	{name = "Grasslands", n = 6, r = {106, 78, 123, 169, 139, 154}, g = {168, 138, 194, 184, 111, 154}, b = {79, 58, 94, 106, 71, 154}, w = {35, 25, 15, 12, 9, 4}, sr = 106, sg = 168, sb = 79, hi = 9, st = 12, lo = 6, ridge = 12, valley = 10, flat = 0, shore = 6, snow = 9},
	{name = "Meadow", n = 6, r = {95, 123, 63, 242, 244, 46}, g = {191, 215, 154, 213, 244, 125}, b = {74, 71, 52, 75, 236, 50}, w = {30, 25, 20, 8, 7, 10}, sr = 95, sg = 191, sb = 74, hi = 8, st = 12, lo = 15, ridge = 12, valley = 15, flat = 1, shore = 6, snow = 9},
	{name = "Temperate", n = 6, r = {45, 58, 92, 93, 122, 122}, g = {90, 125, 138, 64, 98, 122}, b = {39, 46, 60, 55, 48, 122}, w = {30, 25, 15, 12, 12, 6}, sr = 45, sg = 90, sb = 39, hi = 8, st = 12, lo = 0, ridge = 12, valley = 0, flat = 2, shore = 6, snow = 9},
	{name = "Pine", n = 5, r = {31, 46, 107, 74, 74, 0}, g = {77, 107, 74, 55, 122, 0}, b = {46, 52, 47, 40, 58, 0}, w = {35, 25, 15, 15, 10, 0}, sr = 31, sg = 77, sb = 46, hi = 9, st = 12, lo = 2, ridge = 12, valley = 2, flat = 3, shore = 6, snow = 9},
	{name = "Jungle", n = 5, r = {30, 52, 21, 123, 92, 0}, g = {138, 179, 122, 215, 74, 0}, b = {58, 74, 58, 71, 47, 0}, w = {30, 25, 20, 12, 13, 0}, sr = 30, sg = 138, sb = 58, hi = 3, st = 12, lo = 10, ridge = 12, valley = 4, flat = 1, shore = 6, snow = 9},
	{name = "Savanna", n = 5, r = {194, 184, 122, 154, 107, 0}, g = {169, 147, 143, 112, 78, 0}, b = {75, 63, 63, 64, 46, 0}, w = {35, 25, 15, 15, 10, 0}, sr = 194, sg = 169, sb = 75, hi = 7, st = 13, lo = 15, ridge = 13, valley = 15, flat = 5, shore = 6, snow = 9},
	{name = "Beach", n = 5, r = {232, 223, 242, 248, 196, 0}, g = {216, 201, 232, 244, 168, 0}, b = {160, 138, 192, 232, 120, 0}, w = {35, 25, 20, 10, 10, 0}, sr = 232, sg = 216, sb = 160, hi = 7, st = 12, lo = 6, ridge = 12, valley = 6, flat = 6, shore = 6, snow = 9},
	{name = "Dunes", n = 5, r = {224, 212, 196, 168, 154, 0}, g = {185, 165, 143, 120, 138, 0}, b = {106, 90, 69, 56, 112, 0}, w = {35, 30, 20, 10, 5, 0}, sr = 224, sg = 185, sb = 106, hi = 13, st = 13, lo = 6, ridge = 7, valley = 6, flat = 7, shore = 6, snow = 9},
	{name = "Tundra", n = 5, r = {200, 168, 122, 138, 232, 0}, g = {208, 184, 154, 143, 236, 0}, b = {184, 152, 106, 138, 232, 0}, w = {30, 25, 15, 12, 18, 0}, sr = 200, sg = 208, sb = 184, hi = 9, st = 12, lo = 14, ridge = 12, valley = 14, flat = 8, shore = 8, snow = 9},
	{name = "Snowfield", n = 5, r = {244, 232, 200, 168, 122, 0}, g = {248, 238, 216, 208, 128, 0}, b = {250, 242, 232, 232, 136, 0}, w = {40, 25, 15, 10, 10, 0}, sr = 244, sg = 248, sb = 250, hi = 25, st = 12, lo = 8, ridge = 12, valley = 8, flat = 8, shore = 8, snow = 9},
	{name = "Swamp", n = 5, r = {74, 58, 90, 122, 46, 0}, g = {107, 90, 78, 143, 64, 0}, b = {58, 74, 56, 74, 56, 0}, w = {30, 20, 20, 15, 15, 0}, sr = 74, sg = 107, sb = 58, hi = 2, st = 12, lo = 15, ridge = 12, valley = 15, flat = 10, shore = 15, snow = 9},
	{name = "Volcanic", n = 5, r = {46, 90, 74, 200, 122, 0}, g = {46, 90, 46, 184, 46, 0}, b = {52, 96, 40, 74, 32, 0}, w = {35, 25, 15, 10, 15, 0}, sr = 46, sg = 46, sb = 52, hi = 18, st = 23, lo = 18, ridge = 23, valley = 18, flat = 11, shore = 18, snow = 18},
	{name = "Scree", n = 5, r = {138, 110, 168, 138, 122, 0}, g = {138, 110, 168, 116, 154, 0}, b = {138, 110, 168, 96, 90, 0}, w = {30, 25, 20, 15, 10, 0}, sr = 138, sg = 138, sb = 138, hi = 9, st = 12, lo = 0, ridge = 12, valley = 0, flat = 12, shore = 0, snow = 9},
	{name = "Canyon", n = 5, r = {184, 168, 200, 216, 122, 0}, g = {92, 78, 120, 160, 64, 0}, b = {56, 48, 72, 104, 48, 0}, w = {30, 25, 20, 15, 10, 0}, sr = 184, sg = 92, sb = 56, hi = 12, st = 13, lo = 7, ridge = 12, valley = 15, flat = 7, shore = 6, snow = 9},
	{name = "Moor", n = 5, r = {122, 90, 74, 106, 126, 0}, g = {90, 122, 56, 138, 126, 0}, b = {138, 58, 40, 74, 120, 0}, w = {25, 30, 20, 15, 10, 0}, sr = 90, sg = 122, sb = 58, hi = 8, st = 12, lo = 15, ridge = 12, valley = 15, flat = 14, shore = 15, snow = 9},
	{name = "Riverbank", n = 5, r = {107, 78, 94, 154, 200, 0}, g = {81, 58, 138, 154, 176, 0}, b = {56, 40, 62, 144, 136, 0}, w = {30, 20, 20, 15, 15, 0}, sr = 107, sg = 81, sb = 56, hi = 0, st = 12, lo = 6, ridge = 12, valley = 6, flat = 15, shore = 6, snow = 9},
	{name = "Mars", n = 5, r = {193, 168, 216, 94, 232, 0}, g = {68, 58, 122, 36, 168, 0}, b = {46, 36, 74, 24, 120, 0}, w = {35, 25, 15, 15, 10, 0}, sr = 193, sg = 68, sb = 46, exotic = true, hi = 16, st = 13, lo = 7, ridge = 13, valley = 7, flat = 16, shore = 7, snow = 6},
	{name = "Burned", n = 5, r = {30, 74, 232, 74, 200, 0}, g = {30, 74, 84, 42, 191, 0}, b = {34, 80, 32, 26, 168, 0}, w = {35, 25, 8, 17, 15, 0}, sr = 30, sg = 30, sb = 34, exotic = true, hi = 18, st = 11, lo = 18, ridge = 11, valley = 18, flat = 17, shore = 18, snow = 18},
	{name = "Ash waste", n = 5, r = {138, 106, 168, 58, 200, 0}, g = {133, 101, 163, 56, 184, 0}, b = {128, 96, 156, 53, 74, 0}, w = {35, 25, 20, 15, 5, 0}, sr = 138, sg = 133, sb = 128, exotic = true, hi = 18, st = 11, lo = 18, ridge = 11, valley = 18, flat = 18, shore = 18, snow = 18},
	{name = "Alien jungle", n = 5, r = {0, 0, 94, 122, 58, 0}, g = {184, 122, 242, 74, 42, 0}, b = {154, 104, 200, 154, 90, 0}, w = {30, 25, 12, 13, 20, 0}, sr = 0, sg = 184, sb = 154, exotic = true, hi = 22, st = 21, lo = 24, ridge = 21, valley = 24, flat = 19, shore = 24, snow = 22},
	{name = "Alien desert", n = 5, r = {154, 122, 200, 74, 94, 0}, g = {106, 74, 168, 42, 242, 0}, b = {200, 168, 232, 106, 232, 0}, w = {35, 25, 15, 15, 10, 0}, sr = 154, sg = 106, sb = 200, exotic = true, hi = 22, st = 16, lo = 20, ridge = 16, valley = 20, flat = 20, shore = 20, snow = 22},
	{name = "Fungal", n = 5, r = {200, 232, 242, 58, 90, 0}, g = {58, 216, 232, 154, 58, 0}, b = {74, 184, 216, 138, 74, 0}, w = {30, 10, 8, 22, 30, 0}, sr = 200, sg = 58, sb = 74, exotic = true, hi = 22, st = 17, lo = 21, ridge = 17, valley = 21, flat = 21, shore = 24, snow = 22},
	{name = "Crystal", n = 5, r = {94, 154, 232, 58, 184, 0}, g = {216, 94, 232, 58, 242, 0}, b = {242, 242, 242, 74, 255, 0}, w = {25, 20, 20, 25, 10, 0}, sr = 94, sg = 216, sb = 242, exotic = true, hi = 25, st = 11, lo = 22, ridge = 11, valley = 22, flat = 22, shore = 22, snow = 25},
	{name = "Lava field", n = 5, r = {26, 58, 242, 255, 90, 0}, g = {26, 42, 84, 184, 90, 0}, b = {30, 36, 26, 74, 96, 0}, w = {44, 26, 4, 2, 24, 0}, sr = 26, sg = 26, sb = 30, exotic = true, hi = 23, st = 12, lo = 11, ridge = 12, valley = 12, flat = 23, shore = 17, snow = 23},
	{name = "Toxic", n = 5, r = {122, 58, 232, 74, 138, 0}, g = {216, 168, 232, 90, 74, 0}, b = {26, 74, 58, 42, 26, 0}, w = {30, 20, 12, 23, 15, 0}, sr = 122, sg = 216, sb = 26, exotic = true, hi = 21, st = 17, lo = 10, ridge = 17, valley = 10, flat = 24, shore = 10, snow = 21},
	{name = "Ice planet", n = 5, r = {168, 232, 42, 216, 58, 0}, g = {232, 244, 106, 242, 74, 0}, b = {242, 250, 154, 255, 90, 0}, w = {35, 25, 15, 15, 10, 0}, sr = 168, sg = 232, sb = 242, exotic = true, hi = 9, st = 22, lo = 9, ridge = 22, valley = 9, flat = 25, shore = 9, snow = 9},
	{name = "Blood marsh", n = 5, r = {122, 58, 200, 74, 216, 0}, g = {20, 10, 106, 42, 207, 0}, b = {32, 18, 90, 42, 192, 0}, w = {30, 25, 12, 20, 13, 0}, sr = 122, sg = 20, sb = 32, exotic = true, hi = 17, st = 11, lo = 26, ridge = 11, valley = 26, flat = 26, shore = 10, snow = 17},
	{name = "Graveyard", n = 5, r = {122, 74, 74, 184, 46, 0}, g = {122, 107, 64, 184, 46, 0}, b = {114, 58, 56, 172, 52, 0}, w = {30, 20, 25, 15, 10, 0}, sr = 122, sg = 122, sb = 114, exotic = true, hi = 18, st = 11, lo = 27, ridge = 11, valley = 27, flat = 27, shore = 14, snow = 18},
	{name = "Gas giant", n = 5, r = {232, 216, 194, 168, 230, 0}, g = {216, 178, 150, 120, 120, 0}, b = {184, 140, 110, 90, 60, 0}, w = {30, 25, 20, 15, 10, 0}, sr = 232, sg = 216, sb = 184, exotic = true, hi = 28, st = 13, lo = 28, ridge = 13, valley = 28, flat = 28, shore = 28, snow = 25},
	{name = "Cratered moon", n = 5, r = {168, 200, 122, 90, 220, 0}, g = {168, 200, 122, 90, 220, 0}, b = {170, 200, 128, 96, 224, 0}, w = {40, 20, 15, 15, 10, 0}, sr = 168, sg = 168, sb = 170, exotic = true, hi = 29, st = 12, lo = 18, ridge = 12, valley = 18, flat = 29, shore = 29, snow = 29},
	{name = "Coral atoll", n = 5, r = {242, 64, 150, 60, 250, 0}, g = {236, 200, 120, 160, 250, 0}, b = {210, 230, 90, 60, 240, 0}, w = {30, 25, 20, 15, 10, 0}, sr = 242, sg = 236, sb = 210, exotic = true, hi = 30, st = 6, lo = 30, ridge = 6, valley = 30, flat = 30, shore = 6, snow = 30},
	{name = "Mushroom world", n = 5, r = {200, 240, 120, 250, 90, 0}, g = {60, 220, 180, 240, 60, 0}, b = {70, 200, 160, 250, 100, 0}, w = {30, 10, 8, 22, 30, 0}, sr = 200, sg = 60, sb = 70, exotic = true, hi = 21, st = 17, lo = 21, ridge = 17, valley = 21, flat = 31, shore = 15, snow = 22},
	{name = "Shattered earth", n = 5, r = {30, 200, 120, 60, 20, 0}, g = {28, 120, 60, 50, 20, 0}, b = {30, 60, 40, 45, 24, 0}, w = {40, 20, 15, 15, 10, 0}, sr = 30, sg = 28, sb = 30, exotic = true, hi = 11, st = 23, lo = 23, ridge = 11, valley = 23, flat = 32, shore = 17, snow = 9},
	{name = "Glass desert", n = 5, r = {220, 240, 200, 160, 250, 0}, g = {230, 240, 210, 200, 250, 0}, b = {200, 230, 180, 220, 255, 0}, w = {35, 25, 20, 12, 8, 0}, sr = 220, sg = 230, sb = 200, exotic = true, hi = 7, st = 7, lo = 7, ridge = 7, valley = 6, flat = 33, shore = 6, snow = 9},
	{name = "Storm world", n = 5, r = {60, 150, 40, 200, 90, 0}, g = {64, 170, 44, 220, 110, 0}, b = {70, 190, 50, 240, 130, 0}, w = {35, 20, 15, 15, 15, 0}, sr = 60, sg = 64, sb = 70, exotic = true, hi = 34, st = 13, lo = 34, ridge = 13, valley = 34, flat = 34, shore = 34, snow = 25},
	{name = "Ember wastes", n = 5, r = {25, 40, 150, 230, 255, 0}, g = {24, 36, 80, 130, 200, 0}, b = {28, 40, 60, 40, 80, 0}, w = {36, 28, 14, 14, 8, 0}, sr = 25, sg = 24, sb = 28, exotic = true, hi = 23, st = 23, lo = 23, ridge = 18, valley = 23, flat = 35, shore = 23, snow = 23},
	{name = "Crevasse glacier", n = 5, r = {240, 200, 120, 170, 90, 0}, g = {248, 230, 170, 210, 140, 0}, b = {255, 245, 220, 240, 200, 0}, w = {35, 25, 15, 15, 10, 0}, sr = 240, sg = 248, sb = 255, exotic = true, hi = 36, st = 22, lo = 36, ridge = 22, valley = 36, flat = 36, shore = 22, snow = 36},
	{name = "Pillar forest", n = 5, r = {60, 150, 130, 200, 80, 0}, g = {140, 160, 140, 190, 90, 0}, b = {70, 130, 135, 180, 95, 0}, w = {38, 15, 22, 8, 17, 0}, sr = 60, sg = 140, sb = 70, exotic = true, hi = 4, st = 4, lo = 4, ridge = 12, valley = 4, flat = 37, shore = 4, snow = 4},
}

// biome_pick resolves a weighted palette entry. roll should be uniform in
// [0, 100); out-of-range biome indices fall back to entry 0.
biome_pick :: proc(biome_idx: int, roll: int) -> (r, g, b: u8) {
	e := biome_entry_ptr(biome_idx)
	acc := 0
	for i in 0 ..< e.n {
		acc += e.w[i]
		if roll < acc {
			return e.r[i], e.g[i], e.b[i]
		}
	}
	return e.r[0], e.g[0], e.b[0]
}

// (biome_pick reads the effective entry via biome_entry_ptr so the session
// ramp override in utils/biome_ramp.odin changes painted colours; with no
// override active it is the compiled BIOME_TABLE entry and output is
// byte-identical.)

// biome_pick_cum is biome_pick over a precomputed cumulative-weight
// table (built once per paint; see biome_paint). Same mapping,
// byte-identical output: the accumulation just moves out of the loop.
biome_pick_cum :: proc(biome_idx: int, roll: int, cum: ^[BIOME_COUNT][6]int) -> (r, g, b: u8) {
	bi := clamp(biome_idx, 0, BIOME_COUNT - 1)
	e := biome_entry_ptr(bi)
	n := e.n
	if roll < cum[bi][0] {
		return e.r[0], e.g[0], e.b[0]
	}
	for i in 1 ..< n {
		if roll < cum[bi][i] {
			return e.r[i], e.g[i], e.b[i]
		}
	}
	return e.r[0], e.g[0], e.b[0]
}

// biome_rng is a tiny xorshift64* for deterministic auto-biome scatter
// (manual painting uses the global RNG; auto-biome must be byte-identical
// across runs, so it carries its own seeded state, no context dependency).
biome_rng_next :: proc(state: ^u64) -> u32 {
	x := state^
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	state^ = x
	return u32(x * 0x2545F4914F6CDD1D)
}

BIOME_AUTO_SEED :: u64(0x9E3779B97F4A7C15)
BIOME_PAINT_SEED :: 20261012 // zoned painter seed for Auto-biome (fixed = deterministic)
// Slope tiers (Horn gradient magnitude, normalized height per px).
// Four tiers per the milestone spec: gentle (< MOD: full zone colour),
// moderate (MOD..STEEP: scree blend toward the steep companion), steep
// (STEEP..EXTREME: hard cliff), extreme (>= EXTREME: bare cap, same
// companion until the table gains one). MOD matches the old single cliff
// threshold, so rock starts appearing exactly where it used to — softly
// now instead of flipping hard.
BIOME_SLOPE_MOD    :: f32(0.12) // scree blend starts (old ROCK line)
BIOME_SLOPE_STEEP  :: f32(0.22) // hard cliff from here
BIOME_SLOPE_EXTREME :: f32(0.35) // bare-rock cap (same companion for now)
BIOME_SLOPE_ROCK   :: BIOME_SLOPE_MOD // compat alias (classify probe)
BIOME_SUN_AZ       :: f32(0.7853982) // fixed sun azimuth, NE (deterministic)
BIOME_ASPECT_SHIFT :: i32(8) // max +/- RGB warmth shift on sun/shade faces
// Curvature character (slice 2, relative since slice 2b): valley/concave
// = lush, ridge/convex = barren. Absolute thresholds calibrated on
// 64-256px noise went blind on 4033 real maps (93.8% |ch|<0.05, 99.96%
// flat-gated, zero tier-1+ slopes), so character + flatness + aspect all
// normalize against the map's own mean deviations from a strided
// prepass (no extra grid, same cancel contract). A perfectly flat map
// has zero norms and reads character 0 / all-flat by guard.
BIOME_NORM_STRIDE :: 4 // prepass samples every 4th px (mean estimate)
BIOME_CHAR_K      :: f32(3.0) // c = lap/(K*nLap)*.5 + tpi/(K*nTpi)*.5
BIOME_FLAT_SLOPE_K :: f32(0.4) // flat when slope < K * mean slope
BIOME_FLAT_CURV_K  :: f32(0.5) // ... and |lap| < K * mean |lap|
BIOME_SUN_K        :: f32(0.4) // aspect dead zone below K * mean slope
BIOME_NORM_EPS     :: f32(1e-9)
BIOME_TPI_DIV     :: 128 // radius = min(w,h)/DIV clamped below
BIOME_TPI_RMIN    :: 8
BIOME_TPI_RMAX    :: 32
BIOME_VALLEY_MAX  :: f32(0.5) // max blend toward the valley companion
BIOME_RIDGE_MAX   :: f32(0.4) // max blend toward the ridge companion
BIOME_FLAT_MAX    :: f32(0.5) // max blend toward the flat companion (mid band only)
BIOME_HIGHLAND_DRY :: f32(0.15) // highland dry-shift on character (orographic barrenness)
BIOME_HIGHLAND_LO :: f32(0.45) // dry-shift ramp start (normalized height)
BIOME_HIGHLAND_HI :: f32(0.55) // dry-shift full strength from here
// Moisture proxy (slice 6, lite): bounded downhill relaxation on a
// half-res grid. Every cell starts with 1.0 water; each pass moves
// FRAC of each cell downhill to its lowest cardinal neighbour (pits
// keep theirs). After PASSES, valley bottoms/pits read wet, ridges
// dry. A catchment proxy, not hydrology: no sink-fill, no rain model,
// travel bounded by PASSES (context-scale, like the TPI radius).
// Steers character additively (wet lush, dry barren) with GAIN.
// Deterministic (fixed row-major order, in-place), cancel-polled.
BIOME_MOIST_FRAC :: f32(0.5)
BIOME_MOIST_PMIN :: 6
BIOME_MOIST_PMAX :: 12
BIOME_MOIST_PDIV :: 32 // passes = clamp(min(coarse)/PDIV, PMIN, PMAX)
BIOME_MOIST_GAIN :: f32(0.3)
// Snowline with slope shedding (slice 3): above the wandering line,
// gentle caps go snow (hi companion until slice 5) while steeps shed
// to bare rock (st). Below-line peaks stay rock via the hi band.
// Shed is map-relative (like character): absolute tiers never fire on
// 4033 real maps, so couloirs would never shed without it. The ABS
// floor stops high plateaus (uniform tiny slopes) from shedding.
BIOME_SNOW_LINE   :: f32(0.84) // above the hi edge-blend top (0.815)
BIOME_SNOW_EDGE   :: f32(0.03) // hard 50/50 border blend, zone style
BIOME_SNOW_WANDER :: f32(0.10) // peak-to-peak line wander (own fbm stream)
// Lowest h01 that can touch snow: the wandering line bottoms at
// LINE - WANDER/2 (fbm in [0, 1]) and the border reaches EDGE below
// it. Pixels at/below this skip the snowline fbm + shed outright
// (byte-identical: both tests they feed can only fail down there).
BIOME_SNOW_MIN    :: f32(0.76)
BIOME_SHED_K      :: f32(2.0) // shed when slope > K * mean slope...
BIOME_SHED_ABS    :: f32(0.01) // ...and above this absolute floor
// Shoreline ring (slice 4): flat + at/near the water table paints sand
// (lo companion until slice 5), a coast ring instead of a height
// cutoff. Sea = 5th height percentile from the norm prepass (adapts to
// loaded and Make maps alike); ring proximity needs no extra grid (8
// ring samples, TPI-style). MAXH keeps high flat plateaus alpine
// instead of sandy; mountain tarns above it lose their ring (rare,
// documented).
BIOME_SEA_PCTL    :: f32(0.05)
BIOME_SHORE_EPS   :: f32(0.02) // h within eps above sea counts as shore
BIOME_SHORE_MAXH  :: f32(0.5) // no sand above this altitude, ever
BIOME_SHORE_DIV   :: 256
BIOME_SHORE_RMIN  :: 4
BIOME_SHORE_RMAX  :: 16
BIOME_ZONE_LO :: f32(0.22) // shore band edge (noise-perturbed, see below)
BIOME_ZONE_HI :: f32(0.78) // peak band edge

// biome_auto_classify maps a normalized height + slope to a biome table
// index, themed around base (usually the selected biome): base covers the
// mid bands, its companions take shores (lo), peaks (hi) and cliffs (st).
// Steep cells become the steep companion at any altitude. (Kept for the
// headless parity probe; the painter below is the real path.)
biome_auto_classify :: proc(h01, slope: f32, base: int) -> int {
	b := clamp(base, 0, BIOME_COUNT - 1)
	e := BIOME_TABLE[b]
	if slope > BIOME_SLOPE_ROCK {
		return e.st
	}
	if h01 < 0.15 {
		return e.lo
	}
	if h01 > 0.88 {
		return e.hi
	}
	return b
}

// biome_zone picks the theme companion for a (possibly
// noise-perturbed) height: 0 = lo, 1 = base, 2 = hi.
biome_zone :: proc(biome_idx: int, z: f32) -> int {
	e := BIOME_TABLE[clamp(biome_idx, 0, BIOME_COUNT - 1)]
	if z < BIOME_ZONE_LO {
		return e.lo
	}
	if z > BIOME_ZONE_HI {
		return e.hi
	}
	return clamp(biome_idx, 0, BIOME_COUNT - 1)
}

// biome_horn returns the Horn (Sobel-weighted) gradient + magnitude at
// (x, y): smoother than max-neighbour drop, and the same stencil yields
// aspect for free. Cell size is 1 px; heights are normalized 0..1, so the
// magnitude is directly comparable to the old per-px drop thresholds.
biome_horn :: proc(hs: []f32, ww, hh, x, y: int) -> (slope, gx, gy: f32) {
	at := proc(hs: []f32, ww, hh, x, y: int) -> f32 {
		return hs[clamp(y, 0, hh-1) * ww + clamp(x, 0, ww-1)]
	}
	tl := at(hs, ww, hh, x-1, y-1)
	t  := at(hs, ww, hh, x,   y-1)
	tr := at(hs, ww, hh, x+1, y-1)
	l  := at(hs, ww, hh, x-1, y)
	r  := at(hs, ww, hh, x+1, y)
	bl := at(hs, ww, hh, x-1, y+1)
	b  := at(hs, ww, hh, x,   y+1)
	br := at(hs, ww, hh, x+1, y+1)
	gx = ((tr + 2*r + br) - (tl + 2*l + bl)) / 8
	gy = ((bl + 2*b + br) - (tl + 2*t + tr)) / 8
	slope = math.sqrt(gx*gx + gy*gy)
	return slope, gx, gy
}

// biome_slope_tier buckets a Horn magnitude: 0 gentle, 1 moderate
// (scree blend), 2 steep (cliff), 3 extreme (bare cap).
biome_slope_tier :: proc(slope: f32) -> int {
	if slope >= BIOME_SLOPE_EXTREME {
		return 3
	}
	if slope >= BIOME_SLOPE_STEEP {
		return 2
	}
	if slope >= BIOME_SLOPE_MOD {
		return 1
	}
	return 0
}

// biome_sun returns -1 (shaded) .. +1 (sun-facing) from the gradient.
// Below the (relative) dead zone it returns 0 (no aspect). Convention
// is fixed (gradient-based, SUN_AZ in the same space), so only
// consistency matters, not compass truth.
biome_sun :: proc(gx, gy, slope, nSl: f32) -> f32 {
	if slope < BIOME_SUN_K * nSl {
		return 0
	}
	a := math.atan2(gy, gx)
	return math.cos(a - BIOME_SUN_AZ)
}

// biome_norms is the slice-2b prepass: mean |laplacian|, mean |tpi|,
// mean slope, and the sea level (5th height percentile via a 256-bin
// histogram) over a strided sample (stride 4: 16x fewer reads, plenty
// for normalizers). Fixed order, pure arithmetic: deterministic.
// Cancel-polled per row; the painter aborts on request like anywhere.
biome_norms :: proc(hs: []f32, w, h: int, cancel: ^bool = nil) -> (nLap, nTpi, nSl, sea: f32) {
	tr := biome_tpi_radius(w, h)
	sL, sT, sS := f32(0), f32(0), f32(0)
	hist := [256]int{}
	n := 0
	for y := 0; y < h; y += BIOME_NORM_STRIDE {
		if cancel != nil && sync.atomic_load(cancel) {
			return 0, 0, 0, 0
		}
		for x := 0; x < w; x += BIOME_NORM_STRIDE {
			h01 := hs[y*w+x]
			s, _, _ := biome_horn(hs, w, h, x, y)
			l := abs(biome_laplacian(hs, w, h, x, y))
			t := abs(biome_tpi(hs, w, h, x, y, tr))
			sL += l
			sT += t
			sS += s
			bin := clamp(int((clamp(h01, -1, 1) + 1) / 2 * 256), 0, 255)
			hist[bin] += 1
			n += 1
		}
	}
	if n == 0 {
		return 0, 0, 0, 0
	}
	want := int(f32(n) * BIOME_SEA_PCTL)
	acc := 0
	sea = 0
	for b in 0 ..< 256 {
		acc += hist[b]
		if acc >= want {
			sea = f32(b) / 256 * 2 - 1
			break
		}
	}
	return sL / f32(n), sT / f32(n), sS / f32(n), sea
}

// biome_flat reports full flatness against the map's own norms: calmer
// than typical in both slope and curvature. All-flat maps (zero norms)
// read flat everywhere by guard. Shoreline + table-flat reuse this.
biome_flat :: proc(slope, lap, nSl, nLap: f32) -> bool {
	if nSl <= BIOME_NORM_EPS && nLap <= BIOME_NORM_EPS {
		return true
	}
	return slope < BIOME_FLAT_SLOPE_K * nSl && abs(lap) < BIOME_FLAT_CURV_K * nLap
}

// biome_laplacian is the 4-neighbour discrete Laplacian (positive =
// concave/valley, negative = convex/ridge). Division-free, so flats
// read exactly 0 instead of blowing up like Zevenbergen-Thorne ratios.
biome_laplacian :: proc(hs: []f32, ww, hh, x, y: int) -> f32 {
	at := proc(hs: []f32, ww, hh, x, y: int) -> f32 {
		return hs[clamp(y, 0, hh-1) * ww + clamp(x, 0, ww-1)]
	}
	c := at(hs, ww, hh, x, y)
	return (at(hs, ww, hh, x-1, y) + at(hs, ww, hh, x+1, y) +
		at(hs, ww, hh, x, y-1) + at(hs, ww, hh, x, y+1)) / 4 - c
}

// biome_tpi_radius scales the context ring with map size so a 4033 map
// reads landforms, not pixels. Pure fn of (w, h): deterministic.
biome_tpi_radius :: proc(w, h: int) -> int {
	return clamp(min(w, h) / BIOME_TPI_DIV, BIOME_TPI_RMIN, BIOME_TPI_RMAX)
}

// biome_stencil fuses the three per-pixel neighbourhood reads (Horn
// gradient, Laplacian, ring-TPI) into one 3x3 load + one 8-tap ring.
// Same reads, same float-op order as the three separate procs, so the
// results are bit-identical — 17 reads instead of 23. Borders clamp
// exactly like the originals.
// Returns the center height first so the caller skips its own at().
biome_stencil :: proc(hs: []f32, ww, hh, x, y, r: int) -> (c, slope, gx, gy, lap, tpi: f32) {
	at := proc(hs: []f32, ww, hh, x, y: int) -> f32 {
		return hs[clamp(y, 0, hh-1) * ww + clamp(x, 0, ww-1)]
	}
	c = at(hs, ww, hh, x, y)
	tl := at(hs, ww, hh, x-1, y-1)
	t  := at(hs, ww, hh, x,   y-1)
	tv := at(hs, ww, hh, x+1, y-1)
	l  := at(hs, ww, hh, x-1, y)
	rv := at(hs, ww, hh, x+1, y)
	bl := at(hs, ww, hh, x-1, y+1)
	b  := at(hs, ww, hh, x,   y+1)
	br := at(hs, ww, hh, x+1, y+1)
	gx = ((tv + 2*rv + br) - (tl + 2*l + bl)) / 8
	gy = ((bl + 2*b + br) - (tl + 2*t + tv)) / 8
	slope = math.sqrt(gx*gx + gy*gy)
	lap = (l + rv + t + b) / 4 - c
	d := int(f32(r) * 0.7071 + 0.5)
	acc := at(hs, ww, hh, x-r, y) + at(hs, ww, hh, x+r, y) +
		at(hs, ww, hh, x, y-r) + at(hs, ww, hh, x, y+r) +
		at(hs, ww, hh, x-d, y-d) + at(hs, ww, hh, x+d, y-d) +
		at(hs, ww, hh, x-d, y+d) + at(hs, ww, hh, x+d, y+d)
	tpi = acc / 8 - c
	return c, slope, gx, gy, lap, tpi
}

// biome_stencil_interior is biome_stencil for pixels whose whole ring
// sits in-bounds (x-r..x+r, y-r..y+r): raw indexing, zero clamps.
// The caller guarantees the bounds; out-of-range use is a bug.
biome_stencil_interior :: proc(hs: []f32, ww, x, y, r: int) -> (c, slope, gx, gy, lap, tpi: f32) {
	i := y*ww + x
	c = hs[i]
	tl := hs[i-ww-1]
	t  := hs[i-ww]
	tv := hs[i-ww+1]
	l  := hs[i-1]
	rv := hs[i+1]
	bl := hs[i+ww-1]
	b  := hs[i+ww]
	br := hs[i+ww+1]
	gx = ((tv + 2*rv + br) - (tl + 2*l + bl)) / 8
	gy = ((bl + 2*b + br) - (tl + 2*t + tv)) / 8
	slope = math.sqrt(gx*gx + gy*gy)
	lap = (l + rv + t + b) / 4 - c
	d := int(f32(r) * 0.7071 + 0.5)
	acc := hs[i-r] + hs[i+r] +
		hs[i-r*ww] + hs[i+r*ww] +
		hs[i-d*ww-d] + hs[i-d*ww+d] +
		hs[i+d*ww-d] + hs[i+d*ww+d]
	tpi = acc / 8 - c
	return c, slope, gx, gy, lap, tpi
}

// biome_tpi is a cheap topographic-position index: mean of 8 ring
// samples at radius r minus the center (positive = cell sits below its
// surroundings). Ring sampling costs 8 reads/px with no scratch grid,
// unlike a full-window blur. (Kept for the norms prepass; the paint
// loop uses the fused biome_stencil instead.)
biome_tpi :: proc(hs: []f32, ww, hh, x, y, r: int) -> f32 {
	at := proc(hs: []f32, ww, hh, x, y: int) -> f32 {
		return hs[clamp(y, 0, hh-1) * ww + clamp(x, 0, ww-1)]
	}
	d := int(f32(r) * 0.7071 + 0.5)
	acc := at(hs, ww, hh, x-r, y) + at(hs, ww, hh, x+r, y) +
		at(hs, ww, hh, x, y-r) + at(hs, ww, hh, x, y+r) +
		at(hs, ww, hh, x-d, y-d) + at(hs, ww, hh, x+d, y-d) +
		at(hs, ww, hh, x-d, y+d) + at(hs, ww, hh, x+d, y+d)
	return acc / 8 - at(hs, ww, hh, x, y)
}

// biome_character fuses local + context curvature into -1 (ridge) ..
// +1 (valley), normalized by the map's own mean deviations so valleys
// read on any map size. A lerp weight, never a switch: hard curvature
// flips would reintroduce the splat look the zones killed.
biome_character :: proc(lap, tpi, nLap, nTpi: f32) -> f32 {
	return clamp(lap / (BIOME_CHAR_K * nLap + BIOME_NORM_EPS) * 0.5 +
		tpi / (BIOME_CHAR_K * nTpi + BIOME_NORM_EPS) * 0.5, -1, 1)
}

// biome_snowline returns the wandering snowline height at (nx, ny):
// SNOW_LINE perturbed by its own fbm stream (same seed family as the
// zone wander, different coords so the borders don't correlate).
biome_snowline :: proc(nx, ny: f32, seed: u64) -> f32 {
	ms := proc_fbm(nx * 5 + 11.3, ny * 5 + 2.9, 3, seed)
	return BIOME_SNOW_LINE + (ms - 0.5) * BIOME_SNOW_WANDER
}

// biome_shed reports whether snow slides off: relatively steep AND
// above an absolute floor (so high plateaus keep their caps).
biome_shed :: proc(slope, nSl: f32) -> bool {
	return slope > max(BIOME_SHED_K * nSl, BIOME_SHED_ABS)
}

// biome_shore_radius scales the water-adjacency ring with map size
// (pure fn of w, h: deterministic).
biome_shore_radius :: proc(w, h: int) -> int {
	return clamp(min(w, h) / BIOME_SHORE_DIV, BIOME_SHORE_RMIN, BIOME_SHORE_RMAX)
}

// biome_shore reports water adjacency: the cell itself at/below the
// water table (+eps for damp sand just above it) or any ring sample
// below it. No grid: 9 height reads. The caller gates on flatness and
// the MAXH ceiling; the painter overrides the colour outright.
biome_shore :: proc(hs: []f32, ww, hh, x, y: int, sea: f32, r: int) -> bool {
	at := proc(hs: []f32, ww, hh, x, y: int) -> f32 {
		return hs[clamp(y, 0, hh-1) * ww + clamp(x, 0, ww-1)]
	}
	if at(hs, ww, hh, x, y) < sea + BIOME_SHORE_EPS {
		return true
	}
	d := int(f32(r) * 0.7071 + 0.5)
	if at(hs, ww, hh, x-r, y) < sea ||
		at(hs, ww, hh, x+r, y) < sea ||
		at(hs, ww, hh, x, y-r) < sea ||
		at(hs, ww, hh, x, y+r) < sea ||
		at(hs, ww, hh, x-d, y-d) < sea ||
		at(hs, ww, hh, x+d, y-d) < sea ||
		at(hs, ww, hh, x-d, y+d) < sea ||
		at(hs, ww, hh, x+d, y+d) < sea {
		return true
	}
	return false
}

// biome_moisture builds the caller-owned half-res moisture grid (nil
// on cancel). Coords halve (nearest sample); the mean comes from a
// full sum on the final pass. See constants for the model.
biome_moisture :: proc(hs: []f32, w, h: int, cancel: ^bool = nil) -> (grid: []f32, mean: f32) {
	w2 := max(2, (w + 1) / 2)
	h2 := max(2, (h + 1) / 2)
	cs := make([]f32, w2 * h2) // coarse heights (nearest)
	for y in 0 ..< h2 {
		if cancel != nil && sync.atomic_load(cancel) {
			delete(cs)
			return nil, 0
		}
		for x in 0 ..< w2 {
			cs[y*w2+x] = hs[clamp(y*2, 0, h-1)*w + clamp(x*2, 0, w-1)]
		}
	}
	m := make([]f32, w2 * h2)
	for i in 0 ..< len(m) {
		m[i] = 1.0
	}
	passes := clamp(min(w2, h2) / BIOME_MOIST_PDIV, BIOME_MOIST_PMIN, BIOME_MOIST_PMAX)
	for _ in 0 ..< passes {
		for y in 0 ..< h2 {
			if cancel != nil && sync.atomic_load(cancel) {
				delete(cs)
				delete(m)
				return nil, 0
			}
			for x in 0 ..< w2 {
				i := y * w2 + x
				c := cs[i]
				best := -1
				// lowest strictly-lower cardinal neighbour
				if y > 0 && cs[i-w2] < c && (best == -1 || cs[i-w2] < cs[best]) {
					best = i - w2
				}
				if y < h2 - 1 && cs[i+w2] < c && (best == -1 || cs[i+w2] < cs[best]) {
					best = i + w2
				}
				if x > 0 && cs[i-1] < c && (best == -1 || cs[i-1] < cs[best]) {
					best = i - 1
				}
				if x < w2 - 1 && cs[i+1] < c && (best == -1 || cs[i+1] < cs[best]) {
					best = i + 1
				}
				if best == -1 {
					continue // pit: keeps its water
				}
				move := m[i] * BIOME_MOIST_FRAC
				m[i] -= move
				m[best] += move
			}
		}
	}
	delete(cs)
	acc := f32(0)
	for v in m {
		acc += v
	}
	return m, acc / f32(len(m))
}

// biome_moist_steer turns grid water into a character nudge: wet
// (above mean) pushes lush, dry pushes barren. Bounded by GAIN.
biome_moist_steer :: proc(mv, mean: f32) -> f32 {
	rel := mv / (mean + BIOME_NORM_EPS)
	return clamp(rel - 1.0, -1, 1) * BIOME_MOIST_GAIN
}

// Biome_Blend describes the optional two-theme transition (P3). The primary
// theme paints the lowlands, `secondary` paints the highlands, and a graded
// band centred on the middle of the map's own height range mixes them
// continuously (smoothstep over `width` percent of that range). Width 0 (the
// default) disables blending and keeps the single-theme output byte-identical.
Biome_Blend :: struct {
	secondary: int, // secondary theme index (0..BIOME_COUNT-1)
	width:     int, // transition band width, percent of height range (0 = off)
}

BIOME_BLEND_MAX    :: 100
BIOME_BLEND_CENTER :: f32(0.5)

// biome_blend_weight returns the smooth blend factor 0 (primary) .. 1
// (secondary) at height h01, given the map's own height range [hmin, hmax]
// and width as a fraction of that range. Pure arithmetic: deterministic,
// continuous in h01, and exactly 0 below / 1 above the band.
biome_blend_weight :: proc(h01, hmin, hmax, width: f32) -> f32 {
	span := hmax - hmin
	if span <= BIOME_NORM_EPS || width <= 0 {
		return 0
	}
	center := hmin + span * BIOME_BLEND_CENTER
	half := span * clamp(width, 0, 1) * 0.5
	if half <= BIOME_NORM_EPS {
		return 1 if h01 > center else 0
	}
	t := clamp((h01 - (center - half)) / (2 * half), 0, 1)
	return t * t * (3 - 2 * t)
}

// biome_height_range scans the grid for its min/max height (the blend band
// is relative to the map's own elevation range, so it works on native file
// maps and Make maps alike). Cancel-polled per row; returns 0,1 on abort.
biome_height_range :: proc(hs: []f32, w, h: int, cancel: ^bool = nil) -> (lo, hi: f32) {
	if len(hs) == 0 || w <= 0 || h <= 0 {
		return 0, 1
	}
	lo, hi = hs[0], hs[0]
	for y in 0 ..< h {
		if cancel != nil && sync.atomic_load(cancel) {
			return 0, 1
		}
		base := y * w
		for x in 0 ..< w {
			v := hs[base+x]
			if v < lo {
				lo = v
			}
			if v > hi {
				hi = v
			}
		}
	}
	return lo, hi
}

// Biome_Chunk is one row range of the paint loop for a worker thread.
// Everything the loop reads is shared read-only (or the chunk's own
// disjoint out rows); the same proc runs inline when threading is off,
// so single- and multi-threaded output is byte-identical by construction.
Biome_Chunk :: struct {
	heights: []f32, // full grid, read-only
	out:     []u8, // full RGBA, this chunk writes rows y0..<y1 only
	moist:   []f32, // coarse moisture grid, read-only
	cum:     ^[BIOME_COUNT][6]int, // pick thresholds, read-only
	cancel:  ^bool, // polled per row, never written by workers
	w:       int,
	h:       int,
	y0:      int,
	y1:      int,
	b:       int, // clamped theme index
	sd:      u64, // paint seed stream
	tr:      int, // TPI ring radius
	shr:     int, // shore ring radius
	mw:      int,
	mh:      int, // coarse moisture dims
	nLap:    f32,
	nTpi:    f32,
	nSl:     f32,
	sea:     f32,
	mMean:   f32, // norms + moisture mean
	blend_on: bool, // two-theme blend active (secondary != primary, width > 0)
	b2:       int, // secondary theme index
	blend_w:  f32, // band width as a fraction of height range
	hmin:     f32, // map height range for the blend criterion
	hmax:     f32,
}

// biome_shade computes one theme's colour at a pixel from the shared
// stencil/character/roll fields. This is the old per-pixel painter body
// verbatim, parameterized by theme so the blend path can evaluate both
// themes on the same inputs without duplicating the rules.
biome_shade :: proc(
	c: ^Biome_Chunk,
	x, y, theme, tier: int,
	h01, slope, gx, gy, lap, nx, ny, z: f32,
	roll: int,
	ch: f32,
) -> (pr, pg, pb: u8) {
	if tier >= 2 {
		// Steep/extreme read hard (no blend, no aspect shift).
		st := BIOME_TABLE[theme].st
		return biome_pick_cum(st, roll, c.cum)
	}
	// Snowline (spec order: right after slope extremes). Above the
	// wandering line: shed steeps go bare rock, gentle caps go snow.
	// Clean picks (no character/aspect: snow covers lush and barren
	// alike). Lowlands below SNOW_MIN skip the fbm + shed (both tests
	// they feed can only fail down there: line bottoms at 0.79).
	line := f32(2.0) // sentinel: above every h01
	shed := false
	if h01 > BIOME_SNOW_MIN {
		line = biome_snowline(nx, ny, c.sd)
		shed = biome_shed(slope, c.nSl)
	}
	if h01 > line + BIOME_SNOW_EDGE {
		if shed {
			return biome_pick_cum(BIOME_TABLE[theme].st, roll, c.cum)
		}
		return biome_pick_cum(BIOME_TABLE[theme].snow, roll, c.cum)
	}
	zi := biome_zone(theme, z)
	pr, pg, pb = biome_pick_cum(zi, roll, c.cum)
	if tier == 1 {
		// Moderate: scree blend toward the steep companion
		// (rock starts exactly at the old 0.12 line, softly).
		sr, sg, sb := biome_pick_cum(BIOME_TABLE[theme].st, roll, c.cum)
		pr = pr / 2 + sr / 2
		pg = pg / 2 + sg / 2
		pb = pb / 2 + sb / 2
	}
	// Valley/ridge character: concave blends toward the valley
	// companion, convex toward the ridge companion. Lerp weight, never a
	// switch.
	if ch > 0 {
		f := min(ch * BIOME_VALLEY_MAX, BIOME_VALLEY_MAX)
		vr, vg, vb := biome_pick_cum(BIOME_TABLE[theme].valley, roll, c.cum)
		pr = u8(f32(pr) * (1 - f) + f32(vr) * f + 0.5)
		pg = u8(f32(pg) * (1 - f) + f32(vg) * f + 0.5)
		pb = u8(f32(pb) * (1 - f) + f32(vb) * f + 0.5)
	} else if ch < 0 {
		f := min(-ch * BIOME_RIDGE_MAX, BIOME_RIDGE_MAX)
		rr, rg, rb := biome_pick_cum(BIOME_TABLE[theme].ridge, roll, c.cum)
		pr = u8(f32(pr) * (1 - f) + f32(rr) * f + 0.5)
		pg = u8(f32(pg) * (1 - f) + f32(rg) * f + 0.5)
		pb = u8(f32(pb) * (1 - f) + f32(rb) * f + 0.5)
	}
	// Mid-band flats read the flat companion (meadow benches,
	// plateau pastures). Low/high flats keep their shore and rock
	// readings from the bands above and below.
	if z >= BIOME_ZONE_LO && z <= BIOME_ZONE_HI && biome_flat(slope, lap, c.nSl, c.nLap) {
		fr, fg, fb := biome_pick_cum(BIOME_TABLE[theme].flat, roll, c.cum)
		pr = u8(f32(pr) * (1 - BIOME_FLAT_MAX) + f32(fr) * BIOME_FLAT_MAX + 0.5)
		pg = u8(f32(pg) * (1 - BIOME_FLAT_MAX) + f32(fg) * BIOME_FLAT_MAX + 0.5)
		pb = u8(f32(pb) * (1 - BIOME_FLAT_MAX) + f32(fb) * BIOME_FLAT_MAX + 0.5)
	}
	// Aspect warmth: sun faces shift warm (+r/-b), shade faces cool
	// (-r/+b). Subtle by design (+/-8 max).
	sun := biome_sun(gx, gy, slope, c.nSl)
	if sun != 0 {
		sh := i32(sun * f32(BIOME_ASPECT_SHIFT))
		pr = u8(clamp(i32(pr) + sh, 0, 255))
		pb = u8(clamp(i32(pb) - sh, 0, 255))
	}
	// Transition cells blend with the neighbouring band.
	EDGE :: f32(0.035)
	if abs(z - BIOME_ZONE_LO) < EDGE {
		// blend with the band across the border
		oz := BIOME_TABLE[theme].lo if z >= BIOME_ZONE_LO else theme
		qr, qg, qb := biome_pick_cum(oz, roll, c.cum)
		pr = pr / 2 + qr / 2
		pg = pg / 2 + qg / 2
		pb = pb / 2 + qb / 2
	} else if abs(z - BIOME_ZONE_HI) < EDGE {
		oz := BIOME_TABLE[theme].hi if z >= BIOME_ZONE_HI else theme
		qr, qg, qb := biome_pick_cum(oz, roll, c.cum)
		pr = pr / 2 + qr / 2
		pg = pg / 2 + qg / 2
		pb = pb / 2 + qb / 2
	}
	// Snow border blends with the cap across the line.
	if abs(h01 - line) < BIOME_SNOW_EDGE {
		qr, qg, qb := biome_pick_cum(BIOME_TABLE[theme].st if shed else BIOME_TABLE[theme].snow, roll, c.cum)
		pr = pr / 2 + qr / 2
		pg = pg / 2 + qg / 2
		pb = pb / 2 + qb / 2
	}
	// Shoreline override (spec order: after snow, before band/character
	// — total replace, so placement here is equivalent to an early
	// branch with zero reindent). Lowlands at/near the water table read
	// sand. Gated on tier (cliffs drop straight into the water as rock),
	// not flatness: uniform beaches fail a relative flat gate (island
	// probe: zero ring with it).
	if h01 < BIOME_SHORE_MAXH && tier < 2 &&
		biome_shore(c.heights, c.w, c.h, x, y, c.sea, c.shr) {
		pr, pg, pb = biome_pick_cum(BIOME_TABLE[theme].shore, roll, c.cum)
	}
	return
}

// biome_paint_chunk paints rows y0..<y1. Shared stencil/character fields
// are computed once per pixel; the single-theme path shades the primary
// theme exactly as before, while the blend path shades both themes and
// lerps continuously by the altitude-band weight.
biome_paint_chunk :: proc(c: ^Biome_Chunk) {
	for y in c.y0 ..< c.y1 {
		if c.cancel != nil && sync.atomic_load(c.cancel) {
			return
		}
		// Interior rows skip every clamp (ring fully in-bounds);
		// border rows fall back to the clamping stencil. The y test
		// hoists out of the x loop; ~97% of 4033² px go interior.
		y_in := y >= c.tr && y < c.h - c.tr
		for x in 0 ..< c.w {
			h01, slope, gx, gy, lap, tpi: f32
			if y_in && x >= c.tr && x < c.w - c.tr {
				h01, slope, gx, gy, lap, tpi = biome_stencil_interior(c.heights, c.w, x, y, c.tr)
			} else {
				h01, slope, gx, gy, lap, tpi = biome_stencil(c.heights, c.w, c.h, x, y, c.tr)
			}
			tier := biome_slope_tier(slope)
			ch := biome_character(lap, tpi, c.nLap, c.nTpi)
			// Highland dry-shift: the upper base band reads slightly
			// more barren (ramped, never a hard line).
			if h01 > BIOME_HIGHLAND_LO {
				ch -= BIOME_HIGHLAND_DRY * clamp((h01 - BIOME_HIGHLAND_LO) / (BIOME_HIGHLAND_HI - BIOME_HIGHLAND_LO), 0, 1)
				ch = clamp(ch, -1, 1)
			}
			if biome_flat(slope, lap, c.nSl, c.nLap) {
				ch *= 0.25 // flats stay calm
			}
			// Moisture steer (slice 6): wet cells read lusher, dry
			// cells more barren. After the flat calm so wet flats
			// still go marshy; dry flats stay meadows.
			cx := min(x / 2, c.mw - 1)
			cy := min(y / 2, c.mh - 1)
			ch += biome_moist_steer(c.moist[cy*c.mw+cx], c.mMean)
			ch = clamp(ch, -1, 1)
			// Wandering borders: perturb the zone coordinate with
			// low-frequency noise (same field as the patchiness).
			nx := f32(x) / f32(max(c.w, 1))
			ny := f32(y) / f32(max(c.h, 1))
			m := proc_fbm(nx * 6 + 3.1, ny * 6 + 7.7, 3, c.sd)
			z := h01 + (m - 0.5) * 0.24
			// Patch roll: mostly the smooth field (clumps), a dash
			// of per-pixel hash (texture) so bands aren't flat fills.
			j := int(proc_hash2(x * 2 + 5, y * 2 + 13, c.sd) % 100)
			roll := (int(m * 80) + j / 5) % 100
			pr, pg, pb: u8
			if c.blend_on {
				t := biome_blend_weight(h01, c.hmin, c.hmax, c.blend_w)
				if t <= 0 {
					pr, pg, pb = biome_shade(c, x, y, c.b, tier, h01, slope, gx, gy, lap, nx, ny, z, roll, ch)
				} else if t >= 1 {
					pr, pg, pb = biome_shade(c, x, y, c.b2, tier, h01, slope, gx, gy, lap, nx, ny, z, roll, ch)
				} else {
					ar, ag, ab := biome_shade(c, x, y, c.b, tier, h01, slope, gx, gy, lap, nx, ny, z, roll, ch)
					br, bg, bb := biome_shade(c, x, y, c.b2, tier, h01, slope, gx, gy, lap, nx, ny, z, roll, ch)
					pr = u8(f32(ar) * (1 - t) + f32(br) * t + 0.5)
					pg = u8(f32(ag) * (1 - t) + f32(bg) * t + 0.5)
					pb = u8(f32(ab) * (1 - t) + f32(bb) * t + 0.5)
				}
			} else {
				pr, pg, pb = biome_shade(c, x, y, c.b, tier, h01, slope, gx, gy, lap, nx, ny, z, roll, ch)
			}
			o := (y * c.w + x) * 4
			c.out[o] = pr
			c.out[o+1] = pg
			c.out[o+2] = pb
			c.out[o+3] = 255
		}
	}
}

// biome_chunk_thread runs one Biome_Chunk on a worker thread (t.data).
// No allocations, no shared writes: nothing needs cleanup.
biome_chunk_thread :: proc(t: ^thread.Thread) {
	c := (^Biome_Chunk)(t.data)
	biome_paint_chunk(c)
}

// biome_paint fills an RGBA grid (alpha forced opaque) from normalized
// heights with ZONED, coherent colour: altitude bands (shore/base/peak
// companions) with noise-perturbed borders so shores wander like real
// coastlines, low-frequency patchiness INSIDE each band (clumps, not
// confetti), 50/50 blended transition cells at band borders, and hard
// steep-companion cliffs over everything. Deterministic in (heights,
// base, seed): same inputs byte-identical, no RNG state carried.
// cancel (nil = run to completion) is polled per row for the async
// biome worker; an abort leaves `out` partial and the caller must
// discard it, never commit — so cancellation can't alter output.
biome_paint :: proc(heights_in: []f32, w, h: int, base, seed: int, out: []u8, cancel: ^bool = nil, times: ^Paint_Times = nil, height_ref: f32 = 1, blend: Biome_Blend = {}) {
	b := clamp(base, 0, BIOME_COUNT - 1)
	// Make maps are stretched to the full 8-bit range for precision, but
	// every threshold below (snow, zones, highlands, shore, slope tiers)
	// was tuned in native units. Rescale back to that scale first, so the
	// painter's colour decisions are unchanged and only the grid is finer.
	owned: []f32
	defer delete(owned)
	heights := heights_in
	if height_ref > 0 && height_ref != 1 {
		owned = make([]f32, len(heights_in))
		for i in 0 ..< len(heights_in) {
			owned[i] = heights_in[i] * height_ref
		}
		heights = owned
	}
	sd := u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x51EED51EED
	tr := biome_tpi_radius(w, h)
	shr := biome_shore_radius(w, h)
	t0 := time.now()
	nLap, nTpi, nSl, sea := biome_norms(heights, w, h, cancel)
	if times != nil {
		times.norms = time.duration_seconds(time.since(t0))
	}
	if cancel != nil && sync.atomic_load(cancel) {
		return
	}
	t1 := time.now()
	moist, mMean := biome_moisture(heights, w, h, cancel)
	if times != nil {
		times.moisture = time.duration_seconds(time.since(t1))
	}
	if moist == nil {
		return // cancelled: partial out is discarded by the caller
	}
	defer delete(moist)
	mw := max(2, (w + 1) / 2)
	mh := max(2, (h + 1) / 2)
	// Optional two-theme transition: secondary != primary with a positive
	// width activates the altitude-band blend. Height range is relative to
	// the (rescaled) grid, so native maps and Make maps both work.
	b2 := clamp(blend.secondary, 0, BIOME_COUNT - 1)
	blend_w := f32(clamp(blend.width, 0, BIOME_BLEND_MAX)) / f32(BIOME_BLEND_MAX)
	blend_on := blend_w > 0 && b2 != b
	hmin, hmax := f32(0), f32(1)
	if blend_on {
		hmin, hmax = biome_height_range(heights, w, h, cancel)
		if cancel != nil && sync.atomic_load(cancel) {
			return
		}
	}
	// Cumulative pick thresholds, once per paint (Slice-1 perf: the
	// per-pixel accumulation moves out of the loop; mapping identical).
	cum: [BIOME_COUNT][6]int
	for bi in 0 ..< BIOME_COUNT {
		acc := 0
		e := biome_entry_ptr(bi)
		for i in 0 ..< e.n {
			acc += e.w[i]
			cum[bi][i] = acc
		}
	}
	t2 := time.now()
	// Row-chunk threading: one chunk per core, counted at runtime so
	// any machine uses all it has (never fixed to one box). Chunks
	// cover disjoint rows with the same proc, so output is identical
	// at any thread count. A failed spawn paints its chunk inline.
	n := clamp(os.get_processor_core_count(), 1, max(h, 1))
	if n <= 1 {
		c := Biome_Chunk{heights = heights, out = out, moist = moist, cum = &cum, cancel = cancel,
			w = w, h = h, y0 = 0, y1 = h, b = b, sd = sd, tr = tr, shr = shr, mw = mw, mh = mh,
			nLap = nLap, nTpi = nTpi, nSl = nSl, sea = sea, mMean = mMean,
			blend_on = blend_on, b2 = b2, blend_w = blend_w, hmin = hmin, hmax = hmax}
		biome_paint_chunk(&c)
	} else {
		chunks := make([]Biome_Chunk, n)
		defer delete(chunks)
		threads := make([]^thread.Thread, n)
		defer delete(threads)
		for i in 0 ..< n {
			chunks[i] = Biome_Chunk{heights = heights, out = out, moist = moist, cum = &cum, cancel = cancel,
				w = w, h = h, y0 = i * h / n, y1 = (i + 1) * h / n, b = b, sd = sd, tr = tr, shr = shr,
				mw = mw, mh = mh, nLap = nLap, nTpi = nTpi, nSl = nSl, sea = sea, mMean = mMean,
				blend_on = blend_on, b2 = b2, blend_w = blend_w, hmin = hmin, hmax = hmax}
			t := thread.create(biome_chunk_thread)
			if t == nil {
				biome_paint_chunk(&chunks[i]) // spawn failed: inline
				continue
			}
			t.data = &chunks[i]
			threads[i] = t
			thread.start(t)
		}
		for t in threads {
			if t != nil {
				thread.join(t)
				thread.destroy(t)
			}
		}
	}
	if times != nil {
		times.main = time.duration_seconds(time.since(t2))
	}
}

