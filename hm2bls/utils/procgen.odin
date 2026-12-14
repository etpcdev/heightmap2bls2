package utils

import "core:math"

// Procedural map generation for the Make tab: seeded value-noise fBm
// height fields smoothed by thermal-erosion (talus) passes. Pure procs,
// no GUI state — headless-testable. Deterministic: same
// (size, seed, scale, octaves, erosion) yields byte-identical grids.

// proc_hash2 is a deterministic 2D lattice hash (splitmix64-style mix
// of the cell coords + seed). Negative coords are fine (wrapping
// multiply), though the generator only samples x, y >= 0.
proc_hash2 :: proc(x, y: int, seed: u64) -> u64 {
	z := u64(x) * 0x9E3779B97F4A7C15 + u64(y) * 0xBF58476D1CE4E5B9 + seed * 0x94D049BB133111EB
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}

// proc_lattice returns the pseudo-random gradient-free value [0, 1] of
// one lattice cell (top 24 bits of the hash — plenty for 8-bit maps).
proc_lattice :: proc(x, y: int, seed: u64) -> f32 {
	return f32(proc_hash2(x, y, seed) >> 40) / f32(1 << 24)
}

// proc_value_noise samples smooth value noise at float coords: bilinear
// blend of the four lattice corners under a smootherstep curve.
proc_value_noise :: proc(x, y: f32, seed: u64) -> f32 {
	xi := int(math.floor(x))
	yi := int(math.floor(y))
	xf := x - f32(xi)
	yf := y - f32(yi)
	sx := xf * xf * xf * (xf * (xf * 6 - 15) + 10)
	sy := yf * yf * yf * (yf * (yf * 6 - 15) + 10)
	a := proc_lattice(xi, yi, seed)
	b := proc_lattice(xi + 1, yi, seed)
	c := proc_lattice(xi, yi + 1, seed)
	d := proc_lattice(xi + 1, yi + 1, seed)
	return a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy
}

// proc_fbm stacks octaves of value noise (2x frequency, 0.5x amplitude
// each), normalized by total amplitude so the output stays in [0, 1].
proc_fbm :: proc(x, y: f32, octaves: int, seed: u64) -> f32 {
	amp := f32(0.5)
	freq := f32(1)
	sum := f32(0)
	norm := f32(0)
	for o in 0 ..< max(1, octaves) {
		// Distinct stream per octave (offset the seed, not the coords,
		// so octave 0 tiles identically at any octave count).
		sum += amp * proc_value_noise(x * freq, y * freq, seed + u64(o) * 0x9E3779B97F4A7C15)
		norm += amp
		amp *= 0.5
		freq *= 2
	}
	return sum / norm
}

// procgen_heights builds a size x size height field in [0, 1] (row-major,
// owned by the caller). scale 1 = ~4 features across the map, 8 = ~32.
// (Kept for headless parity; the Make tab uses procgen_heights2 +
// PROC_RECIPES below.)
procgen_heights :: proc(size, seed, scale, octaves: int, allocator := context.allocator) -> []f32 {
	s := max(16, size)
	out := make([]f32, s * s, allocator)
	f := f32(max(1, scale)) * 4 / f32(s)
	sd := u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x12345
	for y in 0 ..< s {
		for x in 0 ..< s {
			out[y * s + x] = proc_fbm(f32(x) * f, f32(y) * f, octaves, sd)
		}
	}
	return out
}

PROC_TALUS :: f32(0.02) // normalized-height cliff limit per talus pass

// ---------------------------------------------------------------------------
// Recipe-driven generation (Make tab v2): per-biome landforms.
// ---------------------------------------------------------------------------

// Proc_Arch groups biomes into landform families. Cliffs are not their
// own family: they emerge from terrace walls (canyon/mesas), steep
// island coasts, and sharp ridged gradients (mountains).
Proc_Arch :: enum {
	Plains, // gentle warped fBm (grasslands, tundra ...)
	Hills, // rolling mid fBm (temperate, moor ...)
	Mountains, // ridged multifractal (snowfield, scree, crystal ...)
	Canyon, // terraced bands + slot carve (canyon, mars mesas)
	Dunes, // directionally stretched (dunes, ash, alien desert)
	Islands, // radial mask + coast (beach, riverbank channels)
	Volcanic, // cone + crater (volcanic, lava)
	Basin, // flat + high water table (swamp, toxic, blood marsh)
}

