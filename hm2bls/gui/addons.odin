package gui

import "core:fmt"
import "core:strings"
import hm "../utils"

// ---------------------------------------------------------------------------
// Add-on dependency check UI glue (utils/addons.odin)
// ---------------------------------------------------------------------------
//
// The report is cached in App and rebuilt only when the preset or the two
// paths that carry the Blockland root change (Colorset -> config/server/
// colorSet.txt, Output -> saves/<name>.bls). Scanning Add-Ons every frame
// would be wasteful and a missing pack must never block Generate: it shows
// as an amber hint in the panel, in Help > Add-ons, and in the status line
// after a run (the save is still written as requested).

addon_refresh :: proc(app: ^App) {
	key := fmt.tprintf("%d|%s|%s", int(app.preset), app.cs_path, app.out_path)
	if len(app.addon_key) > 0 && app.addon_key == key {
		return
	}
	if len(app.addon_key) > 0 {
		delete(app.addon_key)
	}
	app.addon_key = strings.clone(key)
	hm.addon_report_destroy(&app.addon)
	root := ""
	if r, ok := hm.blockland_root_from_paths(app.cs_path, app.out_path); ok {
		root = r
	}
	app.addon = hm.addon_check(root, app.preset, context.allocator)
}

// help_draw_addons renders Help > Add-ons: the static rules plus live status
// for the current preset/root so the user can see exactly what is missing
// before pressing Generate.
help_draw_addons :: proc(app: ^App, br: Rect, y: int) -> int {
	yy := y
	for line in HELP_ADDONS {
		col := col_white if line.head else col_text
		help_wrapped(&yy, br.x, br.w, line.text, col)
	}
	yy += 8
	help_wrapped(&yy, br.x, br.w,
		fmt.tprintf("Current preset: %s", hm.addon_preset_label(app.preset)), col_text)
	if !app.addon.root_known {
		help_wrapped(&yy, br.x, br.w,
			"Blockland root: unknown (pick BL Root on Colorset or Output to enable the check).",
			col_text_dim)
	} else {
		help_wrapped(&yy, br.x, br.w,
			fmt.tprintf("Blockland root: %s", app.addon.root), col_text)
		if app.addon.addons_found {
			help_wrapped(&yy, br.x, br.w,
				fmt.tprintf("Add-Ons folder: %s", app.addon.addons_dir), col_text)
		} else {
			help_wrapped(&yy, br.x, br.w,
				"Add-Ons folder: not found under that root", col_warn)
		}
		if app.addon.built_in {
			help_wrapped(&yy, br.x, br.w,
				"ModTer: built-in (base/ present in this install)", col_ok)
		}
		for i in 0 ..< app.addon.pack_count {
			p := app.addon.packs[i]
			if p.built_in {
				help_wrapped(&yy, br.x, br.w,
					fmt.tprintf("%s: built-in", p.zip_name), col_ok)
			} else if p.found {
				help_wrapped(&yy, br.x, br.w,
					fmt.tprintf("%s: present (%s)", p.zip_name, p.matched), col_ok)
			} else {
				help_wrapped(&yy, br.x, br.w,
					fmt.tprintf("%s: MISSING", p.zip_name), col_warn)
			}
		}
	}
	if w := hm.addon_warning(&app.addon, context.temp_allocator); len(w) > 0 {
		yy += 6
		help_wrapped(&yy, br.x, br.w, w, col_warn)
	}
	return yy
}
