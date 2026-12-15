package utils

import "core:slice"
import a2b "../asset2bls"

// Habitat rules for the flora post-process.
//
// The scatter itself (asset2bls) is biome-blind: a biome's layer lists say
// WHAT grows there, never WHERE on the terrain a sample may land. That let
// nonsense through — the clearest case being a tree anchored on the low shore
// band the biome painter colours as sand (or on the waterbed itself), which
// read as a tree growing out of the water.
//
// This file adds the missing half, as data:
//
//   1. FLORA_CLASS: every asset kind -> a habitat class (a spruce is a
//      conifer, a saguaro a cactus, reeds ground cover, ...).
//   2. FLORA_CONTEXT: per class, the local terrain contexts it may anchor in
//      (waterbed / shore / land) with an optional density scale per context
//      (0 = denied). This is the rule that keeps trees out of the water.
//   3. FLORA_BIOME: per biome id (same 0..37 ids as a2b.Biome), the classes
//      that biome refuses outright, the ones it refuses only while the rolled
//      asset reads alive (a charred snag survives in a lava field, a living
//      snow pine does not survive in a desert), and the marsh/reef classes it
//      lets stand in its own shallow water.
//
// Everything is a pure function of (biome, class, rolled attributes, anchor
// cell, height grid): deterministic, no RNG of its own, and it never shifts
// the scatter's RNG stream (the gate runs after a sample's last draw), so the
// same seed keeps the same placements apart from the gated-out ones.

// Local terrain context under an anchor cell. Derived from the height grid
// alone (the flora path has no colour grid): the biome painter paints the
// lowest 5% of heights (BIOME_SEA_PCTL) and the damp band just above it
// (BIOME_SHORE_EPS) with the biome's shore companion — sand on coastal
// themes. Classifying by height therefore lines these gates up with the
// shore band the map actually shows; the one approximation is that a theme
// whose shore companion is not sand (swamp, marsh) still gets the same band,
// which its FLORA_BIOME `allow_water` rules then relax.
Flora_Terrain :: enum u8 {
	Land, // above the shore band, or low ground far from any water
	Shore, // dry low band within reach of the water table
	Waterbed, // below the water table (submerged)
}

// Water table of a height grid, in the grid's own height units.
Flora_Water :: struct {
	sea:   int, // cells at or below this are the waterbed
	band:  int, // cells up to sea + band are candidates for shore
	reach: int, // cells: shore needs a waterbed cell within this distance
	valid: bool, // false = no water concept (flat or empty grid)
}

// Water table constants. The sea percentile mirrors the biome painter's
// (BIOME_SEA_PCTL); the band is BIOME_SHORE_EPS (2% of the height range as
// plates) and the reach mirrors BIOME_SHORE_DIV's ring radius, so the gates
// cover the same coast the painter sand-rings.
FLORA_SEA_PCTL :: f32(0.05)
FLORA_SHORE_DIV :: 50 // band = height range / DIV (= 2%)
FLORA_SHORE_BAND_MIN :: 1
FLORA_SHORE_BAND_MAX :: 12
FLORA_SHORE_REACH_DIV :: 256 // reach = min(w, h) / DIV ...
FLORA_SHORE_REACH_MIN :: 4
FLORA_SHORE_REACH_MAX :: 16

