package asset2bls

import "core:math"

// Attributes: continuous dials that change *how* an asset is generated.
//
// They come from three sources, combined by attributes_for():
//   * the biome's climate (its identity: a burned forest burns, a swamp is
//     wet, a snowfield snows),
//   * the terrain at the placement spot (Environment: the host's moisture,
//     ridge/valley character, altitude, slope, sun, snowline signals),
//   * a per-asset roll inside the biome entry's ranges.
//
// Generators read them from Generate_Options.attrs. Trees respond
// structurally (age -> size/branching/roots, exposure + wind -> stunting,
// lean and wind-flagging, vigor -> leaf cover down to fully dead, burn ->
// scorched to charred with embers). Every asset also gets generic surface
// effects keyed on material roles (dry/scorched foliage, charred or greyed
// wood, soot and moss on stone, wilted blooms, snow load).

Attributes :: struct {
	age:      f32, // 0 sapling .. 0.6 mature (preset size) .. 1 ancient
	vigor:    f32, // 0 dead .. 1 lush
	burn:     f32, // 0 untouched .. 0.3 scorched .. 0.6 leafless/charred .. 1 embers
	exposure: f32, // 0 sheltered .. 1 wind-swept (stunting, flagging)
	wind:     [2]f32, // wind direction * strength (0..1); trees lean and flag downwind
	moisture: f32, // 0 arid .. 1 wet (moss, lushness)
	snow:     f32, // 0 none .. 1 heavy snow load
}

// Attributes that reproduce the presets as they were before attributes.
DEFAULT_ATTRIBUTES :: Attributes {
	age      = 0.6,
	vigor    = 0.85,
	moisture = 0.5,
}

// Vigor below this is a dead plant (no foliage at all).
DEAD_VIGOR :: f32(0.15)

// What a material represents, so attribute effects know what to change.
Material_Role :: enum u8 {
	Other,
	Foliage, // leaves, grass, fronds, cactus flesh
	Wood, // bark, stems, logs
	Stone,
	Bloom, // flowers, blossoms, berries, caps
}

@(private)
DRY_LEAF :: RGBA{168, 146, 72, 255}
@(private)
SCORCHED :: RGBA{62, 44, 30, 255}
@(private)
CHAR :: RGBA{30, 30, 34, 255}
@(private)
EMBER :: RGBA{232, 84, 32, 255}
@(private)
DEAD_WOOD :: RGBA{140, 132, 120, 255}
@(private)
WILT :: RGBA{120, 96, 70, 255}
@(private)
SOOT :: RGBA{40, 40, 44, 255}
@(private)
MOSS :: RGBA{84, 128, 58, 255}
@(private)
SNOW_WHITE :: RGBA{245, 248, 250, 255}

// Attributes in effect for a builder (defaults when none were given).
@(private)
opts_attrs :: proc(o: Generate_Options) -> Attributes {
	if a, ok := o.attrs.?; ok {
		return a
	}
	return DEFAULT_ATTRIBUTES
}

// Size multiplier for an age: 0.3 at 0, 1 at 0.6 (presets), 1.35 at 1.
age_size :: proc(age: f32) -> f32 {
	a := saturate(age)
	if a < 0.6 {
		return lerp(0.3, 1, a / 0.6)
	}
	return lerp(1, 1.35, (a - 0.6) / 0.4)
}

// Stunting multiplier from exposure: 1 up to 0.5 exposure, 0.5 at 1.
exposure_stunt :: proc(exposure: f32) -> f32 {
	return lerp(1, 0.5, saturate((exposure - 0.5) / 0.5))
}

// Effective lean/flagging strength: wind matters more where exposed.
wind_strength :: proc(at: Attributes) -> f32 {
	return saturate(length3({at.wind.x, at.wind.y, 0})) * (0.3 + 0.7 * saturate(at.exposure))
}

// Fraction of foliage blobs that survive vigor and burn.
foliage_keep :: proc(at: Attributes) -> f32 {
	if at.vigor < DEAD_VIGOR || at.burn >= 0.6 {
		return 0
	}
	v := saturate((at.vigor - DEAD_VIGOR) / (1 - DEAD_VIGOR))
	return saturate(math.pow(v, 0.6) * (1 - at.burn * 1.5))
}

// Foliage colour after drought (low vigor) and scorching.
foliage_tint :: proc(c: RGBA, at: Attributes) -> RGBA {
	r := mix_rgba(c, DRY_LEAF, saturate((0.7 - at.vigor) / 0.7) * 0.8)
	return mix_rgba(r, SCORCHED, saturate(at.burn * 1.6))
}

// Bark colour for dead (bleached grey) wood; charring is applied per cell.
wood_tint :: proc(c: RGBA, at: Attributes) -> RGBA {
	return mix_rgba(c, DEAD_WOOD, saturate((DEAD_VIGOR * 2 - at.vigor) / (DEAD_VIGOR * 2)) * 0.45)
}

