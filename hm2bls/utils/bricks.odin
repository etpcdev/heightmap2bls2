package utils

import "core:fmt"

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
	ModTerLayered, // stepped modTer terrain: full cubes + corner wedges
	ModTerFull, // smooth modTer terrain: full fractional + steep piece range
}

preset_is_modter :: proc(p: Brick_Preset) -> bool {
	return p == .ModTerLayered || p == .ModTerFull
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
	case .ModTerLayered, .ModTerFull:
		// No large brick: merging is disabled (merge_ratio 1x1). Corner
		// wedges are handled separately via modter_set's wedge def.
		// (Placeholder 4x4x10 cube; the pipeline overwrites small/large
		// per modter_size for both modTer presets.)
		cube := BrickDef{ui_name = " 4x Cube", shape_x = 4, shape_y = 4, shape_z = 10}
		return cube, cube
	}
	return {}, {}
}

// modter_wedge_angle maps the direction of the OUTSIDE diagonal of a convex
// layer corner to a wedge angle: the wedge sits in the UPPER corner cell and
// its slope face descends toward that diagonal (away from the plateau).
// Verified in game 2026-10-11: at angle 0 the face looks down the -x-y
// diagonal (from the 4cW.blb quads), and angles rotate the face clockwise
// seen from above, same convention as the old ramps.
modter_wedge_angle :: proc(dx, dy: int) -> int {
	if dx == 1 && dy == 1 {
		return 2
	}
	if dx == -1 && dy == 1 {
		return 1
	}
	if dx == 1 && dy == -1 {
		return 3
	}
	return 0
}

// Wedge open-face geometry (W/S open at angle 0, verified 4x/8x): shared
// by the chain-breaking pass below.
_wrot_cw :: proc(x, y: int) -> (int, int) {
	return y, -x
}

_wopen_sides :: proc(angle: int, s1x, s1y, s2x, s2y: ^int) {
	ax, ay := -1, 0 // W
	bx, by := 0, -1 // S
	for _ in 0 ..< angle {
		ax, ay = _wrot_cw(ax, ay)
		bx, by = _wrot_cw(bx, by)
	}
	s1x^, s1y^ = ax, ay
	s2x^, s2y^ = bx, by
}

_wfaces_open :: proc(angle, dx, dy: int) -> bool {
	s1x, s1y, s2x, s2y := 0, 0, 0, 0
	_wopen_sides(angle, &s1x, &s1y, &s2x, &s2y)
	return (dx == s1x && dy == s1y) || (dx == s2x && dy == s2y)
}