// flora_water derives the water table from a height grid. Two cases:
//
//   * The 5% percentile lands on the map's own lowest value (a flat lake or
//     ocean floor covering >= 5% of the cells): the whole floor is the
//     waterbed, i.e. the water table sits at that value (inclusive).
//   * Otherwise the percentile lands on a plateau above the minimum (a plain
//     with pits): only cells strictly below the table are submerged, so the
//     plain stays land and just its pit lakes are water. Without this split a
//     low-relief map (swamp, marsh) turned every cell into waterbed and lost
//     all flora.
//
// A perfectly flat grid has no water concept at all (all land).
flora_water :: proc(heights: []int, w, h: int) -> Flora_Water {
	if w <= 0 || h <= 0 || len(heights) != w * h {
		return {}
	}
	mn, mx := heights[0], heights[0]
	for v in heights {
		mn = min(mn, v)
		mx = max(mx, v)
	}
	span := mx - mn
	if span <= 0 {
		return {}
	}
	// Percentile via a sorted copy: an O(span) histogram over the raw height
	// span blew up (and panicked on allocation failure) when Max height was
	// set absurdly high with flora enabled (fuzz harness, 2026-12-14).
	// sorted[want-1] is exactly the value the ascending histogram picked.
	sorted := make([]int, len(heights), context.temp_allocator)
	copy(sorted, heights)
	slice.sort(sorted)
	want := max(1, int(f32(len(heights)) * FLORA_SEA_PCTL))
	pctl := sorted[clamp(want, 1, len(sorted)) - 1]
	// Flat floor at the map minimum: table on it. Plateau above it: table
	// just under the plateau (strictly-below cells only).
	sea := pctl == mn ? pctl : pctl - 1
	return flora_water_at(heights, w, h, sea, span)
}

// flora_water_at wraps a resolved sea plate into a Flora_Water with the
// shared shore band/reach (span = max-min in plates).
flora_water_at :: proc(heights: []int, w, h, sea, span: int) -> Flora_Water {
	return Flora_Water {
		sea = sea,
		band = clamp(span / FLORA_SHORE_DIV, FLORA_SHORE_BAND_MIN, FLORA_SHORE_BAND_MAX),
		reach = clamp(min(w, h) / FLORA_SHORE_REACH_DIV, FLORA_SHORE_REACH_MIN, FLORA_SHORE_REACH_MAX),
		valid = true,
	}
}

// flora_water_for resolves the versioned Water level setting against a height
// grid: Auto (0) keeps the legacy 5% percentile/plateau rule exactly; an
// explicit percent uses that percent of the grid's height range. Shared by
// the ecosystem gate, the live estimate and the pipeline so all agree.
flora_water_for :: proc(heights: []int, w, h, water_level: int) -> Flora_Water {
	ws := water_level_decode(water_level)
	if ws.auto {
		return flora_water(heights, w, h)
	}
	if w <= 0 || h <= 0 || len(heights) != w * h {
		return {}
	}
	mn, mx := heights[0], heights[0]
	for v in heights {
		mn = min(mn, v)
		mx = max(mx, v)
	}
	span := mx - mn
	if span <= 0 {
		return {}
	}
	sea, ok := water_pct_plate(heights, ws.pct)
	if !ok {
		return {}
	}
	return flora_water_at(heights, w, h, sea, span)
}

// flora_cell_terrain classifies one grid cell against the water table. Shore
// needs water within `reach` cells (Chebyshev, like the painter's ring), so
// a low plateau far from any water bed reads land.
flora_cell_terrain :: proc(water: Flora_Water, heights: []int, w, h, cx, cy: int) -> Flora_Terrain {
	if !water.valid || cx < 0 || cy < 0 || cx >= w || cy >= h {
		return .Land
	}
	h0 := heights[cy*w+cx]
	if h0 <= water.sea {
		return .Waterbed
	}
	if h0 > water.sea + water.band {
		return .Land
	}
	for dy in -water.reach ..= water.reach {
		ny := cy + dy
		if ny < 0 || ny >= h {
			continue
		}
		for dx in -water.reach ..= water.reach {
			nx := cx + dx
			if nx < 0 || nx >= w {
				continue
			}
			if heights[ny*w+nx] <= water.sea {
				return .Shore
			}
		}
	}
	return .Land
}

// ---------------------------------------------------------------------------
// 1. Asset kind -> habitat class

Flora_Class :: enum u8 {
	Tree_Conifer, // spruce and other needle trees
	Tree_Broadleaf, // oak / birch / maple / cherry / jungle canopy
	Tree_Wet, // willow
	Tree_Dry, // acacia / baobab (dry country, often standing dead)
	Tree_Palm,
	Tree_Alien,
	Cactus,
	Shrub, // bushes and dead brush
	Ground_Cover, // grass, ferns, reeds, flowers, undergrowth
	Fungus, // mushrooms, giant mushrooms, spore pods
	Rock, // boulders, clusters, spires, columns, pebbles, shards
	Ice, // ice spikes, snow drifts
	Crystal,
	Deadwood, // logs and stumps
	Landmark, // standing stones, graves, cairns, mounds, craters
}

