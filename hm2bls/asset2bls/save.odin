package asset2bls

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"

// A placed brick. Positions are integer grid cells (studs on X/Y, plates on Z)
// of the brick's minimum corner, so placement is always exactly grid-aligned
// and overlap tests are trivial.
Brick :: struct {
	id:         Brick_ID,
	pos:        Cell, // min corner (x, y studs; z plates)
	angle:      u8, // 0..3 quarter turns
	color:      u8, // colorset index
	color_fx:   u8,
	shape_fx:   u8,
	print:      string, // print texture for print bricks (not owned)
	no_raycast: bool,
	no_collide: bool,
	no_render:  bool,
}

// Rotated footprint of a placed brick.
brick_size :: proc(b: Brick) -> [3]i32 {
	return rotated_size(b.id, b.angle)
}

// Brick centre in Blockland world units (Z up), as written to .bls files.
brick_world_center :: proc(b: Brick) -> [3]f32 {
	s := brick_size(b)
	return {
		f32(2 * b.pos.x + s.x) * 0.25,
		f32(2 * b.pos.y + s.y) * 0.25,
		f32(2 * b.pos.z + s.z) * 0.1,
	}
}

// Inverse of brick_world_center: min corner cell from a world-space centre.
// Returns ok = false when the centre is not on Blockland's placement grid.
brick_pos_from_center :: proc(id: Brick_ID, angle: u8, center: [3]f64) -> (pos: Cell, ok: bool) {
	s := rotated_size(id, angle)
	qx := center.x * 4 - f64(s.x) // = 2 * pos.x
	qy := center.y * 4 - f64(s.y)
	qz := center.z * 10 - f64(s.z)
	rx, ry, rz := round_f64(qx), round_f64(qy), round_f64(qz)
	EPS :: 0.01
	ok = abs(qx - rx) < EPS && abs(qy - ry) < EPS && abs(qz - rz) < EPS
	ix, iy, iz := i64(rx), i64(ry), i64(rz)
	ok = ok && ix % 2 == 0 && iy % 2 == 0 && iz % 2 == 0
	pos = Cell{i32(floor_div(ix, 2)), i32(floor_div(iy, 2)), i32(floor_div(iz, 2))}
	return
}

@(private)
round_f64 :: proc(x: f64) -> f64 {
	return x >= 0 ? f64(i64(x + 0.5)) : -f64(i64(-x + 0.5))
}

@(private)
floor_div :: proc(a, b: i64) -> i64 {
	q := a / b
	if (a % b != 0) && ((a < 0) != (b < 0)) {
		q -= 1
	}
	return q
}

// ---------------------------------------------------------------------------
// Assets
// ---------------------------------------------------------------------------

// A generated object. Bricks are in local cells where (0, 0, 0) is the ground
// anchor: the asset's base centre sits at the corner between cells, with the
// first plate above the ground at z = 0. Rocks may extend below z = 0 so they
// can be sunk into sloped terrain.
Asset :: struct {
	name:       string,
	seed:       u64,
	bricks:     [dynamic]Brick,
	bounds_min: Cell, // inclusive
	bounds_max: Cell, // exclusive
}

asset_destroy :: proc(a: ^Asset) {
	delete(a.bricks)
	a.bricks = nil
}

asset_compute_bounds :: proc(a: ^Asset) {
	if len(a.bricks) == 0 {
		a.bounds_min, a.bounds_max = {}, {}
		return
	}
	lo := Cell{max(i32), max(i32), max(i32)}
	hi := Cell{min(i32), min(i32), min(i32)}
	for b in a.bricks {
		lo = cell_min(lo, b.pos)
		hi = cell_max(hi, b.pos + brick_size(b))
	}
	a.bounds_min, a.bounds_max = lo, hi
}

// Rotates the asset about the ground anchor by `turns` quarter turns, using
// Blockland's angle convention so ramps and rotated bricks stay consistent.
asset_rotate :: proc(a: ^Asset, turns: int) {
	t := u8(((turns % 4) + 4) % 4)
	if t == 0 {
		return
	}
	for &b in a.bricks {
		s := brick_size(b)
		// doubled centre, relative to the anchor at (0, 0)
		c2 := [2]i32{2 * b.pos.x + s.x, 2 * b.pos.y + s.y}
		r := rotate_xy(c2, t)
		b.angle = (b.angle + t) & 3
		ns := brick_size(b)
		b.pos.x = (r.x - ns.x) / 2
		b.pos.y = (r.y - ns.y) / 2
	}
	asset_compute_bounds(a)
}

