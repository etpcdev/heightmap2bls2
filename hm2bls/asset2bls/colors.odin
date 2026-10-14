package asset2bls

import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"

RGBA :: [4]u8

COLORSET_SIZE :: 64

// A Blockland colorset ("paint can" table). Every .bls file embeds all 64
// slots; unused slots are written as transparent magenta like the game does.
Colorset :: struct {
	colors: [COLORSET_SIZE]RGBA,
	count:  int, // number of valid leading entries
}

UNUSED_COLOR :: RGBA{255, 0, 255, 0}

// The stock v21 colorset exactly as the game writes it into save files
// (taken from the shipped saves; the engine truncates to 8 bits per channel).
DEFAULT_COLORS := [?]RGBA {
	{229, 0, 0, 255}, // 0  red
	{229, 229, 0, 255}, // 1  yellow
	{0, 127, 63, 255}, // 2  green
	{51, 0, 204, 255}, // 3  blue-violet
	{229, 229, 229, 255}, // 4  white
	{191, 191, 191, 255}, // 5  light grey
	{127, 127, 127, 255}, // 6  grey
	{51, 51, 51, 255}, // 7  dark grey
	{100, 49, 0, 255}, // 8  brown
	{230, 86, 20, 255}, // 9  orange
	{191, 45, 123, 255}, // 10 magenta
	{98, 0, 29, 255}, // 11 maroon
	{33, 68, 68, 255}, // 12 dark teal
	{0, 35, 84, 255}, // 13 navy
	{26, 117, 195, 255}, // 14 blue
	{255, 255, 255, 255}, // 15 bright white
	{20, 20, 20, 255}, // 16 black
	{255, 255, 255, 63}, // 17 glass
	{235, 131, 172, 255}, // 18 pink
	{255, 154, 107, 255}, // 19 peach
	{255, 223, 156, 255}, // 20 light yellow
	{244, 223, 200, 255}, // 21 beige
	{200, 235, 124, 255}, // 22 lime
	{137, 177, 140, 255}, // 23 sage
	{142, 237, 244, 255}, // 24 light cyan
	{177, 168, 230, 255}, // 25 lavender
	{223, 142, 244, 255}, // 26 light purple
	{170, 0, 0, 178}, // 27..35 transparent
	{255, 127, 0, 178},
	{252, 244, 0, 178},
	{0, 120, 49, 178},
	{0, 51, 163, 178},
	{151, 40, 100, 177},
	{140, 178, 255, 178},
	{216, 216, 216, 178},
	{25, 25, 25, 178},
}

// An optional palette tuned for natural scenery: several leaf greens, barks,
// stone greys, sandstone, and flower colours. Load the generated save with the
// "use colors from file" option to get these exact colours in game.
NATURE_COLORS := [?]RGBA {
	// greens (leaves, grass, moss)
	{34, 70, 30, 255},
	{46, 94, 38, 255},
	{60, 120, 46, 255},
	{84, 148, 58, 255},
	{118, 170, 70, 255},
	{156, 196, 88, 255},
	{30, 72, 62, 255}, // conifer
	{44, 92, 76, 255}, // conifer light
	{98, 120, 52, 255}, // olive
	{128, 140, 70, 255}, // dry grass
	{182, 170, 96, 255}, // straw
	{88, 128, 96, 255}, // sage
	// barks and woods
	{58, 38, 24, 255},
	{82, 54, 32, 255},
	{110, 74, 44, 255},
	{150, 108, 68, 255},
	{196, 160, 112, 255}, // cut wood
	{226, 222, 210, 255}, // birch bark
	{40, 38, 36, 255}, // birch marks
	{120, 96, 72, 255}, // palm trunk
	// stone
	{70, 70, 74, 255},
	{100, 100, 104, 255},
	{132, 130, 128, 255},
	{164, 160, 154, 255},
	{196, 192, 184, 255},
	{122, 110, 96, 255}, // brown stone
	{206, 170, 120, 255}, // sandstone
	{186, 120, 76, 255}, // red sandstone
	{150, 86, 56, 255}, // rust rock
	// flowers and fruit
	{220, 30, 40, 255},
	{240, 120, 30, 255},
	{250, 210, 40, 255},
	{250, 250, 245, 255},
	{240, 160, 200, 255}, // blossom pink
	{250, 200, 220, 255}, // pale pink
	{170, 90, 210, 255},
	{110, 100, 220, 255},
	{70, 130, 230, 255},
	{200, 40, 120, 255},
	{120, 30, 40, 255}, // berry
	// misc
	{20, 20, 20, 255},
	{60, 50, 40, 255}, // soil
	{240, 236, 220, 255}, // mushroom stem
	{176, 40, 30, 255}, // mushroom cap
	{150, 150, 60, 255}, // lichen
	{255, 255, 255, 80}, // glass / water
}

default_colorset :: proc() -> Colorset {
	return colorset_from_slice(DEFAULT_COLORS[:])
}

nature_colorset :: proc() -> Colorset {
	return colorset_from_slice(NATURE_COLORS[:])
}

// Builds a colorset from up to 64 colours; remaining slots are unused.
colorset_from_slice :: proc(colors: []RGBA) -> Colorset {
	cs: Colorset
	cs.count = min(len(colors), COLORSET_SIZE)
	for i in 0 ..< COLORSET_SIZE {
		cs.colors[i] = i < cs.count ? colors[i] : UNUSED_COLOR
	}
	return cs
}

