package utils

import "core:strings"
import a2b "../asset2bls"

// Riparian flora seeded along river banks (part of the river network
// feature). Reeds are generated through asset2bls (the same Reeds model the
// flora scatter uses), fitted with the same terrain-fit rules and written as
// regular host brick lines. Deterministic: candidate cells, in-cell offsets,
// variant, rotation and placement all come from the fixed seed + cell hash;
// no shared RNG state. Surface violations are checked exactly like
// flora_emit and must stay 0.

Riparian_Ctx :: struct {
	heights:  []int, // final generation heights (plates, post-mirror orientation)
	w:        int,
	h:        int,
	shape_x:  int, // studs per cell
	shape_z:  int, // top brick height in plates (ignored when is_full)
	is_full:  bool, // ModTer Full: heights[] is already the surface
	sloped:   []bool, // per cell slope mask (nil = none)
	bank:     []bool, // per cell bank mask from hydro_apply (post-mirror)
	cs:       ^Colorset, // host colorset (reed colours snap to it)
	bl_id:    int,
	write_owner: bool,
	no_collide: bool, // non-collidable decor layer (wave3 output extra)
	seed:     u64,
	occupied: ^a2b.Occupancy, // optional: shared occupancy with flora/signs
	surface_violations: ^int,
}

RIPARIAN_KEEP_PCT :: 10 // % of bank cells that seed a reed cluster
RIPARIAN_VARIANTS :: 4
RIPARIAN_OFFMAP_Z :: 1 << 24

@(private)
riparian_cell :: proc(c: ^Riparian_Ctx, x, y: i32) -> int {
	if x < 0 || y < 0 || int(x) >= c.w * c.shape_x || int(y) >= c.h * c.shape_x {
		return -1
	}
	return (int(y) / c.shape_x) * c.w + (int(x) / c.shape_x)
}

@(private)
riparian_height :: proc(x, y: i32, user: rawptr) -> i32 {
	c := (^Riparian_Ctx)(user)
	idx := riparian_cell(c, x, y)
	if idx < 0 {
		return RIPARIAN_OFFMAP_Z
	}
	if c.is_full {
		return i32(c.heights[idx])
	}
	return i32(c.heights[idx] + c.shape_z)
}

// river_reeds_emit appends deterministic reed bricks along the river bank
// mask to `bb`. Returns the number of brick lines written; sets
// surface_violations when non-nil. `occupied` (borrowed) is populated so a
// following flora_emit pass does not overlap the reeds.
river_reeds_emit :: proc(bb: ^strings.Builder, c: Riparian_Ctx) -> (bricks: int) {
	if c.surface_violations != nil {
		c.surface_violations^ = 0
	}
	if c.w <= 0 || c.h <= 0 || c.shape_x <= 0 || c.cs == nil || c.cs.count <= 0 {
		return 0
	}
	if c.bank == nil || len(c.bank) < c.w * c.h || len(c.heights) < c.w * c.h {
		return 0
	}
	if c.heights == nil {
		return 0
	}

	acs := flora_colorset(c.cs)
	opts := a2b.Generate_Options{colorset = &acs}

	// A small variant pool, deterministic from the seed.
	variants: [RIPARIAN_VARIANTS]a2b.Asset
	for k in 0 ..< RIPARIAN_VARIANTS {
		vseed := c.seed + u64(k + 1) * 0x9E3779B97F4A7C15 + 0x5245564552
		variants[k] = a2b.generate(.Reeds, vseed, opts)
	}
	defer for &v in variants {
		a2b.asset_destroy(&v)
	}

	local_occ: a2b.Occupancy
	occ: ^a2b.Occupancy
	if c.occupied != nil {
		occ = c.occupied
	} else {
		a2b.occupancy_init(&local_occ)
		defer a2b.occupancy_destroy(&local_occ)
		occ = &local_occ
	}

	// `c` is a value parameter: point terrain at a stable local copy so
	// callbacks read the same fields.
	ctx_copy := c
	terrain := a2b.Terrain{
		height = riparian_height,
		user   = rawptr(&ctx_copy),
	}

	map_w := i32(c.w * c.shape_x)
	map_h := i32(c.h * c.shape_x)
	violations := 0
	for row in 0 ..< c.h {
		for col in 0 ..< c.w {
			idx := row * c.w + col
			if !c.bank[idx] {
				continue
			}
			if c.sloped != nil && idx < len(c.sloped) && c.sloped[idx] {
				continue
			}
			h0 := proc_hash2(col, row, c.seed ~ 0x5249564552000001)
			if int(h0 % 100) >= RIPARIAN_KEEP_PCT {
				continue
			}
			// In-cell stud anchor (deterministic from the hash).
			ox := int((h0 >> 32) % u64(c.shape_x))
			oy := int((h0 >> 48) % u64(c.shape_x))
			at := [2]i32{i32(col * c.shape_x + ox), i32(row * c.shape_x + oy)}
			vi := int((h0 >> 16) % u64(RIPARIAN_VARIANTS))
			turns := int((h0 >> 24) % 4)
			a := a2b.asset_clone(&variants[vi])
			a2b.asset_rotate(&a, turns)
			f := a2b.fit_asset(&a, .Reeds, at, terrain)
			if !a2b.fit_ok(f) {
				a2b.asset_destroy(&a)
				continue
			}
			a2b.conform_asset(&a, at, f, terrain)
			origin := a2b.Cell{at.x, at.y, f.z}
			inside := at.x + a.bounds_min.x >= 0 && at.y + a.bounds_min.y >= 0 &&
				at.x + a.bounds_max.x <= map_w && at.y + a.bounds_max.y <= map_h
			if !inside || !a2b.occupancy_fits_asset(occ, &a, origin) {
				a2b.asset_destroy(&a)
				continue
			}
			a2b.occupancy_add_asset(occ, &a, origin)
			for b in a.bricks {
				nb := b
				nb.pos += origin
				flora_write_brick(bb, nb, c.bl_id, c.write_owner, c.no_collide)
				bricks += 1
				if c.surface_violations != nil {
					sz := a2b.brick_size(nb)
					for y in nb.pos.y ..< nb.pos.y + sz.y {
						for x in nb.pos.x ..< nb.pos.x + sz.x {
							if nb.pos.z < riparian_height(x, y, terrain.user) {
								violations += 1
							}
						}
					}
				}
			}
			a2b.asset_destroy(&a)
		}
	}
	if c.surface_violations != nil {
		c.surface_violations^ = violations
	}
	return bricks
}