// Whether accents (berries, blossoms, flowers on cacti) should appear.
blooms_alive :: proc(at: Attributes) -> bool {
	return at.vigor >= 0.35 && at.burn < 0.25
}

// Applies the generic attribute effects to every material by role. Called
// by finish() before snow and packing.
@(private)
apply_attribute_surface :: proc(b: ^Builder, at: Attributes) {
	n := len(b.materials)
	for i in 1 ..< n {
		m := &b.materials[i]
		#partial switch m.role {
		case .Foliage:
			m.color = foliage_tint(m.color, at)
		case .Wood:
			m.color = wood_tint(m.color, at)
		case .Bloom:
			if !blooms_alive(at) {
				m.color = mix_rgba(m.color, WILT, 0.7)
			}
		}
	}
	if at.burn > 0 {
		burn_cells(b, at.burn)
	}
	// moss: wet, old things gather it on wood and stone tops
	// (none at average moisture, so the presets stay as designed)
	moss_amount := saturate((at.moisture - 0.55) * 2.2) * saturate(0.3 + at.age) * (1 - at.burn)
	if moss_amount > 0.05 {
		moss := add_material(b, Material{color = MOSS, priority = 5, role = .Foliage})
		Moss_Data :: struct {
			seed:      i64,
			threshold: f32,
		}
		md := Moss_Data{b.noise_seed + 61, 1 - 2 * moss_amount}
		for i in 1 ..< n {
			if b.materials[i].role != .Wood && b.materials[i].role != .Stone {
				continue
			}
			recolor(b, u8(i), moss, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
				d := (^Moss_Data)(data)
				return is_top_exposed(b, c) && fbm3(d.seed, cell_center(c) * 0.25, 2) > d.threshold
			}, &md)
		}
	}
}

// Charring: wood is blackened from the ground up to a height that grows
// with burn (wholly charred above 0.6, with glowing embers above 0.75);
// stone gets soot patches; foliage left over is scorched.
@(private)
burn_cells :: proc(b: ^Builder, burn: f32) {
	lo, hi, _ := grid_bounds(&b.grid) // an empty grid has nothing to recolor
	n := len(b.materials)
	char := add_material(b, Material{color = CHAR, priority = 1, role = .Other})
	ember := add_material(b, Material{color = EMBER, priority = 1, color_fx = FX_GLOW, role = .Other})
	soot := add_material(b, Material{color = SOOT, priority = 1, role = .Other})
	Burn_Data :: struct {
		seed:       i64,
		top:        f32, // plates below which wood is charred
		burn:       f32,
		char, ember, soot: u8,
	}
	h := f32(hi.z - lo.z + 1)
	bd := Burn_Data{b.noise_seed + 71, f32(lo.z) + h * saturate(0.15 + burn * 1.4), burn, char, ember, soot}
	for i in 1 ..< n {
		role := b.materials[i].role
		if role == .Wood {
			recolor(b, u8(i), char, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
				d := (^Burn_Data)(data)
				wobble := noise3(d.seed, cell_center(c) * 0.5) * 6
				return f32(c.z) + wobble < d.top
			}, &bd)
		} else if role == .Stone {
			recolor(b, u8(i), soot, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
				d := (^Burn_Data)(data)
				return is_exposed(b, c) && noise3(d.seed + 5, cell_center(c) * 0.3) > 1 - d.burn * 1.2
			}, &bd)
		}
	}
	if burn > 0.75 {
		recolor(b, char, ember, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			d := (^Burn_Data)(data)
			return is_exposed(b, c) && noise3(d.seed + 9, cell_center(c) * 0.9) > 1.55 - d.burn
		}, &bd)
	}
}

// Snow load (amount > 0): covers upward faces; partial loads leave noise gaps.
@(private)
apply_snow_amount :: proc(b: ^Builder, color: RGBA, amount: f32) -> int {
	if amount >= 0.99 {
		return add_snow(b, color)
	}
	snow := add_material(b, Material{color = color, priority = 250})
	Snow_Data :: struct {
		seed:      i64,
		threshold: f32,
	}
	sd := Snow_Data{b.noise_seed + 83, 1 - 2 * amount}
	count := 0
	for m in 1 ..< len(b.materials) - 1 {
		count += recolor(b, u8(m), snow, proc(b: ^Builder, c: Cell, data: rawptr) -> bool {
			d := (^Snow_Data)(data)
			return is_top_exposed(b, c) && noise3(d.seed, cell_center(c) * 0.35) > d.threshold
		}, &sd)
	}
	return count
}

// ---------------------------------------------------------------------------
// Environment -> attributes
// ---------------------------------------------------------------------------

