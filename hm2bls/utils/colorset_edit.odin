package utils

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"

// ---------------------------------------------------------------------------
// Colourset preview/editor buffer (spec: heightmap2bls/COLORSET_GEN.md)
// ---------------------------------------------------------------------------
// The generator already produces exactly 64 colours (colorset_generate). This
// is the working copy the GUI edits slot by slot before an explicit Save As:
//
//   * `colors` is the live buffer — the only thing a save serialises;
//   * `generated` keeps the pristine generator output, so Reset-slot restores
//     it exactly (not a re-quantised approximation) and the editor can mark
//     which slots were touched;
//   * `info` is the slot-usage report the caption/status line repeat.
//
// Nothing here re-runs the generator: an edit touches one slot, and the same
// buffer always serialises to the same bytes (colorset_serialize is pure).
// Deliberately GUI-free and heap-free (fixed arrays only), so the edit ->
// serialise contract is provable headlessly and the GUI owns no new memory.

Colorset_Edit :: struct {
	colors:    [COLORSET_SLOTS]ColorF, // working buffer: what Save writes
	generated: [COLORSET_SLOTS]ColorF, // generator output (Reset source)
	info:      Colorset_Gen_Info, // slot-usage report (caption + status)
	has_data:  bool, // false until the first generation
}

// colorset_edit_init generates the 64 colours for the grid and seeds both the
// working buffer and the Reset baseline from the same run.
colorset_edit_init :: proc(img: ImageRGBA, theme: int) -> Colorset_Edit {
	colours, info := colorset_generate(img, theme)
	return Colorset_Edit{colors = colours, generated = colours, info = info, has_data = true}
}

// colorset_edit_init_solve fills the buffer with the per-map solved palette
// (utils/colorset_solve.odin) and seeds the Reset baseline from it too, so
// Reset slot restores the solved colour. Returns false when the grid has no
// opaque pixels to cluster.
colorset_edit_init_solve :: proc(img: ImageRGBA) -> (e: Colorset_Edit, ok: bool) {
	colours, solved := colorset_solve(img)
	if !solved {
		return {}, false
	}
	info := Colorset_Gen_Info{
		source  = .Grid,
		theme   = 0,
		sampled = COLORSET_SLOTS,
		width   = img.width,
		height  = img.height,
	}
	return Colorset_Edit{colors = colours, generated = colours, info = info, has_data = true}, true
}

// colorset_slot_ok reports whether slot addresses one of the 64 slots.
colorset_slot_ok :: proc(slot: int) -> bool {
	return slot >= 0 && slot < COLORSET_SLOTS
}

// colorset_slot_step wraps a slot index into 0..63 (Prev/Next cycling and the
// arrow keys: -1 from slot 0 lands on 63).
colorset_slot_step :: proc(slot, delta: int) -> int {
	n := COLORSET_SLOTS
	return ((slot + delta) % n + n) % n
}

// colorset_edit_group_of maps a flat slot index to its DIV group position in
// COLORSET_GEN_GROUPS (0 = Nature ... 4 = Biome), -1 when out of range. The
// preview lays its swatches out by this, so the editor always shows the same
// grouping the file writes.
colorset_edit_group_of :: proc(slot: int) -> int {
	if !colorset_slot_ok(slot) {
		return -1
	}
	base := 0
	for g, i in COLORSET_GEN_GROUPS {
		if slot < base + g.count {
			return i
		}
		base += g.count
	}
	return -1
}

// colorset_rgb_u8 converts a colour to rounded 0..255 channels (the editor's
// channel boxes and hex readout work in 8-bit units).
colorset_rgb_u8 :: proc(c: ColorF) -> [3]int {
	return {
		int(math.round(clamp(c.r, 0, 1) * 255)),
		int(math.round(clamp(c.g, 0, 1) * 255)),
		int(math.round(clamp(c.b, 0, 1) * 255)),
	}
}

