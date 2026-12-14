package utils

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"

// Generation report card (optional, default off): analyses the exact brick
// lines that were emitted (the same string written into the save) and writes
// a JSON and/or HTML report next to the save. Because every count is derived
// from the final brick lines:
//   - bricks_total equals the save's Linecount;
//   - sum(bricks_by_colour) == bricks_total;
//   - sum(height_histogram.counts) == bricks_total;
//   - sum(biome_coverage) == bricks_total.
// Height histogram bins brick centre height in plates (z * 5, 10-plate bins).
// Biome coverage assigns each brick to the altitude-zone biome of the cell
// under its (x, y) centre for the active theme (lo/base/hi companion).
// File size is stat()ed from the written .bls after writing.

REPORT_HEIGHT_BIN :: 10

Report_Stats :: struct {
	save_path:    string,
	file_size:    i64,
	bricks_total: int,
	bricks_by_colour: [64]int,
	height_bin_plates: int,
	height_min:   int,
	height_max:   int,
	height_counts: []int,
	height_bins:  int, // index of height_counts[i] = min + i*bin
	biome_theme:  int,
	biome_counts: [BIOME_COUNT]int,
	terrain_bricks: int,
	flora_bricks: int, // includes river reeds (see reeds_bricks)
	sign_bricks:  int,
	reeds_bricks: int, // subset of flora_bricks from river banks
	river_cells:  int,
	flooded_cells: int,
	grid_w:       int,
	grid_h:       int,
	times:        Gen_Times,
}

// report_resolve_paths derives the JSON and HTML report paths from the save
// path and an optional explicit --report-path base. Caller owns results
// (allocated with allocator; temp strings are fine as they are used now).
report_resolve_paths :: proc(
	out_path, report_path: string,
	want_json, want_html: bool,
	allocator := context.allocator,
) -> (json_path, html_path: string) {
	if len(report_path) == 0 {
		base := out_path
		if i := strings.last_index_byte(base, '.'); i > 0 {
			// strip only a filename extension (not a directory dot)
			slash := strings.last_index_byte(base, '/')
			bslash := strings.last_index_byte(base, '\\')
			if i > slash && i > bslash {
				base = base[:i]
			}
		}
		if want_json {
			json_path = strings.concatenate({base, ".report.json"}, allocator)
		}
		if want_html {
			html_path = strings.concatenate({base, ".report.html"}, allocator)
		}
		return
	}
	lower := strings.to_lower(report_path, context.temp_allocator)
	if strings.has_suffix(lower, ".json") {
		stem := report_path[:len(report_path) - 5]
		if want_json {
			json_path = strings.clone(report_path, allocator)
		}
		if want_html {
			html_path = strings.concatenate({stem, ".html"}, allocator)
		}
	} else if strings.has_suffix(lower, ".html") {
		stem := report_path[:len(report_path) - 5]
		if want_html {
			html_path = strings.clone(report_path, allocator)
		}
		if want_json {
			json_path = strings.concatenate({stem, ".json"}, allocator)
		}
	} else if strings.has_suffix(lower, ".htm") {
		stem := report_path[:len(report_path) - 4]
		if want_html {
			html_path = strings.clone(report_path, allocator)
		}
		if want_json {
			json_path = strings.concatenate({stem, ".json"}, allocator)
		}
	} else {
		// Base stem: append .json / .html.
		if want_json {
			json_path = strings.concatenate({report_path, ".json"}, allocator)
		}
		if want_html {
			html_path = strings.concatenate({report_path, ".html"}, allocator)
		}
	}
	return
}

// report_make_biomes classifies every generation cell into a biome table
// index using the active theme's altitude zones (biome_zone: lo/base/hi).
// Returned slice is caller-owned.
report_make_biomes :: proc(heights: []int, w, h, base_theme: int) -> []u8 {
	out := make([]u8, w * h)
	if w <= 0 || h <= 0 || len(heights) < w * h {
		return out
	}
	hmin, hmax := heights[0], heights[0]
	for v in heights[:w * h] {
		if v < hmin {
			hmin = v
		}
		if v > hmax {
			hmax = v
		}
	}
	span := max(hmax - hmin, 1)
	base := clamp(base_theme, 0, BIOME_COUNT - 1)
	for i in 0 ..< w * h {
		z := f32(heights[i] - hmin) / f32(span)
		out[i] = u8(clamp(biome_zone(base, z), 0, BIOME_COUNT - 1))
	}
	return out
}

