package asset2bls

import "core:math"

// High level entry point: one enum value per asset model.
Asset_Kind :: enum u8 {
	// trees
	Oak,
	Birch,
	Willow,
	Acacia,
	Spruce,
	Palm,
	Cherry,
	Maple,
	// rocks
	Boulder,
	Rock_Cluster,
	Rock_Spire,
	// foliage
	Bush,
	Berry_Bush,
	Flowering_Bush,
	Fern,
	Grass_Tuft,
	Reeds,
	// flora
	Tulip,
	Daisy,
	Sunflower,
	Lupine,
	Flower_Patch,
	Mushrooms,
	Giant_Mushroom,
	Saguaro,
	Barrel_Cactus,
	Prickly_Pear,
	Log,
	Stump,
	// biome extras
	Jungle_Tree,
	Baobab,
	Alien_Tree,
	Dead_Shrub,
	Termite_Mound,
	Basalt_Columns,
	Crystal_Cluster,
	Standing_Stones,
	Grave,
	Jungle_Plant,
	Tentacle_Plant,
	Lava_Rock,
	Pebbles,
	Ice_Spikes,
	Snow_Drift,
	Cairn,
	Obsidian_Shards,
	Impact_Crater,
	Spore_Pods,
}

ASSET_NAMES := [Asset_Kind]string {
	.Oak            = "Oak",
	.Birch          = "Birch",
	.Willow         = "Willow",
	.Acacia         = "Acacia",
	.Spruce         = "Spruce",
	.Palm           = "Palm",
	.Cherry         = "Cherry",
	.Maple          = "Maple",
	.Boulder        = "Boulder",
	.Rock_Cluster   = "Rock Cluster",
	.Rock_Spire     = "Rock Spire",
	.Bush           = "Bush",
	.Berry_Bush     = "Berry Bush",
	.Flowering_Bush = "Flowering Bush",
	.Fern           = "Fern",
	.Grass_Tuft     = "Grass Tuft",
	.Reeds          = "Reeds",
	.Tulip          = "Tulip",
	.Daisy          = "Daisy",
	.Sunflower      = "Sunflower",
	.Lupine         = "Lupine",
	.Flower_Patch   = "Flower Patch",
	.Mushrooms      = "Mushrooms",
	.Giant_Mushroom = "Giant Mushroom",
	.Saguaro        = "Saguaro",
	.Barrel_Cactus  = "Barrel Cactus",
	.Prickly_Pear   = "Prickly Pear",
	.Log            = "Log",
	.Stump          = "Stump",
	.Jungle_Tree    = "Jungle Tree",
	.Baobab         = "Baobab",
	.Alien_Tree     = "Alien Tree",
	.Dead_Shrub     = "Dead Shrub",
	.Termite_Mound  = "Termite Mound",
	.Basalt_Columns = "Basalt Columns",
	.Crystal_Cluster = "Crystal Cluster",
	.Standing_Stones = "Standing Stones",
	.Grave          = "Grave",
	.Jungle_Plant   = "Jungle Plant",
	.Tentacle_Plant = "Tentacle Plant",
	.Lava_Rock      = "Lava Rock",
	.Pebbles        = "Pebbles",
	.Ice_Spikes     = "Ice Spikes",
	.Snow_Drift     = "Snow Drift",
	.Cairn          = "Cairn",
	.Obsidian_Shards = "Obsidian Shards",
	.Impact_Crater  = "Impact Crater",
	.Spore_Pods     = "Spore Pods",
}

Generate_Options :: struct {
	colorset:  ^Colorset, // nil = Blockland's default colorset
	scale:     f32, // 0 or 1 = natural size; 2 = twice as large
	snow:      RGBA, // a > 0: cover upward faces with this colour (tundra, snowfields)
	collision: Collision, // generate(): .Auto makes small plants walk-through
	attrs:     Maybe(Attributes), // nil = DEFAULT_ATTRIBUTES (the presets as designed)
}

Collision :: enum u8 {
	Auto, // walk-through for small plants (WALK_THROUGH), solid otherwise
	Solid,
	Walk_Through,
}

// Kinds players should walk through rather than bump into.
WALK_THROUGH :: bit_set[Asset_Kind]{.Fern, .Grass_Tuft, .Reeds, .Tulip, .Daisy, .Sunflower, .Lupine, .Flower_Patch, .Mushrooms, .Dead_Shrub, .Jungle_Plant, .Spore_Pods}

// Sets the in-game collision flag of every brick.
asset_set_collision :: proc(a: ^Asset, solid: bool) {
	for &b in a.bricks {
		b.no_collide = !solid
	}
}

