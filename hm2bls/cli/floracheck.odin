package main

import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:strings"
import hm "../utils"
import a2b "../asset2bls"

// floracheck: the habitat acceptance sweep. Runs the real flora post-process
// over a generated map for every biome id (0..37) and proves the placement
// rules that keep biome/terrain nonsense out of saves:
//
//   1. no tree-class asset anchors on the waterbed or the shore sand ring
//      (the original complaint: trees standing in the lake);
//   2. land forests survive unchanged: with the rules disabled the same seed
//      places the same land trees, so gated land counts must equal ungated
//      ones exactly (this also proves the gate never shifts the RNG stream);
//   3. no cactus in frost biomes, no living conifer in hot/dry biomes;
//   4. reruns are identical (same seed -> same brick lines) and the live
//      preview estimate equals the save's flora brick count on the same
//      height grid (exact while the map fits the whole-map scatter);
//   5. no flora brick dips below the terrain surface (surface_violations 0).
//
// The biome sets below are the acceptance spec, written out here instead of
// read from the habitat table, so the sweep checks the rules rather than
// restating them.

FLORA_SWEEP_SIZE :: 160
FLORA_SWEEP_SEED :: 1234

// Frost biomes: a cactus here would be nonsense.
FLORA_COLD := bit_set[a2b.Biome]{.Tundra, .Snowfield, .Ice_Planet, .Crevasse_Glacier}
// Hot, dry biomes: no living needle tree here (fire themes keep dead snags,
// which is why the habitat rule is deny-alive, and the sweep mirrors that).
FLORA_DRY := bit_set[a2b.Biome]{.Dunes, .Canyon, .Glass_Desert, .Alien_Desert, .Mars}

// Land tree floors: a second, seed-robust guard that woodland biomes still
// grow trees at all (the exact before/after equality above is the primary
// "forests intact" proof, since it fails if the gate ever removes a land
// tree). Only biomes that reliably carry trees on the sweep map get a floor;
// sparse ones (Snowfield, Moor, Storm world) measure 0-3 depending on seed
// and would make the gate flaky. 0 = no floor.
FLORA_LAND_FLOOR := #partial [a2b.Biome]int {
	.Grasslands = 1,
	.Meadow     = 1,
	.Temperate  = 1,
	.Pine       = 2,
	.Jungle     = 2,
	.Savanna    = 1,
	.Riverbank  = 1,
	.Burned     = 2,
}

// Whole-sweep land tree floor (sum over every biome): a last-resort guard
// against a change that quietly empties every biome's large layer. Measured
// 45-48 on the default sweep map (seeds 99 / 1234 both measure in that band).
FLORA_LAND_TOTAL_FLOOR :: 20

TREE_CLASSES :: bit_set[hm.Flora_Class]{.Tree_Conifer, .Tree_Broadleaf, .Tree_Wet, .Tree_Dry, .Tree_Palm, .Tree_Alien}

// Coral_Atoll's coral assets (Tentacle_Plant coral, Jungle_Plant fan coral):
// underwater-only, so no placement may sit above the water level.
CORAL_KINDS :: bit_set[a2b.Asset_Kind]{.Tentacle_Plant, .Jungle_Plant}

Flora_Sweep_Row :: struct {
	bricks:       int, // gated brick lines (what a save gets)
	est:          int, // live-preview estimate
	trees_land:   int,
	trees_shore:  int,
	trees_water:  int,
	before_placements: int, // rules disabled: total assets placed
	before_land:  int, // rules disabled: same seed, no gate
	before_shore: int,
	before_water: int,
	cacti:        int,
	conifers:     int,
	coral:        int, // Coral_Atoll coral placements total
	coral_above:  int, // ... of which anchored above the water level
	violations:   int,
	deterministic: bool,
	est_ok:       bool,
}

biome_name :: proc(b: a2b.Biome) -> string {
	return hm.BIOME_TABLE[int(b)].name
}

