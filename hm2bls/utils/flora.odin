package utils

import "core:strings"
import a2b "../asset2bls"

// Flora post-process: scatter trees/rocks/ground cover (asset2bls) onto the
// finished terrain right after the emit loop. Assets are fitted to the
// height grid (rest exactly on the surface, never overlapping the terrain),
// snapped to the host colorset and written as regular brick lines.
//
// Placement goes through the habitat rules in habitat.odin: a biome's layer
// lists say WHAT grows there, the habitat table says WHERE (waterbed / shore
// / land, plus per-biome refusals), so e.g. no tree anchors in a lake.
// flora_scatter below is the vendored scatter plus that gate; everything else
// here (fit, surface proof, estimate) is unchanged by it.

// Out-of-map studs report this surface height so any asset overhanging the
// map edge fails its fit (relief / clearance) and is skipped.
FLORA_OFFMAP_Z :: 1 << 24

// Flora_Block is a pre-reserved brick footprint (e.g. a print signpost)
// written in Blockland's stud/plate grid cells: min corner (x, y studs;
// z plates) plus size (studs x/y, plates z). flora_emit seeds its occupancy
// with these before scattering so plants never grow through a sign.
Flora_Block :: struct {
	x, y, z:    i32,
	sx, sy, sz: i32,
}

// Flora_Ctx carries what flora_emit needs from generate's locals.
Flora_Ctx :: struct {
	heights:     []int, // final height grid (plates; see is_full)
	w:           int, // grid columns (cells)
	h:           int, // grid rows
	shape_x:     int, // one cell = shape_x studs square
	shape_z:     int, // top brick height in plates (ignored when is_full)
	is_full:     bool, // ModTer Full: heights[] is already the surface
	sloped:      []bool, // per cell: ramp/wedge/corner top (nil = none)
	cs:          ^Colorset, // host colorset (flora colours snap to it)
	bl_id:       int,
	write_owner: bool,
	biome:       int, // theme index, same IDs as a2b.Biome (0..37)
	seed:        u64,
	density:     f32, // 0..1 thinning multiplier (callers clamp to [0.01, 1])
	// Non-collidable decor layer: when true every flora brick emits
	// collision 0 (walk-through), regardless of its own no_collide flag.
	// Off = legacy flags (byte-identical output).
	no_collide: bool,
	// Pre-reserved brick footprints (signposts); flora placements touching
	// them are rejected through the normal occupancy check.
	blocked: []Flora_Block,
	// Water level setting (encoded, see utils/water.odin): 0 = legacy Auto
	// (5% percentile), else explicit height-range percent + 1. Feeds the
	// habitat water table; trees are denied at/below it and underwater-only
	// assets (coral) are denied above it. Appended after wave3 fields.
	water_level: int,
	// Optional out: placed bricks dipping below the terrain surface
	// (should always stay 0; see the check at the end of flora_emit).
	surface_violations: ^int,
	// Optional out: one record per placed asset (kind, anchor, habitat
	// context), collected only when non-nil. The CLI's floracheck sweep reads
	// it to prove the habitat gates; Generate leaves it nil (no cost).
	placements: ^[dynamic]Flora_Placement,
	// Optional borrowed occupancy populated by an earlier pass (river reeds
	// and/or sign footprints). Nil creates and owns a local occupancy as
	// before. Blocked footprints are seeded into either occupancy.
	occupied: ^a2b.Occupancy,
}

// Flora_Placement is one placed asset as the habitat gate saw it.
Flora_Placement :: struct {
	kind:    a2b.Asset_Kind,
	class:   Flora_Class,
	at:      [2]i32, // anchor stud column
	terrain: Flora_Terrain, // local context under the anchor
	bricks:  int, // brick lines the asset contributed
	bytes:   int, // byte length of those brick lines
}

// flora_seed derives the scatter seed from a host seed (paint-seed pattern).
flora_seed :: proc(seed: int) -> u64 {
	return u64(seed + 1) * 0x9E3779B97F4A7C15 + 0xF10A
}

// FLORA_SEED_GEN is the fixed seed for gen-from-file runs (no host seed):
// reruns stay byte-identical.
FLORA_SEED_GEN :: u64(20261014)