// Proc_Recipe parameterizes one biome's landforms. Zero values disable
// the stage (warp/terrace/stretch/cone/crater/island/channel all off =
// plain fBm, which is what the old generator produced everywhere).
Proc_Recipe :: struct {
	arch:           Proc_Arch,
	scale:          f32, // base frequency: ~4*scale features across
	warp:           f32, // domain-warp strength in map units (0 = off)
	ridged:         f32, // 0 = pure fBm .. 1 = pure ridged blend
	amp:            f32, // height amplitude before the sea offset
	terrace_levels: int, // quantization bands (0 = off)
	terrace_amt:    f32, // 0..1 mix toward the quantized height
	stretch:        f32, // x-axis compression for dune ridges (1 = off)
	cone:           f32, // volcanic cone height (0 = off)
	crater:         f32, // crater bowl depth (0 = off; central bowl, or per-crater with craters)
	craters:        int, // impact field count (0 = off; seeded bowls + rims across the map)
	island_r:       f32, // coast radius in half-map units (0 = off)
	coast_steep:    f32, // higher = cliffier coasts
	channel:        f32, // carve depth for rivers/slots (0 = off)
	bands:          int, // flow-band stripes, horizontal (0 = off; gas giants)
	sea:            f32, // base level offset (+ = drier, - = wetter)
}

// smoothstep helper (edge0 < edge1, x clamped).
proc_smooth :: proc(edge0, edge1, x: f32) -> f32 {
	t := clamp((x - edge0) / (edge1 - edge0), 0, 1)
	return t * t * (3 - 2 * t)
}

// proc_ridged stacks octaves of 1-|noise| (sharp crests, flat valleys),
// normalized to [0, 1] like proc_fbm.
proc_ridged :: proc(x, y: f32, octaves: int, seed: u64) -> f32 {
	amp := f32(0.5)
	freq := f32(1)
	sum := f32(0)
	norm := f32(0)
	for o in 0 ..< max(1, octaves) {
		n := proc_value_noise(x * freq, y * freq, seed + u64(o) * 0xC2B2AE63BE3960EF)
		r := 1 - abs(n * 2 - 1)
		sum += amp * r * r
		norm += amp
		amp *= 0.5
		freq *= 2.1
	}
	return sum / norm
}

