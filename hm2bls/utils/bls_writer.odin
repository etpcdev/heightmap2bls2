package utils

import "core:fmt"
import "core:os"
import "core:strings"

BLS_HEADER := "This is a Blockland save file.  You probably shouldn't modify it cause you'll screw it up."
BLS_DESCRIPTION := "Map Generated with hm2bls"
BLS_PAD_COLOR := "1.000000 0.000000 1.000000 0.000000"

escape_description :: proc(s: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for r in s {
		switch r {
		case '\\':
			strings.write_string(&b, "\\\\")
		case '"':
			strings.write_string(&b, "\\\"")
		case '\n':
			strings.write_string(&b, "\\n")
		case '\r':
			strings.write_string(&b, "\\n")
		case:
			strings.write_rune(&b, r)
		}
	}
	return strings.to_string(b)
}

// brick_line assembles one brick line plus an optional OWNER line,
// CRLF terminated. An empty print yields the visible double space
// (parity with real saves); a named print (e.g. "Letters/-space",
// "ModTer/ground") sits between single spaces, as in real saves.
// Real saves (e.g. Apartment.bls) ship zero
// OWNER lines: ownerless bricks load as public, so ownership is opt-in.
brick_line :: proc(
	b: ^strings.Builder,
	ui_name: string,
	x, y: f32,
	z: f32,
	angle: int,
	color_index: int,
	bl_id: int,
	write_owner: bool,
	print_name := "",
) {
	brick_line_ex(b, ui_name, x, y, z, angle, color_index, bl_id, write_owner, print_name, 0, 0, true, true, true)
}

// print_name_valid reports whether a ModTer print name can be emitted as
// the bare print token of a brick line: no whitespace/control bytes and no
// double quote (the line parser splits on the first quote). Empty is valid.
print_name_valid :: proc(s: string) -> bool {
	for r in s {
		if r <= ' ' || r == 0x7f || r == '"' {
			return false
		}
	}
	return true
}

// write_latin1 appends s as Latin-1 (Blockland's save encoding): runes
// < 256 become a single byte (so "°" U+00B0 writes 0xB0, not its 2-byte
// UTF-8 form), anything else becomes '?'. ASCII output is byte-identical
// to writing the string directly.
write_latin1 :: proc(b: ^strings.Builder, s: string) {
	for r in s {
		if r < 256 {
			strings.write_byte(b, u8(r))
		} else {
			strings.write_byte(b, '?')
		}
	}
}

// brick_line_ex is brick_line with the brick's own colorFx, shapeFx and
// raycast/collision/render flags (flora: glowing flowers, walk-through
// plants). brick_line passes 0 0 1 1 1, the terrain defaults.
brick_line_ex :: proc(
	b: ^strings.Builder,
	ui_name: string,
	x, y: f32,
	z: f32,
	angle: int,
	color_index: int,
	bl_id: int,
	write_owner: bool,
	print_name: string,
	color_fx: int,
	shape_fx: int,
	raycast: bool,
	collision: bool,
	render: bool,
) {
	// <uiName>" <x:.2f> <y:.2f> <z:.1f> <angle> 0 <color> <print> <fx> <sfx> <ray> <col> <ren>
	// uiName (and print) go out as Latin-1 like real saves; ASCII stays
	// byte-identical, "°" in ramp names becomes a single 0xB0 byte.
	write_latin1(b, ui_name)
	fmt.sbprintf(b, "\" %.2f %.2f %.1f %d 0 %d ", x, y, z, angle, color_index)
	if print_name != "" {
		write_latin1(b, print_name)
		strings.write_string(b, " ")
	} else {
		fmt.sbprintf(b, " ")
	}
	if color_fx == 0 && shape_fx == 0 && raycast && collision && render {
		strings.write_string(b, "0 0 1 1 1\r\n")
	} else {
		fmt.sbprintf(b, "%d %d %d %d %d\r\n", color_fx, shape_fx, int(raycast), int(collision), int(render))
	}
	if write_owner {
		fmt.sbprintf(b, "+-OWNER %d\r\n", bl_id)
	}
}

palette_line :: proc(b: ^strings.Builder, c: ColorF) {
	fmt.sbprintf(b, "%.6f %.6f %.6f %.6f\r\n", c.r, c.g, c.b, c.a)
}

// brick_z is the centre height: z = 0.2*h_bottom + 0.1*shape_z.
brick_z :: proc(h_bottom_plates: int, shape_z_plates: int) -> f32 {
	return f32(h_bottom_plates) * 0.2 + f32(shape_z_plates) * 0.1
}

// cell_center is the centre of a span of cells along one axis.
// One pixel = one cell = one small brick; the world pitch of a cell is half
// the small brick's stud footprint (1x1 -> 0.5, 4x4 -> 2.0) so same-size
// bricks tile edge-to-edge instead of overlapping.
cell_center :: proc(cell: int, pitch: f32, span_cells: int) -> f32 {
	return pitch * (f32(cell) + f32(span_cells) * 0.5)
}

write_bls_file :: proc(path: string, cs: Colorset, desc: string, bricks: string, brick_count: int) -> bool {
	b := strings.builder_make(context.temp_allocator)

	strings.write_string(&b, BLS_HEADER)
	strings.write_string(&b, "\r\n")
	ed := escape_description(desc, context.temp_allocator)
	fmt.sbprintf(&b, "1\r\n%s\r\n", ed)
	for i in 0 ..< 64 {
		if i < cs.count {
			palette_line(&b, cs.colors[i])
		} else {
			strings.write_string(&b, BLS_PAD_COLOR)
			strings.write_string(&b, "\r\n")
		}
	}
	fmt.sbprintf(&b, "Linecount %d\r\n", brick_count)
	strings.write_string(&b, bricks)

	return os.write_entire_file(path, b.buf[:]) == nil
}
