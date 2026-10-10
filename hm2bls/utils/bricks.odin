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
	}
	return {}, {}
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