// Cell index under stud column (x, y), or -1 outside the map.
@(private)
flora_cell :: proc(c: ^Flora_Ctx, x, y: i32) -> int {
	if x < 0 || y < 0 || int(x) >= c.w * c.shape_x || int(y) >= c.h * c.shape_x {
		return -1
	}
	return (int(y) / c.shape_x) * c.w + (int(x) / c.shape_x)
}

// Top surface (plates) of the cell under stud column (x, y): the plate just
// above the terrain brick, exactly the value the emit loop leaves on top.
@(private)
flora_height :: proc(x, y: i32, user: rawptr) -> i32 {
	c := (^Flora_Ctx)(user)
	idx := flora_cell(c, x, y)
	if idx < 0 {
		return FLORA_OFFMAP_Z
	}
	if c.is_full {
		return i32(c.heights[idx])
	}
	return i32(c.heights[idx] + c.shape_z)
}

// Mask: flora never anchors on a sloped cell (its slope bricks occupy the
// whole cell top), and never outside the map.
@(private)
flora_allow :: proc(x, y: i32, user: rawptr) -> bool {
	c := (^Flora_Ctx)(user)
	idx := flora_cell(c, x, y)
	return idx >= 0 && (c.sloped == nil || !c.sloped[idx])
}

// Host colorset -> asset2bls colorset (0..1 floats -> 0..255). The generators
// snap their natural colours onto this table, so brick colour indices are
// already valid host colorset slots.
@(private)
flora_colorset :: proc(cs: ^Colorset) -> a2b.Colorset {
	out: a2b.Colorset
	out.count = clamp(cs.count, 0, a2b.COLORSET_SIZE)
	for i in 0 ..< a2b.COLORSET_SIZE {
		if i < out.count {
			c := cs.colors[i]
			out.colors[i] = a2b.RGBA{
				u8(clamp(c.r * 255 + 0.5, 0, 255)),
				u8(clamp(c.g * 255 + 0.5, 0, 255)),
				u8(clamp(c.b * 255 + 0.5, 0, 255)),
				u8(clamp(c.a * 255 + 0.5, 0, 255)),
			}
		} else {
			out.colors[i] = a2b.UNUSED_COLOR
		}
	}
	return out
}

// flora_scatter_begin builds the shared scatter context (colorset table,
// options, terrain procs, seeded asset cache, habitat water table) from a
// Flora_Ctx. Both flora_emit (whole map) and flora_estimate (sample windows)
// go through here so the estimate runs the REAL scatter path, not a model of
// it. The returned struct borrows ctx memory (heights/sloped/cs); the caller
// must keep those alive until flora_scatter_end.
Flora_Scatter :: struct {
	c:       Flora_Ctx,
	acs:     a2b.Colorset,
	opts:    a2b.Generate_Options,
	terrain: a2b.Terrain,
	cache:   a2b.Asset_Cache,
	habitat: Flora_Habitat,
}

// flora_scatter_begin fills a caller-owned Flora_Scatter in place (NOT
// returned by value: opts/terrain/habitat hold pointers into the struct
// itself, so a by-value copy would leave them dangling at the old frame).
flora_scatter_begin :: proc(fs: ^Flora_Scatter, ctx: Flora_Ctx) {
	fs.c = ctx
	fs.acs = flora_colorset(ctx.cs)
	fs.opts = a2b.Generate_Options{colorset = &fs.acs}
	fs.terrain = a2b.Terrain{
		height = flora_height,
		sloped = nil,
		allow = flora_allow,
		user = &fs.c,
	}
	fs.habitat = flora_habitat_init(&fs.c)
	a2b.cache_init(&fs.cache, ctx.seed)
}

flora_scatter_end :: proc(fs: ^Flora_Scatter) {
	a2b.cache_destroy(&fs.cache)
}

// flora_write_brick appends one placed asset brick as a host brick line
// (own colorFx/shapeFx and raycast/collision/render flags; small plants
// are no-collide).
flora_write_brick :: proc(
	bb: ^strings.Builder,
	b: a2b.Brick,
	bl_id: int,
	write_owner: bool,
	no_collide_all := false,
) {
	wpos := a2b.brick_world_center(b)
	brick_line_ex(
		bb,
		a2b.BRICK_DATA[b.id].ui_name,
		wpos.x,
		wpos.y,
		wpos.z,
		int(b.angle),
		int(b.color),
		bl_id,
		write_owner,
		b.print,
		int(b.color_fx),
		int(b.shape_fx),
		!b.no_raycast,
		!(b.no_collide || no_collide_all),
		!b.no_render,
	)
}