is_tree_class :: proc(c: hm.Flora_Class) -> bool {
	return c in TREE_CLASSES
}

tree_terrain_counts :: proc(placements: []hm.Flora_Placement, land, shore, water: ^int) {
	for p in placements {
		if !is_tree_class(p.class) {
			continue
		}
		switch p.terrain {
		case .Land:
			land^ += 1
		case .Shore:
			shore^ += 1
		case .Waterbed:
			water^ += 1
		}
	}
}

// sweep_heights reproduces the Make tab's terrain (same seed, recipe,
// erosion and finalize as `hm2bls-cli make`), so the sweep runs on maps a
// user actually generates.
sweep_heights :: proc(biome, size, seed, max_z: int) -> []int {
	recipe := hm.PROC_RECIPES[clamp(biome, 0, hm.BIOME_COUNT - 1)]
	hs := hm.procgen_heights2(size, seed, recipe, 4, 1, 0)
	defer delete(hs)
	hm.proc_erode_droplets(hs, size, size, 12 * 2000, u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x12345)
	hm.proc_erode(hs, size, size, 5)
	// The sweep needs the height grid only (flora is placed on it, no paint),
	// so the stretch reference the painter would use is dropped.
	_ = hm.procgen_stretch_peak(hs)
	img := hm.ImageRGBA {
		width       = size,
		height      = size,
		pixel_bytes = 4,
		rgba        = make([]u8, size * size * 4),
		h16         = make([]u16, size * size),
	}
	defer delete(img.rgba)
	defer delete(img.h16)
	for v, i in hs {
		g := u8(clamp(int(v * 255 + 0.5), 0, 255))
		img.rgba[i*4+0] = g
		img.rgba[i*4+1] = g
		img.rgba[i*4+2] = g
		img.rgba[i*4+3] = 255
		img.h16[i] = u16(clamp(v * 65535.0 + 0.5, 0, 65535))
	}
	hf, ok := hm.heights_f32_from_image(img, context.temp_allocator)
	if !ok {
		return nil
	}
	for v, i in hf {
		hf[i] = v * 255.0
	}
	hm.finalize_heights_f32(hf, max_z, 1, false, .Default, 8)
	out := make([]int, size * size)
	for v, i in hf {
		out[i] = int(math.round(f64(v)))
	}
	return out
}

// sweep_biome runs the real emit path twice (determinism) plus one run with
// the habitat rules disabled (the "before" tree distribution), and tallies
// the report row.
sweep_biome :: proc(
	heights: []int,
	size: int,
	cs: ^hm.Colorset,
	biome: a2b.Biome,
	all_allow: ^[hm.Flora_Class]hm.Flora_Context,
	no_denies: ^[a2b.Biome]hm.Biome_Habitat,
	water_level: int,
	row: ^Flora_Sweep_Row,
) {
	ctx := hm.Flora_Ctx {
		heights = heights,
		w       = size,
		h       = size,
		shape_x = 1, // default preset: one cell = one stud column
		shape_z = 15, // 1x1x5 top brick
		cs      = cs,
		bl_id   = 999999,
		biome   = int(biome),
		seed        = hm.FLORA_SEED_GEN,
		density     = 1,
		water_level = water_level,
	}
	bb1 := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&bb1)
	placements: [dynamic]hm.Flora_Placement
	defer delete(placements)
	c1 := ctx
	c1.placements = &placements
	c1.surface_violations = &row.violations
	row.bricks = hm.flora_emit(&bb1, c1)

	bb2 := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&bb2)
	hm.flora_emit(&bb2, ctx)
	row.deterministic = strings.to_string(bb1) == strings.to_string(bb2)

	tree_terrain_counts(placements[:], &row.trees_land, &row.trees_shore, &row.trees_water)
	for p in placements {
		if p.class == .Cactus {
			row.cacti += 1
		}
		if p.class == .Tree_Conifer {
			row.conifers += 1
		}
		if biome == .Coral_Atoll && p.kind in CORAL_KINDS {
			row.coral += 1
			if p.terrain != .Waterbed {
				row.coral_above += 1
			}
		}
	}

	// "before": the same scatter with the habitat rules disabled.
	fs: hm.Flora_Scatter
	hm.flora_scatter_begin(&fs, ctx)
	defer hm.flora_scatter_end(&fs)
	fs.habitat.classes = all_allow
	fs.habitat.biomes = no_denies
	before: [dynamic]hm.Flora_Placement
	defer delete(before)
	fs.c.placements = &before
	occ: a2b.Occupancy
	a2b.occupancy_init(&occ)
	defer a2b.occupancy_destroy(&occ)
	save: a2b.Save
	a2b.save_init(&save, fs.acs)
	defer a2b.save_destroy(&save)
	hi := i32(size)
	hm.flora_scatter(&fs, &save, &occ, biome, {0, 0}, {hi, hi}, hm.FLORA_SEED_GEN, 1)
	row.before_placements = len(before)
	tree_terrain_counts(before[:], &row.before_land, &row.before_shore, &row.before_water)

	fe := hm.flora_estimate(
		heights, size, size, .Default, 8,
		cs, 999999, false,
		int(biome), hm.FLORA_SEED_GEN, 1,
		nil, water_level,
	)
	row.est = fe.bricks
	row.est_ok = fe.bricks == row.bricks
}

