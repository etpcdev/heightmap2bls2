package asset2bls

// Catalogue of Blockland v21's *default* bricks (the fxDTSBrickData datablocks
// declared in base/server/scripts/allGameScripts.cs). Sizes come from the first
// line of each .blb file in base/data/bricks: X studs, Y studs, Z plates, where
// a brick at angle 0 spans X studs along world X and Y studs along world Y.
//
// The "Pine Tree" special brick is intentionally absent: every tree in this
// module is generated from ordinary bricks.
//
// Brick_Shape describes the visible geometry. Every brick still occupies its
// full bounding box for Blockland's overlap test, which is what the packer and
// the occupancy helpers reason about.

Brick_Shape :: enum u8 {
	Box,
	Round,
	Cone,
	Disc,
	Ramp, // high side at -Y for angle 0; slope descends towards +Y
	Ramp_Up, // inverted ramp ("-45° Ramp" etc.)
	Ramp_Corner, // high corner at (-X,-Y) for angle 0
	Ramp_Up_Corner,
	Crest,
	Crest_End,
	Crest_Corner,
	Special,
}

Brick_Category :: enum u8 {
	Bricks,
	Plates,
	Rounds,
	Ramps,
	Baseplates,
	Special,
}

Brick_Data :: struct {
	ui_name:   string,
	size:      [3]i32, // x studs, y studs, z plates (angle 0)
	shape:     Brick_Shape,
	category:  Brick_Category,
	slope:     i32, // ramp angle in degrees, 0 when not a ramp
	has_print: bool,
}

Brick_ID :: enum u16 {
	// Bricks
	B1x1, B1x2, B1x3, B1x4, B1x6, B1x8, B1x10, B1x12, B1x16,
	B2x2, B2x3, B2x4, B2x6, B2x8, B2x10,
	B4x4, B4x6, B4x8, B4x10, B4x12, B4x16,
	B8x8, B8x16, B10x10, B10x20, B12x24,
	B2x2x3, B2x4x3, B2x6x3,
	B1x1x5, B1x2x5, B1x3x5, B1x4x5, B1x6x5, B1x12x5,
	B2x2x5, B2x3x5, B2x4x5, B2x6x5, B2x12x5,
	// Plates
	P1x1, P1x2, P1x3, P1x4, P1x6, P1x8, P1x10, P1x12, P1x16,
	P2x2, P2x3, P2x4, P2x6, P2x8, P2x10,
	P4x4, P4x6, P4x8, P4x10, P4x12, P4x16,
	P6x6, P6x8, P6x10, P6x12, P6x16, P6x24,
	P8x8, P8x16,
	// Rounds
	Round_1x1, Cone_1x1, Round_2x2, Cone_2x2x2, Round_1x1F, Round_2x2F, Disc_2x2,
	// Special (walls / misc / interactive)
	Castle_Wall, Window_1x4x5, Lattice_2x2x5, Fence_1x4x2, Music_Brick, Spawn_Point,
	// 25 degree
	Ramp25_1x, Ramp25_2x, Ramp25_4x, Ramp25_Up_1x, Ramp25_Up_2x, Ramp25_Corner, Ramp25_Up_Corner,
	Crest25_4x, Crest25_2x, Crest25_1x, Crest25_End, Crest25_Corner,
	// 45 degree
	Ramp45_1x, Ramp45_2x, Ramp45_4x, Ramp45_Up_1x, Ramp45_Up_2x, Ramp45_Corner, Ramp45_Up_Corner,
	Crest45_4x, Crest45_2x, Crest45_1x, Crest45_End, Crest45_Corner,
	// 72 / 80 degree
	Ramp72_1x, Ramp72_2x, Ramp72_Corner, Ramp72_Up_1x, Ramp72_Up_2x, Ramp72_Up_Corner,
	Ramp80_1x, Ramp80_2x, Ramp80_Corner, Ramp80_Up_1x, Ramp80_Up_2x, Ramp80_Up_Corner,
	// Baseplates
	Base_16x16, Base_16x32, Base_32x32, Base_48x48, Base_64x64,
	Road_32x32, Road_32x32_T, Road_32x32_C, Road_32x32_X,
	// Prints
	Print_Ramp45_2x, Print_Ramp45_Up_2x, Print_2x2F, Print_1x2F, Print_1x1F, Print_1x1, Print_1x4x4,
}

