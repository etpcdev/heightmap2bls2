package utils

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

ColorF :: struct {
	r: f32,
	g: f32,
	b: f32,
	a: f32,
}

Colorset :: struct {
	colors: []ColorF, // flat, file order, len <= 64
	count:  int,
}

colorset_destroy :: proc(cs: ^Colorset) {
	if cs.colors != nil {
		delete(cs.colors)
		cs.colors = nil
	}
	cs.count = 0
}

// load_colorset parses a Blockland colourset file (§6).
// Skips blank lines and any line whose first token starts with "DIV".
// Per-line: if any component > 1, all four are divided by 255.
load_colorset :: proc(path: string, allocator := context.allocator) -> (cs: Colorset, ok: bool) {
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		fmt.println("cannot read colorset:", path)
		return {}, false
	}
	defer delete(data, allocator)

	text := string(data)
	colors := make([dynamic]ColorF, allocator)

	for line in strings.split_lines_iterator(&text) {
		t := strings.trim_space(line)
		if len(t) == 0 {
			continue
		}
		fields := strings.fields(t, context.temp_allocator)
		if len(fields) == 0 {
			continue
		}
		if strings.has_prefix(fields[0], "DIV") {
			continue
		}
		if len(fields) < 4 {
			continue
		}
		r, r_ok := strconv.parse_f32(fields[0])
		g, g_ok := strconv.parse_f32(fields[1])
		b, b_ok := strconv.parse_f32(fields[2])
		a, a_ok := strconv.parse_f32(fields[3])
		if !r_ok || !g_ok || !b_ok || !a_ok {
			continue
		}
		if r > 1 || g > 1 || b > 1 || a > 1 {
			r /= 255
			g /= 255
			b /= 255
			a /= 255
		}
		append(&colors, ColorF{r = r, g = g, b = b, a = a})
		if len(colors) > 64 {
			fmt.println("colorset has more than 64 colours:", path)
			delete(colors)
			return {}, false
		}
	}

	if len(colors) == 0 {
		fmt.println("colorset is empty:", path)
		delete(colors)
		return {}, false
	}

	return Colorset{colors = colors[:], count = len(colors)}, true
}