asset_translate :: proc(a: ^Asset, offset: Cell) {
	for &b in a.bricks {
		b.pos += offset
	}
	asset_compute_bounds(a)
}

// Lowest plate of the asset that is at or above local ground (z >= 0) for each
// footprint column is not tracked; callers usually just need the footprint.
asset_footprint :: proc(a: ^Asset) -> (lo, hi: [2]i32) {
	return a.bounds_min.xy, a.bounds_max.xy
}

// ---------------------------------------------------------------------------
// Overlap detection & world occupancy
// ---------------------------------------------------------------------------

// Number of cells claimed by more than one brick. Blockland refuses to load
// overlapping bricks, so a valid build always returns 0.
count_overlaps :: proc(bricks: []Brick, allocator := context.allocator) -> int {
	seen := make(map[Cell]struct{}, allocator = allocator)
	defer delete(seen)
	overlaps := 0
	for b in bricks {
		s := brick_size(b)
		for z in 0 ..< s.z {
			for y in 0 ..< s.y {
				for x in 0 ..< s.x {
					c := b.pos + Cell{x, y, z}
					if c in seen {
						overlaps += 1
					} else {
						seen[c] = {}
					}
				}
			}
		}
	}
	return overlaps
}

// Sparse set of occupied cells for an entire world (terrain + assets). Use it
// to keep scattered assets from overlapping each other or the terrain.
Occupancy :: struct {
	cells: map[Cell]struct{},
}

occupancy_init :: proc(o: ^Occupancy, allocator := context.allocator) {
	o.cells = make(map[Cell]struct{}, allocator = allocator)
}

occupancy_destroy :: proc(o: ^Occupancy) {
	delete(o.cells)
}

occupancy_fits_brick :: proc(o: ^Occupancy, b: Brick, offset: Cell = {}) -> bool {
	s := brick_size(b)
	for z in 0 ..< s.z {
		for y in 0 ..< s.y {
			for x in 0 ..< s.x {
				if (b.pos + offset + Cell{x, y, z}) in o.cells {
					return false
				}
			}
		}
	}
	return true
}

occupancy_add_brick :: proc(o: ^Occupancy, b: Brick, offset: Cell = {}) {
	s := brick_size(b)
	for z in 0 ..< s.z {
		for y in 0 ..< s.y {
			for x in 0 ..< s.x {
				o.cells[b.pos + offset + Cell{x, y, z}] = {}
			}
		}
	}
}

occupancy_fits_asset :: proc(o: ^Occupancy, a: ^Asset, origin: Cell) -> bool {
	for b in a.bricks {
		if !occupancy_fits_brick(o, b, origin) {
			return false
		}
	}
	return true
}

occupancy_add_asset :: proc(o: ^Occupancy, a: ^Asset, origin: Cell) {
	for b in a.bricks {
		occupancy_add_brick(o, b, origin)
	}
}

// ---------------------------------------------------------------------------
// Save files
// ---------------------------------------------------------------------------

SAVE_HEADER :: "This is a Blockland save file.  You probably shouldn't modify it cause you'll screw it up."

Save :: struct {
	description: [dynamic]string,
	colorset:    Colorset,
	bricks:      [dynamic]Brick,
	strings:     [dynamic]string, // owned strings (description lines, prints)
	allocator:   mem.Allocator,
}

save_init :: proc(s: ^Save, colorset: Colorset, allocator := context.allocator) {
	s.allocator = allocator
	s.colorset = colorset
	s.description = make([dynamic]string, allocator)
	s.bricks = make([dynamic]Brick, allocator)
	s.strings = make([dynamic]string, allocator)
}

save_destroy :: proc(s: ^Save) {
	for str in s.strings {
		delete(str, s.allocator)
	}
	delete(s.strings)
	delete(s.description)
	delete(s.bricks)
}

// Adds a description line (copied).
save_add_description :: proc(s: ^Save, line: string) {
	c := strings.clone(line, s.allocator)
	append(&s.strings, c)
	append(&s.description, c)
}

save_add_brick :: proc(s: ^Save, b: Brick) {
	append(&s.bricks, b)
}

// Appends an asset's bricks translated so its ground anchor lands on `origin`.
save_add_asset :: proc(s: ^Save, a: ^Asset, origin: Cell) {
	for b in a.bricks {
		nb := b
		nb.pos += origin
		append(&s.bricks, nb)
	}
}

