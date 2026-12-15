package utils

import "core:math"
import "core:testing"

@(test)
test_cave_smooth_weight_falloff :: proc(t: ^testing.T) {
	strength := f32(0.8)
	prev := f32(1e9)
	for d in 1 ..= 3 {
		w := cave_smooth_weight(d, 3, strength)
		testing.expect(t, w > 0)
		testing.expect(t, w < prev)
		prev = w
	}
	testing.expect_value(t, cave_smooth_weight(0, 3, strength), f32(0))
	testing.expect_value(t, cave_smooth_weight(4, 3, strength), f32(0))
	// Documented quadratic formula: strength * ((R + 1 - d)/(R + 1))^2.
	expected := strength * f32(3.0 / 4.0) * f32(3.0 / 4.0)
	testing.expect(t, math.abs(cave_smooth_weight(1, 3, strength) - expected) < 1e-6)
}

@(test)
test_cave_point_drag_elastic_falloff_math :: proc(t: ^testing.T) {
	pts := make([]Cave_Point, 9)
	defer delete(pts)
	for i in 0 ..< len(pts) {
		pts[i] = Cave_Point{x = f32(i) * 0.1, y = 0.5, z = 50}
	}
	drag_idx := 4
	target := Cave_Point{x = 0.4, y = 0.7, z = 70}
	strength := f32(0.6)
	// passes=0 isolates the exact proportional-falloff formula.
	cave_apply_point_drag(pts, drag_idx, target, strength, 3, 0)
	testing.expect_value(t, pts[drag_idx], target)
	for d in 1 ..= 3 {
		w := cave_smooth_weight(d, 3, strength)
		testing.expect(t, math.abs(pts[drag_idx-d].y - (0.5 + 0.2*w)) < 1e-5)
		testing.expect(t, math.abs(pts[drag_idx+d].z - (50 + 20*w)) < 1e-4)
	}
	// Far points (outside radius) stay untouched.
	testing.expect_value(t, pts[0].y, f32(0.5))
	testing.expect_value(t, pts[8].y, f32(0.5))
	// Neighbour displacement decreases monotonically with distance.
	dy1 := pts[5].y - 0.5
	dy2 := pts[6].y - 0.5
	dy3 := pts[7].y - 0.5
	testing.expect(t, dy1 > dy2 && dy2 > dy3 && dy3 > 0)
}

@(test)
test_cave_point_drag_laplacian_smooths_curve :: proc(t: ^testing.T) {
	pts := make([]Cave_Point, 9)
	defer delete(pts)
	// Kinked path before the drag.
	for i in 0 ..< len(pts) {
		pts[i] = Cave_Point{x = f32(i) * 0.1, y = 0.5 + (0.06 if i == 4 else 0), z = 50}
	}
	drag_idx := 4
	target := Cave_Point{x = 0.4, y = 0.82, z = 70}
	cave_apply_point_drag(pts, drag_idx, target, CAVE_SMOOTH_STRENGTH, CAVE_SMOOTH_RADIUS, CAVE_SMOOTH_PASSES)
	// Dragged point pinned, far points outside radius unchanged.
	testing.expect_value(t, pts[drag_idx], target)
	testing.expect_value(t, pts[0].y, f32(0.5))
	testing.expect_value(t, pts[8].y, f32(0.5))
	// Neighbours follow in the drag direction with smooth falloff, and the
	// Laplacian relaxation keeps the curve monotone (no overshoot above the
	// target or below the original baseline).
	testing.expect(t, pts[3].y > 0.5 && pts[3].y < target.y)
	testing.expect(t, pts[5].y > 0.5 && pts[5].y < target.y)
	testing.expect(t, pts[3].y > pts[2].y && pts[2].y > pts[1].y)
	testing.expect(t, pts[5].y > pts[6].y && pts[6].y > pts[7].y)
}

@(test)
test_cave_ops_from_points_minimums :: proc(t: ^testing.T) {
	pts := []Cave_Point{
		{x = 0.2, y = 0.3, z = 20},
		{x = 0.6, y = 0.5, z = 40},
	}
	ops := cave_ops_from_points(pts, 4, 5, context.temp_allocator)
	testing.expect_value(t, len(ops), 1)
	testing.expect_value(t, ops[0].kind, Cave_Op_Kind.Tunnel)
	testing.expect(t, ops[0].sloped)
	testing.expect(t, ops[0].floor == 20 && ops[0].floor1 == 40)
	// Clear height clamps to the 10-plate minimum layer.
	testing.expect(t, ops[0].ceil - ops[0].floor >= CAVE_MIN_CLEAR)
	testing.expect(t, ops[0].ceil1 - ops[0].floor1 >= CAVE_MIN_CLEAR)
}