// procgen_heights2 builds a size x size height field from a recipe
// (row-major, owned by the caller). scale_mult multiplies the recipe
// frequency (the UI Scale slider, neutral at 3); sea_user offsets the
// water table in [-0.2, +0.2] (the UI Sea slider, neutral at 50).
procgen_heights2 :: proc(size, seed: int, r: Proc_Recipe, octaves: int, scale_mult, sea_user: f32, allocator := context.allocator) -> []f32 {
	s := max(16, size)
	out := make([]f32, s * s, allocator)
	// nx/ny are normalized [0, 1): f is features across the whole map.
	f := r.scale * scale_mult * 4
	sd := u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x12345
	wseed := sd ~ 0xABCDEF0123456789
	cseed := sd ~ 0x5778103323AB47E1
	// Impact-field crater list, spawned once (fixed order = deterministic).
	ccx := make([]f32, max(r.craters, 0), allocator)
	ccy := make([]f32, max(r.craters, 0), allocator)
	ccr := make([]f32, max(r.craters, 0), allocator)
	defer delete(ccx)
	defer delete(ccy)
	defer delete(ccr)
	if r.craters > 0 && r.crater > 0 {
		cst := sd ~ 0xC4A7E3581D02739
		for i in 0 ..< r.craters {
			cst = cst * 0x2545F4914F6CDD1D + 0x9E3779B97F4A7C15
			ccx[i] = (f32((cst >> 11) & 0xFFFF) / 65535 - 0.5) * 2
			cst = cst * 0x2545F4914F6CDD1D + 0x9E3779B97F4A7C15
			ccy[i] = (f32((cst >> 11) & 0xFFFF) / 65535 - 0.5) * 2
			cst = cst * 0x2545F4914F6CDD1D + 0x9E3779B97F4A7C15
			ccr[i] = f32(0.06) * (0.5 + f32((cst >> 11) & 0xFFFF) / 65535 * 1.7)
		}
	}
	for y in 0 ..< s {
		for x in 0 ..< s {
			nx := f32(x) / f32(s)
			ny := f32(y) / f32(s)
			// Dune stretch: compress x so ridges run one direction.
			px := nx * max(r.stretch, 1)
			// Domain warp: offset the sample point by its own noise.
			wx, wy := f32(0), f32(0)
			if r.warp > 0 {
				qx := proc_fbm(px * f * 2, ny * f * 2, 3, wseed)
				qy := proc_fbm(px * f * 2 + 5.2, ny * f * 2 + 1.3, 3, wseed)
				wx = (qx - 0.5) * r.warp
				wy = (qy - 0.5) * r.warp
			}
			base := proc_fbm((px + wx) * f, (ny + wy) * f, octaves, sd)
			rg := proc_ridged((px + wx) * f, (ny + wy) * f, octaves, sd)
			h := base * (1 - r.ridged) + rg * r.ridged
			// Volcanic cone + crater (radial, centre of the map).
			if r.cone > 0 || r.crater > 0 {
				dx := (nx - 0.5) * 2
				dy := (ny - 0.5) * 2
				d := math.sqrt(dx * dx + dy * dy)
				if r.cone > 0 {
					h += r.cone * math.pow(max(0, 1 - d / 0.9), 1.5)
				}
				if r.crater > 0 && r.craters <= 0 {
					h -= r.crater * math.pow(max(0, 1 - d / 0.28), 2)
				}
			}
			// Impact field: pre-spawned crater bowls with raised rims.
			if r.craters > 0 && r.crater > 0 {
				ax := (nx - 0.5) * 2
				ay := (ny - 0.5) * 2
				for i in 0 ..< r.craters {
					dx := ax - ccx[i]
					// Cheap x-reject before the sqrt.
					if abs(dx) > ccr[i] * 1.4 {
						continue
					}
					dy := ay - ccy[i]
					dd := math.sqrt(dx * dx + dy * dy)
					if dd < ccr[i] {
						t := dd / ccr[i]
						h -= r.crater * (1 - t * t)
					} else if dd < ccr[i] * 1.4 {
						t := (dd - ccr[i]) / (ccr[i] * 0.4)
						h += r.crater * 0.5 * (1 - t * t)
					}
				}
			}
			// Island mask: radial falloff pushes the rim below the sea.
			// coast_steep narrows the smoothstep = cliffier coasts.
			if r.island_r > 0 {
				dx := (nx - 0.5) * 2
				dy := (ny - 0.5) * 2
				d := math.sqrt(dx * dx + dy * dy)
				w := 0.35 / max(r.coast_steep, 0.2)
				h -= proc_smooth(r.island_r - w, r.island_r + w, d) * 0.9
			}
			// Channel carve: narrow bands of a warped field cut rivers.
			if r.channel > 0 {
				c := proc_fbm((nx - wy) * f * 1.5 + 9.1, (ny + wx) * f * 1.5 + 3.7, 4, cseed)
				band := proc_smooth(0.72, 0.97, 1 - abs(c * 2 - 1))
				h -= band * r.channel
			}
			// Flow bands: triangle wave over a stretched-warped field reads
			// as horizontal stripes (gas giants). Half-blend keeps base
			// variation so bands wander instead of printing flat lines.
			if r.bands > 0 {
				c := proc_fbm((nx - wy) * f * 0.7 + 4.7, (ny + wx) * f * 2.2 + 8.3, 3, cseed)
				tri := abs((c * f32(r.bands) * 0.5 - math.floor(c * f32(r.bands) * 0.5)) - 0.5) * 2
				h = h * 0.5 + tri * 0.5
			}
			// Terraces quantize soft slopes into cliff bands.
			if r.terrace_levels > 1 && r.terrace_amt > 0 {
				q := math.floor(h * f32(r.terrace_levels)) / f32(r.terrace_levels)
				h = h * (1 - r.terrace_amt) + q * r.terrace_amt
			}
			out[y * s + x] = h * r.amp + r.sea + sea_user
		}
	}
	return out
}

