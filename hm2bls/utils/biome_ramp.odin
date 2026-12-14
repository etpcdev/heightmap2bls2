package utils

// ---------------------------------------------------------------------------
// Session colour-ramp overrides for biome themes
// ---------------------------------------------------------------------------
// A theme's weighted ramp is the 6-slot r/g/b/w block in Biome_Entry. The
// ramp editor edits a session-only copy per theme; compiled BIOME_TABLE is
// never mutated. When no override is active for a theme, biome_entry_ptr
// returns the table entry itself, so default/off behaviour (including paint
// output bytes) is identical to before overrides existed.
//
// Only the ramp colours (r/g/b) are replaced; slot count, weights and the
// companion indices (hi/st/lo/ridge/valley/flat/shore/snow) stay from the
// compiled table. Overrides are plain package state (like the BIOME_TABLE
// itself) and biome_paint reads them through biome_entry_ptr while painting;
// callers must not mutate an override while a paint worker is running.

RAMP_SLOTS :: 6

@(private)
_biome_ramp_entries: [BIOME_COUNT]Biome_Entry
@(private)
_biome_ramp_active: [BIOME_COUNT]bool

// biome_entry_ptr returns the effective entry for a biome index: the session
// override when active, else the compiled BIOME_TABLE entry. Out-of-range
// indices clamp to the table like biome_pick.
biome_entry_ptr :: proc(biome_idx: int) -> ^Biome_Entry {
	bi := clamp(biome_idx, 0, BIOME_COUNT - 1)
	if _biome_ramp_active[bi] {
		return &_biome_ramp_entries[bi]
	}
	return &BIOME_TABLE[bi]
}

// biome_ramp_override_active reports whether a session override is active for
// the theme (the UI uses it for the override marker).
biome_ramp_override_active :: proc(theme: int) -> bool {
	return _biome_ramp_active[clamp(theme, 0, BIOME_COUNT - 1)]
}

// biome_ramp_override_count returns how many themes currently have overrides.
biome_ramp_override_count :: proc() -> int {
	n := 0
	for i in 0 ..< BIOME_COUNT {
		if _biome_ramp_active[i] {
			n += 1
		}
	}
	return n
}

// biome_ramp_override_apply stores `colors` (first n slots, clamped to 1..6)
// as the active ramp for `theme`. Colours are clamped to 0..255; weights,
// dominant colour and companion indices are copied from the compiled entry.
biome_ramp_override_apply :: proc(theme: int, colors: [RAMP_SLOTS][3]u8, n: int) {
	bi := clamp(theme, 0, BIOME_COUNT - 1)
	e := BIOME_TABLE[bi]
	nn := clamp(n, 1, RAMP_SLOTS)
	e.n = nn
	for i in 0 ..< nn {
		e.r[i] = colors[i][0]
		e.g[i] = colors[i][1]
		e.b[i] = colors[i][2]
	}
	for i in nn ..< RAMP_SLOTS {
		e.r[i] = 0
		e.g[i] = 0
		e.b[i] = 0
	}
	_biome_ramp_entries[bi] = e
	_biome_ramp_active[bi] = true
}

// biome_ramp_override_clear removes the session override for one theme.
biome_ramp_override_clear :: proc(theme: int) {
	_biome_ramp_active[clamp(theme, 0, BIOME_COUNT - 1)] = false
}

// biome_ramp_override_clear_all removes every session override.
biome_ramp_override_clear_all :: proc() {
	for i in 0 ..< BIOME_COUNT {
		_biome_ramp_active[i] = false
	}
}

// biome_ramp_effective_ramp copies a theme's effective ramp colours (override
// if active, else compiled table) into a fixed 6-slot array. Slots beyond
// the entry's n are zero. Handy for the editor buffer and headless proofs.
biome_ramp_effective_ramp :: proc(theme: int) -> (colors: [RAMP_SLOTS][3]u8, n: int) {
	e := biome_entry_ptr(theme)
	n = clamp(e.n, 0, RAMP_SLOTS)
	for i in 0 ..< n {
		colors[i] = {e.r[i], e.g[i], e.b[i]}
	}
	return colors, n
}
