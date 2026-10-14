package utils

import "core:strings"
import a2b "../asset2bls"

// Flora post-process: scatter trees/rocks/ground cover (asset2bls) onto the
// finished terrain right after the emit loop. Assets are fitted to the
// height grid (rest exactly on the surface, never overlapping the terrain),
// snapped to the host colorset and written as regular brick lines.

// Out-of-map studs report this surface height so any asset overhanging the
// map edge fails its fit (relief / clearance) and is skipped.
FLORA_OFFMAP_Z :: 1 << 24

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
	// Optional out: placed bricks dipping below the terrain surface
	// (should always stay 0; see the check at the end of flora_emit).
	surface_violations: ^int,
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

// flora_emit scatters one biome over the whole map rectangle and appends the
// resulting bricks to `bb` as host brick lines (own colorFx/shapeFx and
// raycast/collision/render flags; small plants are no-collide). Returns the
// number of brick lines written (0 when the biome is out of range).
flora_emit :: proc(bb: ^strings.Builder, ctx: Flora_Ctx) -> (bricks: int) {
	c := ctx
	if c.surface_violations != nil {
		c.surface_violations^ = 0
	}
	if c.biome < int(a2b.Biome.Grasslands) || c.biome > int(a2b.Biome.Pillar_Forest) {
		return 0
	}
	acs := flora_colorset(c.cs)
	opts := a2b.Generate_Options{colorset = &acs}
	terrain := a2b.Terrain{
		height = flora_height,
		sloped = nil,
		allow = flora_allow,
		user = &c,
	}
	cache: a2b.Asset_Cache
	a2b.cache_init(&cache, c.seed)
	occ: a2b.Occupancy
	a2b.occupancy_init(&occ)
	s: a2b.Save
	a2b.save_init(&s, acs)

	hi := [2]i32{i32(c.w * c.shape_x), i32(c.h * c.shape_x)}
	a2b.biome_scatter(&s, &occ, a2b.Biome(c.biome), [2]i32{0, 0}, hi, c.seed, opts, 0, nil, nil, nil, &terrain, &cache, c.density)

	// Surface check: every flora brick must rest at or above the terrain
	// surface of every cell it covers (modTer slope add-ons are invisible
	// to overlap checkers, so this is the terrain-fit proof).
	if c.surface_violations != nil {
		bad := 0
		for b in s.bricks {
			sz := a2b.brick_size(b)
			for y in b.pos.y ..< b.pos.y + sz.y {
				for x in b.pos.x ..< b.pos.x + sz.x {
					if b.pos.z < flora_height(x, y, &c) {
						bad += 1
					}
				}
			}
		}
		c.surface_violations^ = bad
	}

	for b in s.bricks {
		wpos := a2b.brick_world_center(b)
		brick_line_ex(
			bb,
			a2b.BRICK_DATA[b.id].ui_name,
			wpos.x,
			wpos.y,
			wpos.z,
			int(b.angle),
			int(b.color),
			c.bl_id,
			c.write_owner,
			b.print,
			int(b.color_fx),
			int(b.shape_fx),
			!b.no_raycast,
			!b.no_collide,
			!b.no_render,
		)
		bricks += 1
	}

	a2b.save_destroy(&s)
	a2b.occupancy_destroy(&occ)
	a2b.cache_destroy(&cache)
	return bricks
}