run_floracheck :: proc(o: Gen_Opts) -> int {
	size := clamp(o.proc_size, 32, 512)
	seed := o.proc_seed
	max_z := o.max_z > 0 ? o.max_z : 300
	cs_path := o.cs_path
	if cs_path == "" {
		base := cli_base_dir(context.temp_allocator)
		cs_path, _ = filepath.join({base, "hm2bls", "resources", "colorset_default.txt"}, context.temp_allocator)
	}
	cs, cs_ok := hm.load_colorset(cs_path)
	if !cs_ok {
		fmt.printf("error: cannot load colorset: %s\n", cs_path)
		return 1
	}
	defer hm.colorset_destroy(&cs)

	all_allow: [hm.Flora_Class]hm.Flora_Context
	for &c in all_allow {
		c = {waterbed = 1, shore = 1, land = 1}
	}
	no_denies: [a2b.Biome]hm.Biome_Habitat

	exact_estimate := size <= hm.FLORA_EST_WHOLE
	fmt.printf(
		"floracheck: %d biomes, %dx%d map, seed %d, max_z %d, estimate %s\n",
		hm.BIOME_COUNT,
		size,
		size,
		seed,
		max_z,
		exact_estimate ? "exact (whole-map scatter)" : "area-extrapolated (sampled)",
	)
	fmt.printf(
		"%-16s %7s %7s %6s %6s %6s %5s %4s %4s %4s %5s %6s %4s\n",
		"biome", "bricks", "est", "landT", "shorT", "watT", "bTotal", "bLand", "bShor", "bWat", "cac/pine", "coral", "ok",
	)

	fail := 0
	land_total := 0
	before_total := 0
	water_total := 0
	coral_total := 0
	coral_above_total := 0
	wl := hm.water_level_encode(o.water_auto, o.water_pct)
	for bi in 0 ..< hm.BIOME_COUNT {
		heights := sweep_heights(bi, size, seed, max_z)
		if heights == nil {
			fmt.printf("FAIL: biome %d: height generation failed\n", bi)
			fail += 1
			continue
		}
		row: Flora_Sweep_Row
		sweep_biome(heights, size, &cs, a2b.Biome(bi), &all_allow, &no_denies, wl, &row)
		coral_total += row.coral
		coral_above_total += row.coral_above
		land_total += row.trees_land
		before_total += row.before_land
		water_total += row.before_water + row.before_shore
		if !exact_estimate {
			row.est_ok = true // sampled path is a prediction, not an exact count
		}
		// Land-tree floors are calibrated on the default sweep map; scale
		// them by area so a deliberately smaller --size does not fail on
		// sparse biomes (a 128^2 Meadow is simply below one expected tree).
		floor := FLORA_LAND_FLOOR[a2b.Biome(bi)]
		if size < FLORA_SWEEP_SIZE {
			floor = floor * size * size / (FLORA_SWEEP_SIZE * FLORA_SWEEP_SIZE)
		}
		ok := row.deterministic &&
			row.est_ok &&
			row.violations == 0 &&
			row.trees_water == 0 &&
			row.trees_shore == 0 &&
			row.before_land == row.trees_land &&
			row.trees_land >= floor
		if a2b.Biome(bi) in FLORA_COLD && row.cacti > 0 {
			ok = false
		}
		if a2b.Biome(bi) in FLORA_DRY && row.conifers > 0 {
			ok = false
		}
		if a2b.Biome(bi) == .Coral_Atoll && row.coral_above > 0 {
			ok = false
		}
		fmt.printf(
			"%-16s %7d %7d %6d %6d %6d %5d %4d %4d %4d %5s %6s %4s\n",
			biome_name(a2b.Biome(bi)),
			row.bricks,
			row.est,
			row.trees_land,
			row.trees_shore,
			row.trees_water,
			row.before_placements,
			row.before_land,
			row.before_shore,
			row.before_water,
			fmt.tprintf("%d/%d", row.cacti, row.conifers),
			fmt.tprintf("%d/%d", row.coral, row.coral_above),
			ok ? "ok" : "FAIL",
		)
		if !ok {
			fail += 1
			n := biome_name(a2b.Biome(bi))
			if !row.deterministic {
				fmt.printf("  FAIL %s: reruns differ (nondeterministic)\n", n)
			}
			if !row.est_ok {
				fmt.printf("  FAIL %s: estimate %d != save %d\n", n, row.est, row.bricks)
			}
			if row.violations > 0 {
				fmt.printf("  FAIL %s: %d surface violations\n", n, row.violations)
			}
			if row.trees_water > 0 {
				fmt.printf("  FAIL %s: %d trees on the waterbed\n", n, row.trees_water)
			}
			if row.trees_shore > 0 {
				fmt.printf("  FAIL %s: %d trees on shore sand\n", n, row.trees_shore)
			}
			if row.before_land != row.trees_land {
				fmt.printf("  FAIL %s: land trees %d != ungated %d\n", n, row.trees_land, row.before_land)
			}
			if row.trees_land < floor {
				fmt.printf("  FAIL %s: %d land trees below floor %d\n", n, row.trees_land, floor)
			}
			if a2b.Biome(bi) in FLORA_COLD && row.cacti > 0 {
				fmt.printf("  FAIL %s: %d cacti in a frost biome\n", n, row.cacti)
			}
			if a2b.Biome(bi) in FLORA_DRY && row.conifers > 0 {
				fmt.printf("  FAIL %s: %d living conifers in a dry biome\n", n, row.conifers)
			}
			if a2b.Biome(bi) == .Coral_Atoll && row.coral_above > 0 {
				fmt.printf("  FAIL %s: %d coral assets above the water level\n", n, row.coral_above)
			}
		}
		delete(heights)
	}
	fmt.printf(
		"\nland trees: %d gated / %d ungated (%d water+shore trees removed by the rules)\n",
		land_total,
		before_total,
		water_total,
	)
	if land_total < FLORA_LAND_TOTAL_FLOOR {
		fmt.printf("FAIL: %d land trees across the sweep, floor %d\n", land_total, FLORA_LAND_TOTAL_FLOOR)
		fail += 1
	}
	fmt.printf("coral: %d below water / %d above water\n", coral_total, coral_above_total)
	if fail > 0 {
		fmt.printf("floracheck: %d biome(s) FAILED\n", fail)
		return 1
	}
	fmt.println(
		"floracheck: all biomes ok (zero waterbed/shore trees, zero coral above water, land trees unchanged, biome rules held, deterministic, estimate == save, no surface violations)",
	)
	return 0
}

