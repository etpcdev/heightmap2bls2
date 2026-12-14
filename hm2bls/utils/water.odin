package utils

import "core:math"

// Explicit water level: one map setting shared by the flora habitat gates,
// the live flora estimate and the 3D preview water plane. Make preserves the
// setting unchanged (the Sea slider shapes terrain only).
//
// Settings.water_level is append-only and encoded in one int so old files
// (missing field => 0) keep the legacy behaviour exactly:
//
//   0       = Auto: the legacy 5% height-percentile water table
//             (flora_water in habitat.odin, including its plateau rule);
//   1..101  = explicit height-range percent: stored = pct + 1, pct in 0..100.
//
// The explicit level is a percent of the grid's height range (min..max),
// rounded down to a whole plate: sea = min + floor((max-min) * pct / 100).
// Every consumer works in the height grid's own plate units, so the value
// scales with Max height and is independent of map resolution.

WATER_LEVEL_AUTO      :: 0
WATER_LEVEL_PCT_MAX   :: 100
WATER_LEVEL_STORE_MAX :: WATER_LEVEL_PCT_MAX + 1
// Auto's display value: the legacy sea percentile (see FLORA_SEA_PCTL).
WATER_AUTO_DISPLAY_PCT :: 5

Water_Level :: struct {
	auto: bool,
	pct:  int, // 0..100 (display default 5 in Auto mode)
}

// water_level_encode maps (Auto, pct) to the persisted Settings encoding.
water_level_encode :: proc(auto: bool, pct: int) -> int {
	if auto {
		return WATER_LEVEL_AUTO
	}
	return clamp(pct, 0, WATER_LEVEL_PCT_MAX) + 1
}

// water_level_decode maps a persisted Settings value back to (Auto, pct).
// Missing/out-of-range values from old or hand-edited presets fall back to
// Auto (the legacy behaviour).
water_level_decode :: proc(v: int) -> Water_Level {
	if v <= WATER_LEVEL_AUTO || v > WATER_LEVEL_STORE_MAX {
		return Water_Level{auto = true, pct = WATER_AUTO_DISPLAY_PCT}
	}
	return Water_Level{auto = false, pct = clamp(v - 1, 0, WATER_LEVEL_PCT_MAX)}
}

// water_pct_plate resolves an explicit height-range percent against a height
// grid. ok is false for an empty or perfectly flat grid (no water concept,
// matching flora_water's flat-grid rule).
water_pct_plate :: proc(heights: []int, pct: int) -> (plate: int, ok: bool) {
	if len(heights) == 0 {
		return 0, false
	}
	mn, mx := heights[0], heights[0]
	for v in heights {
		mn = min(mn, v)
		mx = max(mx, v)
	}
	if mx <= mn {
		return mn, false
	}
	p := clamp(pct, 0, WATER_LEVEL_PCT_MAX)
	if p <= 0 {
		return mn, true
	}
	if p >= WATER_LEVEL_PCT_MAX {
		return mx, true
	}
	span := f64(mx) - f64(mn)
	return mn + int(math.floor(span * f64(p) / 100.0)), true
}