// PROC_RECIPES maps every biome (BIOME_TABLE order: 16 natural +
// 12 exotic + 10 new worlds) to its landforms. Tuned for maps that read correctly at a
// glance: plains stay walkable, mountains spike, canyons band.
PROC_RECIPES := [BIOME_COUNT]Proc_Recipe{
	// 0 Grasslands: gentle plains.
	{arch = .Plains, scale = 1.2, warp = 0.10, amp = 0.45},
	// 1 Meadow: soft plains, slightly livelier.
	{arch = .Plains, scale = 1.6, warp = 0.14, amp = 0.50},
	// 2 Temperate: rolling hills.
	{arch = .Hills, scale = 2.0, warp = 0.16, amp = 0.62},
	// 3 Pine: foothills (ridged blend).
	{arch = .Hills, scale = 2.2, warp = 0.15, ridged = 0.35, amp = 0.70},
	// 4 Jungle: tangled warped hills.
	{arch = .Hills, scale = 2.4, warp = 0.30, amp = 0.66},
	// 5 Savanna: plains + flat-topped mesas.
	{arch = .Plains, scale = 1.1, warp = 0.08, amp = 0.42, terrace_levels = 5, terrace_amt = 0.55},
	// 6 Beach: island fringe (mostly land, water at the rim).
	{arch = .Islands, scale = 1.4, warp = 0.10, amp = 0.55, island_r = 1.15, coast_steep = 0.7, sea = -0.10},
	// 7 Dunes: wind-combed ridges.
	{arch = .Dunes, scale = 2.6, warp = 0.06, amp = 0.50, stretch = 3.0},
	// 8 Tundra: cold plains.
	{arch = .Plains, scale = 1.3, warp = 0.12, amp = 0.44},
	// 9 Snowfield: high ridged peaks.
	{arch = .Mountains, scale = 2.0, warp = 0.18, ridged = 0.85, amp = 1.05, sea = 0.10},
	// 10 Swamp: drowned flats.
	{arch = .Basin, scale = 1.0, warp = 0.12, amp = 0.30, sea = -0.16},
	// 11 Volcanic: cone + crater + ridged flanks.
	{arch = .Volcanic, scale = 2.2, warp = 0.12, ridged = 0.5, amp = 0.72, cone = 0.55, crater = 0.30},
	// 12 Scree: rubble slopes (ridged, heavy talus finish).
	{arch = .Mountains, scale = 2.4, warp = 0.10, ridged = 0.7, amp = 0.85},
	// 13 Canyon: terraced bands + slots.
	{arch = .Canyon, scale = 1.5, warp = 0.16, amp = 0.80, terrace_levels = 7, terrace_amt = 0.8, channel = 0.35},
	// 14 Moor: bleak low hills.
	{arch = .Hills, scale = 1.7, warp = 0.20, amp = 0.55},
	// 15 Riverbank: plains cut by one meandering channel.
	{arch = .Islands, scale = 1.3, warp = 0.22, amp = 0.50, channel = 0.45},
	// 16 Mars: rust mesas over desert.
	{arch = .Canyon, scale = 1.2, warp = 0.12, amp = 0.55, terrace_levels = 5, terrace_amt = 0.6},
	// 17 Burned: charred hills.
	{arch = .Hills, scale = 2.1, warp = 0.18, amp = 0.60},
	// 18 Ash waste: grey drifts.
	{arch = .Dunes, scale = 2.2, warp = 0.10, amp = 0.45, stretch = 2.5},
	// 19 Alien jungle: extremely tangled hills.
	{arch = .Hills, scale = 2.8, warp = 0.45, amp = 0.70},
	// 20 Alien desert: dunes + mesas.
	{arch = .Dunes, scale = 2.0, warp = 0.10, amp = 0.55, stretch = 2.5, terrace_levels = 4, terrace_amt = 0.4},
	// 21 Fungal: blobby low-frequency mounds.
	{arch = .Hills, scale = 0.9, warp = 0.35, amp = 0.55},
	// 22 Crystal: sharp spires.
	{arch = .Mountains, scale = 2.8, warp = 0.10, ridged = 1.0, amp = 1.0, sea = 0.05},
	// 23 Lava field: volcanic cone + heavy channels (flows).
	{arch = .Volcanic, scale = 2.0, warp = 0.14, ridged = 0.4, amp = 0.70, cone = 0.45, crater = 0.25, channel = 0.30},
	// 24 Toxic: poison pools in flats.
	{arch = .Basin, scale = 1.1, warp = 0.16, amp = 0.30, sea = -0.14},
	// 25 Ice planet: glaciated ridges.
	{arch = .Mountains, scale = 2.2, warp = 0.22, ridged = 0.75, amp = 0.95, sea = 0.05},
	// 26 Blood marsh: drowned flats.
	{arch = .Basin, scale = 1.0, warp = 0.14, amp = 0.30, sea = -0.15},
	// 27 Graveyard: gloomy knolls.
	{arch = .Hills, scale = 1.9, warp = 0.16, amp = 0.58},
	// 28 Gas giant: horizontal flow bands (band field + rust crests).
	{arch = .Dunes, scale = 1.0, warp = 0.15, ridged = 0.4, amp = 0.50, bands = 7, sea = 0.15},
	// 29 Cratered moon: pocked regolith plains (seeded crater field).
	{arch = .Plains, scale = 1.0, warp = 0.06, amp = 0.35, craters = 48, crater = 0.32, sea = 0.15},
	// 30 Coral atoll: sand island + turquoise reef slopes (steep mask
	// drop-off + deep bowl; flats read sand, slopes read reef).
	{arch = .Islands, scale = 1.2, warp = 0.10, amp = 0.40, island_r = 1.0, coast_steep = 0.9, crater = 0.45, sea = -0.10},
	// 31 Mushroom world: giant fungal forest floor.
	{arch = .Hills, scale = 1.1, warp = 0.30, amp = 0.50},
	// 32 Shattered earth: crack network over ember (heavy channels).
	{arch = .Hills, scale = 2.0, warp = 0.20, amp = 0.60, channel = 0.40},
	// 33 Glass desert: vitrified dune sea.
	{arch = .Dunes, scale = 2.4, warp = 0.05, amp = 0.45, stretch = 3.5},
	// 34 Storm world: dark banded rock.
	{arch = .Dunes, scale = 1.6, warp = 0.30, amp = 0.55, stretch = 5.0},
	// 35 Ember wastes: hotter volcanic cone + flows.
	{arch = .Volcanic, scale = 2.0, warp = 0.14, amp = 0.70, cone = 0.50, crater = 0.30, channel = 0.25},
	// 36 Crevasse glacier: cracked ice sheet.
	{arch = .Mountains, scale = 2.4, warp = 0.16, ridged = 0.8, amp = 0.90, channel = 0.35, sea = 0.10},
	// 37 Pillar forest: karst needle columns (thin pure-ridged spikes,
	// terraced sides, vegetated cliffs, misty forest floor).
	{arch = .Mountains, scale = 4.2, warp = 0.05, ridged = 1.0, amp = 0.95, terrace_levels = 6, terrace_amt = 0.65},
}

