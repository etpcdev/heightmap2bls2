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
// Button-only by design: generating never swaps the loaded colourset (the
// Colorset row keeps feeding Generate until the user picks a file), and the
// write always goes through Save-As (or the typed path when the session has
// no native picker) — never a silent overwrite of the loaded file.

COLORSET_GEN_BTN_W :: 84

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

// colorset_gen_save generates the 64 colours from the current grid and
// writes them to the box path (dialog-picked when a native picker exists,
// typed otherwise). Sets the status line; nothing else in the app changes.
colorset_gen_save :: proc(app: ^App) {
	if app.colour_source == .Biome && app.bm_busy {
		app.status = "biome paint running (Cancel first)"
		app.status_ok = false
		return
	}
	img, source := colorset_gen_grid(app)
	if img.rgba == nil {
		app.status = "colorset gen needs a colormap or a biome layer"
		app.status_ok = false
		return
	}

	typed := len(app.cs_gen_path) > 0
	target := app.cs_gen_path
	owned := false
	if dialog_tool() != .None {
		seed := target
		if !typed {
			seed = colorset_gen_default_path(app)
			owned = true
		}
		sel, picked := browse_file("Save generated colourset", seed, true)
		if !picked {
			if owned {
				delete(seed)
			}
			app.status = "colorset gen cancelled"
			app.status_ok = false
			return
		}
		if owned {
			delete(seed)
		}
		target = sel
		owned = true
	} else if !typed {
		// No picker in this session (AGENTS.md §2): degrade to the typed
		// path instead of telling the user to install anything.
		app.status = "no file picker — type an output path, then Gen"
		app.status_ok = false
		return
	}

	colours, info := hm.colorset_generate(img, app.biome_idx)
	wrote := hm.colorset_write(target, colours[:])

	if wrote {
		// Clone before freeing: when the box path was used as-is, `target`
		// aliases app.cs_gen_path and deleting first would clone freed memory.
		fresh := strings.clone(target)
		delete(app.cs_gen_path)
		app.cs_gen_path = fresh
		app.cs_gen_cursor = len(app.cs_gen_path)
		// Loaded colourset row untouched on purpose (see header note); the
		// status names the file so the user can point the row at it.
		app.status = strings.clone(fmt.tprintf(
			"colorset %s: 55 base + %d from %s, %d theme fill (64 slots)",
			filepath.base(app.cs_gen_path),
			info.sampled,
			source,
			info.from_theme,
		))
		app.status_ok = true
	} else {
		app.status = strings.clone(fmt.tprintf("cannot write colourset: %s", target))
		app.status_ok = false
	}
	if owned {
		delete(target)
	}
}

// colorset_gen_row draws the Colour-tab generation row: the target path box
// plus the Gen button. Returns the y below the row.
colorset_gen_row :: proc(ui: ^UI, app: ^App, r: Rect, y: int) -> int {
	draw_label("Gen colorset: 55 base + 9 sampled", r.x + 8, y, col_text_dim)
	yy := y + 18
	box := Rect{x = r.x + 8, y = yy, w = r.w - 16 - COLORSET_GEN_BTN_W - 6, h = 24}
	_ = text_box(ui, ID_CS_GEN_PATH, box, &app.cs_gen_path, &app.cs_gen_cursor)
	btn := Rect{x = box.x + box.w + 6, y = yy, w = COLORSET_GEN_BTN_W, h = 24}
	if button(ui, btn, "Gen", col_field_bg, col_text) {
		colorset_gen_save(app)
	}
	return yy + 24 + 6
}