// flora_class_is_tree reports the six dry-land tree classes (never allowed
// at/below water, even by a biome allow_water rule).
flora_class_is_tree :: proc(c: Flora_Class) -> bool {
	#partial switch c {
	case .Tree_Conifer, .Tree_Broadleaf, .Tree_Wet, .Tree_Dry, .Tree_Palm, .Tree_Alien:
		return true
	}
	return false
}

// One class per asset kind. The table is exhaustive so a new asset2bls kind
// fails the build here instead of silently escaping the habitat rules.
FLORA_CLASS := [a2b.Asset_Kind]Flora_Class {
	.Oak             = .Tree_Broadleaf,
	.Birch           = .Tree_Broadleaf,
	.Willow          = .Tree_Wet,
	.Acacia          = .Tree_Dry,
	.Spruce          = .Tree_Conifer,
	.Palm            = .Tree_Palm,
	.Cherry          = .Tree_Broadleaf,
	.Maple           = .Tree_Broadleaf,
	.Boulder         = .Rock,
	.Rock_Cluster    = .Rock,
	.Rock_Spire      = .Rock,
	.Bush            = .Shrub,
	.Berry_Bush      = .Shrub,
	.Flowering_Bush  = .Shrub,
	.Fern            = .Ground_Cover,
	.Grass_Tuft      = .Ground_Cover,
	.Reeds           = .Ground_Cover,
	.Tulip           = .Ground_Cover,
	.Daisy           = .Ground_Cover,
	.Sunflower       = .Ground_Cover,
	.Lupine          = .Ground_Cover,
	.Flower_Patch    = .Ground_Cover,
	.Mushrooms       = .Fungus,
	.Giant_Mushroom  = .Fungus,
	.Saguaro         = .Cactus,
	.Barrel_Cactus   = .Cactus,
	.Prickly_Pear    = .Cactus,
	.Log             = .Deadwood,
	.Stump           = .Deadwood,
	.Jungle_Tree     = .Tree_Broadleaf,
	.Baobab          = .Tree_Dry,
	.Alien_Tree      = .Tree_Alien,
	.Dead_Shrub      = .Shrub,
	.Termite_Mound   = .Landmark,
	.Basalt_Columns  = .Rock,
	.Crystal_Cluster = .Crystal,
	.Standing_Stones = .Landmark,
	.Grave           = .Landmark,
	.Jungle_Plant    = .Ground_Cover,
	.Tentacle_Plant  = .Ground_Cover,
	.Lava_Rock       = .Rock,
	.Pebbles         = .Rock,
	.Ice_Spikes      = .Ice,
	.Snow_Drift      = .Ice,
	.Cairn           = .Landmark,
	.Obsidian_Shards = .Rock,
	.Impact_Crater   = .Landmark,
	.Spore_Pods      = .Fungus,
}

// ---------------------------------------------------------------------------
// 2. Class -> allowed terrain contexts

// Density scale per context: 0 denies the class there, 1 places it at the
// biome's normal density, values between thin it (e.g. cacti on a shore).
Flora_Context :: struct {
	waterbed: f32,
	shore: f32,
	land: f32,
}

NO_WATER :: Flora_Context{waterbed = 0, shore = 0, land = 1}