// Terrain signals at a placement spot, as computed by the host's biome
// painter (heightmap2bls2 utils/biome.odin). All values are normalised.
Environment :: struct {
	height:    f32, // 0..1 normalised altitude
	slope:     f32, // 0 flat .. 1 cliff
	downhill:  [2]f32, // unit vector down the slope
	character: f32, // -1 convex ridge .. +1 concave valley (host's biome_character)
	moisture:  f32, // 0..1 drainage-based moisture
	sun:       f32, // -1 shaded .. +1 sun-facing
	snowline:  f32, // < 0 below the snowline, > 0 above (normalised distance)
	shore:     bool, // within the shore ring
	wind:      [2]f32, // the map's prevailing wind (direction * strength)
}

// A neutral spot (mid altitude, flat, average moisture, no wind).
NEUTRAL_ENVIRONMENT :: Environment {
	height   = 0.4,
	moisture = 0.5,
	snowline = -1,
}

// The biome's identity: how its climate shifts every asset in it.
Climate :: struct {
	moisture: f32, // baseline wetness 0..1
	heat:     f32, // 0 frigid .. 0.5 temperate .. 1 scorching
	fire:     [2]f32, // burn range assets roll in (burned / volcanic biomes)
	snow:     f32, // baseline snow load
	vigor:    f32, // baseline vigor (lushness) of plants
	wind:     f32, // multiplier on the environment's wind
}

DEFAULT_CLIMATE :: Climate {
	moisture = 0.5,
	heat     = 0.5,
	vigor    = 0.85,
	wind     = 1,
}

// Per-entry overrides: ranges the asset rolls in. A zero range ({0, 0})
// means "use the climate/environment value".
Attr_Ranges :: struct {
	age:   [2]f32,
	vigor: [2]f32,
	burn:  [2]f32,
}

// Combines climate, local terrain and a per-asset roll into attributes.
attributes_for :: proc(climate: Climate, ranges: Attr_Ranges, env: Environment, r: ^Rng) -> Attributes {
	roll :: proc(r: ^Rng, rg: [2]f32) -> f32 {
		return rng_range(r, rg[0], rg[1])
	}
	set :: proc(rg: [2]f32) -> bool {
		return rg[0] != 0 || rg[1] != 0
	}
	at: Attributes
	ridge := max(-env.character, 0)
	valley := max(env.character, 0)

	// moisture: biome baseline nudged by the spot's drainage, valleys
	// collect water, ridges and sun-facing slopes dry out, shores are wet
	at.moisture = saturate(lerp(climate.moisture, env.moisture, 0.5) + valley * 0.2 - ridge * 0.15 - env.sun * 0.08 + (env.shore ? 0.1 : 0))
	// exposure: ridges, high ground, steep slopes and open shores
	at.exposure = saturate(ridge * 0.6 + env.height * 0.3 + env.slope * 0.25 + (env.shore ? 0.25 : 0) - valley * 0.3)
	at.wind = env.wind * climate.wind

	// age: the roll, slightly biased young on exposed spots (slow growth)
	age_rg := set(ranges.age) ? ranges.age : [2]f32{0.25, 0.95}
	at.age = saturate(roll(r, age_rg) - at.exposure * 0.15)

	// vigor: lush where wet and mild, failing where dry, hot or wind-swept
	if set(ranges.vigor) {
		at.vigor = roll(r, ranges.vigor)
	} else {
		v := climate.vigor + (at.moisture - 0.5) * 0.5 - at.exposure * 0.2 - max(climate.heat - 0.7, 0) * 0.8
		at.vigor = saturate(v + rng_signed(r) * 0.12)
	}

	// burn: from the biome's fire range (or the entry's)
	burn_rg := set(ranges.burn) ? ranges.burn : climate.fire
	at.burn = saturate(roll(r, burn_rg))

	// snow: baseline, more above the snowline, sheds off steep slopes,
	// lingers on shaded faces
	s := climate.snow + saturate(env.snowline * 2) * 0.8 - env.slope * 0.6 - env.sun * 0.1
	at.snow = saturate(s)
	return at
}

// Quantises attributes into `levels` steps per dial (for variant caching).
quantize_attributes :: proc(at: Attributes, levels: int) -> Attributes {
	q :: proc(x: f32, n: f32) -> f32 {
		return math.round(saturate(x) * (n - 1)) / (n - 1)
	}
	n := f32(max(levels, 2))
	out := at
	out.age = q(at.age, n)
	out.vigor = q(at.vigor, n)
	out.burn = q(at.burn, n)
	out.exposure = q(at.exposure, n)
	out.moisture = q(at.moisture, n)
	out.snow = q(at.snow, n)
	// wind: 8 compass directions x strength levels
	strength := length3({at.wind.x, at.wind.y, 0})
	if strength < 1e-4 {
		out.wind = {}
	} else {
		ang := math.round(math.atan2(at.wind.y, at.wind.x) / (math.TAU / 8)) * (math.TAU / 8)
		st := q(strength, n)
		out.wind = {math.cos(ang) * st, math.sin(ang) * st}
	}
	return out
}
