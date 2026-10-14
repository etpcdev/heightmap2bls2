package asset2bls

import "core:mem"

// Variant cache: big maps stay fast by generating a small pool of variants
// per (biome entry, quantised attributes) and reusing them with random
// rotation. Scatter places a *copy* of a pooled variant (asset_clone), so
// terrain fit and skirts never touch the pool and one variant serves many
// spots.

Asset_Cache :: struct {
	variants:     int, // pool size per key (default 4)
	levels:       int, // quantize_attributes levels (default 4)
	seed:         u64, // mixed into every variant's generation seed
	pools:        map[Cache_Key]Asset,
	hits, misses: int,
	allocator:    mem.Allocator,
}

Cache_Key :: struct {
	spec:    uintptr, // ^Biome_Spec identity
	layer:   Biome_Layer,
	entry:   int, // index into the layer's entry list
	attrs:   Attributes, // already quantised
	variant: int,
}

// Prepares an empty cache; pooled assets and the pool map use `allocator`.
cache_init :: proc(c: ^Asset_Cache, seed: u64, variants := 4, levels := 4, allocator := context.allocator) {
	c^ = Asset_Cache {
		variants  = variants,
		levels    = levels,
		seed      = seed,
		pools     = make(map[Cache_Key]Asset, allocator),
		allocator = allocator,
	}
}

// Frees every pooled asset and the pool map.
cache_destroy :: proc(c: ^Asset_Cache) {
	for _, &a in c.pools {
		asset_destroy(&a)
	}
	delete(c.pools)
	c.pools = nil
}

// Returns the pooled asset for the key, generating it on a miss. The
// generation seed is derived only from (c.seed, key) via the rng helpers,
// so the result never depends on lookup order. The returned pointer is
// owned by the cache: callers must copy before mutating. It stays valid
// until the next miss (which may grow the pool map) or cache_destroy.
// On a miss the entry is generated like spec_generate builds it (entry
// scale, biome snow colour when attrs.snow > 0) with `attrs` as attributes.
// `opts` are not part of the key: use the same opts for every lookup.
cache_get :: proc(c: ^Asset_Cache, spec: ^Biome_Spec, layer: Biome_Layer, entry: int, attrs: Attributes, variant: int, opts := Generate_Options{}) -> ^Asset {
	key := Cache_Key {
		spec    = uintptr(spec),
		layer   = layer,
		entry   = entry,
		attrs   = attrs,
		variant = variant,
	}
	if a, found := &c.pools[key]; found {
		c.hits += 1
		return a
	}
	c.misses += 1
	e := spec_entries(spec, layer)[entry]
	o := opts
	o.scale = entry_scale(e, opts)
	o.attrs = attrs
	o.snow = spec_snow(spec, attrs, o.snow)
	c.pools[key] = generate_tinted(e.kind, e.tint, cache_seed(c.seed, key), o, e.variant, c.allocator)
	return &c.pools[key]
}

// Deep copy of `a` (its bricks are copied into `allocator`).
asset_clone :: proc(a: ^Asset, allocator := context.allocator) -> Asset {
	out := a^
	out.bricks = make([dynamic]Brick, len(a.bricks), allocator)
	copy(out.bricks[:], a.bricks[:])
	return out
}

// Generation seed of a pooled variant: c.seed chained through one rng step
// per key field. The spec pointer is left out so the same spec contents give
// the same variants in every run (its address may change between runs).
@(private = "file")
cache_seed :: proc(seed: u64, key: Cache_Key) -> u64 {
	at := key.attrs
	words := [?]u64 {
		u64(key.layer),
		u64(key.entry),
		u64(key.variant),
		u64(transmute(u32)at.age),
		u64(transmute(u32)at.vigor),
		u64(transmute(u32)at.burn),
		u64(transmute(u32)at.exposure),
		u64(transmute(u32)at.wind.x),
		u64(transmute(u32)at.wind.y),
		u64(transmute(u32)at.moisture),
		u64(transmute(u32)at.snow),
	}
	h := seed
	for w in words {
		r := rng_make(h, w)
		h = rng_u64(&r)
	}
	return h
}
