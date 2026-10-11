package utils

BrickDef :: struct {
	ui_name:      string,
	shape_x:      int, // studs
	shape_y:      int,
	shape_z:      int, // plates
	offset_x:     f32,
	offset_y:     f32,
	is_baseplate: int,
}

Brick_Preset :: enum {
	Default, // 1x1x5 / 2x2x5, no add-on needed
	Mini, // 4x4 / 8x8 5brick (Brick_4n8brickH addon)
	Mini_Tall, // 4x4 / 8x8 30brick (Brick_4n8brickT addon, fewer bricks per stack)
	ModTer, // 4x Cube / 4x Wedge (Brick_ModTer_4xPack addon, 10-plate steps + corner wedges)
}

// Hardcoded presets matching the reference JSON files:
// default = res/default/defaultBricks.json, mini = res/terrainBricks.json,
// mini_tall = res/terrainTall.json.
preset_bricks :: proc(p: Brick_Preset) -> (small, large: BrickDef) {
	switch p {
	case .Default:
		return BrickDef{ui_name = "1x1x5", shape_x = 1, shape_y = 1, shape_z = 15},
			BrickDef{ui_name = "2x2x5", shape_x = 2, shape_y = 2, shape_z = 15, offset_x = 0.5, offset_y = 0.5}
	case .Mini:
		return BrickDef{ui_name = "4x4 5brick", shape_x = 4, shape_y = 4, shape_z = 15},
			BrickDef{ui_name = "8x8 5brick", shape_x = 8, shape_y = 8, shape_z = 15, offset_x = 1, offset_y = 1}
	case .Mini_Tall:
		return BrickDef{ui_name = "4x4 30brick", shape_x = 4, shape_y = 4, shape_z = 90},
			BrickDef{ui_name = "8x8 30brick", shape_x = 8, shape_y = 8, shape_z = 90, offset_x = 1, offset_y = 1}
	case .ModTer:
		// No large brick: merging is disabled (merge_ratio 1x1). Corner
		// wedges are handled separately via modter_set's wedge def.
		cube := BrickDef{ui_name = " 4x Cube", shape_x = 4, shape_y = 4, shape_z = 10}
		return cube, cube
	}
	return {}, {}
}

// modter_wedge_angle maps the direction of the OUTSIDE diagonal of a convex
// layer corner to a wedge angle: the wedge sits in the UPPER corner cell and
// its slope face descends toward that diagonal (away from the plateau).
// UNVERIFIED hypothesis from the 4cW.blb quads (slope face toward the -x-y
// diagonal at angle 0), rotated under the same clockwise-from-above angle
// convention the ramps verified in game: (-1,-1) -> 0, (1,-1) -> 1,
// (1,1) -> 2, (-1,1) -> 3. Confirm with the 4-wedge calibration save before
// trusting it.
modter_wedge_angle :: proc(dx, dy: int) -> int {
	if dx == 1 && dy == 1 {
		return 2
	}
	if dx == 1 && dy == -1 {
		return 1
	}
	if dx == -1 && dy == 1 {
		return 3
	}
	return 0
}

// merge_ratio is how many small bricks fit across one large brick per axis.
// The large brick merges ratio x ratio cells (pixels). All shipped presets
// use 2x2; anything else (or a non-divisible pair) disables merging.
merge_ratio :: proc(small, large: BrickDef) -> (kx, ky: int) {
	if large.shape_x < small.shape_x || large.shape_y < small.shape_y {
		return 0, 0
	}
	if large.shape_x % small.shape_x != 0 || large.shape_y % small.shape_y != 0 {
		return 0, 0
	}
	return large.shape_x / small.shape_x, large.shape_y / small.shape_y
}

// ModTer cell sizes (studs per side). Cube height is always 2.5x the
// footprint (4->10, 8->20, 16->40, 32->80, 64->160 plates).
ModTer_Sizes :: [5]int{4, 8, 16, 32, 64}

modter_valid_size :: proc(s: int) -> int {
	for v in ModTer_Sizes {
		if s == v {
			return s
		}
	}
	return 8
}

modter_step :: proc(size: int) -> int {
	return 5 * size / 2
}

// modter_set returns the cube and the corner wedge for a cell size.
// Wedge uiNames are byte-exact from the packs' Server.cs files ("Nx Wedge"
// has no padding spaces, unlike the cubes). Corners A-D exist in the packs
// too but are not used: they join perpendicular ramp runs, and this
// generator emits no ramps.
modter_set :: proc(size: int) -> (cube, wedge: BrickDef) {
	switch size {
	case 4:
		return BrickDef{ui_name = " 4x Cube", shape_x = 4, shape_y = 4, shape_z = 10},
			BrickDef{ui_name = "4x Wedge", shape_x = 4, shape_y = 4, shape_z = 10}
	case 8:
		return BrickDef{ui_name = "8x Cube ", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Wedge", shape_x = 8, shape_y = 8, shape_z = 20}
	case 16:
		return BrickDef{ui_name = "16x Cube ", shape_x = 16, shape_y = 16, shape_z = 40},
			BrickDef{ui_name = "16x Wedge", shape_x = 16, shape_y = 16, shape_z = 40}
	case 32:
		return BrickDef{ui_name = "32x Cube ", shape_x = 32, shape_y = 32, shape_z = 80},
			BrickDef{ui_name = "32x Wedge", shape_x = 32, shape_y = 32, shape_z = 80}
	case 64:
		return BrickDef{ui_name = "64x Cube ", shape_x = 64, shape_y = 64, shape_z = 160},
			BrickDef{ui_name = "64x Wedge", shape_x = 64, shape_y = 64, shape_z = 160}
	}
	return modter_set(8)
}