// Index of the colorset entry perceptually closest to `c`: delta E in
// L*a*b* with lightness weighted at half (k_L = 2, as in CIE94 "textiles"),
// so a pale pink prefers a darker pink/rose over a light grey -- colourful
// intents keep their hue instead of collapsing to neutrals on colorsets that
// lack a close match. Opaque and translucent entries never substitute for
// each other unless the colorset has no entry of the requested kind. This is what the
// generators use to snap their natural colours onto whatever colorset the
// terrain program uses.
colorset_nearest :: proc(cs: ^Colorset, c: RGBA) -> u8 {
	best := 0
	best_d := f32(math.F32_MAX)
	lc := rgb_to_lab(c)
	opaque := c.a >= 250
	for i in 0 ..< cs.count {
		e := cs.colors[i]
		le := rgb_to_lab(e)
		dl := (lc.x - le.x) * 0.5
		d := math.sqrt(dl * dl + (lc.y - le.y) * (lc.y - le.y) + (lc.z - le.z) * (lc.z - le.z))
		if (e.a >= 250) != opaque {
			d += 1000
		}
		d += abs(f32(e.a) - f32(c.a)) / 255 * 50
		if d < best_d {
			best_d = d
			best = i
		}
	}
	return u8(best)
}

// Blockland's own matching rule (load ColorMethod 3, "nearest match"):
// manhattan RGB distance with a large penalty for mixing opaque and
// translucent colours. Useful to predict how a save maps onto another
// server's colorset.
colorset_nearest_blockland :: proc(cs: ^Colorset, c: RGBA) -> u8 {
	best := 0
	best_diff := f32(math.F32_MAX)
	ca := f32(c.a) / 255
	for i in 0 ..< cs.count {
		e := cs.colors[i]
		diff := abs(f32(e.r) - f32(c.r)) + abs(f32(e.g) - f32(c.g)) + abs(f32(e.b) - f32(c.b))
		diff /= 255
		ea := f32(e.a) / 255
		if (ea > 0.99 && ca < 0.99) || (ea < 0.99 && ca > 0.99) {
			diff += 1000
		} else {
			diff += abs(ea - ca) * 0.5
		}
		if diff < best_diff {
			best_diff = diff
			best = i
		}
	}
	return u8(best)
}

// sRGB (D65) to CIE L*a*b*.
rgb_to_lab :: proc(c: RGBA) -> [3]f32 {
	lin :: proc(v: u8) -> f32 {
		x := f32(v) / 255
		return x <= 0.04045 ? x / 12.92 : math.pow((x + 0.055) / 1.055, 2.4)
	}
	r, g, b := lin(c.r), lin(c.g), lin(c.b)
	x := (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047
	y := (0.2126 * r + 0.7152 * g + 0.0722 * b)
	z := (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
	f :: proc(t: f32) -> f32 {
		return t > 0.008856 ? math.pow(t, 1.0 / 3.0) : 7.787 * t + 16.0 / 116.0
	}
	fx, fy, fz := f(x), f(y), f(z)
	return {116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)}
}

lab_distance :: proc(a, b: [3]f32) -> f32 {
	d := a - b
	return math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
}

// Linear blend of two colours (t = 0 -> a, t = 1 -> b).
mix_rgba :: proc(a, b: RGBA, t: f32) -> RGBA {
	k := saturate(t)
	r: RGBA
	for i in 0 ..< 4 {
		r[i] = u8(math.round(lerp(f32(a[i]), f32(b[i]), k)))
	}
	return r
}

// Multiplies the RGB channels by `f` (alpha untouched), clamped to 0..255.
shade_rgba :: proc(c: RGBA, f: f32) -> RGBA {
	r := c
	for i in 0 ..< 3 {
		r[i] = u8(clamp(math.round(f32(c[i]) * f), 0, 255))
	}
	return r
}

Colorset_Error :: enum {
	None,
	Bad_Line, // a colour line without 4 numbers
	Not_Found, // file could not be read
}

// Parses a Blockland colorSet.txt (config/server/colorSet.txt or a gamemode's
// colorset.txt) with the game's own rules from setSprayCanColors():
//   * "DIV:<name>" lines end a paint-can column and blank lines are ignored;
//   * each other line is "r g b a"; if every value is an integer and any of
//     them is above 1 the line is 0..255, otherwise it's 0..1 floats;
//   * only the first 64 colours are used.
// Returns the colorset and the number of DIV groups.
colorset_parse :: proc(text: string) -> (cs: Colorset, divisions: int, err: Colorset_Error) {
	rest := text
	for raw in strings.split_lines_iterator(&rest) {
		line := strings.trim_space(raw)
		if strings.has_prefix(line, "DIV:") {
			divisions += 1
			continue
		}
		if line == "" {
			continue
		}
		v: [4]f64
		n := 0
		fields := line
		for f in strings.fields_iterator(&fields) {
			x, ok := strconv.parse_f64(f)
			if !ok || n >= 4 {
				return cs, divisions, .Bad_Line
			}
			v[n] = abs(x)
			n += 1
		}
		if n < 4 {
			return cs, divisions, .Bad_Line
		}
		if cs.count >= COLORSET_SIZE {
			continue
		}
		integral := true
		small := true
		for x in v {
			integral &&= math.floor(x) == x
			small &&= x <= 1
		}
		c: RGBA
		for x, k in v {
			f := integral && !small ? x : x * 255
			c[k] = u8(clamp(math.floor(f + 1e-6), 0, 255))
		}
		if integral && !small {
			c.a = max(c.a, 1) // the game clamps integer alpha to 1..255
		}
		cs.colors[cs.count] = c
		cs.count += 1
	}
	for i in cs.count ..< COLORSET_SIZE {
		cs.colors[i] = UNUSED_COLOR
	}
	return cs, divisions, .None
}

colorset_read_file :: proc(path: string) -> (cs: Colorset, divisions: int, err: Colorset_Error) {
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil {
		return {}, 0, .Not_Found
	}
	return colorset_parse(string(data))
}