BRICK_DATA := [Brick_ID]Brick_Data {
	.B1x1    = Brick_Data{"1x1", {1, 1, 3}, .Box, .Bricks, 0, false},
	.B1x2    = Brick_Data{"1x2", {1, 2, 3}, .Box, .Bricks, 0, false},
	.B1x3    = Brick_Data{"1x3", {1, 3, 3}, .Box, .Bricks, 0, false},
	.B1x4    = Brick_Data{"1x4", {1, 4, 3}, .Box, .Bricks, 0, false},
	.B1x6    = Brick_Data{"1x6", {1, 6, 3}, .Box, .Bricks, 0, false},
	.B1x8    = Brick_Data{"1x8", {1, 8, 3}, .Box, .Bricks, 0, false},
	.B1x10   = Brick_Data{"1x10", {1, 10, 3}, .Box, .Bricks, 0, false},
	.B1x12   = Brick_Data{"1x12", {1, 12, 3}, .Box, .Bricks, 0, false},
	.B1x16   = Brick_Data{"1x16", {1, 16, 3}, .Box, .Bricks, 0, false},
	.B2x2    = Brick_Data{"2x2", {2, 2, 3}, .Box, .Bricks, 0, false},
	.B2x3    = Brick_Data{"2x3", {2, 3, 3}, .Box, .Bricks, 0, false},
	.B2x4    = Brick_Data{"2x4", {2, 4, 3}, .Box, .Bricks, 0, false},
	.B2x6    = Brick_Data{"2x6", {2, 6, 3}, .Box, .Bricks, 0, false},
	.B2x8    = Brick_Data{"2x8", {2, 8, 3}, .Box, .Bricks, 0, false},
	.B2x10   = Brick_Data{"2x10", {2, 10, 3}, .Box, .Bricks, 0, false},
	.B4x4    = Brick_Data{"4x4", {4, 4, 3}, .Box, .Bricks, 0, false},
	.B4x6    = Brick_Data{"4x6", {4, 6, 3}, .Box, .Bricks, 0, false},
	.B4x8    = Brick_Data{"4x8", {4, 8, 3}, .Box, .Bricks, 0, false},
	.B4x10   = Brick_Data{"4x10", {4, 10, 3}, .Box, .Bricks, 0, false},
	.B4x12   = Brick_Data{"4x12", {4, 12, 3}, .Box, .Bricks, 0, false},
	.B4x16   = Brick_Data{"4x16", {4, 16, 3}, .Box, .Bricks, 0, false},
	.B8x8    = Brick_Data{"8x8", {8, 8, 3}, .Box, .Bricks, 0, false},
	.B8x16   = Brick_Data{"8x16", {8, 16, 3}, .Box, .Bricks, 0, false},
	.B10x10  = Brick_Data{"10x10", {10, 10, 3}, .Box, .Bricks, 0, false},
	.B10x20  = Brick_Data{"10x20", {10, 20, 3}, .Box, .Bricks, 0, false},
	.B12x24  = Brick_Data{"12x24", {12, 24, 3}, .Box, .Bricks, 0, false},
	.B2x2x3  = Brick_Data{"2x2x3", {2, 2, 9}, .Box, .Bricks, 0, false},
	.B2x4x3  = Brick_Data{"2x4x3", {2, 4, 9}, .Box, .Bricks, 0, false},
	.B2x6x3  = Brick_Data{"2x6x3", {2, 6, 9}, .Box, .Bricks, 0, false},
	.B1x1x5  = Brick_Data{"1x1x5", {1, 1, 15}, .Box, .Bricks, 0, false},
	.B1x2x5  = Brick_Data{"1x2x5", {1, 2, 15}, .Box, .Bricks, 0, false},
	.B1x3x5  = Brick_Data{"1x3x5", {1, 3, 15}, .Box, .Bricks, 0, false},
	.B1x4x5  = Brick_Data{"1x4x5", {1, 4, 15}, .Box, .Bricks, 0, false},
	.B1x6x5  = Brick_Data{"1x6x5", {1, 6, 15}, .Box, .Bricks, 0, false},
	.B1x12x5 = Brick_Data{"1x12x5", {1, 12, 15}, .Box, .Bricks, 0, false},
	.B2x2x5  = Brick_Data{"2x2x5", {2, 2, 15}, .Box, .Bricks, 0, false},
	.B2x3x5  = Brick_Data{"2x3x5", {2, 3, 15}, .Box, .Bricks, 0, false},
	.B2x4x5  = Brick_Data{"2x4x5", {2, 4, 15}, .Box, .Bricks, 0, false},
	.B2x6x5  = Brick_Data{"2x6x5", {2, 6, 15}, .Box, .Bricks, 0, false},
	.B2x12x5 = Brick_Data{"2x12x5", {2, 12, 15}, .Box, .Bricks, 0, false},

	.P1x1  = Brick_Data{"1x1F", {1, 1, 1}, .Box, .Plates, 0, false},
	.P1x2  = Brick_Data{"1x2F", {1, 2, 1}, .Box, .Plates, 0, false},
	.P1x3  = Brick_Data{"1x3F", {1, 3, 1}, .Box, .Plates, 0, false},
	.P1x4  = Brick_Data{"1x4F", {1, 4, 1}, .Box, .Plates, 0, false},
	.P1x6  = Brick_Data{"1x6F", {1, 6, 1}, .Box, .Plates, 0, false},
	.P1x8  = Brick_Data{"1x8F", {1, 8, 1}, .Box, .Plates, 0, false},
	.P1x10 = Brick_Data{"1x10F", {1, 10, 1}, .Box, .Plates, 0, false},
	.P1x12 = Brick_Data{"1x12F", {1, 12, 1}, .Box, .Plates, 0, false},
	.P1x16 = Brick_Data{"1x16F", {1, 16, 1}, .Box, .Plates, 0, false},
	.P2x2  = Brick_Data{"2x2F", {2, 2, 1}, .Box, .Plates, 0, false},
	.P2x3  = Brick_Data{"2x3F", {2, 3, 1}, .Box, .Plates, 0, false},
	.P2x4  = Brick_Data{"2x4F", {2, 4, 1}, .Box, .Plates, 0, false},
	.P2x6  = Brick_Data{"2x6F", {2, 6, 1}, .Box, .Plates, 0, false},
	.P2x8  = Brick_Data{"2x8F", {2, 8, 1}, .Box, .Plates, 0, false},
	.P2x10 = Brick_Data{"2x10F", {2, 10, 1}, .Box, .Plates, 0, false},
	.P4x4  = Brick_Data{"4x4F", {4, 4, 1}, .Box, .Plates, 0, false},
	.P4x6  = Brick_Data{"4x6F", {4, 6, 1}, .Box, .Plates, 0, false},
	.P4x8  = Brick_Data{"4x8F", {4, 8, 1}, .Box, .Plates, 0, false},
	.P4x10 = Brick_Data{"4x10F", {4, 10, 1}, .Box, .Plates, 0, false},
	.P4x12 = Brick_Data{"4x12F", {4, 12, 1}, .Box, .Plates, 0, false},
	.P4x16 = Brick_Data{"4x16F", {4, 16, 1}, .Box, .Plates, 0, false},
	.P6x6  = Brick_Data{"6x6F", {6, 6, 1}, .Box, .Plates, 0, false},
	.P6x8  = Brick_Data{"6x8F", {6, 8, 1}, .Box, .Plates, 0, false},
	.P6x10 = Brick_Data{"6x10F", {6, 10, 1}, .Box, .Plates, 0, false},
	.P6x12 = Brick_Data{"6x12F", {6, 12, 1}, .Box, .Plates, 0, false},
	.P6x16 = Brick_Data{"6x16F", {6, 16, 1}, .Box, .Plates, 0, false},
	.P6x24 = Brick_Data{"6x24F", {6, 24, 1}, .Box, .Plates, 0, false},
	.P8x8  = Brick_Data{"8x8F", {8, 8, 1}, .Box, .Plates, 0, false},
	.P8x16 = Brick_Data{"8x16F", {8, 16, 1}, .Box, .Plates, 0, false},

	.Round_1x1  = Brick_Data{"1x1 Round", {1, 1, 3}, .Round, .Rounds, 0, false},
	.Cone_1x1   = Brick_Data{"1x1 Cone", {1, 1, 3}, .Cone, .Rounds, 0, false},
	.Round_2x2  = Brick_Data{"2x2 Round", {2, 2, 3}, .Round, .Rounds, 0, false},
	.Cone_2x2x2 = Brick_Data{"2x2x2 Cone", {2, 2, 6}, .Cone, .Rounds, 0, false},
	.Round_1x1F = Brick_Data{"1x1F Round", {1, 1, 1}, .Round, .Rounds, 0, false},
	.Round_2x2F = Brick_Data{"2x2F Round", {2, 2, 1}, .Round, .Rounds, 0, false},
	.Disc_2x2   = Brick_Data{"2x2 Disc", {3, 3, 1}, .Disc, .Rounds, 0, false}, // collision box is 3x3

	.Castle_Wall   = Brick_Data{"Castle Wall", {3, 1, 18}, .Special, .Special, 0, false},
	.Window_1x4x5  = Brick_Data{"1x4x5 Window", {4, 1, 15}, .Special, .Special, 0, false},
	.Lattice_2x2x5 = Brick_Data{"2x2x5 Lattice", {2, 2, 15}, .Special, .Special, 0, false},
	.Fence_1x4x2   = Brick_Data{"1x4x2 Fence", {4, 1, 6}, .Special, .Special, 0, false},
	.Music_Brick   = Brick_Data{"Music Brick", {1, 1, 3}, .Special, .Special, 0, false},
	.Spawn_Point   = Brick_Data{"Spawn Point", {3, 3, 15}, .Special, .Special, 0, false},

	.Ramp25_1x        = Brick_Data{"25° Ramp 1x", {1, 3, 3}, .Ramp, .Ramps, 25, false},
	.Ramp25_2x        = Brick_Data{"25° Ramp 2x", {2, 3, 3}, .Ramp, .Ramps, 25, false},
	.Ramp25_4x        = Brick_Data{"25° Ramp 4x", {4, 3, 3}, .Ramp, .Ramps, 25, false},
	.Ramp25_Up_1x     = Brick_Data{"-25° Ramp 1x", {1, 3, 3}, .Ramp_Up, .Ramps, 25, false},
	.Ramp25_Up_2x     = Brick_Data{"-25° Ramp 2x", {2, 3, 3}, .Ramp_Up, .Ramps, 25, false},
	.Ramp25_Corner    = Brick_Data{"25° Ramp Corner", {3, 3, 3}, .Ramp_Corner, .Ramps, 25, false},
	.Ramp25_Up_Corner = Brick_Data{"-25° Ramp Corner", {3, 3, 3}, .Ramp_Up_Corner, .Ramps, 25, false},
	.Crest25_4x       = Brick_Data{"25° Crest 4x", {4, 2, 3}, .Crest, .Ramps, 25, false},
	.Crest25_2x       = Brick_Data{"25° Crest 2x", {2, 2, 3}, .Crest, .Ramps, 25, false},
	.Crest25_1x       = Brick_Data{"25° Crest 1x", {1, 2, 3}, .Crest, .Ramps, 25, false},
	.Crest25_End      = Brick_Data{"25° Crest End", {1, 2, 3}, .Crest_End, .Ramps, 25, false},
	.Crest25_Corner   = Brick_Data{"25° Crest Corner", {2, 2, 3}, .Crest_Corner, .Ramps, 25, false},

	.Ramp45_1x        = Brick_Data{"45° Ramp 1x", {1, 2, 3}, .Ramp, .Ramps, 45, false},
	.Ramp45_2x        = Brick_Data{"45° Ramp 2x", {2, 2, 3}, .Ramp, .Ramps, 45, false},
	.Ramp45_4x        = Brick_Data{"45° Ramp 4x", {4, 2, 3}, .Ramp, .Ramps, 45, false},
	.Ramp45_Up_1x     = Brick_Data{"-45° Ramp 1x", {1, 2, 3}, .Ramp_Up, .Ramps, 45, false},
	.Ramp45_Up_2x     = Brick_Data{"-45° Ramp 2x", {2, 2, 3}, .Ramp_Up, .Ramps, 45, false},
	.Ramp45_Corner    = Brick_Data{"45° Ramp Corner", {2, 2, 3}, .Ramp_Corner, .Ramps, 45, false},
	.Ramp45_Up_Corner = Brick_Data{"-45° Ramp Corner", {2, 2, 3}, .Ramp_Up_Corner, .Ramps, 45, false},
	.Crest45_4x       = Brick_Data{"45° Crest 4x", {4, 2, 3}, .Crest, .Ramps, 45, false},
	.Crest45_2x       = Brick_Data{"45° Crest 2x", {2, 2, 3}, .Crest, .Ramps, 45, false},
	.Crest45_1x       = Brick_Data{"45° Crest 1x", {1, 2, 3}, .Crest, .Ramps, 45, false},
	.Crest45_End      = Brick_Data{"45° Crest End", {1, 2, 3}, .Crest_End, .Ramps, 45, false},
	.Crest45_Corner   = Brick_Data{"45° Crest Corner", {2, 2, 3}, .Crest_Corner, .Ramps, 45, false},

	.Ramp72_1x        = Brick_Data{"72° Ramp 1x", {1, 2, 9}, .Ramp, .Ramps, 72, false},
	.Ramp72_2x        = Brick_Data{"72° Ramp 2x", {2, 2, 9}, .Ramp, .Ramps, 72, false},
	.Ramp72_Corner    = Brick_Data{"72° Ramp Corner", {2, 2, 9}, .Ramp_Corner, .Ramps, 72, false},
	.Ramp72_Up_1x     = Brick_Data{"-72° Ramp 1x", {1, 2, 9}, .Ramp_Up, .Ramps, 72, false},
	.Ramp72_Up_2x     = Brick_Data{"-72° Ramp 2x", {2, 2, 9}, .Ramp_Up, .Ramps, 72, false},
	.Ramp72_Up_Corner = Brick_Data{"-72° Ramp Corner", {2, 2, 9}, .Ramp_Up_Corner, .Ramps, 72, false},
	.Ramp80_1x        = Brick_Data{"80° Ramp 1x", {1, 2, 15}, .Ramp, .Ramps, 80, false},
	.Ramp80_2x        = Brick_Data{"80° Ramp 2x", {2, 2, 15}, .Ramp, .Ramps, 80, false},
	.Ramp80_Corner    = Brick_Data{"80° Ramp Corner", {2, 2, 15}, .Ramp_Corner, .Ramps, 80, false},
	.Ramp80_Up_1x     = Brick_Data{"-80° Ramp 1x", {1, 2, 15}, .Ramp_Up, .Ramps, 80, false},
	.Ramp80_Up_2x     = Brick_Data{"-80° Ramp 2x", {2, 2, 15}, .Ramp_Up, .Ramps, 80, false},
	.Ramp80_Up_Corner = Brick_Data{"-80° Ramp Corner", {2, 2, 15}, .Ramp_Up_Corner, .Ramps, 80, false},

	.Base_16x16   = Brick_Data{"16x16 Base", {16, 16, 1}, .Box, .Baseplates, 0, false},
	.Base_16x32   = Brick_Data{"16x32 Base", {16, 32, 1}, .Box, .Baseplates, 0, false},
	.Base_32x32   = Brick_Data{"32x32 Base", {32, 32, 1}, .Box, .Baseplates, 0, false},
	.Base_48x48   = Brick_Data{"48x48 Base", {48, 48, 1}, .Box, .Baseplates, 0, false},
	.Base_64x64   = Brick_Data{"64x64 Base", {64, 64, 1}, .Box, .Baseplates, 0, false},
	.Road_32x32   = Brick_Data{"32x32 Road", {32, 32, 1}, .Box, .Baseplates, 0, false},
	.Road_32x32_T = Brick_Data{"32x32 Road T", {32, 32, 1}, .Box, .Baseplates, 0, false},
	.Road_32x32_C = Brick_Data{"32x32 Road C", {32, 32, 1}, .Box, .Baseplates, 0, false},
	.Road_32x32_X = Brick_Data{"32x32 Road X", {32, 32, 1}, .Box, .Baseplates, 0, false},

	.Print_Ramp45_2x    = Brick_Data{"45° Ramp 2x Print", {2, 2, 3}, .Ramp, .Ramps, 45, true},
	.Print_Ramp45_Up_2x = Brick_Data{"-45° Ramp 2x Print", {2, 2, 3}, .Ramp_Up, .Ramps, 45, true},
	.Print_2x2F         = Brick_Data{"2x2F Print", {2, 2, 1}, .Box, .Plates, 0, true},
	.Print_1x2F         = Brick_Data{"1x2F Print", {2, 1, 1}, .Box, .Plates, 0, true}, // note: 2x1 in its .blb
	.Print_1x1F         = Brick_Data{"1x1F Print", {1, 1, 1}, .Box, .Plates, 0, true},
	.Print_1x1          = Brick_Data{"1x1 Print", {1, 1, 3}, .Box, .Bricks, 0, true},
	.Print_1x4x4        = Brick_Data{"1x4x4 Print", {4, 1, 12}, .Box, .Bricks, 0, true},
}

