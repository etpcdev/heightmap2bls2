package asset2bls

// Biomes of the host terrain program (IDs 0..37 match its biome numbering).
//
// Each biome lists two spawn layers: `large` (trees, rocks, landmarks;
// sparse) and `small` (ground cover; dense, walk-through). Every entry is an
// asset kind plus a Tint that re-skins the generator with colours taken from
// the biome's palette, so e.g. the same boulder generator yields grey scree,
// red Mars rock or blue ice. `biome_generate` picks and builds one asset;
// `biome_scatter` fills an area with both layers using Poisson-disk spacing
// and an Occupancy map so nothing overlaps.

Biome :: enum u8 {
	// naturals (available to auto-biome)
	Grasslands,
	Meadow,
	Temperate,
	Pine,
	Jungle,
	Savanna,
	Beach,
	Dunes,
	Tundra,
	Snowfield,
	Swamp,
	Volcanic,
	Scree,
	Canyon,
	Moor,
	Riverbank,
	// exotics (make-tab themes)
	Mars,
	Burned,
	Ash_Waste,
	Alien_Jungle,
	Alien_Desert,
	Fungal,
	Crystal,
	Lava_Field,
	Toxic,
	Ice_Planet,
	Blood_Marsh,
	Graveyard,
	Gas_Giant,
	Cratered_Moon,
	Coral_Atoll,
	Mushroom_World,
	Shattered_Earth,
	Glass_Desert,
	Storm_World,
	Ember_Wastes,
	Crevasse_Glacier,
	Pillar_Forest,
}

FIRST_EXOTIC :: Biome.Mars

// Colour overrides for a generator. Zero colours (alpha 0) keep the
// generator's own colour. Meaning per kind: see generate_tinted.
Tint :: struct {
	foliage: [3]RGBA, // leaves, grass, cactus bodies, plant stalks
	wood:    [2]RGBA, // bark/stems + accent (rings, cut wood, earth)
	stone:   [2]RGBA, // rock + darker rock (also mounds, columns, fences)
	accent:  [3]RGBA, // flowers, berries, caps, crystals, moss, glow details
}

Biome_Entry :: struct {
	kind:    Asset_Kind,
	weight:  f32,
	tint:    Tint,
	scale:   f32, // 0 = 1
	ranges:  Attr_Ranges, // attribute ranges this entry rolls in (e.g. dead trees)
	variant: int, // kind specific: Standing_Stones = stone count, Crystal_Cluster 1 = no glow
}

Weighted_Color :: struct {
	color:  RGBA,
	weight: u8,
}

Biome_Spec :: struct {
	name:          string,
	solid:         RGBA, // the host's flat ground colour
	palette:       []Weighted_Color, // the host's ground palette
	snow:          RGBA, // snow colour (white when unset)
	climate:       Climate, // the biome's identity for attributes
	large:         []Biome_Entry,
	small:         []Biome_Entry,
	large_spacing: f32, // studs between Poisson samples of the large layer
	small_spacing: f32,
	large_density: f32, // chance that a sample actually spawns (0..1)
	small_density: f32,
}

Biome_Layer :: enum u8 {
	Large,
	Small,
}

// Applies `tint` to the default parameters of `kind` and generates it.
// Collision follows opts.collision like generate().
generate_tinted :: proc(kind: Asset_Kind, tint: Tint, seed: u64, opts := Generate_Options{}, variant := 0, allocator := context.allocator) -> Asset {
	set :: proc(dst: ^RGBA, c: RGBA) {
		if c.a > 0 {
			dst^ = c
		}
	}
	t := tint
	s := kind_scale(kind, opts)
	a: Asset
	#partial switch kind {
	case .Oak, .Birch, .Willow, .Acacia, .Spruce, .Palm, .Cherry, .Maple, .Jungle_Tree, .Baobab, .Alien_Tree:
		r := rng_make(seed, 1)
		p := tree_params(TREE_FOR_KIND[kind], &r, s)
		for i in 0 ..< 3 {
			set(&p.leaves[i], t.foliage[i])
		}
		set(&p.bark, t.wood[0])
		set(&p.bark_accent, t.wood[1])
		#partial switch kind {
		case .Alien_Tree:
			set(&p.bulbs, t.accent[0])
		case .Jungle_Tree:
			set(&p.vines, t.accent[0])
		}
		a = generate_tree(p, seed, opts, allocator)
	case .Boulder, .Rock_Cluster, .Rock_Spire, .Lava_Rock, .Pebbles:
		r := rng_make(seed, 2)
		p := rock_params(ROCK_FOR_KIND[kind], &r, s)
		set(&p.stone, t.stone[0])
		set(&p.stone_dark, t.stone[1])
		set(&p.moss, t.foliage[0])
		set(&p.bands[0], t.stone[0])
		set(&p.bands[1], t.stone[1])
		set(&p.bands[2], t.accent[1])
		set(&p.cracks, t.accent[0])
		set(&p.pebble_colors[0], t.stone[0])
		set(&p.pebble_colors[1], t.stone[1])
		set(&p.pebble_colors[2], t.accent[1])
		a = generate_rock(p, seed, opts, allocator)
	case .Bush, .Berry_Bush, .Flowering_Bush:
		r := rng_make(seed, 3)
		p := bush_params(BUSH_FOR_KIND[kind], &r, s)
		set(&p.leaves[0], t.foliage[0])
		set(&p.leaves[1], t.foliage[1])
		set(&p.stem, t.wood[0])
		set(&p.accent[0], t.accent[0])
		set(&p.accent[1], t.accent[1])
		a = generate_bush(p, seed, opts, allocator)
	case .Fern:
		p := fern_params(s)
		set(&p.leaves[0], t.foliage[0])
		set(&p.leaves[1], t.foliage[1])
		a = generate_fern(p, seed, opts, allocator)
	case .Grass_Tuft:
		p := grass_params(s)
		for i in 0 ..< 3 {
			set(&p.colors[i], t.foliage[i])
		}
		a = generate_grass(p, seed, opts, allocator)
	case .Reeds:
		p := reeds_params(s)
		set(&p.stalk, t.foliage[0])
		set(&p.head, t.wood[0])
		a = generate_reeds(p, seed, opts, allocator)
	case .Tulip, .Daisy, .Sunflower, .Lupine:
		r := rng_make(seed, 4)
		p := flower_params(FLOWER_FOR_KIND[kind], &r, s)
		set(&p.stem, t.foliage[0])
		set(&p.bloom, t.accent[0])
		set(&p.center, t.accent[1])
		a = generate_flower(p, seed, opts, allocator)
	case .Flower_Patch:
		p := flower_patch_params(s)
		set(&p.greens[0], t.foliage[0])
		set(&p.greens[1], t.foliage[1])
		p.blooms = t.accent
		a = generate_flower_patch(p, seed, opts, allocator)
	case .Mushrooms, .Giant_Mushroom:
		p := mushroom_params(kind == .Giant_Mushroom, s)
		set(&p.cap, t.accent[0])
		set(&p.spots, t.accent[1])
		set(&p.gills, t.accent[2])
		set(&p.stem, t.wood[0])
		a = generate_mushroom(p, seed, opts, allocator)
	case .Saguaro, .Barrel_Cactus, .Prickly_Pear:
		p := cactus_params(CACTUS_FOR_KIND[kind], s)
		set(&p.body, t.foliage[0])
		set(&p.ribs, t.foliage[1])
		set(&p.flower, t.accent[0])
		a = generate_cactus(p, seed, opts, allocator)
	case .Log, .Stump:
		p := deadwood_params(kind == .Stump, s)
		set(&p.bark, t.wood[0])
		set(&p.cut, t.wood[1])
		set(&p.moss, t.foliage[0])
		a = generate_deadwood(p, seed, opts, allocator)
	case .Dead_Shrub:
		p := dead_shrub_params(s)
		set(&p.colors[0], t.wood[0])
		set(&p.colors[1], t.wood[1])
		a = generate_dead_shrub(p, seed, opts, allocator)
	case .Termite_Mound:
		p := termite_mound_params(s)
		set(&p.colors[0], t.stone[0])
		set(&p.colors[1], t.stone[1])
		a = generate_termite_mound(p, seed, opts, allocator)
	case .Basalt_Columns:
		p := basalt_params(s)
		set(&p.colors[0], t.stone[0])
		set(&p.colors[1], t.stone[1])
		a = generate_basalt(p, seed, opts, allocator)
	case .Crystal_Cluster:
		p := crystal_params(s)
		for i in 0 ..< 3 {
			set(&p.colors[i], t.accent[i])
		}
		set(&p.base, t.stone[0])
		p.glow = variant != 1
		a = generate_crystals(p, seed, opts, allocator)
	case .Standing_Stones:
		p := standing_stones_params(s)
		set(&p.stone, t.stone[0])
		set(&p.lichen, t.accent[0])
		p.stones = max(variant, 1)
		a = generate_standing_stones(p, seed, opts, allocator)
	case .Grave:
		p := grave_params(s)
		set(&p.stone, t.stone[0])
		set(&p.fence, t.stone[1])
		set(&p.earth, t.wood[0])
		set(&p.moss, t.foliage[0])
		a = generate_grave(p, seed, opts, allocator)
	case .Jungle_Plant:
		p := jungle_plant_params(s)
		set(&p.colors[0], t.foliage[0])
		set(&p.colors[1], t.foliage[1])
		set(&p.stalk, t.foliage[2])
		a = generate_jungle_plant(p, seed, opts, allocator)
	case .Ice_Spikes:
		p := ice_spikes_params(s)
		for i in 0 ..< 3 {
			set(&p.colors[i], t.accent[i])
		}
		set(&p.base, t.stone[0])
		a = generate_ice_spikes(p, seed, opts, allocator)
	case .Snow_Drift:
		p := snow_drift_params(s)
		set(&p.snow, t.stone[0])
		set(&p.crust, t.stone[1])
		a = generate_snow_drift(p, seed, opts, allocator)
	case .Cairn:
		p := cairn_params(s)
		set(&p.stone, t.stone[0])
		set(&p.stone_dark, t.stone[1])
		a = generate_cairn(p, seed, opts, allocator)
	case .Obsidian_Shards:
		// Tint meaning: stone[0]/stone[1] are the shard faces. Dark tints
		// give black obsidian; a pale tint (near-white stone) reads as
		// glass shards (Glass_Desert).
		p := obsidian_shards_params(s)
		set(&p.shard, t.stone[0])
		set(&p.shard_dark, t.stone[1])
		set(&p.base, t.stone[1])
		a = generate_obsidian_shards(p, seed, opts, allocator)
	case .Impact_Crater:
		p := impact_crater_params(s)
		set(&p.rim, t.stone[0])
		set(&p.floor, t.stone[1])
		a = generate_impact_crater(p, seed, opts, allocator)
	case .Spore_Pods:
		p := spore_pods_params(s)
		set(&p.stalk, t.foliage[0])
		set(&p.pod[0], t.accent[0])
		set(&p.pod[1], t.accent[1])
		p.glow = variant != 1
		a = generate_spore_pods(p, seed, opts, allocator)
	case: // .Tentacle_Plant
		p := tentacle_plant_params(s)
		set(&p.stalk[0], t.foliage[0])
		set(&p.stalk[1], t.foliage[1])
		set(&p.tip, t.accent[0])
		a = generate_tentacle_plant(p, seed, opts, allocator)
	}
	apply_collision(&a, kind, opts.collision)
	return a
}

// Picks an entry of `layer` by weight (deterministic in `seed`) and builds
// it with the biome's tint, snow and scale. ok = false if the layer is empty.
// Attributes come from the biome's climate, the terrain at the spot (`env`)
// and the entry's ranges, unless opts.attrs is set explicitly.
biome_generate :: proc(biome: Biome, layer: Biome_Layer, seed: u64, opts := Generate_Options{}, env := NEUTRAL_ENVIRONMENT, allocator := context.allocator) -> (a: Asset, entry: Biome_Entry, ok: bool) {
	return spec_generate(&BIOMES[biome], layer, seed, opts, env, allocator)
}