// modter_layered_wedges runs the Layered wedge census: caps on convex outer
// corners (single-pass trigger + open-face chain breaking), returned as a
// caller-owned array parallel to heights (-1 = cube, else wedge angle).
// Shared by the pipeline (emit + estimate guard) and the preview (backing
// estimate) so both agree on which columns are wedges. The trigger is
// scale-free (strict inequalities only), so it transfers exactly between
// full-res and capped preview grids. Out-of-bounds counts as lower (air).
modter_layered_wedges :: proc(heights: []int, w, h: int, allocator := context.allocator) -> []int {
	wedge_angle := make([]int, w*h, allocator)
	for i in 0 ..< len(wedge_angle) {
		wedge_angle[i] = -1
	}
	lower :: proc(hs: []int, w, h, col, row, hv: int) -> bool {
		if col < 0 || col >= w || row < 0 || row >= h {
			return true
		}
		return hs[row*w+col] < hv
	}
	high :: proc(hs: []int, w, h, col, row, hv: int) -> bool {
		if col < 0 || col >= w || row < 0 || row >= h {
			return true
		}
		return hs[row*w+col] >= hv
	}
	for row in 0 ..< h {
		for col in 0 ..< w {
			idx := row * w + col
			hv := heights[idx]
			// Diagonals (dx, dy); the two adjacent cardinals are the
			// outside faces, the other two continue the plateau.
			// At least one outside face must be real, in-bounds, lower
			// terrain: otherwise flat ground (or a lone plateau) meeting
			// map void at the map corners would bevel into nothing.
			diags := [4][2]int{{1, 1}, {1, -1}, {-1, 1}, {-1, -1}}
			for d in diags {
				dx, dy := d[0], d[1]
				real_drop := false
				if col+dx >= 0 && col+dx < w && heights[row*w+col+dx] < hv {
					real_drop = true
				}
				if row+dy >= 0 && row+dy < h && heights[(row+dy)*w+col] < hv {
					real_drop = true
				}
				if col+dx >= 0 && col+dx < w && row+dy >= 0 && row+dy < h &&
					heights[(row+dy)*w+col+dx] < hv {
					real_drop = true
				}
				if !real_drop {
					continue
				}
				if !lower(heights, w, h, col+dx, row, hv) {
					continue
				}
				if !lower(heights, w, h, col, row+dy, hv) {
					continue
				}
				if !lower(heights, w, h, col+dx, row+dy, hv) {
					continue
				}
				if !high(heights, w, h, col-dx, row, hv) {
					continue
				}
				if !high(heights, w, h, col, row-dy, hv) {
					continue
				}
				wedge_angle[idx] = modter_wedge_angle(dx, dy)
			}
		}
	}
	// Open-face chain breaking: a wedge whose open side faces another
	// wedge's open side resets to a plain cube. Neighbours are cubes or
	// wedges only, and cubes terminate every entry ray, so only
	// wedge/wedge facing pairs matter. Single pass, any order.
	for row in 0 ..< h {
		for col in 0 ..< w {
			idx := row * w + col
			if wedge_angle[idx] < 0 {
				continue
			}
			s1x, s1y, s2x, s2y := 0, 0, 0, 0
			_wopen_sides(wedge_angle[idx], &s1x, &s1y, &s2x, &s2y)
			sides := [2][2]int{{s1x, s1y}, {s2x, s2y}}
			for s in sides {
				nc, nr := col + s[0], row + s[1]
				// Open sides face in-bounds real drops by
				// construction (real_drop gate).
				if nc < 0 || nc >= w || nr < 0 || nr >= h {
					continue
				}
				if na := wedge_angle[nr*w+nc]; na >= 0 &&
					_wfaces_open(na, -s[0], -s[1]) {
					wedge_angle[idx] = -1
					break
				}
			}
		}
	}
	return wedge_angle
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

// modter_ramp_angle maps the fall direction of a straight slope to a brick
// angle: the ramp sits in the UPPER cell and descends toward its single
// lower cardinal neighbour. Clockwise seen from above, verified in game
// during the ramp era (and re-verified for the Full preset's calibration).
modter_ramp_angle :: proc(dx, dy: int) -> int {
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

// modter_ramp_dir inverts modter_ramp_angle: the fall (downhill) direction
// of a placed ramp of the given angle.
modter_ramp_dir :: proc(angle: int) -> (dx, dy: int) {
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

// modter_unit is the ModTerFull height quantum in plates: quarter steps for
// 8/16/32/64, half steps for 4x (the packs only ship 1/2h pieces at 4x).
modter_unit :: proc(size: int) -> int {
	switch size {
	case 4:
		return 5
	case 16:
		return 10
	case 32:
		return 20
	case 64:
		return 40
	}
	return 5
}

// ModTerFull height classes: quarter-step fractions of the cube step, plus
// the double-height steep piece. Index selects the uiName/shape_z row.
MT_HQ1    :: 0 // 1 quarter (1 half at 4x)
MT_HQ2    :: 1 // 2 quarters (full step at 4x)
MT_HQ3    :: 2 // 3 quarters
MT_HFULL  :: 3 // full step
MT_HSTEEP :: 4 // double step (8/16/32 only; 4x and 64x have no steep piece)

// Top-piece kinds for the Full autotiler.
MT_CUBE   :: 0 // closed flat top (all heights)
MT_RAMP   :: 1 // closed slope, straight drop (all heights incl. steep)
MT_WEDGE  :: 2 // open half-bottom corner cap: always needs solid below
MT_CORNER :: 3 // corner piece (variant in top_variant)

// ModTer_Pieces is the full non-inverted piece range for one cell size
// (roads excluded: separate road-tiling system, not heightfield smoothing).
// Missing combinations stay zero-valued (empty ui_name): 4x has half+full
// only, 64x has no steep. uiNames are byte-exact from the packs' Server.cs
// files: full cubes carry padding (" 4x Cube" leading, "Nx Cube "
// trailing); every fractional/ramp/wedge/steep/corner name has no padding.
// Corner solids decoded from .blb quads + filed normals (8x full ref):
// CA = NE tetra tip, open half-bottom (backing needed); CB = box-minus-SW
// concave fill, closed; CC = full pyramid apex NE, closed; CD = corner bowl
// draining to SW-bottom, closed. In-game testing assigns the pocket trigger
// (level pair + relief, non-uniform toe) to CA, not CD: CA's slope faces
// the relief and its open faces sit against the pocket. CD is benched (no
// distinct safe trigger remains: pockets=CA, pits=CB, convex=CC, all
// user-verified); reinstate on demand.
ModTer_Pieces :: struct {
	cube:    [5]BrickDef,
	ramp:    [5]BrickDef,
	wedge:   [5]BrickDef,
	corners: [4][5]BrickDef, // variant A,B,C,D x height class
}

// ModTer corner variants.
MT_CA :: 0
MT_CB :: 1
MT_CC :: 2
MT_CD :: 3

modter_has_steep :: proc(size: int) -> bool {
	return size == 8 || size == 16 || size == 32
}

// modter_class_for_units maps a drop (or height remainder) measured in the
// size's quantization units to a height class, or -1 when no piece spans
// it: quarter sizes take 1..4 quarters and 8 (steep, 8/16/32 only); 4x
// halves take 1 (half) and 2 (full). Drops of 5..7 quarters, 8+ without a
// steep piece, and 3+ halves at 4x have no piece: callers fall back to
// cubes (pack limitation, documented per call site).
modter_class_for_units :: proc(size: int, n: int) -> int {
	if size == 4 {
		if n == 1 {
			return MT_HQ2
		}
		if n == 2 {
			return MT_HFULL
		}
		return -1
	}
	if n >= 1 && n <= 4 {
		return n - 1
	}
	if n == 8 && modter_has_steep(size) {
		return MT_HSTEEP
	}
	return -1
}

// modter_corner_name builds the byte-exact uiName for a corner piece:
// "<size>x Corner<V>[ 1/4h| 1/2h| 3/4h|| Steep]" with no padding (verified
// against every pack Server.cs). Corner letters: 0=A, 1=B, 2=C, 3=D.
modter_corner_name :: proc(size, variant, class: int, allocator := context.temp_allocator) -> string {
	letters := [4]string{"A", "B", "C", "D"}
	suffixes := [5]string{" 1/4h", " 1/2h", " 3/4h", "", " Steep"}
	return fmt.tprintf("%dx Corner%s%s", size, letters[variant], suffixes[class])
}

// modter_corner_rise returns the plate height of a corner class: quarter
// fractions of the step, except 4x halves (Q2 = half step 5, Full = 10).
modter_corner_rise :: proc(size, class: int) -> int {
	u := modter_unit(size)
	s := modter_step(size)
	switch class {
	case MT_HQ1:
		return u
	case MT_HQ2:
		if size == 4 {
			return 5
		}
		return 2 * u
	case MT_HQ3:
		return 3 * u
	case MT_HFULL:
		return s
	}
	return 2 * s
}

// modter_corner_avail reports whether a corner variant+class ships in the
// packs, verified against every pack Server.cs: 4x ships full-height
// corners A-D (4xPack) plus 1/2h A/B only (RampsPack has no CC/CD 1/2h);
// 64x ships everything but steep; 8/16/32 ship everything.
modter_corner_avail :: proc(size, variant, class: int) -> bool {
	if size == 4 {
		if class == MT_HFULL {
			return true
		}
		// RampsPack 1/2h stops at CornerB; there is no 4x CornerC/D 1/2h.
		return class == MT_HQ2 && (variant == MT_CA || variant == MT_CB)
	}
	if class == MT_HSTEEP {
		return modter_has_steep(size)
	}
	return true
}

// modter_pieces_corners fills the corner table for a size. Corner angles
// share the wedge diagonal mapping (all variants orient by their outside
// diagonal at angle 0 — hypothesis; per-variant calibration decides).
modter_pieces_corners :: proc(size: int, p: ^ModTer_Pieces) {
	s := modter_valid_size(size)
	for v in 0 ..< 4 {
		for c in 0 ..< 5 {
			if !modter_corner_avail(s, v, c) {
				continue
			}
			p.corners[v][c] = BrickDef{
				ui_name = modter_corner_name(s, v, c),
				shape_x = s,
				shape_y = s,
				shape_z = modter_corner_rise(s, c),
			}
		}
	}
}

modter_pieces :: proc(size: int) -> ModTer_Pieces {
	switch size {
	case 4:
		return ModTer_Pieces{
			cube = {
				{},
				BrickDef{ui_name = "4x Cube 1/2h", shape_x = 4, shape_y = 4, shape_z = 5},
				{},
				BrickDef{ui_name = " 4x Cube", shape_x = 4, shape_y = 4, shape_z = 10},
				{},
			},
			ramp = {
				{},
				BrickDef{ui_name = "4x Ramp 1/2h", shape_x = 4, shape_y = 4, shape_z = 5},
				{},
				BrickDef{ui_name = "4x Ramp", shape_x = 4, shape_y = 4, shape_z = 10},
				{},
			},
			wedge = {
				{},
				BrickDef{ui_name = "4x Wedge 1/2h", shape_x = 4, shape_y = 4, shape_z = 5},
				{},
				BrickDef{ui_name = "4x Wedge", shape_x = 4, shape_y = 4, shape_z = 10},
				{},
			},
		}
	case 16:
		return ModTer_Pieces{
			cube = {
				BrickDef{ui_name = "16x Cube 1/4h", shape_x = 16, shape_y = 16, shape_z = 10},
				BrickDef{ui_name = "16x Cube 1/2h", shape_x = 16, shape_y = 16, shape_z = 20},
				BrickDef{ui_name = "16x Cube 3/4h", shape_x = 16, shape_y = 16, shape_z = 30},
				BrickDef{ui_name = "16x Cube ", shape_x = 16, shape_y = 16, shape_z = 40},
				BrickDef{ui_name = "16x Cube Steep", shape_x = 16, shape_y = 16, shape_z = 80},
			},
			ramp = {
				BrickDef{ui_name = "16x Ramp 1/4h", shape_x = 16, shape_y = 16, shape_z = 10},
				BrickDef{ui_name = "16x Ramp 1/2h", shape_x = 16, shape_y = 16, shape_z = 20},
				BrickDef{ui_name = "16x Ramp 3/4h", shape_x = 16, shape_y = 16, shape_z = 30},
				BrickDef{ui_name = "16x Ramp", shape_x = 16, shape_y = 16, shape_z = 40},
				BrickDef{ui_name = "16x Ramp Steep", shape_x = 16, shape_y = 16, shape_z = 80},
			},
			wedge = {
				BrickDef{ui_name = "16x Wedge 1/4h", shape_x = 16, shape_y = 16, shape_z = 10},
				BrickDef{ui_name = "16x Wedge 1/2h", shape_x = 16, shape_y = 16, shape_z = 20},
				BrickDef{ui_name = "16x Wedge 3/4h", shape_x = 16, shape_y = 16, shape_z = 30},
				BrickDef{ui_name = "16x Wedge", shape_x = 16, shape_y = 16, shape_z = 40},
				BrickDef{ui_name = "16x Wedge Steep", shape_x = 16, shape_y = 16, shape_z = 80},
			},
		}
	case 32:
		return ModTer_Pieces{
			cube = {
				BrickDef{ui_name = "32x Cube 1/4h", shape_x = 32, shape_y = 32, shape_z = 20},
				BrickDef{ui_name = "32x Cube 1/2h", shape_x = 32, shape_y = 32, shape_z = 40},
				BrickDef{ui_name = "32x Cube 3/4h", shape_x = 32, shape_y = 32, shape_z = 60},
				BrickDef{ui_name = "32x Cube ", shape_x = 32, shape_y = 32, shape_z = 80},
				BrickDef{ui_name = "32x Cube Steep", shape_x = 32, shape_y = 32, shape_z = 160},
			},
			ramp = {
				BrickDef{ui_name = "32x Ramp 1/4h", shape_x = 32, shape_y = 32, shape_z = 20},
				BrickDef{ui_name = "32x Ramp 1/2h", shape_x = 32, shape_y = 32, shape_z = 40},
				BrickDef{ui_name = "32x Ramp 3/4h", shape_x = 32, shape_y = 32, shape_z = 60},
				BrickDef{ui_name = "32x Ramp", shape_x = 32, shape_y = 32, shape_z = 80},
				BrickDef{ui_name = "32x Ramp Steep", shape_x = 32, shape_y = 32, shape_z = 160},
			},
			wedge = {
				BrickDef{ui_name = "32x Wedge 1/4h", shape_x = 32, shape_y = 32, shape_z = 20},
				BrickDef{ui_name = "32x Wedge 1/2h", shape_x = 32, shape_y = 32, shape_z = 40},
				BrickDef{ui_name = "32x Wedge 3/4h", shape_x = 32, shape_y = 32, shape_z = 60},
				BrickDef{ui_name = "32x Wedge", shape_x = 32, shape_y = 32, shape_z = 80},
				BrickDef{ui_name = "32x Wedge Steep", shape_x = 32, shape_y = 32, shape_z = 160},
			},
		}
	case 64:
		return ModTer_Pieces{
			cube = {
				BrickDef{ui_name = "64x Cube 1/4h", shape_x = 64, shape_y = 64, shape_z = 40},
				BrickDef{ui_name = "64x Cube 1/2h", shape_x = 64, shape_y = 64, shape_z = 80},
				BrickDef{ui_name = "64x Cube 3/4h", shape_x = 64, shape_y = 64, shape_z = 120},
				BrickDef{ui_name = "64x Cube ", shape_x = 64, shape_y = 64, shape_z = 160},
				{},
			},
			ramp = {
				BrickDef{ui_name = "64x Ramp 1/4h", shape_x = 64, shape_y = 64, shape_z = 40},
				BrickDef{ui_name = "64x Ramp 1/2h", shape_x = 64, shape_y = 64, shape_z = 80},
				BrickDef{ui_name = "64x Ramp 3/4h", shape_x = 64, shape_y = 64, shape_z = 120},
				BrickDef{ui_name = "64x Ramp", shape_x = 64, shape_y = 64, shape_z = 160},
				{},
			},
			wedge = {
				BrickDef{ui_name = "64x Wedge 1/4h", shape_x = 64, shape_y = 64, shape_z = 40},
				BrickDef{ui_name = "64x Wedge 1/2h", shape_x = 64, shape_y = 64, shape_z = 80},
				BrickDef{ui_name = "64x Wedge 3/4h", shape_x = 64, shape_y = 64, shape_z = 120},
				BrickDef{ui_name = "64x Wedge", shape_x = 64, shape_y = 64, shape_z = 160},
				{},
			},
		}
	}
	// size 8 (and fallback)
	return ModTer_Pieces{
		cube = {
			BrickDef{ui_name = "8x Cube 1/4h", shape_x = 8, shape_y = 8, shape_z = 5},
			BrickDef{ui_name = "8x Cube 1/2h", shape_x = 8, shape_y = 8, shape_z = 10},
			BrickDef{ui_name = "8x Cube 3/4h", shape_x = 8, shape_y = 8, shape_z = 15},
			BrickDef{ui_name = "8x Cube ", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Cube Steep", shape_x = 8, shape_y = 8, shape_z = 40},
		},
		ramp = {
			BrickDef{ui_name = "8x Ramp 1/4h", shape_x = 8, shape_y = 8, shape_z = 5},
			BrickDef{ui_name = "8x Ramp 1/2h", shape_x = 8, shape_y = 8, shape_z = 10},
			BrickDef{ui_name = "8x Ramp 3/4h", shape_x = 8, shape_y = 8, shape_z = 15},
			BrickDef{ui_name = "8x Ramp", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Ramp Steep", shape_x = 8, shape_y = 8, shape_z = 40},
		},
		wedge = {
			BrickDef{ui_name = "8x Wedge 1/4h", shape_x = 8, shape_y = 8, shape_z = 5},
			BrickDef{ui_name = "8x Wedge 1/2h", shape_x = 8, shape_y = 8, shape_z = 10},
			BrickDef{ui_name = "8x Wedge 3/4h", shape_x = 8, shape_y = 8, shape_z = 15},
			BrickDef{ui_name = "8x Wedge", shape_x = 8, shape_y = 8, shape_z = 20},
			BrickDef{ui_name = "8x Wedge Steep", shape_x = 8, shape_y = 8, shape_z = 40},
		},
	}
}