brick_data :: proc(id: Brick_ID) -> ^Brick_Data {
	return &BRICK_DATA[id]
}

// Looks up a default brick by its in-game UI name (UTF-8, e.g. "45° Ramp 2x").
// Lookup is case-insensitive like TorqueScript's $uiNameTable.
find_brick :: proc(ui_name: string) -> (id: Brick_ID, ok: bool) {
	for d, i in BRICK_DATA {
		if ascii_equal_fold(d.ui_name, ui_name) {
			return i, true
		}
	}
	return {}, false
}

@(private)
ascii_equal_fold :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca, cb := a[i], b[i]
		if ca >= 'A' && ca <= 'Z' {ca += 32}
		if cb >= 'A' && cb <= 'Z' {cb += 32}
		if ca != cb {
			return false
		}
	}
	return true
}

// Footprint of a brick after rotation. Odd angles swap X and Y.
rotated_size :: proc(id: Brick_ID, angle: u8) -> [3]i32 {
	s := BRICK_DATA[id].size
	if angle & 1 == 1 {
		return {s.y, s.x, s.z}
	}
	return s
}

brick_volume :: proc(id: Brick_ID) -> i32 {
	s := BRICK_DATA[id].size
	return s.x * s.y * s.z
}

// Angle whose ramp slope descends towards the given horizontal direction.
// Verified against the shipped saves: angle 0 descends towards +Y, and each
// angle step rotates that clockwise (seen from above): +Y, +X, -Y, -X.
ramp_angle_for_direction :: proc(dir: [2]i32) -> u8 {
	if dir == {0, 1} {
		return 0
	} else if dir == {1, 0} {
		return 1
	} else if dir == {0, -1} {
		return 2
	}
	return 3
}