// Serialises the save in Blockland's format: Latin-1 text with CRLF endings.
save_to_bytes :: proc(s: ^Save, allocator := context.allocator) -> []u8 {
	sb := strings.builder_make(allocator)
	line :: proc(sb: ^strings.Builder, text: string) {
		write_latin1(sb, text)
		strings.write_string(sb, "\r\n")
	}
	line(&sb, SAVE_HEADER)
	line(&sb, fmt.tprintf("%d", len(s.description)))
	for d in s.description {
		line(&sb, d)
	}
	for c in s.colorset.colors {
		line(&sb, fmt.tprintf("%.6f %.6f %.6f %.6f", f32(c.r) / 255, f32(c.g) / 255, f32(c.b) / 255, f32(c.a) / 255))
	}
	line(&sb, fmt.tprintf("Linecount %d", len(s.bricks)))
	for b in s.bricks {
		write_brick_line(&sb, b, latin1 = true)
		strings.write_string(&sb, "\r\n")
	}
	return sb.buf[:]
}

// One brick record, e.g. `2x2F Round" 0.5 0.5 0.1 0 1 18  0 0 1 1 1`.
brick_line :: proc(b: Brick, allocator := context.allocator) -> string {
	sb := strings.builder_make(allocator)
	write_brick_line(&sb, b)
	return strings.to_string(sb)
}

// Writes one brick record (without line ending) into `sb`. The UI name is the
// only non-ASCII content; `latin1` encodes it the way save files expect.
write_brick_line :: proc(sb: ^strings.Builder, b: Brick, latin1 := false) {
	d := BRICK_DATA[b.id]
	s := brick_size(b)
	if latin1 {
		write_latin1(sb, d.ui_name)
	} else {
		strings.write_string(sb, d.ui_name)
	}
	strings.write_string(sb, "\" ")
	write_fixed(sb, 2 * b.pos.x + s.x, 4)
	strings.write_byte(sb, ' ')
	write_fixed(sb, 2 * b.pos.y + s.y, 4)
	strings.write_byte(sb, ' ')
	write_fixed(sb, 2 * b.pos.z + s.z, 10)
	fmt.sbprintf(
		sb,
		" %d %d %d %s %d %d %d %d %d",
		b.angle,
		b.pos.z == 0 ? 1 : 0, // "baseplate": resting on the ground plane
		b.color,
		b.print,
		b.color_fx,
		b.shape_fx,
		b.no_raycast ? 0 : 1,
		b.no_collide ? 0 : 1,
		b.no_render ? 0 : 1,
	)
}

// Exact decimal for n / div (div is 4 or 10) without float noise, trailing
// zeros trimmed: 5/4 = "1.25", -2/4 = "-0.5", 8/4 = "2", 3/10 = "0.3".
write_fixed :: proc(sb: ^strings.Builder, n: i32, div: i32) {
	if n < 0 {
		strings.write_byte(sb, '-')
	}
	m := abs(n)
	strings.write_int(sb, int(m / div))
	frac := m % div
	if frac == 0 {
		return
	}
	strings.write_byte(sb, '.')
	if div == 4 {
		strings.write_string(sb, frac == 1 ? "25" : frac == 2 ? "5" : "75")
	} else {
		strings.write_int(sb, int(frac))
	}
}

save_write_file :: proc(s: ^Save, path: string) -> bool {
	data := save_to_bytes(s)
	defer delete(data)
	return os.write_entire_file(path, data) == nil
}

// Appends UTF-8 text as Latin-1 (Blockland's encoding); non-Latin-1 runes
// become '?'.
@(private)
write_latin1 :: proc(sb: ^strings.Builder, text: string) {
	for r in text {
		if r < 256 {
			strings.write_byte(sb, u8(r))
		} else {
			strings.write_byte(sb, '?')
		}
	}
}

// Latin-1 bytes to UTF-8 string.
latin1_to_utf8 :: proc(data: []u8, allocator := context.allocator) -> string {
	sb := strings.builder_make(allocator)
	for c in data {
		strings.write_rune(&sb, rune(c))
	}
	return strings.to_string(sb)
}

Parse_Error :: enum {
	None,
	Bad_Header,
	Bad_Description,
	Bad_Colorset,
	Missing_Linecount,
}

Parse_Stats :: struct {
	unknown_bricks: int, // brick lines whose UI name isn't a default brick
	bad_lines:      int, // malformed brick lines
	extra_lines:    int, // "+-EVENT", "+-OWNER", ... records (skipped)
	linecount:      int, // value of the Linecount header
}

