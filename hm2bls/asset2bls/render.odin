package asset2bls

// Renderer-agnostic preview data. The main program draws these with raylib
// (see examples/preview); keeping raylib out of this package means the module
// and its tests build without a window or GPU.

Render_Box :: struct {
	center: [3]f32, // Blockland world units, Z up
	size:   [3]f32, // world units, already rotated
	color:  RGBA,
	shape:  Brick_Shape,
	angle:  u8,
	id:     Brick_ID,
}

render_box :: proc(b: Brick, cs: ^Colorset) -> Render_Box {
	s := brick_size(b)
	return Render_Box {
		center = brick_world_center(b),
		size = {f32(s.x) * STUD_UNITS, f32(s.y) * STUD_UNITS, f32(s.z) * PLATE_UNITS},
		color = cs.colors[b.color],
		shape = BRICK_DATA[b.id].shape,
		angle = b.angle,
		id = b.id,
	}
}

// Converts bricks (e.g. asset.bricks or save.bricks) into preview boxes.
render_boxes :: proc(bricks: []Brick, cs: ^Colorset, allocator := context.allocator) -> []Render_Box {
	out := make([]Render_Box, len(bricks), allocator)
	for b, i in bricks {
		out[i] = render_box(b, cs)
	}
	return out
}

// Blockland is Z-up and right handed; raylib is Y-up and right handed.
to_y_up :: proc(v: [3]f32) -> [3]f32 {
	return {v.x, v.z, -v.y}
}

// Same mapping for extents (no sign flip).
size_to_y_up :: proc(v: [3]f32) -> [3]f32 {
	return {v.x, v.z, v.y}
}

// Downhill direction of a ramp-like brick in world space (X, Y), following
// the verified angle convention. Returns {0, 0} for non-ramps.
ramp_down_dir :: proc(b: Brick) -> [2]i32 {
	#partial switch BRICK_DATA[b.id].shape {
	case .Ramp, .Ramp_Up:
		return rotate_xy({0, 1}, b.angle)
	case .Ramp_Corner, .Ramp_Up_Corner:
		return rotate_xy({1, 1}, b.angle)
	}
	return {0, 0}
}
