package utils

import "core:strconv"
import "core:strings"
import "core:os"

// ---------------------------------------------------------------------------
// Extract the embedded 64-colour palette from a Blockland .bls save
// ---------------------------------------------------------------------------
// A .bls save starts with a fixed header line, the description line count +
// lines, then exactly 64 palette lines (AGENTS.md §4) and the brick body.
// Saves reach ~10 MB, so this reader is bounded: it streams the file in small
// chunks and stops the moment the 64th palette line lands. It never reads or
// parses the brick body, and caps the header at BLS_PALETTE_MAX_HEADER bytes
// so a malformed file cannot make it slurp a huge body looking for a palette.
//
// Errors are static strings; an empty err means success. The returned
// Colorset owns its 64-colour slice and must be freed with colorset_destroy.

BLS_PALETTE_MAX_HEADER :: 256 * 1024
BLS_PALETTE_CHUNK       :: 4096
BLS_PALETTE_MAX_LINE    :: 4096
BLS_PALETTE_SLOTS       :: 64
BLS_SAVE_HEADER_PREFIX  :: "This is a Blockland save file."

@(private)
_BLS_Line_State :: enum {
	Header,
	Desc_Count,
	Desc_Skip,
	Palette,
	Done,
}

@(private)
_BLS_Parse :: struct {
	state:       _BLS_Line_State,
	desc_count:  int,
	desc_seen:   int,
	pal_count:   int,
	colors:      [BLS_PALETTE_SLOTS]ColorF,
}

// bls_palette_parse_line feeds one complete line (without the line ending).
// Returns an error message or "" to continue; sets state = .Done after the
// 64th palette line.
@(private)
bls_palette_parse_line :: proc(p: ^_BLS_Parse, raw: []u8) -> string {
	t := strings.trim_space(string(raw))
	switch p.state {
	case .Header:
		if !strings.has_prefix(t, BLS_SAVE_HEADER_PREFIX) {
			return "not a Blockland save file (header line mismatch)"
		}
		p.state = .Desc_Count
	case .Desc_Count:
		n, ok := strconv.parse_int(t)
		if !ok || n < 0 || n > 1_000_000 {
			return "malformed save: bad description line count"
		}
		p.desc_count = n
		p.desc_seen = 0
		p.state = .Palette if n == 0 else .Desc_Skip
	case .Desc_Skip:
		p.desc_seen += 1
		if p.desc_seen >= p.desc_count {
			p.state = .Palette
		}
	case .Palette:
		fields := strings.fields(t, context.temp_allocator)
		if len(fields) != 4 {
			return "malformed save: palette line must have 4 numbers"
		}
		vals: [4]f32
		for f, i in fields {
			v, ok := strconv.parse_f32(f)
			if !ok || v < 0 || v > 1 {
				return "malformed save: palette line has an invalid colour value"
			}
			vals[i] = v
		}
		p.colors[p.pal_count] = ColorF{r = vals[0], g = vals[1], b = vals[2], a = vals[3]}
		p.pal_count += 1
		if p.pal_count == BLS_PALETTE_SLOTS {
			p.state = .Done
		}
	case .Done:
	}
	return ""
}

// bls_extract_palette reads only the save header + the 64-line embedded
// palette (bounded streaming; stops after the palette, never touches the
// brick body). Returns a 64-colour Colorset and "" on success, or a static
// error description on failure.
bls_extract_palette :: proc(
	path: string,
	allocator := context.allocator,
) -> (cs: Colorset, err: string) {
	f, oerr := os.open(path)
	if oerr != nil {
		return {}, "cannot open save file"
	}
	defer os.close(f)

	p: _BLS_Parse
	chunk: [BLS_PALETTE_CHUNK]u8
	line: [BLS_PALETTE_MAX_LINE]u8
	line_len := 0
	total := 0

	for p.state != .Done {
		n, _ := os.read(f, chunk[:])
		if n <= 0 {
			break // EOF (or read error): truncation handling below
		}
		total += n
		for i in 0 ..< n {
			b := chunk[i]
			if b == '\n' {
				if err2 := bls_palette_parse_line(&p, line[:line_len]); len(err2) > 0 {
					return {}, err2
				}
				line_len = 0
				if p.state == .Done {
					break
				}
				continue
			}
			if line_len >= len(line) {
				return {}, "malformed save: line too long in palette header"
			}
			line[line_len] = b
			line_len += 1
		}
		if p.state == .Done {
			break
		}
		if total >= BLS_PALETTE_MAX_HEADER {
			return {}, "palette not found in the first 256 KB of the save"
		}
	}

	if p.state != .Done {
		// Handle a final line without a trailing newline (truncated saves /
		// minimal hand-written fixtures): only accept it if it completes the
		// palette; anything short is a truncation error.
		if line_len > 0 {
			if err2 := bls_palette_parse_line(&p, line[:line_len]); len(err2) > 0 {
				return {}, err2
			}
		}
	}
	if p.state != .Done {
		return {}, "truncated save: palette incomplete (need 64 colour lines)"
	}

	out := make([]ColorF, BLS_PALETTE_SLOTS, allocator)
	copy(out, p.colors[:])
	return Colorset{colors = out, count = BLS_PALETTE_SLOTS}, ""
}