// Rotates a local horizontal offset by `angle` quarter turns, using the same
// convention as Blockland's angle IDs: (x, y) -> (y, -x) per step.
rotate_xy :: proc(v: [2]i32, angle: u8) -> [2]i32 {
	r := v
	for _ in 0 ..< (angle & 3) {
		r = {r.y, -r.x}
	}
	return r
}

// Box-shaped bricks usable to fill solid volume, largest first. Built once at
// program start-up (@(init)) so concurrent generator calls never race.
@(private)
solid_list: [len(Brick_ID)]Brick_ID
@(private)
solid_count: int
@(private)
plate_list: [len(Brick_ID)]Brick_ID
@(private)
plate_count: int

@(private, init)
build_shape_lists :: proc "contextless" () {
	for d, id in BRICK_DATA {
		if d.shape != .Box || d.has_print {
			continue
		}
		if (d.category == .Bricks || d.category == .Plates) && d.size.z <= 3 {
			solid_list[solid_count] = id
			solid_count += 1
		}
		if d.category == .Plates {
			plate_list[plate_count] = id
			plate_count += 1
		}
	}
	sort_by_volume(solid_list[:solid_count])
	sort_by_volume(plate_list[:plate_count])
}

// Insertion sort: largest volume first, taller first on ties, then by
// enum order for determinism. Only bricks up to 3 plates tall are listed;
// taller ones are produced by merging stacked columns (see pack.odin).
@(private)
sort_by_volume :: proc "contextless" (list: []Brick_ID) {
	less :: proc "contextless" (a, b: Brick_ID) -> bool {
		sa, sb := BRICK_DATA[a].size, BRICK_DATA[b].size
		va, vb := sa.x * sa.y * sa.z, sb.x * sb.y * sb.z
		if va != vb {
			return va > vb
		}
		if sa.z != sb.z {
			return sa.z > sb.z
		}
		return a < b
	}
	for i in 1 ..< len(list) {
		j := i
		for j > 0 && less(list[j], list[j - 1]) {
			list[j], list[j - 1] = list[j - 1], list[j]
			j -= 1
		}
	}
}

solid_bricks :: proc() -> []Brick_ID {
	return solid_list[:solid_count]
}

plate_bricks :: proc() -> []Brick_ID {
	return plate_list[:plate_count]
}
