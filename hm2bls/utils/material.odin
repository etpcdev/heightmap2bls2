package utils

import "core:sync"

// ---------------------------------------------------------------------------
// Material painter: theme-independent colours derived from physical terrain
// rules (Auto-material colour source)
// ---------------------------------------------------------------------------
//
// The zoned biome painter (utils/biome.odin) needs a THEME: its palette comes
// from BIOME_TABLE and the result is art-directed (a savanna is tan, a snow
// field is white). Auto-material instead answers one question only: what is
// the ground MADE OF at this cell? Rock on steep faces, sand at the water
// line, snow on high flats, grass/soil on gentle lowland, loose scree on
// mid slopes, plus valley/ridge character shading between grass, moss and
// soil. The canonical RGBs below are physical material colours, not a theme;
// the pipeline maps them onto whatever colourset is loaded via nearest
// colour (map_colors), so the mode works with ANY palette and no colourmap
// file.
//
// Rule table (first match wins, all inputs from the cell + its neighbours):
//
//   #  condition                                    -> material
//   1  slope >= STEEP (0.22)                        -> rock
//   2  h01 >= SNOWLINE (0.80) and slope < SLOPE     -> snow
//   3  h01 <= sea + SHORE_EPS (0.04)                -> sand
//   4  water within the shore ring, h01 < 0.50 and
//      slope < SLOPE (0.12)                         -> sand
//   5  slope >= SLOPE (0.12)                        -> scree
//   6  h01 < GRASS_TOP (0.45):
//        character > +CHAR (0.10, concave valley)   -> moss
//        character < -CHAR (0.10, convex ridge)     -> soil
//        otherwise                                  -> grass
//   7  otherwise (gentle highland below snowline)   -> soil
//
// Definitions:
//  * h01 is the cell height normalised over the map's OWN min..max, so the
//    rules read relief (a 10-plate garden and a 300-plate range both reach
//    their own peaks) and need no absolute altitude. A flat map reads h01 = 0
//    everywhere: grass, or scree/rock by slope alone.
//  * slope is the Horn gradient magnitude on that normalised grid (relative
//    units per pixel), shared with the biome painter, so its thresholds are
//    directly comparable.
//  * sea is the map's 5th height percentile (same percentile prepass as the
//    biome painter), i.e. "the low ground that reads as water".
//  * character is the biome painter's normalised curvature/TPI blend
//    (biome_character), reused unchanged: positive = valley/concave,
//    negative = ridge/convex.
//
// Determinism: fixed row-major order, pure arithmetic, NO random numbers and
// NO seed. Same heights + same size -> byte-identical output, at any thread
// state (the paint is single-threaded and cancel-polled per row). A cancel
// leaves `out` partial and the caller must discard it, exactly like the
// biome painter's contract.

Material :: enum {
	Grass,
	Moss,
	Soil,
	Sand,
	Scree,
	Rock,
	Snow,
}

MATERIAL_COUNT :: 7

MATERIAL_NAME := [MATERIAL_COUNT]string {
	"grass",
	"moss",
	"soil",
	"sand",
	"scree",
	"rock",
	"snow",
}

// Canonical material colours (sRGB). These are not a palette to install:
// generate maps each one to the nearest colour in the loaded colourset
// (cache in map_colors), which is what makes the mode palette-independent.
// Values are chosen far apart in RGBA so ordinary coloursets resolve them to
// distinct slots.
MATERIAL_RGB := [MATERIAL_COUNT][3]u8 {
	{ 99, 138, 74}, // grass: lowland green
	{ 74, 110, 62}, // moss: shaded, lush valley green
	{124, 96, 67}, // soil: bare earth / dry ridge
	{219, 202, 155}, // sand: shore and waterbed
	{150, 145, 137}, // scree: loose rock on mid slopes
	{112, 109, 104}, // rock: bare cliff face
	{240, 243, 247}, // snow: high, gentle caps
}

// Thresholds. Slope tiers and the character normalisation are shared with the
// biome painter (BIOME_SLOPE_MOD / BIOME_SLOPE_STEEP / biome_character) so the
// two painters agree on what counts as steep.
MATERIAL_SLOPE      :: BIOME_SLOPE_MOD // gentle upper bound (0.12)
MATERIAL_STEEP      :: BIOME_SLOPE_STEEP // rock from here (0.22)
MATERIAL_SNOWLINE   :: f32(0.80) // high flats above this go snow
MATERIAL_SHORE_EPS  :: f32(0.04) // at/below sea + eps reads sand
MATERIAL_SHORE_MAXH :: f32(0.50) // no shore sand above mid altitude
MATERIAL_GRASS_TOP  :: f32(0.45) // grass band top; above is soil
MATERIAL_CHAR       :: f32(0.1) // |character| that flips grass -> moss/soil

