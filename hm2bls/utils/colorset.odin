package utils

import "core:fmt"
import "core:math"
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

// path_is_bls reports whether path has a .bls extension (case-insensitive).
// Used to route a save file's embedded palette through the bounded header
// reader instead of parsing the whole (up to ~10 MB) save as a colourset.
path_is_bls :: proc(path: string) -> bool {
	if len(path) < 4 {
		return false
	}
	ext := strings.to_lower(path[len(path) - 4:], context.temp_allocator)
	return ext == ".bls"
}

// load_colorset parses a Blockland colourset file (§6), or extracts the
// 64-colour palette embedded in a .bls save header (bounded read, see
// bls_palette.odin). Skips blank lines and any line whose first token starts
// with "DIV". Per-line: if any component > 1, all four are divided by 255.
load_colorset :: proc(path: string, allocator := context.allocator) -> (cs: Colorset, ok: bool) {
	if path_is_bls(path) {
		scs, err := bls_extract_palette(path, allocator)
		if len(err) > 0 {
			fmt.println("cannot load save palette:", path, "-", err)
			return {}, false
		}
		return scs, true
	}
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
		// A non-finite component cannot be written as a valid palette value
		// (it printed as NaN/Inf): skip the line like any other bad entry.
		if math.is_nan(r) || math.is_nan(g) || math.is_nan(b) || math.is_nan(a) ||
			math.is_inf(r) || math.is_inf(g) || math.is_inf(b) || math.is_inf(a) {
			continue
		}
		if r > 1 || g > 1 || b > 1 || a > 1 {
			r /= 255
			g /= 255
			b /= 255
			a /= 255
		}
		// The save palette is 0..1 per channel: clamp negatives and residual
		// out-of-range values instead of emitting them verbatim.
		r = clamp(r, 0, 1)
		g = clamp(g, 0, 1)
		b = clamp(b, 0, 1)
		a = clamp(a, 0, 1)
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

// Colorset_Grouped keeps the DIV column structure of a colorset file for
// the palette overlay (each DIV group is one column, left to right). The
// leading block before any DIV line is named "Base". colors is the flat
// file-order list (same order as Colorset); groups index into it.
Colorset_Grouped :: struct {
	names:  []string, // group labels, file order
	starts: []int, // first flat slot per group
	counts: []int, // slots per group
	colors: []ColorF, // flat, file order
}

colorset_grouped_destroy :: proc(g: ^Colorset_Grouped, allocator := context.allocator) {
	for n in g.names {
		delete(n, allocator)
	}
	delete(g.names, allocator)
	delete(g.starts, allocator)
	delete(g.counts, allocator)
	delete(g.colors, allocator)
	g^ = {}
}

// load_colorset_groups parses a colorset like load_colorset but retains
// the DIV grouping. Same acceptance rules (per-line /255, <= 64 total,
// non-empty) or it fails the same way.
load_colorset_groups :: proc(path: string, allocator := context.allocator) -> (g: Colorset_Grouped, ok: bool) {
	if path_is_bls(path) {
		cs, err := bls_extract_palette(path, allocator)
		if len(err) > 0 {
			return {}, false
		}
		names := make([]string, 1, allocator)
		names[0] = strings.clone("Save", allocator)
		starts := make([]int, 1, allocator)
		counts := make([]int, 1, allocator)
		counts[0] = BLS_PALETTE_SLOTS
		return Colorset_Grouped{names = names, starts = starts, counts = counts, colors = cs.colors}, true
	}
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		return {}, false
	}
	defer delete(data, allocator)

	text := string(data)
	names := make([dynamic]string, allocator)
	starts := make([dynamic]int, allocator)
	counts := make([dynamic]int, allocator)
	colors := make([dynamic]ColorF, allocator)
	cleanup := true
	defer if cleanup {
		for n in names {
			delete(n, allocator)
		}
		delete(names)
		delete(starts)
		delete(counts)
		delete(colors)
	}
	begin_group :: proc(names: ^[dynamic]string, starts, counts: ^[dynamic]int, label: string, ncolors: int, allocator := context.allocator) {
		append(names, strings.clone(label, allocator))
		append(starts, ncolors)
		append(counts, 0)
	}
	append(&names, strings.clone("Base", allocator))
	append(&starts, 0)
	append(&counts, 0)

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
			label := "Group"
			if strings.has_prefix(fields[0], "DIV:") && len(fields[0]) > 4 {
				label = fields[0][4:]
			} else if len(fields[0]) > 3 {
				label = fields[0][3:]
			}
			begin_group(&names, &starts, &counts, label, len(colors), allocator)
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
		if math.is_nan(r) || math.is_nan(g) || math.is_nan(b) || math.is_nan(a) ||
			math.is_inf(r) || math.is_inf(g) || math.is_inf(b) || math.is_inf(a) {
			continue
		}
		if r > 1 || g > 1 || b > 1 || a > 1 {
			r /= 255
			g /= 255
			b /= 255
			a /= 255
		}
		r = clamp(r, 0, 1)
		g = clamp(g, 0, 1)
		b = clamp(b, 0, 1)
		a = clamp(a, 0, 1)
		append(&colors, ColorF{r = r, g = g, b = b, a = a})
		counts[len(counts)-1] += 1
		if len(colors) > 64 {
			return {}, false
		}
	}
	if len(colors) == 0 {
		return {}, false
	}
	cleanup = false
	return Colorset_Grouped{names = names[:], starts = starts[:], counts = counts[:], colors = colors[:]}, true
}