// Trees are dry-land plants: not in the lake, not on the wet sand ring.
// Palms included — a palm on the dry beach still has the whole land side of
// the biome, and a palm standing in the water was the original complaint.
FLORA_CONTEXT := [Flora_Class]Flora_Context {
	.Tree_Conifer   = NO_WATER,
	.Tree_Broadleaf = NO_WATER,
	.Tree_Wet       = NO_WATER, // willows want damp ground, not open water
	.Tree_Dry       = NO_WATER,
	.Tree_Palm      = NO_WATER,
	.Tree_Alien     = NO_WATER,
	// Succulents tolerate dry sand but not standing water.
	.Cactus       = {waterbed = 0, shore = 0.4, land = 1},
	.Shrub        = {waterbed = 0, shore = 0.6, land = 1},
	.Ground_Cover = {waterbed = 0, shore = 0.8, land = 1},
	.Fungus       = {waterbed = 0, shore = 0.5, land = 1},
	// Stone belongs in the water as much as on land (stream boulders).
	.Rock      = {waterbed = 0.5, shore = 0.8, land = 1},
	.Ice       = {waterbed = 0, shore = 0.8, land = 1},
	.Crystal   = {waterbed = 0.5, shore = 0.8, land = 1},
	.Deadwood  = {waterbed = 0.6, shore = 1, land = 1}, // driftwood
	.Landmark  = {waterbed = 0, shore = 0.5, land = 1},
}

// ---------------------------------------------------------------------------
// 3. Biome -> refused classes

// Per biome: classes it never grows (`deny`), classes it grows only once the
// rolled asset reads dead/burned (`deny_alive`), and marsh/reef classes it
// lets stand in shallow water (`allow_water`) — a reed bed or a coral fan in
// the lagoon is right where trees are not. `allow_water` only lifts the
// global waterbed denial; it never allows a tree class there.
Biome_Habitat :: struct {
	deny:        bit_set[Flora_Class],
	deny_alive:  bit_set[Flora_Class],
	allow_water: bit_set[Flora_Class],
	// Asset kinds that are underwater-only in this biome (e.g. reef coral
	// and fan coral in Coral_Atoll): denied above water (shore/land) and
	// allowed only on the waterbed. Kind-based because the same generator
	// (Tentacle_Plant / Jungle_Plant) is a normal land plant in other biomes.
	underwater_only: bit_set[a2b.Asset_Kind],
}

// Density scale for a class the biome allows on the waterbed: full, because
// the flooded flat is that biome's own habitat (reed beds, poison pools,
// lagoon corals), not an accident to thin out.
FLORA_WATER_DENSITY :: f32(1)

// flora_attrs_alive: the rolled attributes read as a living plant (the same
// line the generators use to drop foliage: DEAD_VIGOR, and 0.6 = charred).
flora_attrs_alive :: proc(at: a2b.Attributes) -> bool {
	return at.vigor >= a2b.DEAD_VIGOR && at.burn < 0.6
}

FLORA_BIOME := #partial [a2b.Biome]Biome_Habitat {
	// cold: no cactus survives frost
	.Tundra           = {deny = {.Cactus}},
	.Snowfield        = {deny = {.Cactus}},
	.Ice_Planet       = {deny = {.Cactus}},
	.Crevasse_Glacier = {deny = {.Cactus}},
	.Moor             = {deny = {.Cactus}},
	.Storm_World      = {deny = {.Cactus}},

	// wet: cacti rot in marsh and rainforest; marsh and reef plants may
	// stand in the shallow water their biome is made of
	.Swamp = {
		deny        = {.Cactus},
		allow_water = {.Ground_Cover, .Fungus, .Shrub, .Deadwood},
	},
	.Blood_Marsh = {
		deny        = {.Cactus},
		allow_water = {.Ground_Cover, .Fungus, .Shrub},
	},
	.Toxic = {
		deny        = {.Cactus},
		allow_water = {.Ground_Cover, .Fungus},
	},
	.Riverbank = {
		deny        = {.Cactus},
		allow_water = {.Ground_Cover, .Shrub},
	},
	.Coral_Atoll = {
		deny        = {.Cactus},
		allow_water = {.Ground_Cover, .Rock}, // coral fans, shells
		// Coral and fan coral are underwater-only: never on shore/land.
		underwater_only = {.Tentacle_Plant, .Jungle_Plant},
	},
	.Jungle         = {deny = {.Cactus}},
	.Alien_Jungle   = {deny = {.Cactus}},
	.Fungal         = {deny = {.Cactus}},
	.Mushroom_World = {deny = {.Cactus}},
	.Pillar_Forest  = {deny = {.Cactus}},

	// hot / dry: no living conifer (dead snags from fire themes survive)
	.Dunes         = {deny_alive = {.Tree_Conifer}},
	.Canyon        = {deny_alive = {.Tree_Conifer}},
	.Glass_Desert  = {deny_alive = {.Tree_Conifer}},
	.Alien_Desert  = {deny_alive = {.Tree_Conifer}},
	.Mars          = {deny_alive = {.Tree_Conifer}},
	.Ash_Waste     = {deny_alive = {.Tree_Conifer}},
	.Ember_Wastes  = {deny_alive = {.Tree_Conifer}},
	.Lava_Field    = {deny_alive = {.Tree_Conifer}},
	.Volcanic      = {deny_alive = {.Tree_Conifer}},
	.Burned        = {deny_alive = {.Tree_Conifer}},
	.Shattered_Earth = {deny_alive = {.Tree_Conifer}},
}