// flora_brick_line_len measures the exact line length flora_write_brick
// would emit for a placed brick (flora lines differ in length by uiName,
// print and flags, so the estimate averages these instead of reusing the
// terrain sample).
flora_brick_line_len :: proc(b: a2b.Brick, bl_id: int, write_owner: bool) -> int {
	bb := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&bb)
	flora_write_brick(&bb, b, bl_id, write_owner)
	return len(bb.buf)
}

// flora_biome_ok reports whether the biome index selects a real scatter
// biome (same gate as flora_emit).
flora_biome_ok :: proc(biome: int) -> bool {
	return biome >= int(a2b.Biome.Grasslands) && biome <= int(a2b.Biome.Pillar_Forest)
}

// flora_shapes derives the stud footprint / top-brick height / Full flag
// for a preset, mirroring the pipeline's Flora_Ctx setup.
flora_shapes :: proc(preset: Brick_Preset, modter_size: int) -> (shape_x, shape_z: int, is_full: bool) {
	small, _ := preset_bricks(preset)
	shape_x, shape_z = small.shape_x, small.shape_z
	if preset_is_modter(preset) {
		cube, _ := modter_set(modter_valid_size(modter_size))
		shape_x, shape_z = cube.shape_x, cube.shape_z
	}
	return shape_x, shape_z, preset == .ModTerFull
}

// flora_scatter mirrors a2b.spec_scatter (vendored asset2bls) step for step,
// with the habitat gate inserted at the one point where it cannot shift the
// scatter stream: after every draw of a sample. With all-allow rules the
// output is byte-identical to the vendored scatter (proven by floracheck),
// so habitat gating only ever removes placements — the per-seed subset of
// kept placements is unchanged.
//
// Why a copy at all: asset2bls is vendored (VENDORED.md, no host edits) and
// its scatter takes no per-asset hook — the terrain callbacks it offers see a
// cell, never the asset kind chosen for it. The habitat rules are the host's
// terrain knowledge, so they live here, next to the scatter they gate.
flora_scatter :: proc(
	fs: ^Flora_Scatter,
	save: ^a2b.Save,
	occ: ^a2b.Occupancy,
	biome: a2b.Biome,
	lo, hi: [2]i32,
	seed: u64,
	density: f32,
) -> (placed: int) {
	spec := &a2b.BIOMES[biome]
	r := a2b.rng_make(seed, 99)
	thin := a2b.rng_make(seed, 100) // global density stream: never shifts r
	keep := a2b.rng_make(seed, 101) // habitat density scale stream
	size := [2]f32{f32(hi.x - lo.x), f32(hi.y - lo.y)}
	for layer in a2b.Biome_Layer {
		spacing := layer == .Large ? spec.large_spacing : spec.small_spacing
		chance := layer == .Large ? spec.large_density : spec.small_density
		entries := layer == .Large ? spec.large : spec.small
		pts := a2b.poisson_disk(&r, size.x, size.y, spacing, 30, context.temp_allocator)
		for pt in pts {
			if !a2b.rng_chance(&r, chance) {
				continue
			}
			at := [2]i32{lo.x + i32(pt.x), lo.y + i32(pt.y)}
			asset_seed := a2b.rng_u64(&r)
			idx, o, ok := a2b.spec_roll(spec, layer, asset_seed, fs.opts, a2b.NEUTRAL_ENVIRONMENT)
			if !ok {
				continue
			}
			variant := a2b.rng_int(&r, 0, fs.cache.variants)
			turns := a2b.rng_int(&r, 0, 4)
			// every RNG draw of the sample happens before the masks, so
			// masking never shifts the stream
			if density < 1 && !a2b.rng_chance(&thin, density) {
				continue
			}
			if fs.terrain.allow != nil && !fs.terrain.allow(at.x, at.y, fs.terrain.user) {
				continue
			}
			entry := entries[idx]
			attrs := a2b.DEFAULT_ATTRIBUTES
			if rolled, has := o.attrs.?; has {
				attrs = rolled
			}
			allowed, scale := flora_habitat_verdict(&fs.habitat, biome, entry.kind, attrs, at)
			if !allowed {
				continue
			}
			if scale < 1 && !a2b.rng_chance(&keep, scale) {
				continue
			}
			a := a2b.asset_clone(
				a2b.cache_get(&fs.cache, spec, layer, idx, a2b.quantize_attributes(attrs, fs.cache.levels), variant, fs.opts),
			)
			a2b.asset_rotate(&a, turns)
			f := a2b.fit_asset(&a, entry.kind, at, fs.terrain)
			fitted := a2b.fit_ok(f)
			a2b.conform_asset(&a, at, f, fs.terrain) // no-op unless Adapted
			origin := a2b.Cell{at.x, at.y, f.z}
			// keep every brick inside the rectangle
			inside := at.x + a.bounds_min.x >= lo.x && at.y + a.bounds_min.y >= lo.y && at.x + a.bounds_max.x <= hi.x && at.y + a.bounds_max.y <= hi.y
			if fitted && inside && a2b.occupancy_fits_asset(occ, &a, origin) {
				a2b.occupancy_add_asset(occ, &a, origin)
				old_n := len(save.bricks)
				a2b.save_add_asset(save, &a, origin)
				placed += 1
				if fs.c.placements != nil {
					blen := 0
					for b in save.bricks[old_n:] {
						blen += flora_brick_line_len(b, fs.c.bl_id, fs.c.write_owner)
					}
					append(
						fs.c.placements,
						Flora_Placement {
							kind = entry.kind,
							class = FLORA_CLASS[entry.kind],
							at = at,
							terrain = flora_terrain_at(&fs.habitat, at.x, at.y),
							bricks = len(a.bricks),
							bytes = blen,
						},
					)
				}
			}
			a2b.asset_destroy(&a)
		}
	}
	return placed
}