// report_analyze parses the already-assembled brick text (same bytes as the
// save body) and fills the report statistics. `biomes` is the per-cell biome
// index grid from report_make_biomes, or nil (all bricks -> base theme).
report_analyze :: proc(
	brick_text: string,
	save_path: string,
	file_size: i64,
	heights: []int,
	w, h, base_theme: int,
	biomes: []u8,
	pitch_x, pitch_y: f32,
	terrain_bricks, flora_bricks, sign_bricks: int,
	times: Gen_Times,
	allocator := context.allocator,
) -> Report_Stats {
	st := Report_Stats{
		save_path = save_path,
		file_size = file_size,
		height_bin_plates = REPORT_HEIGHT_BIN,
		biome_theme = clamp(base_theme, 0, BIOME_COUNT - 1),
		terrain_bricks = terrain_bricks,
		flora_bricks = flora_bricks,
		sign_bricks = sign_bricks,
		grid_w = w,
		grid_h = h,
		times = times,
	}
	heights_list: [dynamic]int
	defer delete(heights_list)
	it := brick_text
	for len(it) > 0 {
		nl := strings.index_byte(it, '\n')
		line: string
		if nl >= 0 {
			line = it[:nl]
			it = it[nl + 1:]
		} else {
			line = it
			it = ""
		}
		if len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1]
		}
		if len(line) == 0 || strings.has_prefix(line, "+-") {
			continue
		}
		q := strings.index_byte(line, '"')
		if q < 0 || q + 1 >= len(line) {
			continue
		}
		fields := strings.fields(line[q + 1:], context.temp_allocator)
		if len(fields) < 6 {
			continue
		}
		x, xok := strconv.parse_f64(fields[0])
		y, yok := strconv.parse_f64(fields[1])
		z, zok := strconv.parse_f64(fields[2])
		ci, cok := strconv.parse_int(fields[5])
		if !xok || !yok || !zok || !cok {
			continue
		}
		if ci < 0 || ci > 63 {
			continue // malformed color index; savecheck would already fail
		}
		st.bricks_total += 1
		st.bricks_by_colour[ci] += 1
		plate := int(math.round(z * 5.0)) // centre height in plates
		append(&heights_list, plate)
		// biome coverage: cell under the brick centre (clamped into grid)
		bidx := st.biome_theme
		if biomes != nil && len(biomes) == w * h && w > 0 && h > 0 && pitch_x > 0 && pitch_y > 0 {
			col := int(math.floor(f64(f32(x) / pitch_x)))
			row := int(math.floor(f64(f32(y) / pitch_y)))
			col = clamp(col, 0, w - 1)
			row = clamp(row, 0, h - 1)
			bidx = int(biomes[row * w + col])
		}
		st.biome_counts[bidx] += 1
	}
	if len(heights_list) > 0 {
		hmin, hmax := heights_list[0], heights_list[0]
		for v in heights_list {
			if v < hmin {
				hmin = v
			}
			if v > hmax {
				hmax = v
			}
		}
		st.height_min = hmin
		st.height_max = hmax
		nbins := (hmax - hmin) / REPORT_HEIGHT_BIN + 1
		st.height_bins = nbins
		st.height_counts = make([]int, nbins, allocator)
		for v in heights_list {
			bi := (v - hmin) / REPORT_HEIGHT_BIN
			if bi < 0 {
				bi = 0
			}
			if bi >= nbins {
				bi = nbins - 1
			}
			st.height_counts[bi] += 1
		}
	}
	return st
}

