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
	ModTer, // 4x Cube / 4x Ramp (Brick_ModTer_4xPack addon, 10-plate steps + slopes)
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
		// No large brick: merging is disabled (merge_ratio 1x1). Slopes are
		// handled separately via modter_ramp_def.
		cube := BrickDef{ui_name = " 4x Cube", shape_x = 4, shape_y = 4, shape_z = 10}
		return cube, cube
	}
	return {}, {}
}

// modter_ramp_def is the 4x Ramp slope piece: same 4x4x10 box as the cube,
// rising one full step (10 plates) across one cell. At angle 0 it rises
// toward +x (verified from the omni quad in 4cR.blb).
modter_ramp_def :: proc() -> BrickDef {
	return BrickDef{ui_name = "4x Ramp", shape_x = 4, shape_y = 4, shape_z = 10}
}

// modter_slope_angle maps the direction of the cell's single LOWER cardinal
// neighbour to a brick angle: the ramp sits in the UPPER cell and descends
// toward the lower neighbour, i.e. its high edge faces away from it.
// Convention is clockwise seen from above, verified in game: lower +x -> 2,
// lower -x -> 0, lower +y -> 1, lower -y -> 3.
modter_slope_angle :: proc(dx, dy: int) -> int {
	if dx == 1 {
		return 2
	}
	if dx == -1 {
		return 0
	}
	if dy == 1 {
		return 1
	}
	return 3
}

// slope_lower_dir inverts modter_slope_angle: the cardinal direction of
// the lower neighbour for a placed ramp/steep of the given angle.
slope_lower_dir :: proc(angle: int) -> (dx, dy: int) {
	switch angle {
	case 0:
		return -1, 0
	case 1:
		return 0, 1
	case 2:
		return 1, 0
	}
	return 0, -1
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

// modter_set returns the cube, full-height ramp (1-step rise) and steep ramp
// (2-step rise) for a cell size. Steep only exists for 8/16/32.
// uiNames are byte-exact from the mod: " 4x Cube" has a LEADING space,
// "Nx Cube " a TRAILING one.
modter_set :: proc(size: int) -> (cube, ramp, steep: BrickDef, has_steep: bool) {
	switch size {
	case 4:
		return BrickDef{ui_name = " 4x Cube", shape_x = 4, shape_y = 4, shape_z = 10},
			BrickDef{ui_name = "4x Ramp", shape_x = 4, shape_y = 4, shape_z = 10},
			{}, false
	case 8:
		return BrickDef{ui_name = "8x Cube ", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Ramp", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Ramp Steep", shape_x = 8, shape_y = 8, shape_z = 40}, true
	case 16:
		return BrickDef{ui_name = "16x Cube ", shape_x = 16, shape_y = 16, shape_z = 40},
			BrickDef{ui_name = "16x Ramp", shape_x = 16, shape_y = 16, shape_z = 40},
			BrickDef{ui_name = "16x Ramp Steep", shape_x = 16, shape_y = 16, shape_z = 80}, true
	case 32:
		return BrickDef{ui_name = "32x Cube ", shape_x = 32, shape_y = 32, shape_z = 80},
			BrickDef{ui_name = "32x Ramp", shape_x = 32, shape_y = 32, shape_z = 80},
			BrickDef{ui_name = "32x Ramp Steep", shape_x = 32, shape_y = 32, shape_z = 160}, true
	case 64:
		return BrickDef{ui_name = "64x Cube ", shape_x = 64, shape_y = 64, shape_z = 160},
			BrickDef{ui_name = "64x Ramp", shape_x = 64, shape_y = 64, shape_z = 160},
			{}, false
	}
	return modter_set(8)
}