// material_classify is the pure rule table: one cell's material from its
// precomputed terrain scalars. `near_water` is the shore-ring test (rule 4);
// rules 1-3 need no neighbourhood grid. Inputs are described in the file
// header; this proc is the single place the rules live (the grid pass and the
// headless proof both call it).
material_classify :: proc(
	h01, slope, lap, tpi, sea: f32,
	nLap, nTpi: f32,
	near_water: bool,
) -> Material {
	// 1. Steep faces are bare rock at any altitude.
	if slope >= MATERIAL_STEEP {
		return .Rock
	}
	// 2. High, gentle ground is snow (steep high ground already went rock).
	if h01 >= MATERIAL_SNOWLINE && slope < MATERIAL_SLOPE {
		return .Snow
	}
	// 3. At/below the water table: sand (waterbed and beach floor).
	if h01 <= sea + MATERIAL_SHORE_EPS {
		return .Sand
	}
	// 4. Coast ring: flat low ground next to water is beach.
	if near_water && h01 < MATERIAL_SHORE_MAXH && slope < MATERIAL_SLOPE {
		return .Sand
	}
	// 5. Mid slopes are loose scree between the lowland and the cliffs.
	if slope >= MATERIAL_SLOPE {
		return .Scree
	}
	// 6. Gentle lowland: grass, shaded moss in valleys, bare soil on ridges.
	if h01 < MATERIAL_GRASS_TOP {
		ch := biome_character(lap, tpi, nLap, nTpi)
		if ch > MATERIAL_CHAR {
			return .Moss
		}
		if ch < -MATERIAL_CHAR {
			return .Soil
		}
		return .Grass
	}
	// 7. Gentle highland below the snowline: bare soil.
	return .Soil
}

// material_grid fills one Material per cell (w*h). The single rule path: the
// RGBA painter below and the headless proof both call this instead of
// re-deriving the rules. Output is only meaningful after a non-cancelled run.
material_grid :: proc(heights: []f32, w, h: int, out: []Material, cancel: ^bool = nil) {
	if w <= 0 || h <= 0 || len(out) < w * h || len(heights) < w * h {
		return
	}
	// Normalise the map's own height range to 0..1 once: every rule works in
	// relative relief (see header). A flat map leaves rel at 0 (make zeroes).
	rel := make([]f32, w * h)
	defer delete(rel)
	mn, mx := heights[0], heights[0]
	for i in 0 ..< w * h {
		v := heights[i]
		if v < mn {
			mn = v
		}
		if v > mx {
			mx = v
		}
	}
	if span := mx - mn; span > BIOME_NORM_EPS {
		for i in 0 ..< w * h {
			rel[i] = (heights[i] - mn) / span
		}
	}
	if cancel != nil && sync.atomic_load(cancel) {
		return
	}
	// Shared prepass: mean |laplacian| / |TPI| / slope normalisers + the sea
	// percentile, computed on the relative grid.
	nLap, nTpi, _, sea := biome_norms(rel, w, h, cancel)
	if cancel != nil && sync.atomic_load(cancel) {
		return
	}
	tr := biome_tpi_radius(w, h)
	shr := biome_shore_radius(w, h)
	for y in 0 ..< h {
		if cancel != nil && sync.atomic_load(cancel) {
			return
		}
		// Interior rows skip every clamp (ring fully in-bounds), the same
		// fast/safe split the biome painter uses.
		y_in := y >= tr && y < h - tr
		for x in 0 ..< w {
			h01, slope, lap, tpi: f32
			if y_in && x >= tr && x < w - tr {
				h01, slope, _, _, lap, tpi = biome_stencil_interior(rel, w, x, y, tr)
			} else {
				h01, slope, _, _, lap, tpi = biome_stencil(rel, w, h, x, y, tr)
			}
			near := biome_shore(rel, w, h, x, y, sea, shr)
			out[y*w+x] = material_classify(h01, slope, lap, tpi, sea, nLap, nTpi, near)
		}
	}
}

// material_paint writes the canonical material colours as RGBA (alpha 255),
// the colour-grid shape the pipeline maps onto a colourset. Determinism and
// the cancel contract are the grid pass's (see header).
material_paint :: proc(heights: []f32, w, h: int, out: []u8, cancel: ^bool = nil) {
	if w <= 0 || h <= 0 || len(out) < w * h * 4 {
		return
	}
	mats := make([]Material, w * h)
	defer delete(mats)
	material_grid(heights, w, h, mats, cancel)
	if cancel != nil && sync.atomic_load(cancel) {
		return
	}
	for m, i in mats {
		rgb := MATERIAL_RGB[int(m)]
		o := i * 4
		out[o] = rgb[0]
		out[o + 1] = rgb[1]
		out[o + 2] = rgb[2]
		out[o + 3] = 255
	}
}
