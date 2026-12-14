package gui

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import hm "../utils"

// ---------------------------------------------------------------------------
// Colorset generation (roadmap "Colorset generation"; spec
// heightmap2bls/COLORSET_GEN.md, engine utils/colorset_gen.odin)
// ---------------------------------------------------------------------------
// 55 curated base colours + 9 slots sampled from the current colour grid.
//
// Flow (since the preview/editor landed): Gen fills an in-app buffer of 64
// colours (App.cs_edit, utils/colorset_edit.odin) and opens the preview/editor
// modal — it writes nothing. Edits touch that buffer only; the generator never
// re-runs on an edit. The file is written on an explicit Save As (native
// dialog, or the typed path when the session has no picker), and generating
// never swaps the loaded colorset: the Colorset row keeps feeding Generate
// until the user points it at the saved file.

COLORSET_GEN_BTN_W :: 66
COLORSET_GEN_EDIT_W :: 118

// colorset_gen_grid resolves the grid to sample, following the same rule as
// Generate: the Biome layer when it is the active colour source, else the
// loaded/painted colormap (the painted-pixels-first decision), with the
// Biome layer as a last resort. source is a static label for the status line.
colorset_gen_grid :: proc(app: ^App) -> (img: hm.ImageRGBA, source: string) {
	biome_ready := app.bm_img.rgba != nil && !app.bm_busy
	if app.colour_source == .Biome && biome_ready {
		return app.bm_img, "biome layer"
	}
	if app.cm_img.rgba != nil {
		return app.cm_img, "colormap"
	}
	if biome_ready {
		return app.bm_img, "biome layer"
	}
	return {}, ""
}