// procgen_stretch_peak scales the field so its highest point reads 1.0,
// using the full 8-bit range. Sub-sea values stay negative (the 8-bit
// conversion clamps them to the floor, as before). Shared by the GUI and
// CLI so both paths produce identical heights. Returns the height reference
// for the painter: the native peak capped at 1, i.e. the scale its absolute
// thresholds were tuned in (h01 * ref = native-scale height).
procgen_stretch_peak :: proc(hs: []f32) -> f32 {
	mx := f32(0)
	for v in hs {
		mx = max(mx, v)
	}
	if mx <= 0 {
		return 1
	}
	for i in 0 ..< len(hs) {
		hs[i] /= mx
	}
	return min(mx, 1)
}

// Droplet hydraulic erosion (Lague-style): each droplet spawns at a
// seeded random cell with fixed water/speed, runs downhill up to
// lifetime steps picking up sediment when under capacity and depositing
// when over (or on uphill moves), evaporating as it goes. Bilinear
// splats keep it grid-stable; fixed spawn order + seeded RNG make it
// deterministic (byte-identical maps for the same seed).
PROC_DROP_LIFE   :: 30
PROC_DROP_INERT  :: f32(0.05)
PROC_DROP_CAP    :: f32(4.0)
PROC_DROP_MIN_SL :: f32(0.05)
PROC_DROP_ERODE  :: f32(0.3)
PROC_DROP_DEPOS  :: f32(0.3)
PROC_DROP_EVAP   :: f32(0.01)
PROC_DROP_GRAV   :: f32(4.0)

proc_drop_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	x = x * 0x2545F4914F6CDD1D
	state^ = x
	return x
}

// Bilinear height sample / splat (grid-stable droplet I/O).
proc_drop_sample :: proc(h: []f32, w, height: int, px, py: f32) -> f32 {
	x0 := clamp(int(px), 0, w - 1)
	y0 := clamp(int(py), 0, height - 1)
	x1 := min(x0 + 1, w - 1)
	y1 := min(y0 + 1, height - 1)
	fx := clamp(px - f32(x0), 0, 1)
	fy := clamp(py - f32(y0), 0, 1)
	a := h[y0 * w + x0]
	b := h[y0 * w + x1]
	c := h[y1 * w + x0]
	d := h[y1 * w + x1]
	return a + (b - a) * fx + (c - a) * fy + (a - b - c + d) * fx * fy
}

proc_drop_splat :: proc(h: []f32, w, height: int, px, py, dh: f32) {
	x0 := clamp(int(px), 0, w - 1)
	y0 := clamp(int(py), 0, height - 1)
	x1 := min(x0 + 1, w - 1)
	y1 := min(y0 + 1, height - 1)
	fx := clamp(px - f32(x0), 0, 1)
	fy := clamp(py - f32(y0), 0, 1)
	h[y0 * w + x0] += dh * (1 - fx) * (1 - fy)
	h[y0 * w + x1] += dh * fx * (1 - fy)
	h[y1 * w + x0] += dh * (1 - fx) * fy
	h[y1 * w + x1] += dh * fx * fy
}