// Applies a collision mode for `kind` (see Collision).
apply_collision :: proc(a: ^Asset, kind: Asset_Kind, mode: Collision) {
	solid := mode == .Solid || (mode == .Auto && kind not_in WALK_THROUGH)
	asset_set_collision(a, solid)
}

// Package-level copy of the default colorset used when options.colorset is
// nil. Initialised at start-up and never written afterwards (thread safe).
@(private)
default_cs: Colorset

@(private, init)
init_default_colorset :: proc "contextless" () {
	default_cs.count = len(DEFAULT_COLORS)
	for i in 0 ..< COLORSET_SIZE {
		default_cs.colors[i] = i < len(DEFAULT_COLORS) ? DEFAULT_COLORS[i] : UNUSED_COLOR
	}
}

@(private)
opts_colorset :: proc(o: Generate_Options) -> ^Colorset {
	return o.colorset != nil ? o.colorset : &default_cs
}

@(private)
opts_scale :: proc(o: Generate_Options) -> f32 {
	return o.scale > 0 ? o.scale : 1
}

// Plants (other than trees, which handle age structurally) that grow with
// age: their overall scale follows age_size().
GROWS_WITH_AGE :: bit_set[Asset_Kind]{.Bush, .Berry_Bush, .Flowering_Bush, .Fern, .Reeds, .Saguaro, .Barrel_Cactus, .Prickly_Pear, .Giant_Mushroom, .Jungle_Plant, .Tentacle_Plant, .Dead_Shrub, .Termite_Mound}

// Scale for `kind` after age: opts.scale, times age_size for growing plants.
kind_scale :: proc(kind: Asset_Kind, o: Generate_Options) -> f32 {
	s := opts_scale(o)
	if kind in GROWS_WITH_AGE {
		// young plants are smaller, but never so small they vanish
		s *= max(age_size(opts_attrs(o).age), 0.5)
	}
	return s
}

// Generates any asset with its default parameters (randomised by `seed`),
// then applies the collision mode.
generate :: proc(kind: Asset_Kind, seed: u64, opts := Generate_Options{}, allocator := context.allocator) -> Asset {
	a := generate_raw(kind, seed, opts, allocator)
	apply_collision(&a, kind, opts.collision)
	return a
}