// colorset_gen_slug turns a theme name into a filename-safe stem
// ("Ash waste" -> "ash_waste"); only ASCII letters/digits survive.
colorset_gen_slug :: proc(name: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for ch in name {
		switch {
		case ch >= 'A' && ch <= 'Z':
			strings.write_byte(&b, u8(ch - 'A' + 'a'))
		case (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9'):
			strings.write_byte(&b, u8(ch))
		case ch == ' ' || ch == '-' || ch == '_':
			strings.write_byte(&b, '_')
		}
	}
	return strings.to_string(b)
}

// colorset_gen_default_path seeds the Save-As dialog: the generated name
// beside the current output save (the folder the user is already using),
// falling back to a bare relative name.
colorset_gen_default_path :: proc(app: ^App) -> string {
	name := fmt.tprintf("colorset_%s.txt", colorset_gen_slug(hm.BIOME_TABLE[app.biome_idx].name))
	if len(app.out_path) > 0 {
		if d := filepath.dir(app.out_path); len(d) > 0 {
			p, _ := filepath.join({d, name}, context.temp_allocator)
			return strings.clone(p, context.allocator)
		}
	}
	return strings.clone(name, context.allocator)
}

// colorset_gen_to_buffer generates the 64 colours from the current grid into
// App.cs_edit (buffer + Reset baseline) and opens the preview/editor modal.
// Nothing is written: the file only appears on an explicit Save As. Returns
// true when the buffer was filled.
colorset_gen_to_buffer :: proc(app: ^App) -> bool {
	if app.colour_source == .Biome && app.bm_busy {
		app.status = "biome paint running (Cancel first)"
		app.status_ok = false
		return false
	}
	img, source := colorset_gen_grid(app)
	if img.rgba == nil {
		app.status = "colorset gen needs a colormap or a biome layer"
		app.status_ok = false
		return false
	}

	app.cs_edit = hm.colorset_edit_init(img, app.biome_idx)
	cs_edit_select(app, 0)
	app.status = strings.clone(fmt.tprintf(
		"colorset generated: 55 base + %d from %s, %d theme fill (64 slots) - edit, then Save As",
		app.cs_edit.info.sampled,
		source,
		app.cs_edit.info.from_theme,
	))
	app.status_ok = true
	return true
}

// colorset_solve_to_buffer fills App.cs_edit with the per-map solved 64-colour
// palette (utils/colorset_solve.odin) from the current grid. Nothing is
// written; the existing slot editor edits/saves it like a generated buffer.
colorset_solve_to_buffer :: proc(app: ^App) -> bool {
	if app.colour_source == .Biome && app.bm_busy {
		app.status = "biome paint running (Cancel first)"
		app.status_ok = false
		return false
	}
	img, source := colorset_gen_grid(app)
	if img.rgba == nil {
		app.status = "colorset solve needs a colormap or a biome layer"
		app.status_ok = false
		return false
	}
	e, ok := hm.colorset_edit_init_solve(img)
	if !ok {
		app.status = "colorset solve: grid has no opaque pixels"
		app.status_ok = false
		return false
	}
	app.cs_edit = e
	cs_edit_select(app, 0)
	app.status = strings.clone(fmt.tprintf(
		"colorset solved: 64 k-means colours from %s - edit, then Save As",
		source,
	))
	app.status_ok = true
	return true
}

// colorset_pick_save_target resolves where Save As writes: the native dialog
// (seeded from the box path when it has one, else a generated name), or the
// typed box path when the session has no picker. owned reports whether the
// caller must delete the returned string. ok = false means cancelled/failed
// and the status line already says why.
colorset_pick_save_target :: proc(app: ^App) -> (target: string, owned: bool, ok: bool) {
	typed := len(app.cs_gen_path) > 0
	if dialog_tool() != .None {
		seed := app.cs_gen_path
		seed_owned := false
		if !typed {
			seed = colorset_gen_default_path(app)
			seed_owned = true
		}
		sel, picked := browse_file("Save generated colourset", seed, true)
		if seed_owned {
			delete(seed)
		}
		if !picked {
			app.status = "colorset save cancelled"
			app.status_ok = false
			return "", false, false
		}
		return sel, true, true
	}
	if !typed {
		// No picker in this session (AGENTS.md §2): degrade to the typed
		// path instead of telling the user to install anything.
		app.status = "no file picker — type an output path, then Save As"
		app.status_ok = false
		return "", false, false
	}
	return app.cs_gen_path, false, true
}

// colorset_gen_row draws the Colour-tab generation row: the Save-As target
// box plus the Gen and Preview/Edit buttons. Returns the y below the row.
// Gen fills the buffer and opens the editor; it never writes on its own.
colorset_gen_row :: proc(ui: ^UI, app: ^App, r: Rect, y: int) -> int {
	draw_label("Gen colorset: 55 base + 9 sampled", r.x + 8, y, col_text_dim)
	yy := y + 18
	box := Rect {
		x = r.x + 8,
		y = yy,
		w = r.w - 16 - COLORSET_GEN_BTN_W - COLORSET_GEN_EDIT_W - 12,
		h = 24,
	}
	_ = text_box(ui, ID_CS_GEN_PATH, box, &app.cs_gen_path, &app.cs_gen_cursor,
		tip = "Save-As output path for the generated colourset (used when no system file picker is available).")
	btn := Rect{x = box.x + box.w + 6, y = yy, w = COLORSET_GEN_BTN_W, h = 24}
	if button(ui, btn, "Gen", col_field_bg, col_text,
		tip = "Generate 64 colours (55 base + 9 sampled from the active colour grid) and open the preview/editor. Writes nothing until Save As.") {
		if colorset_gen_to_buffer(app) {
			colorset_edit_show(app) // Gen fills the buffer + opens the editor, nothing more
		}
	}
	edt := Rect{x = btn.x + btn.w + 6, y = yy, w = COLORSET_GEN_EDIT_W, h = 24}
	if button(
		ui,
		edt,
		"Preview/Edit",
		col_accent if app.cs_edit_open else col_field_bg,
		col_white if app.cs_edit_open else col_text,
		tip = "Open the colourset preview/editor modal (generates a palette first if none exists).",
	) {
		colorset_edit_show(app)
	}
	return yy + 24 + 6
}