// ---------------------------------------------------------------------------
// Habitat verdict

// Flora_Habitat is the gate's view of one run: the water table of the height
// grid plus the rules to apply. `classes`/`biomes` are overridable so proofs
// (hm2bls-cli floracheck) can run the scatter with the rules disabled
// (all-allow) and compare against the vendored scatter byte for byte.
Flora_Habitat :: struct {
	water:   Flora_Water,
	c:       ^Flora_Ctx, // height grid the contexts are read from
	classes: ^[Flora_Class]Flora_Context, // nil = FLORA_CONTEXT
	biomes:  ^[a2b.Biome]Biome_Habitat, // nil = FLORA_BIOME
}

flora_habitat_init :: proc(fs_c: ^Flora_Ctx) -> Flora_Habitat {
	return Flora_Habitat {
		water = flora_water_for(fs_c.heights, fs_c.w, fs_c.h, fs_c.water_level),
		c = fs_c,
	}
}

// Context of the cell under a stud column (flora_cell resolves the cell).
flora_terrain_at :: proc(h: ^Flora_Habitat, x, y: i32) -> Flora_Terrain {
	if !h.water.valid || h.c == nil {
		return .Land
	}
	idx := flora_cell(h.c, x, y)
	if idx < 0 {
		return .Land
	}
	return flora_cell_terrain(h.water, h.c.heights, h.c.w, h.c.h, idx % h.c.w, idx / h.c.w)
}

// flora_habitat_verdict decides one sample: may this asset anchor here, and
// at what density fraction. Denials come first (biome, then context), so the
// report of why a class is missing is always the biome rule when both apply.
flora_habitat_verdict :: proc(
	h: ^Flora_Habitat,
	biome: a2b.Biome,
	kind: a2b.Asset_Kind,
	attrs: a2b.Attributes,
	at: [2]i32,
) -> (
	allow: bool,
	density: f32,
) {
	cls := FLORA_CLASS[kind]
	bh := (h.biomes != nil ? h.biomes : &FLORA_BIOME)[biome]
	if cls in bh.deny {
		return false, 0
	}
	if cls in bh.deny_alive && flora_attrs_alive(attrs) {
		return false, 0
	}
	rule := (h.classes != nil ? h.classes : &FLORA_CONTEXT)[cls]
	terrain := flora_terrain_at(h, at.x, at.y)
	// Underwater-only kinds belong to the shipped biome table; an injected
	// biomes table is a proof override and gets the rule-free answer. They
	// are denied above water (shore and land) and full density below it.
	if h.biomes == nil && kind in bh.underwater_only {
		if terrain != .Waterbed {
			return false, 0
		}
		return true, FLORA_WATER_DENSITY
	}
	scale := rule.land
	switch terrain {
	case .Waterbed:
		scale = rule.waterbed
		// allow_water belongs to the shipped table; an injected biomes table
		// is a proof override and gets the rule-free answer. Tree classes are
		// never lifted out of the water by allow_water.
		if scale <= 0 && h.biomes == nil && cls in bh.allow_water && !flora_class_is_tree(cls) {
			scale = FLORA_WATER_DENSITY
		}
	case .Shore:
		scale = rule.shore
	case .Land:
		scale = rule.land
	}
	if scale <= 0 {
		return false, 0
	}
	return true, min(scale, 1)
}