@(private)
generate_raw :: proc(kind: Asset_Kind, seed: u64, opts: Generate_Options, allocator := context.allocator) -> Asset {
	#partial switch kind {
	case .Oak, .Birch, .Willow, .Acacia, .Spruce, .Palm, .Cherry, .Maple:
		r := rng_make(seed, 1)
		return generate_tree(tree_params(TREE_FOR_KIND[kind], &r, kind_scale(kind, opts)), seed, opts, allocator)
	case .Boulder, .Rock_Cluster, .Rock_Spire:
		r := rng_make(seed, 2)
		return generate_rock(rock_params(ROCK_FOR_KIND[kind], &r, kind_scale(kind, opts)), seed, opts, allocator)
	case .Bush, .Berry_Bush, .Flowering_Bush:
		r := rng_make(seed, 3)
		return generate_bush(bush_params(BUSH_FOR_KIND[kind], &r, kind_scale(kind, opts)), seed, opts, allocator)
	case .Fern:
		return generate_fern(fern_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Grass_Tuft:
		return generate_grass(grass_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Reeds:
		return generate_reeds(reeds_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Tulip, .Daisy, .Sunflower, .Lupine:
		r := rng_make(seed, 4)
		return generate_flower(flower_params(FLOWER_FOR_KIND[kind], &r, kind_scale(kind, opts)), seed, opts, allocator)
	case .Flower_Patch:
		return generate_flower_patch(flower_patch_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Jungle_Tree, .Baobab, .Alien_Tree:
		r := rng_make(seed, 1)
		return generate_tree(tree_params(TREE_FOR_KIND[kind], &r, kind_scale(kind, opts)), seed, opts, allocator)
	case .Lava_Rock, .Pebbles:
		r := rng_make(seed, 2)
		return generate_rock(rock_params(ROCK_FOR_KIND[kind], &r, kind_scale(kind, opts)), seed, opts, allocator)
	case .Dead_Shrub:
		return generate_dead_shrub(dead_shrub_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Termite_Mound:
		return generate_termite_mound(termite_mound_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Basalt_Columns:
		return generate_basalt(basalt_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Crystal_Cluster:
		return generate_crystals(crystal_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Standing_Stones:
		return generate_standing_stones(standing_stones_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Grave:
		return generate_grave(grave_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Jungle_Plant:
		return generate_jungle_plant(jungle_plant_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Tentacle_Plant:
		return generate_tentacle_plant(tentacle_plant_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Ice_Spikes:
		return generate_ice_spikes(ice_spikes_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Snow_Drift:
		return generate_snow_drift(snow_drift_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Cairn:
		return generate_cairn(cairn_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Mushrooms, .Giant_Mushroom:
		return generate_mushroom(mushroom_params(kind == .Giant_Mushroom, kind_scale(kind, opts)), seed, opts, allocator)
	case .Saguaro, .Barrel_Cactus, .Prickly_Pear:
		return generate_cactus(cactus_params(CACTUS_FOR_KIND[kind], kind_scale(kind, opts)), seed, opts, allocator)
	case .Obsidian_Shards:
		return generate_obsidian_shards(obsidian_shards_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Impact_Crater:
		return generate_impact_crater(impact_crater_params(kind_scale(kind, opts)), seed, opts, allocator)
	case .Spore_Pods:
		return generate_spore_pods(spore_pods_params(kind_scale(kind, opts)), seed, opts, allocator)
	case: // .Log, .Stump
		return generate_deadwood(deadwood_params(kind == .Stump, kind_scale(kind, opts)), seed, opts, allocator)
	}
}

@(private)
TREE_FOR_KIND := #partial [Asset_Kind]Tree_Species {
	.Oak       = .Oak,
	.Birch     = .Birch,
	.Willow    = .Willow,
	.Acacia    = .Acacia,
	.Spruce    = .Spruce,
	.Palm      = .Palm,
	.Cherry    = .Cherry,
	.Maple     = .Maple,
	.Jungle_Tree = .Jungle,
	.Baobab = .Baobab,
	.Alien_Tree = .Alien,
}

@(private)
ROCK_FOR_KIND := #partial [Asset_Kind]Rock_Kind {
	.Boulder      = .Boulder,
	.Rock_Cluster = .Cluster,
	.Rock_Spire   = .Spire,
	.Lava_Rock    = .Lava,
	.Pebbles      = .Pebbles,
}

@(private)
BUSH_FOR_KIND := #partial [Asset_Kind]Bush_Kind {
	.Bush           = .Leafy,
	.Berry_Bush     = .Berry,
	.Flowering_Bush = .Flowering,
}

@(private)
FLOWER_FOR_KIND := #partial [Asset_Kind]Flower_Kind {
	.Tulip     = .Tulip,
	.Daisy     = .Daisy,
	.Sunflower = .Sunflower,
	.Lupine    = .Lupine,
}

@(private)
CACTUS_FOR_KIND := #partial [Asset_Kind]Cactus_Kind {
	.Saguaro       = .Saguaro,
	.Barrel_Cactus = .Barrel,
	.Prickly_Pear  = .Prickly_Pear,
}

// Shared helpers for generators ------------------------------------------------

@(private)
begin :: proc(b: ^Builder, seed: u64, opts: Generate_Options, allocator := context.allocator) {
	builder_init(b, seed, opts_colorset(opts), allocator)
	b.prune_floating = PRUNE_CELLS
	b.snow = opts.snow
	b.attrs = opts_attrs(opts)
	if b.attrs.snow > 0 && b.snow.a == 0 {
		b.snow = SNOW_WHITE
	}
}

// Floating fragments up to this size are dropped from generated assets.
PRUNE_CELLS :: 40

@(private)
finish :: proc(b: ^Builder, name: string, seed: u64, allocator := context.allocator) -> Asset {
	apply_attribute_surface(b, b.attrs)
	if b.snow.a > 0 {
		snap_all(b) // snow goes on the final foliage surface
		// an explicit snow colour without a snow attribute means full cover
		apply_snow_amount(b, b.snow, b.attrs.snow > 0 ? b.attrs.snow : 1)
	}
	a := builder_to_asset(b, name, seed, allocator)
	builder_destroy(b)
	return a
}

@(private)
mat :: proc(b: ^Builder, color: RGBA, style := Pack_Style.Bricks, priority: u8 = 1, ramps := false, role := Material_Role.Other) -> u8 {
	return add_material(b, Material{color = color, style = style, priority = priority, ramps = ramps, role = role})
}

// Point on a circle of `radius` at `angle` radians around `c` (horizontal).
@(private)
ring_point :: proc(c: Vec3, radius, angle: f32) -> Vec3 {
	return c + Vec3{math.cos(angle) * radius, math.sin(angle) * radius, 0}
}