// Parses a .bls file (Latin-1 bytes, LF or CRLF). Bricks that are not default
// bricks (add-ons) are skipped and counted in stats.unknown_bricks.
save_parse :: proc(data: []u8, s: ^Save, allocator := context.allocator) -> (stats: Parse_Stats, err: Parse_Error) {
	text := latin1_to_utf8(data, allocator)
	defer delete(text, allocator)
	save_init(s, default_colorset(), allocator)

	lines := strings.split_lines(text, allocator)
	defer delete(lines, allocator)
	li := 0
	next :: proc(lines: []string, li: ^int) -> (string, bool) {
		if li^ >= len(lines) {
			return "", false
		}
		l := strings.trim_right(lines[li^], "\r")
		li^ += 1
		return l, true
	}

	header, _ := next(lines, &li)
	if !strings.has_prefix(header, "This is a Blockland save file") {
		return stats, .Bad_Header
	}
	count_line, _ := next(lines, &li)
	desc_count, desc_ok := strconv.parse_int(strings.trim_space(count_line))
	if !desc_ok || desc_count < 0 {
		return stats, .Bad_Description
	}
	for _ in 0 ..< desc_count {
		d, ok := next(lines, &li)
		if !ok {
			return stats, .Bad_Description
		}
		save_add_description(s, d)
	}
	cs: Colorset
	for i in 0 ..< COLORSET_SIZE {
		l, ok := next(lines, &li)
		f: [4]f64
		n := 0
		rest := l
		for field in strings.fields_iterator(&rest) {
			if n < 4 {
				f[n], _ = strconv.parse_f64(field)
			}
			n += 1
		}
		if !ok || n < 4 {
			return stats, .Bad_Colorset
		}
		for k in 0 ..< 4 {
			cs.colors[i][k] = u8(clamp(round_f64(f[k] * 255), 0, 255))
		}
		if f[3] > 0.0001 {
			cs.count = i + 1
		}
	}
	s.colorset = cs

	lc, lc_ok := next(lines, &li)
	if !lc_ok || !strings.has_prefix(lc, "Linecount") {
		return stats, .Missing_Linecount
	}
	stats.linecount, _ = strconv.parse_int(strings.trim_space(lc[len("Linecount"):]))

	for li < len(lines) {
		l, _ := next(lines, &li)
		if strings.trim_space(l) == "" {
			continue
		}
		if strings.has_prefix(l, "+-") {
			stats.extra_lines += 1
			continue
		}
		q := strings.index_byte(l, '"')
		if q <= 0 {
			stats.bad_lines += 1
			continue
		}
		id, known := find_brick(l[:q])
		if !known {
			stats.unknown_bricks += 1
			continue
		}
		b, ok := parse_brick_fields(id, l[q + 1:], s)
		if !ok {
			stats.bad_lines += 1
			continue
		}
		append(&s.bricks, b)
	}
	return stats, .None
}

// Parses "x y z angle base color print fx sfx ray col ren" after the quote.
// The print field may be empty, which shows up as a double space.
@(private)
parse_brick_fields :: proc(id: Brick_ID, rest: string, s: ^Save) -> (b: Brick, ok: bool) {
	parts := strings.split(strings.trim_left(rest, " "), " ", context.temp_allocator)
	if len(parts) < 7 {
		return
	}
	x, ok1 := strconv.parse_f64(parts[0])
	y, ok2 := strconv.parse_f64(parts[1])
	z, ok3 := strconv.parse_f64(parts[2])
	angle, ok4 := strconv.parse_int(parts[3])
	color, ok5 := strconv.parse_int(parts[5])
	if !(ok1 && ok2 && ok3 && ok4 && ok5) || angle < 0 || angle > 3 {
		return
	}
	b.id = id
	b.angle = u8(angle)
	b.color = u8(clamp(color, 0, 255))
	b.pos, ok = brick_pos_from_center(id, b.angle, {x, y, z})
	if !ok {
		return
	}
	if parts[6] != "" {
		p := strings.clone(parts[6], s.allocator)
		append(&s.strings, p)
		b.print = p
	}
	int_at :: proc(parts: []string, i: int, def: int) -> int {
		if i >= len(parts) {
			return def
		}
		v, vok := strconv.parse_int(parts[i])
		return vok ? v : def
	}
	b.color_fx = u8(int_at(parts, 7, 0))
	b.shape_fx = u8(int_at(parts, 8, 0))
	b.no_raycast = int_at(parts, 9, 1) == 0
	b.no_collide = int_at(parts, 10, 1) == 0
	b.no_render = int_at(parts, 11, 1) == 0
	return b, true
}

save_read_file :: proc(path: string, s: ^Save, allocator := context.allocator) -> (stats: Parse_Stats, err: Parse_Error, ok: bool) {
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		return {}, .None, false
	}
	defer delete(data, allocator)
	stats, err = save_parse(data, s, allocator)
	return stats, err, true
}