// biome_generate for a custom (e.g. user-edited) biome spec.
spec_generate :: proc(spec: ^Biome_Spec, layer: Biome_Layer, seed: u64, opts := Generate_Options{}, env := NEUTRAL_ENVIRONMENT, allocator := context.allocator) -> (a: Asset, entry: Biome_Entry, ok: bool) {
	idx, o, rolled := spec_roll(spec, layer, seed, opts, env)
	if !rolled {
		return {}, {}, false
	}
	entry = spec_entries(spec, layer)[idx]
	a = generate_tinted(entry.kind, entry.tint, seed, o, entry.variant, allocator)
	return a, entry, true
}

// Picks the entry and rolls its attributes exactly as spec_generate does,
// without generating: returns the entry's index in the layer and the options
// to generate it with (entry scale, rolled attributes and snow colour unless
// opts.attrs is set). ok = false if the layer is empty.
spec_roll :: proc(spec: ^Biome_Spec, layer: Biome_Layer, seed: u64, opts: Generate_Options, env: Environment) -> (entry_index: int, o: Generate_Options, ok: bool) {
	entries := spec_entries(spec, layer)
	weights := make([]f32, len(entries), context.temp_allocator)
	for e, i in entries {
		weights[i] = e.weight
	}
	r := rng_make(seed, 77)
	entry_index = rng_weighted(&r, weights)
	if entry_index < 0 {
		return -1, opts, false
	}
	entry := entries[entry_index]
	o = opts
	o.scale = entry_scale(entry, opts)
	if _, explicit := opts.attrs.?; !explicit {
		at := attributes_for(spec.climate, entry.ranges, env, &r)
		o.attrs = at
		o.snow = spec_snow(spec, at, o.snow)
	}
	return entry_index, o, true
}

// Generation scale of `entry`: opts.scale times the entry's own scale.
@(private)
entry_scale :: proc(entry: Biome_Entry, opts: Generate_Options) -> f32 {
	return opts_scale(opts) * (entry.scale > 0 ? entry.scale : 1)
}

// The entries of one layer of `spec`.
@(private)
spec_entries :: proc(spec: ^Biome_Spec, layer: Biome_Layer) -> []Biome_Entry {
	return layer == .Large ? spec.large : spec.small
}

// Snow colour for attributes `at`: the biome's snow (white when unset) when
// `at` carries snow and no colour was chosen yet, else `current`.
@(private)
spec_snow :: proc(spec: ^Biome_Spec, at: Attributes, current: RGBA) -> RGBA {
	if at.snow > 0 && current.a == 0 {
		return spec.snow.a > 0 ? spec.snow : SNOW_WHITE
	}
	return current
}

// Scatters both layers of `biome` over the stud rectangle [lo, hi) into
// `save`, resting on `ground_z` (plates) or on `height` when given, skipping
// spots blocked in `occ`. When `terrain` is given it replaces `height`/`user`:
// each asset is fitted (fit_asset), skipped unless the fit is ok, and given a
// skirt on uneven ground (conform_asset); spots outside terrain.allow are
// skipped. With a `cache`, assets are clones of pooled variants (see
// Asset_Cache) instead of being generated per spot. `density` (0..1) thins
// both layers: each sample is kept with that chance, drawn from a separate
// stream, so 1 changes nothing and lower values keep a subset of the same
// placements. Returns the number of assets placed.
// Terrain signals at a stud column (see Environment), supplied by the host.
Env_Proc :: #type proc(x, y: i32, user: rawptr) -> Environment

biome_scatter :: proc(save: ^Save, occ: ^Occupancy, biome: Biome, lo, hi: [2]i32, seed: u64, opts := Generate_Options{}, ground_z: i32 = 0, height: Height_Proc = nil, user: rawptr = nil, env: Env_Proc = nil, terrain: ^Terrain = nil, cache: ^Asset_Cache = nil, density: f32 = 1) -> int {
	return spec_scatter(save, occ, &BIOMES[biome], lo, hi, seed, opts, ground_z, height, user, env, terrain, cache, density)
}

// biome_scatter for a custom biome spec.
spec_scatter :: proc(save: ^Save, occ: ^Occupancy, spec: ^Biome_Spec, lo, hi: [2]i32, seed: u64, opts := Generate_Options{}, ground_z: i32 = 0, height: Height_Proc = nil, user: rawptr = nil, env: Env_Proc = nil, terrain: ^Terrain = nil, cache: ^Asset_Cache = nil, density: f32 = 1) -> int {
	r := rng_make(seed, 99)
	thin := rng_make(seed, 100) // density stream: never shifts r
	placed := 0
	size := [2]f32{f32(hi.x - lo.x), f32(hi.y - lo.y)}
	for layer in Biome_Layer {
		spacing := layer == .Large ? spec.large_spacing : spec.small_spacing
		chance := layer == .Large ? spec.large_density : spec.small_density
		pts := poisson_disk(&r, size.x, size.y, spacing, 30, context.temp_allocator)
		for pt in pts {
			if !rng_chance(&r, chance) {
				continue
			}
			at := [2]i32{lo.x + i32(pt.x), lo.y + i32(pt.y)}
			e := env != nil ? env(at.x, at.y, user) : NEUTRAL_ENVIRONMENT
			asset_seed := rng_u64(&r)
			idx, o, ok := spec_roll(spec, layer, asset_seed, opts, e)
			if !ok {
				continue
			}
			// every RNG draw of the sample happens before the mask check, so
			// masking never shifts the stream
			variant := cache != nil ? rng_int(&r, 0, cache.variants) : 0
			turns := rng_int(&r, 0, 4)
			if density < 1 && !rng_chance(&thin, density) {
				continue
			}
			if terrain != nil && terrain.allow != nil && !terrain.allow(at.x, at.y, terrain.user) {
				continue
			}
			entry := spec_entries(spec, layer)[idx]
			a: Asset
			if cache != nil {
				attrs, _ := o.attrs.?
				a = asset_clone(cache_get(cache, spec, layer, idx, quantize_attributes(attrs, cache.levels), variant, opts))
			} else {
				a = generate_tinted(entry.kind, entry.tint, asset_seed, o, entry.variant)
			}
			asset_rotate(&a, turns)
			z := ground_z
			fitted := true
			if terrain != nil {
				f := fit_asset(&a, entry.kind, at, terrain^)
				fitted = fit_ok(f)
				conform_asset(&a, at, f, terrain^) // no-op unless Adapted
				z = f.z
			} else if height != nil {
				z, _, _ = placement_height(&a, at, height, user)
			}
			origin := Cell{at.x, at.y, z}
			// keep every brick inside the rectangle
			inside := at.x + a.bounds_min.x >= lo.x && at.y + a.bounds_min.y >= lo.y && at.x + a.bounds_max.x <= hi.x && at.y + a.bounds_max.y <= hi.y
			if fitted && inside && occupancy_fits_asset(occ, &a, origin) {
				occupancy_add_asset(occ, &a, origin)
				save_add_asset(save, &a, origin)
				placed += 1
			}
			asset_destroy(&a)
		}
	}
	return placed
}

// Weighted pick from the biome's ground palette (for ground cover variety).
biome_ground_color :: proc(biome: Biome, r: ^Rng) -> RGBA {
	return spec_ground_color(&BIOMES[biome], r)
}

spec_ground_color :: proc(spec: ^Biome_Spec, r: ^Rng) -> RGBA {
	weights := make([]f32, len(spec.palette), context.temp_allocator)
	for c, i in spec.palette {
		weights[i] = f32(c.weight)
	}
	i := rng_weighted(r, weights)
	return i < 0 ? spec.solid : spec.palette[i].color
}