proc_erode_droplets_body :: proc() {}
proc_erode_droplets :: proc(h: []f32, w, height, droplets: int, seed: u64) {
	if len(h) != w * height || w < 3 || height < 3 {
		return
	}

	rng := seed | 1 // xorshift dies on a zero state; force odd
	for _ in 0 ..< max(0, droplets) {
		px := f32(proc_drop_next(&rng) % u64(w - 2)) + 1
		py := f32(proc_drop_next(&rng) % u64(height - 2)) + 1
		dx, dy := f32(0), f32(0)
		speed := f32(1)
		water := f32(1)
		sed := f32(0)
		for _ in 0 ..< PROC_DROP_LIFE {
			x0 := clamp(int(px), 0, w - 2)
			y0 := clamp(int(py), 0, height - 2)
			fx := px - f32(x0)
			fy := py - f32(y0)
			h00 := h[y0 * w + x0]
			h10 := h[y0 * w + x0 + 1]
			h01 := h[(y0 + 1) * w + x0]
			h11 := h[(y0 + 1) * w + x0 + 1]
			gx := (h10 - h00) * (1 - fy) + (h11 - h01) * fy
			gy := (h01 - h00) * (1 - fx) + (h11 - h10) * fx
			dx = dx * PROC_DROP_INERT - gx * (1 - PROC_DROP_INERT)
			dy = dy * PROC_DROP_INERT - gy * (1 - PROC_DROP_INERT)
			l := math.sqrt(dx * dx + dy * dy)
			if l < 1e-6 {
				break
			}
			dx /= l
			dy /= l
			px += dx
			py += dy
			if px < 1 || px > f32(w - 2) || py < 1 || py > f32(height - 2) {
				break
			}
			new_h := proc_drop_sample(h, w, height, px, py)
			dh := new_h - (h00 + (h10 - h00) * fx + (h01 - h00) * fy + (h00 - h10 - h01 + h11) * fx * fy)
			cap := max(-dh, PROC_DROP_MIN_SL) * speed * water * PROC_DROP_CAP
			if sed > cap || dh > 0 {
				amt := min(dh, sed) if dh > 0 else (sed - cap) * PROC_DROP_DEPOS
				sed -= amt
				proc_drop_splat(h, w, height, px - dx, py - dy, amt)
			} else {
				amt := min((cap - sed) * PROC_DROP_ERODE, -dh)
				sed += amt
				proc_drop_splat(h, w, height, px - dx, py - dy, -amt)
			}
			speed = math.sqrt(max(0, speed * speed + (-dh) * PROC_DROP_GRAV))
			water *= 1 - PROC_DROP_EVAP
			if speed < 1e-4 || water < 1e-3 {
				break
			}
		}
	}
}