@(private)
report_json_escape :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for r in s {
		switch r {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if r < 0x20 {
				fmt.sbprintf(b, "\\u%04x", int(r))
			} else {
				strings.write_rune(b, r)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private)
report_html_escape :: proc(b: ^strings.Builder, s: string) {
	for r in s {
		switch r {
		case '&':
			strings.write_string(b, "&amp;")
		case '<':
			strings.write_string(b, "&lt;")
		case '>':
			strings.write_string(b, "&gt;")
		case '"':
			strings.write_string(b, "&quot;")
		case:
			strings.write_rune(b, r)
		}
	}
}

// report_write_json writes the JSON report card. Returns false on I/O error.
report_write_json :: proc(path: string, st: ^Report_Stats) -> bool {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "{\n")
	strings.write_string(&b, "  \"save\": ")
	report_json_escape(&b, st.save_path)
	strings.write_string(&b, ",\n")
	fmt.sbprintf(&b, "  \"file_size_bytes\": %d,\n", st.file_size)
	fmt.sbprintf(&b, "  \"bricks_total\": %d,\n", st.bricks_total)
	strings.write_string(&b, "  \"bricks\": {\"terrain\": ")
	fmt.sbprintf(&b, "%d", st.terrain_bricks)
	strings.write_string(&b, ", \"flora\": ")
	fmt.sbprintf(&b, "%d", st.flora_bricks)
	strings.write_string(&b, ", \"signs\": ")
	fmt.sbprintf(&b, "%d", st.sign_bricks)
	strings.write_string(&b, "},\n")
	if st.reeds_bricks > 0 || st.river_cells > 0 || st.flooded_cells > 0 {
		strings.write_string(&b, "  \"bricks_hydro\": {\"reeds\": ")
		fmt.sbprintf(&b, "%d", st.reeds_bricks)
		strings.write_string(&b, ", \"river_cells\": ")
		fmt.sbprintf(&b, "%d", st.river_cells)
		strings.write_string(&b, ", \"flooded_cells\": ")
		fmt.sbprintf(&b, "%d", st.flooded_cells)
		strings.write_string(&b, "},\n")
	}
	strings.write_string(&b, "  \"bricks_by_colour\": {")
	first := true
	for i in 0 ..< 64 {
		if st.bricks_by_colour[i] > 0 {
			if !first {
				strings.write_string(&b, ", ")
			}
			first = false
			fmt.sbprintf(&b, "\"%d\": %d", i, st.bricks_by_colour[i])
		}
	}
	strings.write_string(&b, "},\n")
	strings.write_string(&b, "  \"height_histogram\": {")
	fmt.sbprintf(
		&b,
		"\"bin_plates\": %d, \"min_plate\": %d, \"max_plate\": %d, \"counts\": [",
		st.height_bin_plates,
		st.height_min,
		st.height_max,
	)
	for v, i in st.height_counts {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		fmt.sbprintf(&b, "%d", v)
	}
	strings.write_string(&b, "]},\n")
	strings.write_string(&b, "  \"biome_theme\": ")
	report_json_escape(&b, BIOME_TABLE[clamp(st.biome_theme, 0, BIOME_COUNT - 1)].name)
	strings.write_string(&b, ",\n")
	strings.write_string(&b, "  \"biome_coverage\": {")
	first = true
	for i in 0 ..< BIOME_COUNT {
		if st.biome_counts[i] > 0 {
			if !first {
				strings.write_string(&b, ", ")
			}
			first = false
			report_json_escape(&b, BIOME_TABLE[i].name)
			fmt.sbprintf(&b, ": %d", st.biome_counts[i])
		}
	}
	strings.write_string(&b, "},\n")
	strings.write_string(&b, "  \"grid\": {\"width\": ")
	fmt.sbprintf(&b, "%d", st.grid_w)
	strings.write_string(&b, ", \"height\": ")
	fmt.sbprintf(&b, "%d", st.grid_h)
	strings.write_string(&b, "},\n")
	strings.write_string(&b, "  \"timings_seconds\": {\"load\": ")
	fmt.sbprintf(&b, "%.4f", st.times.load)
	strings.write_string(&b, ", \"mapping\": ")
	fmt.sbprintf(&b, "%.4f", st.times.mapping)
	strings.write_string(&b, ", \"emit\": ")
	fmt.sbprintf(&b, "%.4f", st.times.emit)
	strings.write_string(&b, ", \"write\": ")
	fmt.sbprintf(&b, "%.4f", st.times.write)
	strings.write_string(&b, ", \"total\": ")
	fmt.sbprintf(
		&b,
		"%.4f",
		st.times.load + st.times.mapping + st.times.emit + st.times.write,
	)
	strings.write_string(&b, "}\n")
	strings.write_string(&b, "}\n")
	if os.write_entire_file(path, transmute([]u8)strings.to_string(b)) != nil {
		return false
	}
	return true
}

// report_write_html writes a self-contained HTML report card.
report_write_html :: proc(path: string, st: ^Report_Stats) -> bool {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "<!doctype html>\n<html><head><meta charset=\"utf-8\">\n")
	strings.write_string(&b, "<title>hm2bls generation report</title>\n")
	strings.write_string(
		&b,
		"<style>body{font-family:monospace;background:#181a1f;color:#e6e6e6;padding:24px}h1{font-size:20px}h2{font-size:15px;margin-top:24px}table{border-collapse:collapse}td,th{border:1px solid #444;padding:4px 10px;text-align:left}th{background:#242830}</style>\n",
	)
	strings.write_string(&b, "</head><body>\n<h1>hm2bls generation report</h1>\n")
	strings.write_string(&b, "<p>Save: <strong>")
	report_html_escape(&b, st.save_path)
	strings.write_string(&b, "</strong><br>\n")
	fmt.sbprintf(&b, "File size: %d bytes<br>\n", st.file_size)
	fmt.sbprintf(
		&b,
		"Bricks: %d (terrain %d, flora %d, signs %d)<br>\n",
		st.bricks_total,
		st.terrain_bricks,
		st.flora_bricks,
		st.sign_bricks,
	)
	if st.reeds_bricks > 0 || st.river_cells > 0 || st.flooded_cells > 0 {
		fmt.sbprintf(
			&b,
			"Hydro: rivers %d cells, lakes %d cells, reeds %d bricks (included in flora)<br>\n",
			st.river_cells,
			st.flooded_cells,
			st.reeds_bricks,
		)
	}
	fmt.sbprintf(&b, "Grid: %dx%d</p>\n", st.grid_w, st.grid_h)

	strings.write_string(&b, "<h2>Bricks by colour</h2>\n<table><tr><th>slot</th><th>bricks</th></tr>\n")
	for i in 0 ..< 64 {
		if st.bricks_by_colour[i] > 0 {
			fmt.sbprintf(&b, "<tr><td>%d</td><td>%d</td></tr>\n", i, st.bricks_by_colour[i])
		}
	}
	strings.write_string(&b, "</table>\n")

	strings.write_string(&b, "<h2>Height histogram (plates)</h2>\n<table><tr><th>from</th><th>to</th><th>bricks</th></tr>\n")
	for v, i in st.height_counts {
		lo := st.height_min + i * st.height_bin_plates
		hi := lo + st.height_bin_plates - 1
		if v > 0 {
			fmt.sbprintf(&b, "<tr><td>%d</td><td>%d</td><td>%d</td></tr>\n", lo, hi, v)
		}
	}
	strings.write_string(&b, "</table>\n")

	strings.write_string(&b, "<h2>Biome coverage</h2>\n<p>Theme: ")
	report_html_escape(&b, BIOME_TABLE[clamp(st.biome_theme, 0, BIOME_COUNT - 1)].name)
	strings.write_string(&b, "</p>\n<table><tr><th>biome</th><th>bricks</th></tr>\n")
	for i in 0 ..< BIOME_COUNT {
		if st.biome_counts[i] > 0 {
			strings.write_string(&b, "<tr><td>")
			report_html_escape(&b, BIOME_TABLE[i].name)
			fmt.sbprintf(&b, "</td><td>%d</td></tr>\n", st.biome_counts[i])
		}
	}
	strings.write_string(&b, "</table>\n")

	strings.write_string(&b, "<h2>Timings</h2>\n<table><tr><th>stage</th><th>seconds</th></tr>\n")
	fmt.sbprintf(&b, "<tr><td>load</td><td>%.4f</td></tr>\n", st.times.load)
	fmt.sbprintf(&b, "<tr><td>mapping</td><td>%.4f</td></tr>\n", st.times.mapping)
	fmt.sbprintf(&b, "<tr><td>emit</td><td>%.4f</td></tr>\n", st.times.emit)
	fmt.sbprintf(&b, "<tr><td>write</td><td>%.4f</td></tr>\n", st.times.write)
	fmt.sbprintf(
		&b,
		"<tr><td>total</td><td>%.4f</td></tr>\n</table>\n",
		st.times.load + st.times.mapping + st.times.emit + st.times.write,
	)
	strings.write_string(&b, "</body></html>\n")
	if os.write_entire_file(path, transmute([]u8)strings.to_string(b)) != nil {
		return false
	}
	return true
}