BIOMES := [Biome]Biome_Spec {
	.Grasslands = {
		name = "Grasslands", solid = RGBA{106, 168, 79, 255},
		palette = {{RGBA{106, 168, 79, 255}, 35}, {RGBA{78, 138, 58, 255}, 25}, {RGBA{123, 194, 94, 255}, 15}, {RGBA{169, 184, 106, 255}, 12}, {RGBA{139, 111, 71, 255}, 9}, {RGBA{154, 154, 154, 255}, 4}},
		climate = {moisture = 0.5, heat = 0.55, vigor = 0.85, wind = 1},
		large = {
			{kind = .Oak, weight = 3, tint = {foliage = {RGBA{78, 138, 58, 255}, RGBA{106, 168, 79, 255}, RGBA{63, 120, 50, 255}}, wood = {RGBA{139, 111, 71, 255}, {}}}},
			{kind = .Bush, weight = 3, tint = {foliage = {RGBA{78, 138, 58, 255}, RGBA{106, 168, 79, 255}, {}}, wood = {RGBA{139, 111, 71, 255}, {}}}},
			{kind = .Boulder, weight = 2, tint = {stone = {RGBA{154, 154, 154, 255}, RGBA{122, 122, 122, 255}}, foliage = {RGBA{123, 194, 94, 255}, {}, {}}}},
			{kind = .Birch, weight = 1, tint = {foliage = {RGBA{123, 194, 94, 255}, RGBA{106, 168, 79, 255}, RGBA{169, 184, 106, 255}}}},
		},
		small = {
			{kind = .Grass_Tuft, weight = 6, tint = {foliage = {RGBA{106, 168, 79, 255}, RGBA{123, 194, 94, 255}, RGBA{169, 184, 106, 255}}}},
			{kind = .Daisy, weight = 1, tint = {foliage = {RGBA{78, 138, 58, 255}, {}, {}}}},
			{kind = .Tulip, weight = 1, tint = {foliage = {RGBA{78, 138, 58, 255}, {}, {}}, accent = {RGBA{242, 213, 75, 255}, {}, {}}}},
			{kind = .Flower_Patch, weight = 0.5, tint = {foliage = {RGBA{78, 138, 58, 255}, RGBA{106, 168, 79, 255}, {}}}},
			{kind = .Pebbles, weight = 0.5, tint = {stone = {RGBA{154, 154, 154, 255}, RGBA{139, 111, 71, 255}}, accent = {{}, RGBA{169, 184, 106, 255}, {}}}},
		},
		large_spacing = 18, small_spacing = 4, large_density = 0.45, small_density = 0.6,
	},
	.Meadow = {
		name = "Meadow", solid = RGBA{95, 191, 74, 255},
		palette = {{RGBA{95, 191, 74, 255}, 30}, {RGBA{123, 215, 71, 255}, 25}, {RGBA{63, 154, 52, 255}, 20}, {RGBA{242, 213, 75, 255}, 8}, {RGBA{244, 244, 236, 255}, 7}, {RGBA{46, 125, 50, 255}, 10}},
		climate = {moisture = 0.6, heat = 0.5, vigor = 0.9, wind = 1},
		large = {
			{kind = .Flowering_Bush, weight = 2, tint = {foliage = {RGBA{46, 125, 50, 255}, RGBA{63, 154, 52, 255}, {}}, accent = {RGBA{242, 213, 75, 255}, RGBA{244, 244, 236, 255}, {}}}},
			{kind = .Birch, weight = 2, tint = {foliage = {RGBA{123, 215, 71, 255}, RGBA{95, 191, 74, 255}, RGBA{63, 154, 52, 255}}}},
			{kind = .Oak, weight = 1, tint = {foliage = {RGBA{63, 154, 52, 255}, RGBA{95, 191, 74, 255}, RGBA{46, 125, 50, 255}}}},
		},
		small = {
			{kind = .Flower_Patch, weight = 4, tint = {foliage = {RGBA{63, 154, 52, 255}, RGBA{95, 191, 74, 255}, {}}, accent = {RGBA{242, 213, 75, 255}, RGBA{244, 244, 236, 255}, {}}}},
			{kind = .Daisy, weight = 3, tint = {foliage = {RGBA{63, 154, 52, 255}, {}, {}}, accent = {RGBA{244, 244, 236, 255}, RGBA{242, 213, 75, 255}, {}}}},
			{kind = .Tulip, weight = 2, tint = {foliage = {RGBA{63, 154, 52, 255}, {}, {}}}},
			{kind = .Lupine, weight = 1, tint = {foliage = {RGBA{63, 154, 52, 255}, {}, {}}}},
			{kind = .Sunflower, weight = 1, tint = {foliage = {RGBA{46, 125, 50, 255}, {}, {}}, accent = {RGBA{242, 213, 75, 255}, {}, {}}}},
			{kind = .Grass_Tuft, weight = 4, tint = {foliage = {RGBA{95, 191, 74, 255}, RGBA{123, 215, 71, 255}, RGBA{63, 154, 52, 255}}}},
		},
		large_spacing = 20, small_spacing = 3.5, large_density = 0.35, small_density = 0.7,
	},
	.Temperate = {
		name = "Temperate", solid = RGBA{45, 90, 39, 255},
		palette = {{RGBA{45, 90, 39, 255}, 30}, {RGBA{58, 125, 46, 255}, 25}, {RGBA{92, 138, 60, 255}, 15}, {RGBA{93, 64, 55, 255}, 12}, {RGBA{122, 98, 48, 255}, 12}, {RGBA{122, 122, 122, 255}, 6}},
		climate = {moisture = 0.6, heat = 0.5, vigor = 0.85, wind = 0.8},
		large = {
			{kind = .Oak, weight = 4, tint = {foliage = {RGBA{45, 90, 39, 255}, RGBA{58, 125, 46, 255}, RGBA{92, 138, 60, 255}}, wood = {RGBA{93, 64, 55, 255}, {}}}},
			{kind = .Maple, weight = 2, tint = {wood = {RGBA{93, 64, 55, 255}, {}}}},
			{kind = .Birch, weight = 1, tint = {foliage = {RGBA{92, 138, 60, 255}, RGBA{58, 125, 46, 255}, {}}}},
			{kind = .Boulder, weight = 1, tint = {stone = {RGBA{122, 122, 122, 255}, RGBA{93, 64, 55, 255}}, foliage = {RGBA{58, 125, 46, 255}, {}, {}}}},
			{kind = .Log, weight = 1, tint = {wood = {RGBA{93, 64, 55, 255}, RGBA{122, 98, 48, 255}}, foliage = {RGBA{58, 125, 46, 255}, {}, {}}}},
			{kind = .Stump, weight = 1, tint = {wood = {RGBA{93, 64, 55, 255}, RGBA{122, 98, 48, 255}}, foliage = {RGBA{58, 125, 46, 255}, {}, {}}}},
		},
		small = {
			{kind = .Fern, weight = 3, tint = {foliage = {RGBA{58, 125, 46, 255}, RGBA{92, 138, 60, 255}, {}}}},
			{kind = .Bush, weight = 2, scale = 0.7, tint = {foliage = {RGBA{45, 90, 39, 255}, RGBA{58, 125, 46, 255}, {}}, wood = {RGBA{93, 64, 55, 255}, {}}}},
			{kind = .Mushrooms, weight = 1, tint = {accent = {RGBA{160, 59, 0, 255}, RGBA{244, 244, 236, 255}, {}}}},
			{kind = .Grass_Tuft, weight = 2, tint = {foliage = {RGBA{58, 125, 46, 255}, RGBA{92, 138, 60, 255}, RGBA{45, 90, 39, 255}}}},
		},
		large_spacing = 12, small_spacing = 4, large_density = 0.55, small_density = 0.5,
	},
	.Pine = {
		name = "Pine", solid = RGBA{31, 77, 46, 255},
		palette = {{RGBA{31, 77, 46, 255}, 35}, {RGBA{46, 107, 52, 255}, 25}, {RGBA{107, 74, 47, 255}, 15}, {RGBA{74, 55, 40, 255}, 15}, {RGBA{74, 122, 58, 255}, 10}},
		climate = {moisture = 0.55, heat = 0.35, vigor = 0.85, wind = 1},
		large = {
			{kind = .Spruce, weight = 6, tint = {foliage = {RGBA{31, 77, 46, 255}, RGBA{46, 107, 52, 255}, RGBA{31, 77, 46, 255}}, wood = {RGBA{107, 74, 47, 255}, {}}}},
			{kind = .Boulder, weight = 1, tint = {stone = {RGBA{122, 122, 122, 255}, RGBA{90, 90, 96, 255}}, foliage = {RGBA{74, 122, 58, 255}, {}, {}}}},
			{kind = .Stump, weight = 1, tint = {wood = {RGBA{107, 74, 47, 255}, RGBA{193, 163, 114, 255}}, foliage = {RGBA{74, 122, 58, 255}, {}, {}}}},
			{kind = .Log, weight = 1, tint = {wood = {RGBA{74, 55, 40, 255}, RGBA{193, 163, 114, 255}}, foliage = {RGBA{74, 122, 58, 255}, {}, {}}}},
			{kind = .Spruce, ranges = {vigor = {0, 0.1}}, weight = 0.5, tint = {wood = {RGBA{107, 74, 47, 255}, {}}}},
		},
		small = {
			{kind = .Fern, weight = 3, tint = {foliage = {RGBA{46, 107, 52, 255}, RGBA{74, 122, 58, 255}, {}}}},
			{kind = .Mushrooms, weight = 1, tint = {accent = {RGBA{160, 59, 0, 255}, RGBA{252, 233, 216, 255}, {}}}},
			{kind = .Grass_Tuft, weight = 1, tint = {foliage = {RGBA{46, 107, 52, 255}, RGBA{74, 122, 58, 255}, RGBA{31, 77, 46, 255}}}},
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{122, 122, 122, 255}, RGBA{74, 55, 40, 255}}, foliage = {RGBA{74, 122, 58, 255}, {}, {}}}},
		},
		large_spacing = 10, small_spacing = 4, large_density = 0.6, small_density = 0.45,
	},
	.Jungle = {
		name = "Jungle", solid = RGBA{30, 138, 58, 255},
		palette = {{RGBA{30, 138, 58, 255}, 30}, {RGBA{52, 179, 74, 255}, 25}, {RGBA{21, 122, 58, 255}, 20}, {RGBA{123, 215, 71, 255}, 12}, {RGBA{92, 74, 47, 255}, 13}},
		climate = {moisture = 0.9, heat = 0.8, vigor = 0.95, wind = 0.6},
		large = {
			{kind = .Jungle_Tree, weight = 5, tint = {foliage = {RGBA{30, 138, 58, 255}, RGBA{52, 179, 74, 255}, RGBA{21, 122, 58, 255}}, wood = {RGBA{92, 74, 47, 255}, {}}}},
			{kind = .Palm, weight = 2, tint = {foliage = {RGBA{52, 179, 74, 255}, RGBA{30, 138, 58, 255}, RGBA{123, 215, 71, 255}}}},
			{kind = .Bush, weight = 1, tint = {foliage = {RGBA{21, 122, 58, 255}, RGBA{52, 179, 74, 255}, {}}, wood = {RGBA{92, 74, 47, 255}, {}}}},
		},
		small = {
			{kind = .Jungle_Plant, weight = 4, tint = {foliage = {RGBA{52, 179, 74, 255}, RGBA{30, 138, 58, 255}, RGBA{21, 122, 58, 255}}}},
			{kind = .Fern, weight = 3, tint = {foliage = {RGBA{30, 138, 58, 255}, RGBA{123, 215, 71, 255}, {}}}},
			{kind = .Flowering_Bush, weight = 1, scale = 0.6, tint = {foliage = {RGBA{21, 122, 58, 255}, RGBA{30, 138, 58, 255}, {}}, accent = {RGBA{255, 0, 0, 255}, RGBA{255, 126, 14, 255}, {}}}},
			{kind = .Mushrooms, weight = 0.5},
		},
		large_spacing = 10, small_spacing = 3.5, large_density = 0.6, small_density = 0.6,
	},
	.Savanna = {
		name = "Savanna", solid = RGBA{194, 169, 75, 255},
		palette = {{RGBA{194, 169, 75, 255}, 35}, {RGBA{184, 147, 63, 255}, 25}, {RGBA{122, 143, 63, 255}, 15}, {RGBA{154, 112, 64, 255}, 15}, {RGBA{107, 78, 46, 255}, 10}},
		climate = {moisture = 0.25, heat = 0.85, vigor = 0.7, wind = 1},
		large = {
			{kind = .Acacia, weight = 4, tint = {foliage = {RGBA{122, 143, 63, 255}, RGBA{98, 120, 52, 255}, RGBA{122, 143, 63, 255}}, wood = {RGBA{107, 78, 46, 255}, {}}}},
			{kind = .Baobab, weight = 2, tint = {foliage = {RGBA{122, 143, 63, 255}, RGBA{98, 120, 52, 255}, {}}, wood = {RGBA{154, 112, 64, 255}, {}}}},
			{kind = .Termite_Mound, weight = 1, tint = {stone = {RGBA{154, 112, 64, 255}, RGBA{184, 147, 63, 255}}}},
			{kind = .Boulder, weight = 1, tint = {stone = {RGBA{154, 112, 64, 255}, RGBA{107, 78, 46, 255}}, foliage = {RGBA{122, 143, 63, 255}, {}, {}}}},
		},
		small = {
			{kind = .Grass_Tuft, weight = 5, tint = {foliage = {RGBA{194, 169, 75, 255}, RGBA{184, 147, 63, 255}, RGBA{122, 143, 63, 255}}}},
			{kind = .Dead_Shrub, weight = 2, tint = {wood = {RGBA{154, 112, 64, 255}, RGBA{107, 78, 46, 255}}}},
		},
		large_spacing = 24, small_spacing = 5, large_density = 0.5, small_density = 0.45,
	},
	.Beach = {
		name = "Beach", solid = RGBA{232, 216, 160, 255},
		palette = {{RGBA{232, 216, 160, 255}, 35}, {RGBA{223, 201, 138, 255}, 25}, {RGBA{242, 232, 192, 255}, 20}, {RGBA{248, 244, 232, 255}, 10}, {RGBA{196, 168, 120, 255}, 10}},
		climate = {moisture = 0.45, heat = 0.7, vigor = 0.8, wind = 1.4},
		large = {
			{kind = .Palm, weight = 4},
			{kind = .Log, weight = 2, tint = {wood = {RGBA{196, 168, 120, 255}, RGBA{242, 232, 192, 255}}, foliage = {RGBA{196, 168, 120, 255}, {}, {}}}}, // driftwood
			{kind = .Rock_Cluster, weight = 1, tint = {stone = {RGBA{154, 154, 144, 255}, RGBA{122, 122, 122, 255}}, foliage = {RGBA{196, 168, 120, 255}, {}, {}}}},
		},
		small = {
			{kind = .Grass_Tuft, weight = 3, tint = {foliage = {RGBA{169, 184, 106, 255}, RGBA{122, 143, 63, 255}, RGBA{196, 168, 120, 255}}}}, // dune grass
			{kind = .Pebbles, weight = 2, tint = {stone = {RGBA{248, 244, 232, 255}, RGBA{196, 168, 120, 255}}, accent = {{}, RGBA{242, 232, 192, 255}, {}}}}, // shells
		},
		large_spacing = 22, small_spacing = 6, large_density = 0.45, small_density = 0.35,
	},
	.Dunes = {
		name = "Dunes", solid = RGBA{224, 185, 106, 255},
		palette = {{RGBA{224, 185, 106, 255}, 35}, {RGBA{212, 165, 90, 255}, 30}, {RGBA{196, 143, 69, 255}, 20}, {RGBA{168, 120, 56, 255}, 10}, {RGBA{154, 138, 112, 255}, 5}},
		climate = {moisture = 0.1, heat = 0.95, vigor = 0.55, wind = 1.3},
		large = {
			{kind = .Saguaro, weight = 2},
			{kind = .Rock_Spire, weight = 1, tint = {stone = {RGBA{212, 165, 90, 255}, RGBA{196, 143, 69, 255}}, accent = {{}, RGBA{168, 120, 56, 255}, {}}}},
			{kind = .Acacia, ranges = {vigor = {0, 0.1}}, weight = 1, tint = {wood = {RGBA{154, 138, 112, 255}, {}}}}, // bleached
		},
		small = {
			{kind = .Dead_Shrub, weight = 3, tint = {wood = {RGBA{168, 120, 56, 255}, RGBA{154, 138, 112, 255}}}},
			{kind = .Barrel_Cactus, weight = 2},
			{kind = .Prickly_Pear, weight = 1},
			{kind = .Grass_Tuft, weight = 1, tint = {foliage = {RGBA{196, 143, 69, 255}, RGBA{168, 120, 56, 255}, RGBA{154, 138, 112, 255}}}},
		},
		large_spacing = 28, small_spacing = 7, large_density = 0.4, small_density = 0.3,
	},
	.Tundra = {
		name = "Tundra", solid = RGBA{200, 208, 184, 255},
		palette = {{RGBA{200, 208, 184, 255}, 30}, {RGBA{168, 184, 152, 255}, 25}, {RGBA{122, 154, 106, 255}, 15}, {RGBA{138, 143, 138, 255}, 12}, {RGBA{232, 236, 232, 255}, 18}},
		climate = {moisture = 0.35, heat = 0.15, vigor = 0.65, snow = 0.3, wind = 1.3},
		snow = RGBA{232, 236, 232, 255},
		large = {
			{kind = .Spruce, weight = 3, scale = 0.7, tint = {foliage = {RGBA{46, 90, 62, 255}, RGBA{58, 107, 70, 255}, RGBA{46, 90, 62, 255}}}},
			{kind = .Boulder, weight = 2, tint = {stone = {RGBA{138, 143, 138, 255}, RGBA{110, 110, 110, 255}}, foliage = {RGBA{168, 184, 152, 255}, {}, {}}}},
			{kind = .Standing_Stones, weight = 0.5, tint = {stone = {RGBA{138, 143, 138, 255}, {}}, accent = {RGBA{168, 184, 152, 255}, {}, {}}}},
			{kind = .Spruce, ranges = {vigor = {0, 0.1}}, weight = 1, scale = 0.7, tint = {wood = {RGBA{138, 143, 138, 255}, {}}}},
			{kind = .Cairn, weight = 0.5, tint = {stone = {RGBA{138, 143, 138, 255}, RGBA{110, 110, 110, 255}}}},
		},
		small = {
			{kind = .Grass_Tuft, weight = 4, tint = {foliage = {RGBA{168, 184, 152, 255}, RGBA{122, 154, 106, 255}, RGBA{200, 208, 184, 255}}}},
			{kind = .Bush, weight = 1, scale = 0.6, tint = {foliage = {RGBA{122, 154, 106, 255}, RGBA{168, 184, 152, 255}, {}}}},
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{138, 143, 138, 255}, RGBA{168, 184, 152, 255}}}},
			{kind = .Snow_Drift, weight = 2, tint = {stone = {RGBA{232, 236, 232, 255}, RGBA{200, 208, 184, 255}}}},
		},
		large_spacing = 20, small_spacing = 5, large_density = 0.45, small_density = 0.45,
	},
	.Snowfield = {
		name = "Snowfield", solid = RGBA{244, 248, 250, 255},
		palette = {{RGBA{244, 248, 250, 255}, 40}, {RGBA{232, 238, 242, 255}, 25}, {RGBA{200, 216, 232, 255}, 15}, {RGBA{168, 208, 232, 255}, 10}, {RGBA{122, 128, 136, 255}, 10}},
		climate = {moisture = 0.4, heat = 0.05, vigor = 0.7, snow = 0.85, wind = 1.2},
		snow = RGBA{244, 248, 250, 255},
		large = {
			{kind = .Spruce, weight = 5},
			{kind = .Boulder, weight = 2, tint = {stone = {RGBA{122, 128, 136, 255}, RGBA{90, 96, 104, 255}}}},
			{kind = .Spruce, ranges = {vigor = {0, 0.1}}, weight = 1, tint = {wood = {RGBA{74, 55, 40, 255}, {}}}},
			{kind = .Ice_Spikes, weight = 1, tint = {accent = {RGBA{168, 208, 232, 255}, RGBA{200, 216, 232, 255}, RGBA{232, 238, 242, 255}}, stone = {RGBA{122, 128, 136, 255}, {}}}},
		},
		small = {
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{122, 128, 136, 255}, RGBA{200, 216, 232, 255}}}},
			{kind = .Bush, weight = 1, scale = 0.6, tint = {foliage = {RGBA{46, 90, 62, 255}, RGBA{58, 107, 70, 255}, {}}}},
			{kind = .Snow_Drift, weight = 2, tint = {stone = {RGBA{244, 248, 250, 255}, RGBA{200, 216, 232, 255}}}},
		},
		large_spacing = 16, small_spacing = 7, large_density = 0.6, small_density = 0.2,
	},
	.Swamp = {
		name = "Swamp", solid = RGBA{74, 107, 58, 255},
		palette = {{RGBA{74, 107, 58, 255}, 30}, {RGBA{58, 90, 74, 255}, 20}, {RGBA{90, 78, 56, 255}, 20}, {RGBA{122, 143, 74, 255}, 15}, {RGBA{46, 64, 56, 255}, 15}},
		climate = {moisture = 0.95, heat = 0.6, vigor = 0.8, wind = 0.7},
		large = {
			{kind = .Willow, weight = 4, tint = {foliage = {RGBA{74, 107, 58, 255}, RGBA{122, 143, 74, 255}, RGBA{58, 90, 74, 255}}, wood = {RGBA{90, 78, 56, 255}, {}}}},
			{kind = .Willow, ranges = {vigor = {0, 0.1}}, weight = 2, tint = {wood = {RGBA{90, 78, 56, 255}, {}}}},
			{kind = .Log, weight = 1, tint = {wood = {RGBA{90, 78, 56, 255}, RGBA{122, 98, 48, 255}}, foliage = {RGBA{122, 143, 74, 255}, {}, {}}}},
			{kind = .Giant_Mushroom, weight = 0.5, scale = 0.7, tint = {accent = {RGBA{122, 98, 48, 255}, RGBA{204, 202, 202, 255}, RGBA{193, 163, 114, 255}}}},
		},
		small = {
			{kind = .Reeds, weight = 5, tint = {foliage = {RGBA{122, 143, 74, 255}, {}, {}}, wood = {RGBA{90, 78, 56, 255}, {}}}},
			{kind = .Fern, weight = 2, tint = {foliage = {RGBA{58, 90, 74, 255}, RGBA{74, 107, 58, 255}, {}}}},
			{kind = .Mushrooms, weight = 2, tint = {accent = {RGBA{122, 98, 48, 255}, RGBA{204, 202, 202, 255}, {}}}},
			{kind = .Jungle_Plant, weight = 1, scale = 0.7, tint = {foliage = {RGBA{74, 107, 58, 255}, RGBA{58, 90, 74, 255}, RGBA{46, 64, 56, 255}}}},
		},
		large_spacing = 14, small_spacing = 3.5, large_density = 0.45, small_density = 0.6,
	},
	.Volcanic = {
		name = "Volcanic", solid = RGBA{46, 46, 52, 255},
		palette = {{RGBA{46, 46, 52, 255}, 35}, {RGBA{90, 90, 96, 255}, 25}, {RGBA{74, 46, 40, 255}, 15}, {RGBA{200, 184, 74, 255}, 10}, {RGBA{122, 46, 32, 255}, 15}},
		climate = {moisture = 0.2, heat = 0.8, vigor = 0.45, fire = {0, 0.6}, wind = 1},
		large = {
			{kind = .Basalt_Columns, weight = 3, tint = {stone = {RGBA{46, 46, 52, 255}, RGBA{90, 90, 96, 255}}}},
			{kind = .Lava_Rock, weight = 2, tint = {stone = {RGBA{46, 46, 52, 255}, RGBA{74, 46, 40, 255}}, accent = {RGBA{242, 84, 26, 255}, {}, {}}}},
			{kind = .Oak, ranges = {burn = {0.85, 1}}, weight = 2},
			{kind = .Crystal_Cluster, weight = 1, scale = 0.7, variant = 1, tint = {accent = {RGBA{200, 184, 74, 255}, RGBA{255, 191, 31, 255}, RGBA{200, 184, 74, 255}}, stone = {RGBA{74, 46, 40, 255}, {}}}}, // sulfur
			{kind = .Obsidian_Shards, weight = 2, tint = {stone = {RGBA{46, 46, 52, 255}, RGBA{90, 90, 96, 255}}}},
		},
		small = {
			{kind = .Pebbles, weight = 3, tint = {stone = {RGBA{46, 46, 52, 255}, RGBA{122, 46, 32, 255}}, accent = {{}, RGBA{90, 90, 96, 255}, {}}}},
			{kind = .Dead_Shrub, weight = 1, tint = {wood = {RGBA{46, 46, 52, 255}, RGBA{74, 46, 40, 255}}}},
		},
		large_spacing = 16, small_spacing = 6, large_density = 0.5, small_density = 0.3,
	},
	.Scree = {
		name = "Scree", solid = RGBA{138, 138, 138, 255},
		palette = {{RGBA{138, 138, 138, 255}, 30}, {RGBA{110, 110, 110, 255}, 25}, {RGBA{168, 168, 168, 255}, 20}, {RGBA{138, 116, 96, 255}, 15}, {RGBA{122, 154, 90, 255}, 10}},
		climate = {moisture = 0.3, heat = 0.35, vigor = 0.65, wind = 1.2},
		large = {
			{kind = .Boulder, weight = 5, tint = {stone = {RGBA{138, 138, 138, 255}, RGBA{110, 110, 110, 255}}, foliage = {RGBA{122, 154, 90, 255}, {}, {}}}},
			{kind = .Rock_Cluster, weight = 4, tint = {stone = {RGBA{168, 168, 168, 255}, RGBA{138, 116, 96, 255}}, foliage = {RGBA{122, 154, 90, 255}, {}, {}}}},
			{kind = .Cairn, weight = 1, tint = {stone = {RGBA{138, 138, 138, 255}, RGBA{110, 110, 110, 255}}}},
		},
		small = {
			{kind = .Pebbles, weight = 5, tint = {stone = {RGBA{138, 138, 138, 255}, RGBA{110, 110, 110, 255}}, accent = {{}, RGBA{138, 116, 96, 255}, {}}}},
			{kind = .Grass_Tuft, weight = 2, tint = {foliage = {RGBA{122, 154, 90, 255}, RGBA{106, 138, 74, 255}, RGBA{138, 116, 96, 255}}}},
		},
		large_spacing = 10, small_spacing = 4, large_density = 0.55, small_density = 0.5,
	},
	.Canyon = {
		name = "Canyon", solid = RGBA{184, 92, 56, 255},
		palette = {{RGBA{184, 92, 56, 255}, 30}, {RGBA{168, 78, 48, 255}, 25}, {RGBA{200, 120, 72, 255}, 20}, {RGBA{216, 160, 104, 255}, 15}, {RGBA{122, 64, 48, 255}, 10}},
		climate = {moisture = 0.15, heat = 0.85, vigor = 0.55, wind = 1.1},
		large = {
			{kind = .Rock_Spire, weight = 4, tint = {stone = {RGBA{184, 92, 56, 255}, RGBA{200, 120, 72, 255}}, accent = {{}, RGBA{216, 160, 104, 255}, {}}}},
			{kind = .Boulder, weight = 2, tint = {stone = {RGBA{168, 78, 48, 255}, RGBA{122, 64, 48, 255}}, foliage = {RGBA{216, 160, 104, 255}, {}, {}}}},
			{kind = .Saguaro, weight = 1},
			{kind = .Acacia, ranges = {vigor = {0, 0.1}}, weight = 1, tint = {wood = {RGBA{122, 64, 48, 255}, {}}}},
		},
		small = {
			{kind = .Dead_Shrub, weight = 3, tint = {wood = {RGBA{122, 64, 48, 255}, RGBA{216, 160, 104, 255}}}},
			{kind = .Barrel_Cactus, weight = 1},
			{kind = .Pebbles, weight = 2, tint = {stone = {RGBA{168, 78, 48, 255}, RGBA{200, 120, 72, 255}}, accent = {{}, RGBA{216, 160, 104, 255}, {}}}},
			{kind = .Prickly_Pear, weight = 1},
		},
		large_spacing = 20, small_spacing = 6, large_density = 0.5, small_density = 0.35,
	},
	.Moor = {
		name = "Moor", solid = RGBA{90, 122, 58, 255},
		palette = {{RGBA{122, 90, 138, 255}, 25}, {RGBA{90, 122, 58, 255}, 30}, {RGBA{74, 56, 40, 255}, 20}, {RGBA{106, 138, 74, 255}, 15}, {RGBA{126, 126, 120, 255}, 10}},
		climate = {moisture = 0.65, heat = 0.4, vigor = 0.75, wind = 1.4},
		large = {
			{kind = .Standing_Stones, weight = 1, tint = {stone = {RGBA{126, 126, 120, 255}, {}}, accent = {RGBA{106, 138, 74, 255}, {}, {}}}},
			{kind = .Standing_Stones, weight = 0.5, variant = 5, tint = {stone = {RGBA{126, 126, 120, 255}, {}}, accent = {RGBA{106, 138, 74, 255}, {}, {}}}}, // stone circle
			{kind = .Boulder, weight = 2, tint = {stone = {RGBA{126, 126, 120, 255}, RGBA{104, 104, 98, 255}}, foliage = {RGBA{106, 138, 74, 255}, {}, {}}}},
			{kind = .Oak, ranges = {vigor = {0, 0.1}}, weight = 1, scale = 0.8, tint = {wood = {RGBA{74, 56, 40, 255}, {}}}},
			{kind = .Flowering_Bush, weight = 3, tint = {foliage = {RGBA{90, 122, 58, 255}, RGBA{74, 100, 50, 255}, {}}, accent = {RGBA{122, 90, 138, 255}, RGBA{150, 110, 170, 255}, {}}, wood = {RGBA{74, 56, 40, 255}, {}}}}, // heather
			{kind = .Cairn, weight = 1, tint = {stone = {RGBA{126, 126, 120, 255}, RGBA{104, 104, 98, 255}}}},
		},
		small = {
			{kind = .Flowering_Bush, weight = 4, scale = 0.55, tint = {foliage = {RGBA{90, 122, 58, 255}, RGBA{106, 138, 74, 255}, {}}, accent = {RGBA{122, 90, 138, 255}, RGBA{150, 110, 170, 255}, {}}, wood = {RGBA{74, 56, 40, 255}, {}}}},
			{kind = .Grass_Tuft, weight = 3, tint = {foliage = {RGBA{106, 138, 74, 255}, RGBA{90, 122, 58, 255}, RGBA{126, 126, 120, 255}}}},
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{126, 126, 120, 255}, RGBA{74, 56, 40, 255}}}},
		},
		large_spacing = 22, small_spacing = 4, large_density = 0.45, small_density = 0.6,
	},
	.Riverbank = {
		name = "Riverbank", solid = RGBA{107, 81, 56, 255},
		palette = {{RGBA{107, 81, 56, 255}, 30}, {RGBA{78, 58, 40, 255}, 20}, {RGBA{94, 138, 62, 255}, 20}, {RGBA{154, 154, 144, 255}, 15}, {RGBA{200, 176, 136, 255}, 15}},
		climate = {moisture = 0.85, heat = 0.5, vigor = 0.9, wind = 0.8},
		large = {
			{kind = .Willow, weight = 3, tint = {foliage = {RGBA{94, 138, 62, 255}, RGBA{118, 160, 80, 255}, RGBA{74, 118, 52, 255}}, wood = {RGBA{78, 58, 40, 255}, {}}}},
			{kind = .Birch, weight = 2, tint = {foliage = {RGBA{94, 138, 62, 255}, RGBA{118, 160, 80, 255}, {}}}},
			{kind = .Log, weight = 1, tint = {wood = {RGBA{78, 58, 40, 255}, RGBA{200, 176, 136, 255}}, foliage = {RGBA{94, 138, 62, 255}, {}, {}}}},
			{kind = .Boulder, weight = 1, tint = {stone = {RGBA{154, 154, 144, 255}, RGBA{122, 122, 114, 255}}, foliage = {RGBA{94, 138, 62, 255}, {}, {}}}},
		},
		small = {
			{kind = .Reeds, weight = 4, tint = {foliage = {RGBA{94, 138, 62, 255}, {}, {}}, wood = {RGBA{78, 58, 40, 255}, {}}}},
			{kind = .Pebbles, weight = 3, tint = {stone = {RGBA{154, 154, 144, 255}, RGBA{200, 176, 136, 255}}, accent = {{}, RGBA{122, 122, 114, 255}, {}}}},
			{kind = .Grass_Tuft, weight = 2, tint = {foliage = {RGBA{94, 138, 62, 255}, RGBA{118, 160, 80, 255}, RGBA{107, 81, 56, 255}}}},
			{kind = .Fern, weight = 1, tint = {foliage = {RGBA{94, 138, 62, 255}, RGBA{74, 118, 52, 255}, {}}}},
		},
		large_spacing = 14, small_spacing = 3.5, large_density = 0.4, small_density = 0.6,
	},
	// ---- exotics ----------------------------------------------------------
	.Mars = {
		name = "Mars", solid = RGBA{193, 68, 46, 255},
		palette = {{RGBA{193, 68, 46, 255}, 35}, {RGBA{168, 58, 36, 255}, 25}, {RGBA{216, 122, 74, 255}, 15}, {RGBA{94, 36, 24, 255}, 15}, {RGBA{232, 168, 120, 255}, 10}},
		climate = {moisture = 0.05, heat = 0.7, vigor = 0.3, wind = 1.2},
		large = {
			{kind = .Rock_Spire, weight = 3, tint = {stone = {RGBA{168, 58, 36, 255}, RGBA{216, 122, 74, 255}}, accent = {{}, RGBA{94, 36, 24, 255}, {}}}},
			{kind = .Boulder, weight = 3, tint = {stone = {RGBA{193, 68, 46, 255}, RGBA{94, 36, 24, 255}}, foliage = {RGBA{232, 168, 120, 255}, {}, {}}}},
			{kind = .Rock_Cluster, weight = 2, tint = {stone = {RGBA{168, 58, 36, 255}, RGBA{94, 36, 24, 255}}, foliage = {RGBA{216, 122, 74, 255}, {}, {}}}},
			{kind = .Crystal_Cluster, weight = 0.5, variant = 1, tint = {accent = {RGBA{232, 168, 120, 255}, RGBA{216, 122, 74, 255}, RGBA{232, 168, 120, 255}}, stone = {RGBA{94, 36, 24, 255}, {}}}},
			{kind = .Impact_Crater, weight = 0.7, tint = {stone = {RGBA{168, 58, 36, 255}, RGBA{94, 36, 24, 255}}}},
		},
		small = {
			{kind = .Pebbles, weight = 4, tint = {stone = {RGBA{168, 58, 36, 255}, RGBA{94, 36, 24, 255}}, accent = {{}, RGBA{216, 122, 74, 255}, {}}}},
		},
		large_spacing = 22, small_spacing = 6, large_density = 0.5, small_density = 0.4,
	},
	.Burned = {
		name = "Burned", solid = RGBA{30, 30, 34, 255},
		palette = {{RGBA{30, 30, 34, 255}, 35}, {RGBA{74, 74, 80, 255}, 25}, {RGBA{232, 84, 32, 255}, 8}, {RGBA{74, 42, 26, 255}, 17}, {RGBA{200, 191, 168, 255}, 15}},
		climate = {moisture = 0.3, heat = 0.6, vigor = 0.5, fire = {0.45, 1}, wind = 1},
		large = {
			{kind = .Oak, ranges = {burn = {0.75, 1}}, weight = 3},
			{kind = .Spruce, ranges = {burn = {0.75, 1}}, weight = 2},
			{kind = .Birch, ranges = {burn = {0.3, 0.7}}, weight = 1}, // scorched survivors
			{kind = .Stump, weight = 2, tint = {wood = {RGBA{30, 30, 34, 255}, RGBA{74, 42, 26, 255}}, foliage = {RGBA{200, 191, 168, 255}, {}, {}}}},
			{kind = .Log, weight = 1, tint = {wood = {RGBA{30, 30, 34, 255}, RGBA{74, 42, 26, 255}}, foliage = {RGBA{200, 191, 168, 255}, {}, {}}}},
		},
		small = {
			{kind = .Dead_Shrub, weight = 3, tint = {wood = {RGBA{30, 30, 34, 255}, RGBA{74, 42, 26, 255}}}},
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{200, 191, 168, 255}, RGBA{74, 74, 80, 255}}}},
		},
		large_spacing = 12, small_spacing = 5, large_density = 0.5, small_density = 0.35,
	},
	.Ash_Waste = {
		name = "Ash waste", solid = RGBA{138, 133, 128, 255},
		palette = {{RGBA{138, 133, 128, 255}, 35}, {RGBA{106, 101, 96, 255}, 25}, {RGBA{168, 163, 156, 255}, 20}, {RGBA{58, 56, 53, 255}, 15}, {RGBA{200, 184, 74, 255}, 5}},
		climate = {moisture = 0.15, heat = 0.6, vigor = 0.3, fire = {0.1, 0.45}, wind = 1.2},
		large = {
			{kind = .Oak, ranges = {vigor = {0, 0.1}}, weight = 3, tint = {wood = {RGBA{58, 56, 53, 255}, {}}}},
			{kind = .Boulder, weight = 2, tint = {stone = {RGBA{106, 101, 96, 255}, RGBA{58, 56, 53, 255}}, foliage = {RGBA{168, 163, 156, 255}, {}, {}}}},
			{kind = .Rock_Spire, weight = 1, tint = {stone = {RGBA{106, 101, 96, 255}, RGBA{138, 133, 128, 255}}, accent = {{}, RGBA{58, 56, 53, 255}, {}}}},
			{kind = .Crystal_Cluster, weight = 0.5, scale = 0.6, variant = 1, tint = {accent = {RGBA{200, 184, 74, 255}, RGBA{200, 184, 74, 255}, RGBA{168, 163, 156, 255}}, stone = {RGBA{58, 56, 53, 255}, {}}}},
			{kind = .Impact_Crater, weight = 0.7, tint = {stone = {RGBA{106, 101, 96, 255}, RGBA{58, 56, 53, 255}}}},
		},
		small = {
			{kind = .Dead_Shrub, weight = 3, tint = {wood = {RGBA{58, 56, 53, 255}, RGBA{106, 101, 96, 255}}}},
			{kind = .Pebbles, weight = 2, tint = {stone = {RGBA{106, 101, 96, 255}, RGBA{58, 56, 53, 255}}}},
		},
		large_spacing = 18, small_spacing = 6, large_density = 0.45, small_density = 0.3,
	},
	.Alien_Jungle = {
		name = "Alien jungle", solid = RGBA{0, 184, 154, 255},
		palette = {{RGBA{0, 184, 154, 255}, 30}, {RGBA{0, 122, 104, 255}, 25}, {RGBA{94, 242, 200, 255}, 12}, {RGBA{122, 74, 154, 255}, 13}, {RGBA{58, 42, 90, 255}, 20}},
		climate = {moisture = 0.9, heat = 0.7, vigor = 0.95, wind = 0.6},
		large = {
			{kind = .Alien_Tree, weight = 4, tint = {wood = {RGBA{58, 42, 90, 255}, {}}, accent = {RGBA{94, 242, 200, 255}, {}, {}}}},
			{kind = .Jungle_Tree, weight = 2, tint = {foliage = {RGBA{0, 184, 154, 255}, RGBA{0, 122, 104, 255}, RGBA{94, 242, 200, 255}}, wood = {RGBA{58, 42, 90, 255}, {}}, accent = {RGBA{122, 74, 154, 255}, {}, {}}}},
			{kind = .Giant_Mushroom, weight = 1, tint = {accent = {RGBA{122, 74, 154, 255}, RGBA{94, 242, 200, 255}, RGBA{58, 42, 90, 255}}, wood = {RGBA{0, 122, 104, 255}, {}}}},
		},
		small = {
			{kind = .Tentacle_Plant, weight = 3},
			{kind = .Jungle_Plant, weight = 3, tint = {foliage = {RGBA{0, 184, 154, 255}, RGBA{0, 122, 104, 255}, RGBA{58, 42, 90, 255}}}},
			{kind = .Fern, weight = 1, tint = {foliage = {RGBA{122, 74, 154, 255}, RGBA{0, 122, 104, 255}, {}}}},
			{kind = .Spore_Pods, weight = 2, tint = {foliage = {RGBA{0, 122, 104, 255}, {}, {}}, accent = {RGBA{94, 242, 200, 255}, RGBA{122, 74, 154, 255}, {}}}},
		},
		large_spacing = 12, small_spacing = 4, large_density = 0.55, small_density = 0.55,
	},
	.Alien_Desert = {
		name = "Alien desert", solid = RGBA{154, 106, 200, 255},
		palette = {{RGBA{154, 106, 200, 255}, 35}, {RGBA{122, 74, 168, 255}, 25}, {RGBA{200, 168, 232, 255}, 15}, {RGBA{74, 42, 106, 255}, 15}, {RGBA{94, 242, 232, 255}, 10}},
		climate = {moisture = 0.1, heat = 0.9, vigor = 0.6, wind = 1.2},
		large = {
			{kind = .Crystal_Cluster, weight = 3, tint = {accent = {RGBA{94, 242, 232, 255}, RGBA{200, 168, 232, 255}, RGBA{94, 242, 232, 255}}, stone = {RGBA{74, 42, 106, 255}, {}}}},
			{kind = .Rock_Spire, weight = 2, tint = {stone = {RGBA{122, 74, 168, 255}, RGBA{74, 42, 106, 255}}, accent = {{}, RGBA{200, 168, 232, 255}, {}}}},
			{kind = .Boulder, weight = 1, tint = {stone = {RGBA{122, 74, 168, 255}, RGBA{74, 42, 106, 255}}, foliage = {RGBA{200, 168, 232, 255}, {}, {}}}},
			{kind = .Saguaro, weight = 1, tint = {foliage = {RGBA{74, 42, 106, 255}, RGBA{122, 74, 168, 255}, {}}, accent = {RGBA{94, 242, 232, 255}, {}, {}}}},
		},
		small = {
			{kind = .Tentacle_Plant, weight = 2, scale = 0.7, tint = {foliage = {RGBA{74, 42, 106, 255}, RGBA{122, 74, 168, 255}, {}}, accent = {RGBA{94, 242, 232, 255}, {}, {}}}},
			{kind = .Barrel_Cactus, weight = 2, tint = {foliage = {RGBA{122, 74, 168, 255}, RGBA{74, 42, 106, 255}, {}}, accent = {RGBA{94, 242, 232, 255}, {}, {}}}},
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{122, 74, 168, 255}, RGBA{200, 168, 232, 255}}}},
		},
		large_spacing = 20, small_spacing = 6, large_density = 0.45, small_density = 0.35,
	},
	.Fungal = {
		name = "Fungal", solid = RGBA{200, 58, 74, 255},
		palette = {{RGBA{200, 58, 74, 255}, 25}, {RGBA{232, 216, 184, 255}, 20}, {RGBA{242, 232, 216, 255}, 15}, {RGBA{58, 154, 138, 255}, 15}, {RGBA{90, 58, 74, 255}, 25}},
		climate = {moisture = 0.85, heat = 0.5, vigor = 0.85, wind = 0.5},
		large = {
			{kind = .Giant_Mushroom, weight = 3, tint = {accent = {RGBA{200, 58, 74, 255}, RGBA{242, 232, 216, 255}, RGBA{232, 216, 184, 255}}, wood = {RGBA{232, 216, 184, 255}, {}}}},
			{kind = .Giant_Mushroom, weight = 2, scale = 1.3, tint = {accent = {RGBA{58, 154, 138, 255}, RGBA{242, 232, 216, 255}, RGBA{90, 58, 74, 255}}, wood = {RGBA{242, 232, 216, 255}, {}}}},
			{kind = .Oak, ranges = {vigor = {0, 0.1}}, weight = 0.5, tint = {wood = {RGBA{90, 58, 74, 255}, {}}}},
		},
		small = {
			{kind = .Mushrooms, weight = 5, tint = {accent = {RGBA{200, 58, 74, 255}, RGBA{242, 232, 216, 255}, {}}, wood = {RGBA{232, 216, 184, 255}, {}}}},
			{kind = .Mushrooms, weight = 2, tint = {accent = {RGBA{58, 154, 138, 255}, RGBA{232, 216, 184, 255}, {}}, wood = {RGBA{242, 232, 216, 255}, {}}}},
			{kind = .Tentacle_Plant, weight = 1, scale = 0.6, tint = {foliage = {RGBA{90, 58, 74, 255}, RGBA{200, 58, 74, 255}, {}}, accent = {RGBA{58, 154, 138, 255}, {}, {}}}},
			{kind = .Spore_Pods, weight = 2, tint = {foliage = {RGBA{90, 58, 74, 255}, {}, {}}, accent = {RGBA{200, 58, 74, 255}, RGBA{58, 154, 138, 255}, {}}}},
		},
		large_spacing = 12, small_spacing = 4, large_density = 0.55, small_density = 0.55,
	},
	.Crystal = {
		name = "Crystal", solid = RGBA{94, 216, 242, 255},
		palette = {{RGBA{94, 216, 242, 255}, 25}, {RGBA{154, 94, 242, 255}, 20}, {RGBA{232, 232, 242, 255}, 20}, {RGBA{58, 58, 74, 255}, 25}, {RGBA{184, 242, 255, 255}, 10}},
		climate = {moisture = 0.3, heat = 0.4, vigor = 0.6, wind = 0.8},
		large = {
			{kind = .Crystal_Cluster, weight = 5, scale = 1.4, tint = {accent = {RGBA{94, 216, 242, 255}, RGBA{154, 94, 242, 255}, RGBA{232, 232, 242, 255}}, stone = {RGBA{58, 58, 74, 255}, {}}}},
			{kind = .Boulder, weight = 1, tint = {stone = {RGBA{58, 58, 74, 255}, RGBA{40, 40, 52, 255}}, foliage = {RGBA{184, 242, 255, 255}, {}, {}}}},
		},
		small = {
			{kind = .Crystal_Cluster, weight = 4, scale = 0.45, tint = {accent = {RGBA{184, 242, 255, 255}, RGBA{154, 94, 242, 255}, RGBA{94, 216, 242, 255}}, stone = {RGBA{58, 58, 74, 255}, {}}}},
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{58, 58, 74, 255}, RGBA{232, 232, 242, 255}}}},
		},
		large_spacing = 14, small_spacing = 5, large_density = 0.45, small_density = 0.4,
	},
	.Lava_Field = {
		name = "Lava field", solid = RGBA{26, 26, 30, 255},
		palette = {{RGBA{26, 26, 30, 255}, 40}, {RGBA{58, 42, 36, 255}, 20}, {RGBA{242, 84, 26, 255}, 15}, {RGBA{255, 184, 74, 255}, 8}, {RGBA{90, 90, 96, 255}, 17}},
		climate = {moisture = 0.05, heat = 0.95, vigor = 0.3, fire = {0.4, 0.9}, wind = 1},
		large = {
			{kind = .Lava_Rock, weight = 4, tint = {stone = {RGBA{26, 26, 30, 255}, RGBA{58, 42, 36, 255}}, accent = {RGBA{242, 84, 26, 255}, {}, {}}}},
			{kind = .Basalt_Columns, weight = 3, tint = {stone = {RGBA{26, 26, 30, 255}, RGBA{58, 42, 36, 255}}}},
			{kind = .Spruce, ranges = {burn = {0.85, 1}}, weight = 0.5, tint = {accent = {RGBA{255, 184, 74, 255}, {}, {}}}},
			{kind = .Obsidian_Shards, weight = 2, tint = {stone = {RGBA{26, 26, 30, 255}, RGBA{58, 42, 36, 255}}}},
		},
		small = {
			{kind = .Lava_Rock, weight = 3, scale = 0.4, tint = {stone = {RGBA{26, 26, 30, 255}, RGBA{90, 90, 96, 255}}, accent = {RGBA{255, 184, 74, 255}, {}, {}}}},
			{kind = .Pebbles, weight = 2, tint = {stone = {RGBA{26, 26, 30, 255}, RGBA{58, 42, 36, 255}}, accent = {{}, RGBA{90, 90, 96, 255}, {}}}},
		},
		large_spacing = 14, small_spacing = 6, large_density = 0.45, small_density = 0.35,
	},
	.Toxic = {
		name = "Toxic", solid = RGBA{122, 216, 26, 255},
		palette = {{RGBA{122, 216, 26, 255}, 30}, {RGBA{58, 168, 74, 255}, 20}, {RGBA{232, 232, 58, 255}, 12}, {RGBA{74, 90, 42, 255}, 23}, {RGBA{138, 74, 26, 255}, 15}},
		climate = {moisture = 0.8, heat = 0.6, vigor = 0.55, wind = 0.8},
		large = {
			{kind = .Oak, ranges = {vigor = {0, 0.1}}, weight = 2, tint = {wood = {RGBA{138, 74, 26, 255}, {}}}},
			{kind = .Giant_Mushroom, weight = 2, tint = {accent = {RGBA{122, 216, 26, 255}, RGBA{232, 232, 58, 255}, RGBA{74, 90, 42, 255}}, wood = {RGBA{232, 232, 58, 255}, {}}}},
			{kind = .Willow, weight = 1, tint = {foliage = {RGBA{122, 216, 26, 255}, RGBA{58, 168, 74, 255}, RGBA{74, 90, 42, 255}}, wood = {RGBA{138, 74, 26, 255}, {}}}},
		},
		small = {
			{kind = .Mushrooms, weight = 3, tint = {accent = {RGBA{122, 216, 26, 255}, RGBA{232, 232, 58, 255}, {}}, wood = {RGBA{74, 90, 42, 255}, {}}}},
			{kind = .Tentacle_Plant, weight = 2, scale = 0.7, tint = {foliage = {RGBA{74, 90, 42, 255}, RGBA{58, 168, 74, 255}, {}}, accent = {RGBA{232, 232, 58, 255}, {}, {}}}},
			{kind = .Reeds, weight = 2, tint = {foliage = {RGBA{58, 168, 74, 255}, {}, {}}, wood = {RGBA{138, 74, 26, 255}, {}}}},
			{kind = .Dead_Shrub, weight = 1, tint = {wood = {RGBA{74, 90, 42, 255}, RGBA{138, 74, 26, 255}}}},
			{kind = .Spore_Pods, weight = 2, tint = {foliage = {RGBA{58, 168, 74, 255}, {}, {}}, accent = {RGBA{122, 216, 26, 255}, RGBA{232, 232, 58, 255}, {}}}},
		},
		large_spacing = 14, small_spacing = 4, large_density = 0.45, small_density = 0.55,
	},
	.Ice_Planet = {
		name = "Ice planet", solid = RGBA{168, 232, 242, 255},
		palette = {{RGBA{168, 232, 242, 255}, 35}, {RGBA{232, 244, 250, 255}, 25}, {RGBA{42, 106, 154, 255}, 15}, {RGBA{216, 242, 255, 255}, 15}, {RGBA{58, 74, 90, 255}, 10}},
		climate = {moisture = 0.3, heat = 0, vigor = 0.6, snow = 0.7, wind = 1.3},
		snow = RGBA{232, 244, 250, 255},
		large = {
			{kind = .Crystal_Cluster, weight = 4, scale = 1.2, tint = {accent = {RGBA{168, 232, 242, 255}, RGBA{216, 242, 255, 255}, RGBA{42, 106, 154, 255}}, stone = {RGBA{58, 74, 90, 255}, {}}}},
			{kind = .Rock_Spire, weight = 2, tint = {stone = {RGBA{42, 106, 154, 255}, RGBA{58, 74, 90, 255}}, accent = {{}, RGBA{168, 232, 242, 255}, {}}}},
			{kind = .Boulder, weight = 2, tint = {stone = {RGBA{58, 74, 90, 255}, RGBA{42, 106, 154, 255}}}},
			{kind = .Spruce, weight = 1, tint = {foliage = {RGBA{42, 106, 154, 255}, RGBA{58, 74, 90, 255}, RGBA{42, 106, 154, 255}}, wood = {RGBA{58, 74, 90, 255}, {}}}},
			{kind = .Ice_Spikes, weight = 3, tint = {accent = {RGBA{168, 232, 242, 255}, RGBA{216, 242, 255, 255}, RGBA{232, 244, 250, 255}}, stone = {RGBA{42, 106, 154, 255}, {}}}},
		},
		small = {
			{kind = .Pebbles, weight = 2, tint = {stone = {RGBA{58, 74, 90, 255}, RGBA{216, 242, 255, 255}}}},
			{kind = .Crystal_Cluster, weight = 2, scale = 0.45, tint = {accent = {RGBA{216, 242, 255, 255}, RGBA{168, 232, 242, 255}, RGBA{42, 106, 154, 255}}, stone = {RGBA{58, 74, 90, 255}, {}}}},
			{kind = .Snow_Drift, weight = 2, tint = {stone = {RGBA{232, 244, 250, 255}, RGBA{216, 242, 255, 255}}}},
		},
		large_spacing = 16, small_spacing = 6, large_density = 0.5, small_density = 0.35,
	},
	.Blood_Marsh = {
		name = "Blood marsh", solid = RGBA{122, 20, 32, 255},
		palette = {{RGBA{122, 20, 32, 255}, 30}, {RGBA{58, 10, 18, 255}, 25}, {RGBA{200, 106, 90, 255}, 12}, {RGBA{74, 42, 42, 255}, 20}, {RGBA{216, 207, 192, 255}, 13}},
		climate = {moisture = 0.9, heat = 0.5, vigor = 0.6, wind = 0.7},
		large = {
			{kind = .Willow, weight = 3, tint = {foliage = {RGBA{122, 20, 32, 255}, RGBA{58, 10, 18, 255}, RGBA{200, 106, 90, 255}}, wood = {RGBA{74, 42, 42, 255}, {}}}},
			{kind = .Oak, ranges = {vigor = {0, 0.1}}, weight = 2, tint = {wood = {RGBA{216, 207, 192, 255}, {}}}}, // bone-white
			{kind = .Grave, weight = 0.5, tint = {stone = {RGBA{216, 207, 192, 255}, RGBA{58, 10, 18, 255}}, wood = {RGBA{74, 42, 42, 255}, {}}, foliage = {RGBA{122, 20, 32, 255}, {}, {}}}},
		},
		small = {
			{kind = .Reeds, weight = 4, tint = {foliage = {RGBA{122, 20, 32, 255}, {}, {}}, wood = {RGBA{58, 10, 18, 255}, {}}}},
			{kind = .Mushrooms, weight = 2, tint = {accent = {RGBA{200, 106, 90, 255}, RGBA{216, 207, 192, 255}, {}}, wood = {RGBA{216, 207, 192, 255}, {}}}},
			{kind = .Fern, weight = 1, tint = {foliage = {RGBA{122, 20, 32, 255}, RGBA{74, 42, 42, 255}, {}}}},
		},
		large_spacing = 14, small_spacing = 3.5, large_density = 0.45, small_density = 0.55,
	},
	.Graveyard = {
		name = "Graveyard", solid = RGBA{122, 122, 114, 255},
		palette = {{RGBA{122, 122, 114, 255}, 30}, {RGBA{74, 107, 58, 255}, 20}, {RGBA{74, 64, 56, 255}, 25}, {RGBA{184, 184, 172, 255}, 15}, {RGBA{46, 46, 52, 255}, 10}},
		climate = {moisture = 0.5, heat = 0.45, vigor = 0.5, wind = 0.9},
		large = {
			{kind = .Grave, weight = 6, tint = {stone = {RGBA{184, 184, 172, 255}, RGBA{46, 46, 52, 255}}, wood = {RGBA{74, 64, 56, 255}, {}}, foliage = {RGBA{74, 107, 58, 255}, {}, {}}}},
			{kind = .Oak, ranges = {vigor = {0, 0.1}}, weight = 2, tint = {wood = {RGBA{46, 46, 52, 255}, {}}}},
			{kind = .Standing_Stones, weight = 0.5, tint = {stone = {RGBA{122, 122, 114, 255}, {}}, accent = {RGBA{74, 107, 58, 255}, {}, {}}}},
		},
		small = {
			{kind = .Grass_Tuft, weight = 3, tint = {foliage = {RGBA{74, 107, 58, 255}, RGBA{58, 90, 46, 255}, RGBA{122, 122, 114, 255}}}},
			{kind = .Mushrooms, weight = 1, tint = {accent = {RGBA{184, 184, 172, 255}, RGBA{122, 122, 114, 255}, {}}, wood = {RGBA{184, 184, 172, 255}, {}}}},
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{122, 122, 114, 255}, RGBA{74, 64, 56, 255}}}},
		},
		large_spacing = 9, small_spacing = 4, large_density = 0.6, small_density = 0.4,
	},
	.Gas_Giant = {
		name = "Gas giant", solid = RGBA{232, 216, 184, 255},
		palette = {{RGBA{232, 216, 184, 255}, 30}, {RGBA{216, 178, 140, 255}, 25}, {RGBA{194, 150, 110, 255}, 20}, {RGBA{168, 120, 90, 255}, 15}, {RGBA{230, 120, 60, 255}, 10}},
		climate = {moisture = 0.4, heat = 0.45, vigor = 0.7, wind = 1.5},
		large = {
			{kind = .Alien_Tree, weight = 3, tint = {foliage = {RGBA{216, 178, 140, 255}, RGBA{232, 216, 184, 255}, RGBA{194, 150, 110, 255}}, wood = {RGBA{168, 120, 90, 255}, {}}, accent = {RGBA{230, 120, 60, 255}, {}, {}}}},
			{kind = .Tentacle_Plant, weight = 3, tint = {foliage = {RGBA{194, 150, 110, 255}, RGBA{216, 178, 140, 255}, {}}, accent = {RGBA{230, 120, 60, 255}, {}, {}}}},
			{kind = .Crystal_Cluster, weight = 0.5, scale = 0.8, variant = 1, tint = {accent = {RGBA{232, 216, 184, 255}, RGBA{216, 178, 140, 255}, RGBA{232, 216, 184, 255}}, stone = {RGBA{168, 120, 90, 255}, {}}}}, // ammonia ice
		},
		small = {
			{kind = .Pebbles, weight = 2, tint = {stone = {RGBA{194, 150, 110, 255}, RGBA{168, 120, 90, 255}}, accent = {{}, RGBA{216, 178, 140, 255}, {}}}},
			{kind = .Grass_Tuft, weight = 3, tint = {foliage = {RGBA{216, 178, 140, 255}, RGBA{194, 150, 110, 255}, RGBA{232, 216, 184, 255}}}},
			{kind = .Spore_Pods, weight = 1.5, variant = 1, tint = {foliage = {RGBA{168, 120, 90, 255}, {}, {}}, accent = {RGBA{230, 120, 60, 255}, RGBA{232, 216, 184, 255}, {}}}},
		},
		large_spacing = 22, small_spacing = 6, large_density = 0.4, small_density = 0.35,
	},
	.Cratered_Moon = {
		name = "Cratered moon", solid = RGBA{168, 168, 170, 255},
		palette = {{RGBA{168, 168, 170, 255}, 40}, {RGBA{200, 200, 200, 255}, 20}, {RGBA{122, 122, 128, 255}, 15}, {RGBA{90, 90, 96, 255}, 15}, {RGBA{220, 220, 224, 255}, 10}},
		climate = {moisture = 0, heat = 0.3, vigor = 0.1, wind = 0.2},
		large = {
			{kind = .Boulder, weight = 3, tint = {stone = {RGBA{122, 122, 128, 255}, RGBA{90, 90, 96, 255}}, foliage = {RGBA{168, 168, 170, 255}, {}, {}}}},
			{kind = .Rock_Cluster, weight = 2, tint = {stone = {RGBA{168, 168, 170, 255}, RGBA{122, 122, 128, 255}}, foliage = {RGBA{200, 200, 200, 255}, {}, {}}}},
			{kind = .Impact_Crater, weight = 0.7, tint = {stone = {RGBA{122, 122, 128, 255}, RGBA{90, 90, 96, 255}}}},
		},
		small = {
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{122, 122, 128, 255}, RGBA{200, 200, 200, 255}}, accent = {{}, RGBA{90, 90, 96, 255}, {}}}},
		},
		large_spacing = 24, small_spacing = 7, large_density = 0.35, small_density = 0.25,
	},
	.Coral_Atoll = {
		name = "Coral atoll", solid = RGBA{242, 236, 210, 255},
		palette = {{RGBA{242, 236, 210, 255}, 30}, {RGBA{64, 200, 230, 255}, 25}, {RGBA{150, 120, 90, 255}, 20}, {RGBA{60, 160, 60, 255}, 15}, {RGBA{250, 250, 240, 255}, 10}},
		climate = {moisture = 0.8, heat = 0.8, vigor = 0.9, wind = 1.1},
		large = {
			{kind = .Palm, weight = 3, tint = {foliage = {RGBA{60, 160, 60, 255}, RGBA{80, 180, 70, 255}, RGBA{60, 160, 60, 255}}, wood = {RGBA{150, 120, 90, 255}, {}}}},
			{kind = .Tentacle_Plant, weight = 2, tint = {foliage = {RGBA{242, 120, 140, 255}, RGBA{250, 160, 170, 255}, {}}, accent = {RGBA{64, 200, 230, 255}, {}, {}}}}, // coral
			{kind = .Jungle_Plant, weight = 2, scale = 1.3, tint = {foliage = {RGBA{64, 200, 230, 255}, RGBA{40, 170, 200, 255}, RGBA{242, 120, 140, 255}}}}, // fan coral
		},
		small = {
			{kind = .Reeds, weight = 3, tint = {foliage = {RGBA{60, 160, 60, 255}, {}, {}}, wood = {RGBA{150, 120, 90, 255}, {}}}},
			{kind = .Pebbles, weight = 2, tint = {stone = {RGBA{250, 250, 240, 255}, RGBA{242, 120, 140, 255}}, accent = {{}, RGBA{64, 200, 230, 255}, {}}}}, // shells
			{kind = .Flower_Patch, weight = 2, tint = {foliage = {RGBA{60, 160, 60, 255}, RGBA{40, 170, 200, 255}, {}}, accent = {RGBA{242, 120, 140, 255}, RGBA{64, 200, 230, 255}, RGBA{250, 250, 240, 255}}}},
		},
		large_spacing = 18, small_spacing = 5, large_density = 0.45, small_density = 0.45,
	},
	.Mushroom_World = {
		name = "Mushroom world", solid = RGBA{200, 60, 70, 255},
		palette = {{RGBA{200, 60, 70, 255}, 30}, {RGBA{240, 220, 200, 255}, 10}, {RGBA{120, 180, 160, 255}, 8}, {RGBA{250, 240, 250, 255}, 22}, {RGBA{90, 60, 100, 255}, 30}},
		climate = {moisture = 0.9, heat = 0.45, vigor = 0.85, wind = 0.5},
		large = {
			{kind = .Giant_Mushroom, weight = 4, scale = 1.2, tint = {accent = {RGBA{200, 60, 70, 255}, RGBA{250, 240, 250, 255}, RGBA{240, 220, 200, 255}}, wood = {RGBA{240, 220, 200, 255}, {}}}},
			{kind = .Giant_Mushroom, weight = 2, tint = {accent = {RGBA{120, 180, 160, 255}, RGBA{250, 240, 250, 255}, RGBA{90, 60, 100, 255}}, wood = {RGBA{250, 240, 250, 255}, {}}}},
			{kind = .Giant_Mushroom, weight = 1, scale = 0.7, tint = {accent = {RGBA{90, 60, 100, 255}, RGBA{120, 180, 160, 255}, RGBA{240, 220, 200, 255}}, wood = {RGBA{240, 220, 200, 255}, {}}}},
		},
		small = {
			{kind = .Mushrooms, weight = 4, tint = {accent = {RGBA{200, 60, 70, 255}, RGBA{250, 240, 250, 255}, {}}, wood = {RGBA{240, 220, 200, 255}, {}}}},
			{kind = .Mushrooms, weight = 2, tint = {accent = {RGBA{120, 180, 160, 255}, RGBA{240, 220, 200, 255}, {}}, wood = {RGBA{250, 240, 250, 255}, {}}}},
			{kind = .Fern, weight = 2, tint = {foliage = {RGBA{90, 60, 100, 255}, RGBA{120, 180, 160, 255}, {}}}},
			{kind = .Spore_Pods, weight = 2, tint = {foliage = {RGBA{90, 60, 100, 255}, {}, {}}, accent = {RGBA{200, 60, 70, 255}, RGBA{120, 180, 160, 255}, {}}}},
		},
		large_spacing = 12, small_spacing = 4, large_density = 0.6, small_density = 0.55,
	},
	.Shattered_Earth = {
		name = "Shattered earth", solid = RGBA{30, 28, 30, 255},
		palette = {{RGBA{30, 28, 30, 255}, 40}, {RGBA{200, 120, 60, 255}, 20}, {RGBA{120, 60, 40, 255}, 15}, {RGBA{60, 50, 45, 255}, 15}, {RGBA{20, 20, 24, 255}, 10}},
		climate = {moisture = 0.1, heat = 0.7, vigor = 0.3, fire = {0, 0.3}, wind = 1},
		large = {
			{kind = .Basalt_Columns, weight = 3, tint = {stone = {RGBA{30, 28, 30, 255}, RGBA{60, 50, 45, 255}}}},
			{kind = .Rock_Spire, weight = 2, tint = {stone = {RGBA{60, 50, 45, 255}, RGBA{30, 28, 30, 255}}, accent = {RGBA{200, 120, 60, 255}, RGBA{120, 60, 40, 255}, {}}}}, // glowing seams
			{kind = .Lava_Rock, weight = 2, tint = {stone = {RGBA{30, 28, 30, 255}, RGBA{60, 50, 45, 255}}, accent = {RGBA{200, 120, 60, 255}, {}, {}}}},
			{kind = .Obsidian_Shards, weight = 2, tint = {stone = {RGBA{30, 28, 30, 255}, RGBA{60, 50, 45, 255}}}},
		},
		small = {
			{kind = .Pebbles, weight = 3, tint = {stone = {RGBA{60, 50, 45, 255}, RGBA{20, 20, 24, 255}}, accent = {{}, RGBA{120, 60, 40, 255}, {}}}},
			{kind = .Dead_Shrub, weight = 1, tint = {wood = {RGBA{60, 50, 45, 255}, RGBA{120, 60, 40, 255}}}},
		},
		large_spacing = 16, small_spacing = 6, large_density = 0.5, small_density = 0.3,
	},
	.Glass_Desert = {
		name = "Glass desert", solid = RGBA{220, 230, 200, 255},
		palette = {{RGBA{220, 230, 200, 255}, 35}, {RGBA{240, 240, 230, 255}, 25}, {RGBA{200, 210, 180, 255}, 20}, {RGBA{160, 200, 220, 255}, 12}, {RGBA{250, 250, 255, 255}, 8}},
		climate = {moisture = 0.05, heat = 0.9, vigor = 0.5, wind = 1.2},
		large = {
			{kind = .Crystal_Cluster, weight = 3, variant = 1, tint = {accent = {RGBA{250, 250, 255, 255}, RGBA{160, 200, 220, 255}, RGBA{240, 240, 230, 255}}, stone = {RGBA{200, 210, 180, 255}, {}}}},
			{kind = .Rock_Spire, weight = 2, tint = {stone = {RGBA{200, 210, 180, 255}, RGBA{160, 200, 220, 255}}, accent = {{}, RGBA{240, 240, 230, 255}, {}}}},
			{kind = .Obsidian_Shards, weight = 2, tint = {stone = {RGBA{250, 250, 255, 255}, RGBA{160, 200, 220, 255}}}}, // pale glass
		},
		small = {
			{kind = .Pebbles, weight = 4, tint = {stone = {RGBA{240, 240, 230, 255}, RGBA{160, 200, 220, 255}}, accent = {{}, RGBA{250, 250, 255, 255}, {}}}},
			{kind = .Barrel_Cactus, weight = 0.5},
		},
		large_spacing = 22, small_spacing = 6, large_density = 0.45, small_density = 0.35,
	},
	.Storm_World = {
		name = "Storm world", solid = RGBA{60, 64, 70, 255},
		palette = {{RGBA{60, 64, 70, 255}, 35}, {RGBA{150, 170, 190, 255}, 20}, {RGBA{40, 44, 50, 255}, 15}, {RGBA{200, 220, 240, 255}, 15}, {RGBA{90, 110, 130, 255}, 15}},
		climate = {moisture = 0.6, heat = 0.4, vigor = 0.5, wind = 1.6},
		large = {
			{kind = .Oak, ranges = {vigor = {0, 0.1}}, weight = 2, tint = {wood = {RGBA{40, 44, 50, 255}, {}}}},
			{kind = .Spruce, ranges = {vigor = {0, 0.1}, burn = {0.3, 0.7}}, weight = 1}, // lightning-struck
			{kind = .Standing_Stones, weight = 1, tint = {stone = {RGBA{90, 110, 130, 255}, {}}, accent = {RGBA{150, 170, 190, 255}, {}, {}}}},
			{kind = .Boulder, weight = 2, tint = {stone = {RGBA{60, 64, 70, 255}, RGBA{40, 44, 50, 255}}, foliage = {RGBA{90, 110, 130, 255}, {}, {}}}},
			{kind = .Cairn, weight = 1, tint = {stone = {RGBA{90, 110, 130, 255}, RGBA{40, 44, 50, 255}}}},
		},
		small = {
			{kind = .Grass_Tuft, weight = 3, tint = {foliage = {RGBA{90, 110, 130, 255}, RGBA{60, 64, 70, 255}, RGBA{150, 170, 190, 255}}}},
			{kind = .Dead_Shrub, weight = 2, tint = {wood = {RGBA{40, 44, 50, 255}, RGBA{90, 110, 130, 255}}}},
		},
		large_spacing = 18, small_spacing = 5, large_density = 0.45, small_density = 0.4,
	},
	.Ember_Wastes = {
		name = "Ember wastes", solid = RGBA{25, 24, 28, 255},
		palette = {{RGBA{25, 24, 28, 255}, 36}, {RGBA{40, 36, 40, 255}, 28}, {RGBA{150, 80, 60, 255}, 14}, {RGBA{230, 130, 40, 255}, 14}, {RGBA{255, 200, 80, 255}, 8}},
		climate = {moisture = 0.05, heat = 0.9, vigor = 0.3, fire = {0.5, 1}, wind = 1},
		large = {
			{kind = .Oak, ranges = {burn = {0.85, 1}}, weight = 3},
			{kind = .Spruce, ranges = {burn = {0.85, 1}}, weight = 1},
			{kind = .Lava_Rock, weight = 3, tint = {stone = {RGBA{25, 24, 28, 255}, RGBA{40, 36, 40, 255}}, accent = {RGBA{230, 130, 40, 255}, {}, {}}}},
			{kind = .Obsidian_Shards, weight = 2, tint = {stone = {RGBA{25, 24, 28, 255}, RGBA{40, 36, 40, 255}}}},
		},
		small = {
			{kind = .Pebbles, weight = 3, tint = {stone = {RGBA{40, 36, 40, 255}, RGBA{25, 24, 28, 255}}, accent = {{}, RGBA{150, 80, 60, 255}, {}}}},
			{kind = .Dead_Shrub, weight = 2, tint = {wood = {RGBA{25, 24, 28, 255}, RGBA{150, 80, 60, 255}}}},
		},
		large_spacing = 14, small_spacing = 6, large_density = 0.5, small_density = 0.35,
	},
	.Crevasse_Glacier = {
		name = "Crevasse glacier", solid = RGBA{240, 248, 255, 255},
		palette = {{RGBA{240, 248, 255, 255}, 35}, {RGBA{200, 230, 245, 255}, 25}, {RGBA{120, 170, 220, 255}, 15}, {RGBA{170, 210, 240, 255}, 15}, {RGBA{90, 140, 200, 255}, 10}},
		climate = {moisture = 0.4, heat = 0, vigor = 0.5, snow = 0.8, wind = 1.3},
		snow = RGBA{240, 248, 255, 255},
		large = {
			{kind = .Crystal_Cluster, weight = 3, scale = 1.2, variant = 1, tint = {accent = {RGBA{170, 210, 240, 255}, RGBA{120, 170, 220, 255}, RGBA{200, 230, 245, 255}}, stone = {RGBA{90, 140, 200, 255}, {}}}},
			{kind = .Boulder, weight = 2, tint = {stone = {RGBA{120, 170, 220, 255}, RGBA{90, 140, 200, 255}}}},
			{kind = .Ice_Spikes, weight = 2, tint = {accent = {RGBA{170, 210, 240, 255}, RGBA{120, 170, 220, 255}, RGBA{200, 230, 245, 255}}, stone = {RGBA{90, 140, 200, 255}, {}}}},
		},
		small = {
			{kind = .Pebbles, weight = 1, tint = {stone = {RGBA{170, 210, 240, 255}, RGBA{90, 140, 200, 255}}}},
			{kind = .Snow_Drift, weight = 2, tint = {stone = {RGBA{240, 248, 255, 255}, RGBA{200, 230, 245, 255}}}},
		},
		large_spacing = 18, small_spacing = 7, large_density = 0.45, small_density = 0.25,
	},
	.Pillar_Forest = {
		name = "Pillar forest", solid = RGBA{60, 140, 70, 255},
		palette = {{RGBA{60, 140, 70, 255}, 38}, {RGBA{150, 160, 130, 255}, 15}, {RGBA{130, 140, 135, 255}, 22}, {RGBA{200, 190, 180, 255}, 8}, {RGBA{80, 90, 95, 255}, 17}},
		climate = {moisture = 0.75, heat = 0.5, vigor = 0.9, wind = 0.7},
		large = {
			{kind = .Rock_Spire, weight = 3, scale = 1.4, tint = {stone = {RGBA{130, 140, 135, 255}, RGBA{80, 90, 95, 255}}, foliage = {RGBA{60, 140, 70, 255}, {}, {}}, accent = {{}, RGBA{150, 160, 130, 255}, {}}}}, // mossy pillar
			{kind = .Spruce, weight = 2, tint = {foliage = {RGBA{60, 140, 70, 255}, RGBA{50, 115, 60, 255}, RGBA{60, 140, 70, 255}}, wood = {RGBA{80, 90, 95, 255}, {}}}},
			{kind = .Jungle_Tree, weight = 2, tint = {foliage = {RGBA{60, 140, 70, 255}, RGBA{150, 160, 130, 255}, RGBA{50, 115, 60, 255}}, wood = {RGBA{80, 90, 95, 255}, {}}}},
		},
		small = {
			{kind = .Fern, weight = 3, tint = {foliage = {RGBA{60, 140, 70, 255}, RGBA{150, 160, 130, 255}, {}}}},
			{kind = .Bush, weight = 1, scale = 0.7, tint = {foliage = {RGBA{60, 140, 70, 255}, RGBA{50, 115, 60, 255}, {}}, wood = {RGBA{80, 90, 95, 255}, {}}}},
			{kind = .Grass_Tuft, weight = 2, tint = {foliage = {RGBA{60, 140, 70, 255}, RGBA{150, 160, 130, 255}, RGBA{50, 115, 60, 255}}}},
		},
		large_spacing = 12, small_spacing = 4, large_density = 0.55, small_density = 0.5,
	},
}