// proc_erode runs thermal-erosion (talus) passes in place: any cell
// standing more than PROC_TALUS above its lowest 4-neighbour sheds a
// quarter of the excess downhill. In-place row-major order is
// deterministic; each pass strictly reduces total excess, so steep%
// falls monotonically with the iteration count.
proc_erode :: proc(h: []f32, w, height, iters: int) {
	if len(h) != w * height || w <= 0 || height <= 0 {
		return
	}
	for _ in 0 ..< max(0, iters) {
		for y in 0 ..< height {
			for x in 0 ..< w {
				i := y * w + x
				// Lowest of the 4-neighbourhood (edges clamp inward;
				// ties keep the first in x-, x+, y-, y+ order).
				lo := h[i]
				lo_dir := -1
				if x > 0 && h[i-1] < lo {
					lo, lo_dir = h[i-1], 0
				}
				if x < w - 1 && h[i+1] < lo {
					lo, lo_dir = h[i+1], 1
				}
				if y > 0 && h[i-w] < lo {
					lo, lo_dir = h[i-w], 2
				}
				if y < height - 1 && h[i+w] < lo {
					lo, lo_dir = h[i+w], 3
				}
				drop := h[i] - lo
				if drop > PROC_TALUS {
					move := (drop - PROC_TALUS) * 0.25
					h[i] -= move
					switch lo_dir {
					case 0:
						h[i-1] += move
					case 1:
						h[i+1] += move
					case 2:
						h[i-w] += move
					case 3:
						h[i+w] += move
					}
				}
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Continental masks (Make tab): low-frequency land/water shaping applied to
// the height field before erosion. None is a strict no-op (the generator
// never touches the field, so output stays byte-identical to the old path).
// All shapes are deterministic functions of (mask, seed) — the seed feeds
// both the low-frequency coastline warp and the archipelago island layout.
// ---------------------------------------------------------------------------

PROC_MASK_COUNT :: 5

Proc_Mask :: enum {
	None,
	Island,
	Archipelago,
	Peninsula,
	Continent,
}

PROC_MASK_NAMES := [PROC_MASK_COUNT]string{
	"None",
	"Island",
	"Archipelago",
	"Peninsula",
	"Continent",
}

// proc_apply_continental_mask biases hs in place toward one continental
// silhouette. amp is the recipe amplitude (masks scale with terrain relief so
// mountains still get real coastlines and drowned basins stay drowned).
// The mask is additive: the Sea slider and theme sea offset still shift the
// water table on top of it, and erosion carves the masked terrain normally.
proc_apply_continental_mask :: proc(hs: []f32, w, height: int, mask: Proc_Mask, seed: int, amp: f32) {
	if mask == .None || len(hs) != w * height || w < 2 || height < 2 {
		return
	}
	mseed := u64(seed + 1) * 0x9E3779B97F4A7C15 + 0x5A17C3D9
	scale := clamp(amp / 0.48, 0.7, 1.55)
	// Archipelago island centres + radii: fixed count, seeded layout, order
	// fixed so the field is deterministic.
	ARCH_N :: 8
	cx, cy, cr: [ARCH_N]f32
	{
		st := mseed | 1
		for i in 0 ..< ARCH_N {
			st = proc_drop_next(&st)
			cx[i] = (f32((st >> 11) & 0xFFFFFF) / f32(1 << 24) - 0.5) * 1.30
			st = proc_drop_next(&st)
			cy[i] = (f32((st >> 11) & 0xFFFFFF) / f32(1 << 24) - 0.5) * 1.30
			st = proc_drop_next(&st)
			cr[i] = 0.23 + f32((st >> 11) & 0xFFFFFF) / f32(1 << 24) * 0.19
		}
	}
	nseed_a := mseed ~ 0x3C6EF372FE94F82B
	nseed_b := mseed ~ 0xA54FF53A5F1D36F1
	inv_w := 2 / f32(w)
	inv_h := 2 / f32(height)
	for y in 0 ..< height {
		ny := (f32(y) + 0.5) * inv_h - 1
		for x in 0 ..< w {
			i := y * w + x
			nx := (f32(x) + 0.5) * inv_w - 1
			n1 := proc_fbm(nx * 1.55 + 7.3, ny * 1.55 + 2.9, 3, nseed_a)
			n2 := proc_fbm(nx * 1.55 + 13.7, ny * 1.55 + 8.1, 3, nseed_b)
			delta := f32(0)
			switch mask {
			case .None:
				return
			case .Island:
				d := math.sqrt(nx * nx + ny * ny) + (n1 - 0.5) * 0.36
				v := 1 - proc_smooth(0.35, 0.90, d)
				delta = (v * 0.58 - 0.30) * scale
			case .Archipelago:
				wx := nx + (n1 - 0.5) * 0.28
				wy := ny + (n2 - 0.5) * 0.28
				k := f32(-2)
				for j in 0 ..< ARCH_N {
					dx := wx - cx[j]
					dy := wy - cy[j]
					dd := math.sqrt(dx * dx + dy * dy)
					kk := 1 - dd / cr[j]
					if kk > k {
						k = kk
					}
				}
				delta = (k * 0.62 - 0.21) * scale
			case .Peninsula:
				s := nx + (n1 - 0.5) * 0.45
				v := 1 - proc_smooth(-0.40, 0.30, s)
				delta = (v * 0.60 - 0.31) * scale
			case .Continent:
				d := math.sqrt(nx * nx + ny * ny) + (n1 - 0.5) * 0.45
				v := 1 - proc_smooth(0.65, 1.25, d)
				delta = (v * 0.62 - 0.31) * scale
			}
			hs[i] += delta
		}
	}
}

// ---------------------------------------------------------------------------
// Flow/river-grade hydraulic erosion (Make tab Age slider, CLI --age).
//
// When age > 0 this replaces the legacy droplet pass with a deterministic
// D8 stream-power solver: each pass routes every cell to its steepest
// down-slope neighbour (8-neighbour, diagonal weighted 1/sqrt2), accumulates
// fill from every higher cell by processing in descending-height order
// (binary max-heap, index tie-break -> total order), then lowers each cell
// toward its receiver by a fraction of the local drop weighted by normalized
// flow accumulation ^ 0.70 and the Erosion slider (accumulation is scaled by
// width/128 so channel strength is comparable across 128..1024 maps, seed
// rotates the equal-slope tie order). Cells never cross below their
// receiver, the global minimum never moves, and the surface stays finite;
// a thermal talus pass follows in the caller as before.
//
// age == 0 keeps the legacy droplet algorithm byte-identical. Age is capped
// at PROC_FLOW_AGE_MAX (60), erosion at PROC_FLOW_ER_MAX (60).
// ---------------------------------------------------------------------------

PROC_FLOW_ER_MAX  :: 60
PROC_FLOW_AGE_MAX :: 60

proc_flow_higher :: proc(h: []f32, a, b: int) -> bool {
	if h[a] != h[b] {
		return h[a] > h[b]
	}
	return a > b
}

proc_flow_sift_down :: proc(order: []int, h: []f32, start, count: int) {
	root := start
	for {
		child := root * 2 + 1
		if child >= count {
			break
		}
		if child + 1 < count && proc_flow_higher(h, order[child+1], order[child]) {
			child += 1
		}
		if proc_flow_higher(h, order[child], order[root]) {
			order[root], order[child] = order[child], order[root]
			root = child
		} else {
			break
		}
	}
}

proc_erode_flow :: proc(h: []f32, w, height, erosion, age: int, seed: u64) {
	if len(h) != w * height || w < 3 || height < 3 || erosion <= 0 || age <= 0 {
		return
	}
	n := w * height
	recv := make([]int, n)
	acc := make([]f32, n)
	order := make([]int, n)
	defer delete(recv)
	defer delete(acc)
	defer delete(order)

	// Deterministic neighbour order (N, NE, E, SE, S, SW, W, NW). The seed
	// rotates the tie-break start so equal-slope routing is seed-dependent
	// while remaining fully deterministic for a given seed.
	dxs := [8]int{0, 1, 1, 1, 0, -1, -1, -1}
	dys := [8]int{-1, -1, 0, 1, 1, 1, 0, -1}
	inv_dist := [8]f32{1, 0.70710678, 1, 0.70710678, 1, 0.70710678, 1, 0.70710678}
	rot := int(seed % 8)

	str := clamp(f32(erosion) / f32(PROC_FLOW_ER_MAX), 0, 1)
	inv_area := 1 / f32(n)
	for _ in 0 ..< clamp(age, 0, PROC_FLOW_AGE_MAX) {
		// 1. Steepest-descent D8 receiver (strictly lower only).
		for y in 0 ..< height {
			for x in 0 ..< w {
				i := y * w + x
				hi := h[i]
				best := f32(0)
				r := -1
				for kk in 0 ..< 8 {
					k := (kk + rot) % 8
					nx := x + dxs[k]
					ny := y + dys[k]
					if nx < 0 || nx >= w || ny < 0 || ny >= height {
						continue
					}
					drop := hi - h[ny * w + nx]
					if drop <= 0 {
						continue
					}
					sl := drop * inv_dist[k]
					if sl > best {
						best = sl
						r = ny * w + nx
					}
				}
				recv[i] = r
			}
		}
		// 2. Flow accumulation: descending height order via max-heap.
		for i in 0 ..< n {
			order[i] = i
			acc[i] = 1
		}
		for start := n / 2 - 1; start >= 0; start -= 1 {
			proc_flow_sift_down(order, h, start, n)
		}
		count := n
		for count > 0 {
			root := order[0]
			count -= 1
			if count > 0 {
				order[0] = order[count]
				proc_flow_sift_down(order, h, 0, count)
			}
			r := recv[root]
			if r >= 0 {
				acc[r] += acc[root]
			}
		}
		// 3. Stream-power incision: fraction k of the drop to the receiver,
		// weighted by normalized flow^0.5. k capped below 1 so heights stay
		// monotone toward the receiver and never overshoot.
		for i in 0 ..< n {
			r := recv[i]
			if r < 0 {
				continue
			}
			drop := h[i] - h[r]
			if drop <= 1e-7 {
				continue
			}
			af := clamp(acc[i] * inv_area * (f32(w) / 128.0), 0, 1)
			flow := math.pow(af, 0.70)
			k := str * 70.0 * flow
			if k > 0.5 {
				k = 0.5
			}
			if k > 0 {
				h[i] -= drop * k
			}
		}
	}
}

// proc_erode_hydraulic is the shared Make-tab hydraulic stage: age 0 runs
// the legacy droplet engine (byte-identical old output), age > 0 runs the
// flow-accumulation solver. Thermal talus (proc_erode) stays in the callers
// after this stage, as before.
proc_erode_hydraulic :: proc(h: []f32, w, height, erosion, age: int, seed: u64) {
	if age <= 0 {
		proc_erode_droplets(h, w, height, clamp(erosion, 0, PROC_FLOW_ER_MAX) * 2000, seed)
		return
	}
	proc_erode_flow(h, w, height, erosion, age, seed)
}