// colorset_edit_slot_rgb reads one slot's channels for the editor controls.
colorset_edit_slot_rgb :: proc(e: ^Colorset_Edit, slot: int) -> [3]int {
	if !e.has_data || !colorset_slot_ok(slot) {
		return {}
	}
	return colorset_rgb_u8(e.colors[slot])
}

// colorset_edit_generated_rgb reads one slot's pristine channels (the value
// Reset-slot would restore), for the "was" readout.
colorset_edit_generated_rgb :: proc(e: ^Colorset_Edit, slot: int) -> [3]int {
	if !e.has_data || !colorset_slot_ok(slot) {
		return {}
	}
	return colorset_rgb_u8(e.generated[slot])
}

// colorset_edit_set_rgb writes one slot from 0..255 channel values (clamped;
// alpha is preserved — the editor never touches it). Returns true only when
// the stored colour actually changed, so callers can skip status churn.
colorset_edit_set_rgb :: proc(e: ^Colorset_Edit, slot, r, g, b: int) -> bool {
	if !e.has_data || !colorset_slot_ok(slot) {
		return false
	}
	nr := f32(clamp(r, 0, 255)) / 255
	ng := f32(clamp(g, 0, 255)) / 255
	nb := f32(clamp(b, 0, 255)) / 255
	c := &e.colors[slot]
	if c.r == nr && c.g == ng && c.b == nb {
		return false
	}
	c.r = nr
	c.g = ng
	c.b = nb
	return true
}

// colorset_edit_reset_slot restores one slot's generated colour. Returns true
// when the slot actually changed (false for an untouched slot).
colorset_edit_reset_slot :: proc(e: ^Colorset_Edit, slot: int) -> bool {
	if !e.has_data || !colorset_slot_ok(slot) {
		return false
	}
	if e.colors[slot] == e.generated[slot] {
		return false
	}
	e.colors[slot] = e.generated[slot]
	return true
}

// colorset_edit_slot_edited reports whether one slot differs from its
// generated colour (the preview's edited marker and the editor's tag).
colorset_edit_slot_edited :: proc(e: ^Colorset_Edit, slot: int) -> bool {
	if !e.has_data || !colorset_slot_ok(slot) {
		return false
	}
	return e.colors[slot] != e.generated[slot]
}

// colorset_edit_edited_count counts the slots the user changed.
colorset_edit_edited_count :: proc(e: ^Colorset_Edit) -> int {
	if !e.has_data {
		return 0
	}
	n := 0
	for i in 0 ..< COLORSET_SLOTS {
		if e.colors[i] != e.generated[i] {
			n += 1
		}
	}
	return n
}

// ---------------------------------------------------------------------------
// Serialisation
// ---------------------------------------------------------------------------

// colorset_serialize renders the 64 colour lines with the DIV group headers
// (5 headers + 64 colours = 69 lines, 4 floats each in 0..1, 6 decimals).
// Pure: the same buffer always produces the same bytes, which is what makes
// a re-save of an unedited buffer byte-identical to the generator's own file.
// Slots beyond the supplied slice are padded with the magenta/clear filler
// from AGENTS.md §4 so the file always carries exactly 64 colours.
colorset_serialize :: proc(colors: []ColorF, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	slot := 0
	for g in COLORSET_GEN_GROUPS {
		fmt.sbprintf(&b, "DIV:%s\n", g.name)
		for _ in 0 ..< g.count {
			c := ColorF{r = 1, g = 0, b = 1, a = 0} if slot >= len(colors) else colors[slot]
			fmt.sbprintf(
				&b,
				"%.6f %.6f %.6f %.6f\n",
				clamp(c.r, 0, 1),
				clamp(c.g, 0, 1),
				clamp(c.b, 0, 1),
				clamp(c.a, 0, 1),
			)
			slot += 1
		}
	}
	return strings.to_string(b)
}

// colorset_write_text writes a serialised colourset. Kept separate from
// colorset_write so callers that already hold the text (and tests that compare
// bytes) don't serialise twice.
colorset_write_text :: proc(path: string, text: string) -> bool {
	return os.write_entire_file(path, transmute([]u8)text) == nil
}