// flora_emit scatters one biome over the whole map rectangle and appends the
// resulting bricks to `bb` as host brick lines (own colorFx/shapeFx and
// raycast/collision/render flags; small plants are no-collide). Returns the
// number of brick lines written (0 when the biome is out of range).
flora_emit :: proc(bb: ^strings.Builder, ctx: Flora_Ctx) -> (bricks: int) {
	c := ctx
	if c.surface_violations != nil {
		c.surface_violations^ = 0
	}
	if !flora_biome_ok(c.biome) {
		return 0
	}
	fs: Flora_Scatter
	flora_scatter_begin(&fs, c)
	defer flora_scatter_end(&fs)
	local_occ: a2b.Occupancy
	occ: ^a2b.Occupancy
	if c.occupied != nil {
		occ = c.occupied
	} else {
		a2b.occupancy_init(&local_occ)
		defer a2b.occupancy_destroy(&local_occ)
		occ = &local_occ
	}
	for bl in fs.c.blocked {
		for z in 0 ..< bl.sz {
			for y in 0 ..< bl.sy {
				for x in 0 ..< bl.sx {
					occ.cells[a2b.Cell{bl.x + x, bl.y + y, bl.z + z}] = {}
				}
			}
		}
	}
	s: a2b.Save
	a2b.save_init(&s, fs.acs)
	defer a2b.save_destroy(&s)

	hi := [2]i32{i32(fs.c.w * fs.c.shape_x), i32(fs.c.h * fs.c.shape_x)}
	flora_scatter(&fs, &s, occ, a2b.Biome(fs.c.biome), [2]i32{0, 0}, hi, fs.c.seed, fs.c.density)

	// Surface check: every flora brick must rest at or above the terrain
	// surface of every cell it covers (modTer slope add-ons are invisible
	// to overlap checkers, so this is the terrain-fit proof).
	if c.surface_violations != nil {
		bad := 0
		for b in s.bricks {
			sz := a2b.brick_size(b)
			for y in b.pos.y ..< b.pos.y + sz.y {
				for x in b.pos.x ..< b.pos.x + sz.x {
					if b.pos.z < flora_height(x, y, &fs.c) {
						bad += 1
					}
				}
			}
		}
		c.surface_violations^ = bad
	}

	for b in s.bricks {
		flora_write_brick(bb, b, fs.c.bl_id, fs.c.write_owner, fs.c.no_collide)
		bricks += 1
	}

	return bricks
}

// Estimate tuning: sample windows tile a 3x3 grid over the map (fewer
// along an axis that fits in one window); each core window scatters with
// a FLORA_EST_MARGIN apron so border assets see real neighbour terrain,
// but only bricks fully inside the core count toward the extrapolation.
// Maps fitting FLORA_EST_WHOLE studs per axis scatter whole (no sampling
// error: same rectangle as flora_emit, heights aside).
FLORA_EST_WINDOW :: 128
FLORA_EST_GRID   :: 3
FLORA_EST_MARGIN :: 64
FLORA_EST_WHOLE  :: 512

Flora_Estimate :: struct {
	bricks:     int, // extrapolated full-map flora brick count
	line_bytes: int, // mean measured flora line length (0 when bricks == 0)
	sampled:    int, // core-window bricks actually scattered (whole path: all)
	windows:    int, // sample windows scattered (whole path: 1)
}

// flora_estimate predicts the full-map flora brick count by running the
// REAL flora_scatter (same biome, seed, density, Asset_Cache behaviour,
// terrain fit and habitat rules as flora_emit) over full-resolution FINAL
// heights (finalize_heights applied, identical to what generate scatters
// on): whole map when small, else deterministic sample windows
// extrapolated by area.
//
// Why exact heights instead of upsampling the preview grid: the preview
// grid is a 2x-downsampled smoothing, and small flora fits on 0-1 plate
// tolerances — measured on a 250x250 map, upsampled heights overestimated
// by +43% while exact heights hit +0.0% on the same seed/rect. No
// interpolation recovers the lost 1-plate relief, so the estimate
// rebuilds the heights from source (cheap: one image load + the shared
// height math; the scatter itself dominates).
//
// Slope masking: classic presets need none (exact, emit passes nil too);
// Layered reuses the exact wedge census on the same grid generate uses;
// Full reuses the autotile candidate selection (shared proc with the
// pipeline; the refines only downgrade to cubes, so the mask over-covers
// exactly the downgraded set — small, measured per case). Returns zeros on bad input or when cancel fires
// between windows (the preview worker discards the job either way).
flora_estimate :: proc(
	heights: []int, w, h: int,
	preset: Brick_Preset, modter_size: int,
	cs: ^Colorset, bl_id: int, write_owner: bool,
	biome: int, seed: u64, density: f32,
	cancel: ^bool = nil,
	water_level: int = 0,
) -> (
	est: Flora_Estimate,
) {
	if !flora_biome_ok(biome) {
		return {}
	}
	if w <= 0 || h <= 0 || len(heights) != w*h {
		return {}
	}
	if cs == nil || cs.count <= 0 {
		return {}
	}
	shape_x, shape_z, is_full := flora_shapes(preset, modter_size)

	sloped: []bool
	if preset == .ModTerLayered {
		wa := modter_layered_wedges(heights, w, h, context.temp_allocator)
		sl := make([]bool, len(heights), context.temp_allocator)
		for a, i in wa {
			sl[i] = a >= 0
		}
		sloped = sl
	} else if preset == .ModTerFull {
		// Same candidates as the pipeline autotile (shared proc); the
		// landing/flank + chain-breaking refines only downgrade to
		// cubes, so this over-covers exactly the downgraded set.
		sz := modter_valid_size(modter_size)
		pc := modter_pieces(sz)
		modter_pieces_corners(sz, &pc)
		tk, _, _, _ := modter_full_topkinds(heights, w, h, sz, &pc, context.temp_allocator)
		sl := make([]bool, len(heights), context.temp_allocator)
		for k, i in tk {
			sl[i] = k != MT_CUBE
		}
		sloped = sl
	}
	ctx := Flora_Ctx{
		heights = heights,
		w = w,
		h = h,
		shape_x = shape_x,
		shape_z = shape_z,
		is_full = is_full,
		sloped = sloped,
		cs = cs,
		bl_id = bl_id,
		write_owner = write_owner,
		biome = biome,
		seed = seed,
		density = clamp(density, 0.01, 1),
		water_level = water_level,
	}
	fs: Flora_Scatter
	flora_scatter_begin(&fs, ctx)
	defer flora_scatter_end(&fs)

	map_w := i32(w * shape_x)
	map_h := i32(h * shape_x)
	// Whole-map fast path: same rectangle as flora_emit, so the only
	// approximation left is gone too when heights match generate's (the
	// estimate is then exact up to the Full anchor-mask note above).
	if w*shape_x <= FLORA_EST_WHOLE && h*shape_x <= FLORA_EST_WHOLE {
		if preview_cancelled(cancel) {
			return {}
		}
		occ: a2b.Occupancy
		a2b.occupancy_init(&occ)
		defer a2b.occupancy_destroy(&occ)
		s: a2b.Save
		a2b.save_init(&s, fs.acs)
		defer a2b.save_destroy(&s)
		flora_scatter(&fs, &s, &occ, a2b.Biome(biome), [2]i32{0, 0}, [2]i32{map_w, map_h}, seed, ctx.density)
		byte_sum := 0
		for b in s.bricks {
			byte_sum += flora_brick_line_len(b, bl_id, write_owner)
		}
		n := len(s.bricks)
		est = Flora_Estimate{
			bricks = n,
			line_bytes = byte_sum / max(n, 1) if n > 0 else 0,
			sampled = n,
			windows = 1,
		}
		return est
	}

	// Sampled path: core windows on a 3x3 grid, each scattered with an
	// apron; only bricks fully inside the core count. The window size is
	// capped so the 3x3 cores never overlap: with the old fixed 128 a map
	// like 257x257 placed cores at 0/64/128, double-counting the overlap
	// and under-predicting by ~44%. nx/ny are the windows needed at the
	// maximum size, then win shrinks to fit map/nx and map/ny exactly.
	nx_w := (int(map_w) + FLORA_EST_WINDOW - 1) / FLORA_EST_WINDOW
	ny_w := (int(map_h) + FLORA_EST_WINDOW - 1) / FLORA_EST_WINDOW
	nx := min(FLORA_EST_GRID, max(nx_w, 1))
	ny := min(FLORA_EST_GRID, max(ny_w, 1))
	win_i := min(FLORA_EST_WINDOW, min(int(map_w) / nx, int(map_h) / ny))
	win := i32(max(win_i, 1))
	margin := i32(FLORA_EST_MARGIN)
	total_bricks := 0
	byte_sum := 0
	core_area := i64(0)
	windows := 0
	placements: [dynamic]Flora_Placement
	defer delete(placements)
	fs.c.placements = &placements
	for jy in 0 ..< ny {
		cy0 := i32(jy) * (map_h - win) / i32(max(ny - 1, 1)) if ny > 1 else 0
		for jx in 0 ..< nx {
			if preview_cancelled(cancel) {
				return {}
			}
			cx0 := i32(jx) * (map_w - win) / i32(max(nx - 1, 1)) if nx > 1 else 0
			lo := [2]i32{max(cx0 - margin, 0), max(cy0 - margin, 0)}
			hi := [2]i32{min(cx0 + win + margin, map_w), min(cy0 + win + margin, map_h)}
			core := [4]i32{cx0, cy0, cx0 + win, cy0 + win}
			seed_w := seed + u64(windows + 1) * 0x9E3779B97F4A7C15
			occ: a2b.Occupancy
			a2b.occupancy_init(&occ)
			s: a2b.Save
			a2b.save_init(&s, fs.acs)
			clear(&placements)
			flora_scatter(&fs, &s, &occ, a2b.Biome(biome), lo, hi, seed_w, ctx.density)
			// Count assets by their ANCHOR being inside the core, not bricks
			// fully inside it: an asset placed in the core may extend past the
			// core edge, and whole-map scatter counts it once. Requiring every
			// brick inside the core dropped those boundary assets and made
			// small windows read far low (the 257^2 under-estimate).
			for p in placements {
				if p.at.x >= core[0] && p.at.y >= core[1] &&
					p.at.x < core[2] && p.at.y < core[3] {
					total_bricks += p.bricks
					byte_sum += p.bytes
				}
			}
			a2b.save_destroy(&s)
			a2b.occupancy_destroy(&occ)
			core_area += i64(win) * i64(win)
			windows += 1
		}
	}
	if core_area <= 0 || total_bricks == 0 {
		return Flora_Estimate{sampled = total_bricks, windows = windows}
	}
	map_area := i64(map_w) * i64(map_h)
	est = Flora_Estimate{
		bricks = int((i64(total_bricks) * map_area + core_area / 2) / core_area),
		line_bytes = byte_sum / total_bricks,
		sampled = total_bricks,
		windows = windows,
	}
	return est
}
