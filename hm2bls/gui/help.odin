package gui

import "core:c"
import "core:fmt"
import "core:strings"
import rl "vendor:raylib"

// ---------------------------------------------------------------------------
// In-app help panel (F1 / footer Help button)
// ---------------------------------------------------------------------------
//
// A modal panel: section list on the left, wrapped text on the right. It is
// the one place that documents every shortcut, tab and workflow, so nothing
// needs the source (or the README) to be discovered. The last section keeps
// the recent status lines, so an error survives the action that replaced it
// in the footer.
//
// Input and drawing are two passes: help_panel(interactive=true) runs at the
// TOP of the frame (before any panel widget, so the modal can swallow the
// mouse edges), and help_panel(interactive=false) runs at the END (so the
// panel is on top). Both use the same rects, so they cannot disagree.

Help_Section :: enum {
	Quick_Start,
	Tabs,
	Shortcuts,
	Selection,
	Addons,
	Troubleshooting,
	Update,
	Debug,
	Status_Log,
}

HELP_SECTIONS := [9]string{
	"Quick start",
	"Tabs",
	"Shortcuts",
	"Selection",
	"Add-ons",
	"Troubleshooting",
	"Update",
	"Debug",
	"Status log",
}

HELP_SECTION_TIPS := [9]string{
	"Quick start: load inputs, map settings and Generate.",
	"Tabs: what the Height, Colour, Make and Flora editor tabs do.",
	"Shortcuts: every keyboard shortcut in the app.",
	"Selection: box/lasso, copy/cut/paste and float workflow.",
	"Add-ons: which brick packs each preset needs and live detection.",
	"Troubleshooting: common failures and how to fix them.",
	"Update: opt-in automatic update check and latest result.",
	"Debug: report card debug outputs (JSON/HTML and report path).",
	"Status log: recent footer status messages (newest first).",
}

// Help_Line is one logical line; head lines draw in the bright text colour
// as section headings. Text is word-wrapped to the panel width at draw time.
Help_Line :: struct {
	text: string,
	head: bool,
}

HELP_QUICK := [?]Help_Line{
	{"1. Load the three inputs", true},
	{"Heightmap - greyscale, R channel = height. Click the box", false},
	{"to type a path, ... to browse, or press Ctrl+O.", false},
	{"Colormap - the terrain colours (RGB image). Optional", false},
	{"when Colour source is Auto-biome or Auto-material.", false},
	{"Colour source - File uses the colormap (or the editor's", false},
	{"Biome layer); Auto-biome paints the selected theme", false},
	{"palette from the heightmap; Auto-material derives rock,", false},
	{"scree, sand, snow and grass/soil from the heights with", false},
	{"no theme palette. Generate + preview use the same", false},
	{"colour path, so neither needs a colormap file.", false},
	{"Colorset - Blockland's palette. BL Root picks it from a", false},
	{"game install (config/server/colorSet.txt).", false},
	{"2. Map settings", true},
	{"Width / Length = bricks across the ground plane (Auto", false},
	{"keeps the image size). Max height rescales the height", false},
	{"range; Step quantises plates (1 = plate, 3 = brick).", false},
	{"Water level = % of height range (Auto = legacy 5% sea);", false},
	{"trees stay above it, coral stays below it.", false},
	{"Owner BL_ID stamps +-OWNER lines when Ownership is on.", false},
	{"3. Generate", true},
	{"Green Generate = preflight passes. Grey = it fails; the", false},
	{"status line says why. Output goes to the Output row", false},
	{"(default: Documents/hm2bls2/map.bls).", false},
	{"4. Use it in game", true},
	{"Drop the .bls into Blockland/saves, then load the save.", false},
	{"Tuning", true},
	{"The 3D pane estimates bricks and size live; the panel", false},
	{"timer breaks a run into load/map/emit/write.", false},
	{"Presets (top of the preview area) save and reload a setup;", false},
	{"the last session is restored automatically on launch.", false},
	{"Tip: paint first, preview, then Generate - the preview is", false},
	{"capped, generation is exact.", false},
}

HELP_TABS := [?]Help_Line{
	{"Paint editor (Editor button, top-left)", true},
	{"Docks to the right; Esc or the X undocks it.", false},
	{"Height", true},
	{"Sculpt heights: Raise / Lower / Smudge / Noise / Flat.", false},
	{"Size = radius in px, Str = plates per dab. Shapes: Disc,", false},
	{"Square, Height (cluster of lobes). Flat paints toward a", false},
	{"target brightness (Z field).", false},
	{"Curve... opens the monotone height remap (drag points,", false},
	{"double-click adds; Apply = one undo step, Esc cancels).", false},
	{"Stamps: Off/Crater/Ridge/Cliff/Plateau/Arch (Size=radius,", false},
	{"Str=height). Mirror: Vertical/Horizontal/Both symmetry.", false},
	{"Image: load a PNG path or browse; Size = footprint, ring", false},
	{"and rectangle show the landing area (grey height / RGB).", false},
	{"Stamps: Save as stamp... stores the active selection", false},
	{"(heights+h16+colour); Stamps... lists/renames/deletes and", false},
	{"Place on canvas pastes at the clicked anchor (Esc cancels).", false},
	{"Colour", true},
	{"Paint the colormap. Source File = the loaded image,", false},
	{"Biome = the generated layer. Scatter = patchy strokes,", false},
	{"Solid = flat base coat. Theme list picks the biome.", false},
	{"File grid also supports Mirror + image RGB stamps.", false},
	{"Make", true},
	{"Procedural map: theme, seed (Dice), size, scale,", false},
	{"octaves, erosion, age, sea, water level, mask. Age 0 =", false},
	{"classic droplets; Age >0 = flow/river erosion. Generate", false},
	{"map preserves Water level; Sea shapes terrain. Replaces", false},
	{"the height and colour grids (single-level undo). Same", false},
	{"seed + sliders + mask = same map.", false},
	{"Flora", true},
	{"Scatters brick-built trees and rocks on the terrain;", false},
	{"Density thins them. Trees stay above the Water level;", false},
	{"underwater-only coral stays below it. Flora rides the", false},
	{"generate pipeline. The 3D pane's Water toggle shows", false},
	{"the water-level plane (view only, never saved).", false},
	{"History", true},
	{"Labelled undo timeline for heights, colours and biome", false},
	{"layer (Imports, brush strokes, selections, Curve,", false},
	{"Auto-biome, Make, Clear). Click any entry to jump to", false},
	{"that exact state; Ctrl+Z undoes the jump, Ctrl+Y redoes.", false},
	{"Colour view extras", true},
	{"Auto-biome paints the whole layer, Export PNG saves it,", false},
	{"Clear drops it. Undo steps one generation at a time.", false},
	{"Blend picks a secondary theme; Band % sets the altitude", false},
	{"transition width (0 = off; primary lowlands -> secondary", false},
	{"highlands, mixed continuously across the band).", false},
}

HELP_SHORTCUTS := [?]Help_Line{
	{"Global", true},
	{"Ctrl+G           generate .bls", false},
	{"Ctrl+O           pick the heightmap", false},
	{"F1               open / close this help", false},
	{"Esc              close help, menu or box; undock editor", false},
	{"Tab / Shift+Tab  next / previous number box", false},
	{"Number boxes (Width, Length, Max height, Step, BL_ID,", true},
	{"brush and Make sliders)", false},
	{"Click            caret lands where you clicked", false},
	{"Type             digits insert at the caret", false},
	{"Left / Right     move the caret", false},
	{"Home / End       jump to the ends", false},
	{"Backspace/Del    delete around the caret", false},
	{"Up / Down        step the value (clamped to its range)", false},
	{"Enter            commit + clamp, box stays focused", false},
	{"Esc              restore the value it had on focus", false},
	{"Ctrl+V           paste the clipboard's digits", false},
	{"Dropdowns (Preset, Theme)", true},
	{"Up / Down        move the highlight (Theme: also a grid,", false},
	{"                 Left / Right pick a column)", false},
	{"Enter            select     Esc  close", false},
	{"Paint editor", true},
	{"Ctrl+Z / Ctrl+Y  undo / redo (Ctrl+Shift+Z redo)", false},
	{"M / L            box / lasso selection", false},
	{"V                move a float; arrows nudge it", false},
	{"Ctrl+X/C/V       cut / copy / paste the selection", false},
	{"Ctrl+A / Ctrl+D  select all / deselect", false},
	{"Enter            stamp a float      Esc  cancel a float", false},
}

HELP_SELECTION := [?]Help_Line{
	{"Selection + float workflow", true},
	{"1. Open the editor and pick the Height or Colour tab.", false},
	{"2. Box (M) or Lasso (L), then drag on the canvas.", false},
	{"3. Ctrl+X cuts, Ctrl+C copies, Ctrl+V pastes.", false},
	{"4. Dragging inside the selection lifts a float: it follows", false},
	{"   the mouse until you click to drop it.", false},
	{"5. Arrow keys nudge a float 1 px, Shift+Arrow 10 px.", false},
	{"6. Enter stamps it (undoable), Esc cancels the float and", false},
	{"   keeps the mask, a second Esc drops the mask.", false},
	{"Notes", true},
	{"A selection belongs to one source: the File colormap and", false},
	{"the Biome layer never share a mask. Switching source or", false},
	{"reloading an image clears it.", false},
	{"Selection edits count as painted edits: Generate uses", false},
	{"them and the status line says (edited).", false},
	{"Flora is scattered after terrain edits, so stamp/paste", false},
	{"before a heavy flora run to keep it predictable.", false},
}

HELP_ADDONS := [?]Help_Line{
	{"Brick presets and add-ons", true},
	{"Default uses the base game bricks and needs no add-on.", false},
	{"Mini needs Brick_4n8brickH.zip; MiniTall needs", false},
	{"Brick_4n8brickT.zip. ModTer Layered/Full needs the", false},
	{"Basic, Ramps and 4x packs; current Blockland ships", false},
	{"those built-in (detected via the base/ folder).", false},
	{"Install: copy the zips from the release addons/ folder", false},
	{"into Blockland/Add-Ons and enable them in game.", false},
	{"Detection", true},
	{"The Blockland root comes from Colorset", false},
	{"(.../config/server/colorSet.txt) or Output (.../saves/).", false},
	{"Add-Ons folders and .zip names match case-insensitively;", false},
	{"an extracted pack folder also counts as present.", false},
	{"If the root is unknown the app stays quiet instead of", false},
	{"warning. A missing pack is only a warning: Generate still", false},
	{"runs, but the bricks will be missing in game until enabled.", false},
}

HELP_TROUBLE := [?]Help_Line{
	{"Generate button is grey", true},
	{"Preflight is failing. Press it anyway to get the reason in", false},
	{"the status line: missing input, size mismatch, or too many", false},
	{"bricks. Shrink Width/Length (256x256 is a good first map).", false},
	{"No file dialog appears", true},
	{"No supported picker is installed on this system: type or", false},
	{"paste the path straight into the box, then press Enter.", false},
	{"The same applies to BL Root (it wants a folder).", false},
	{"BL Root says the file is missing", true},
	{"Point it at the game folder itself - the one that contains", false},
	{"config/ and saves/, not at config/ or saves/ inside it.", false},
	{"Colorset looks wrong", true},
	{"The palette must parse to 64 colours or fewer; DIV header", false},
	{"lines are skipped, 0-255 and 0-1 values are both accepted.", false},
	{"A generation never finishes", true},
	{"Long runs show elapsed time and Generate becomes Cancel.", false},
	{"Cancel aborts at the next pipeline checkpoint; nothing is", false},
	{"written, so the previous .bls stays intact.", false},
	{"Overwrite warning", true},
	{"The output .bls is newer than the inputs: press Generate", false},
	{"again within a few seconds to confirm the overwrite.", false},
	{"Add-on warning shown", true},
	{"Copy the named .zip into Blockland/Add-Ons and enable", false},
	{"it in game; Generate still runs. See Help > Add-ons.", false},
}

HELP_UPDATE := [?]Help_Line{
	{"Automatic update check", true},
	{"When enabled, the app asks GitHub once per launch whether a", false},
	{"newer release exists. Off by default; the choice is remembered.", false},
	{"Privacy", true},
	{"The request carries only the User-Agent hm2bls2/<version> and", false},
	{"an Accept header. GitHub necessarily sees your IP address.", false},
	{"No account, token, usage data, or file contents are sent.", false},
	{"Failures are silent: offline, DNS and server errors change", false},
	{"nothing and are never retried in the same launch.", false},
}

HELP_DEBUG := [?]Help_Line{
	{"Debug outputs", true},
	{"Generation report cards are debug outputs, not map settings.", false},
	{"When enabled, a successful Generate writes JSON and/or HTML", false},
	{"next to the save, derived from the exact emitted brick lines", false},
	{"(brick counts, colour slots, height histogram, biome coverage,", false},
	{"timings). Off by default; the choice is saved with presets.", false},
	{"CLI: --report, --report-html, --report-path PATH.", false},
}

// help_rect centres the modal, clamped to the window.
help_rect :: proc() -> Rect {
	sw := int(rl.GetScreenWidth())
	sh := int(rl.GetScreenHeight())
	w := min(sw - 80, 780)
	h := min(sh - 80, 620)
	if w < 420 {
		w = sw
	}
	if h < 320 {
		h = sh
	}
	if w < 320 {
		w = 320 // tiny window: keep the text column positive
	}
	if h < 260 {
		h = 260
	}
	return Rect{x = (sw - w) / 2, y = (sh - h) / 2, w = w, h = h}
}

HELP_NAV_W :: 156

// help_section_rect is the clickable row of section i.
help_section_rect :: proc(r: Rect, i: int) -> Rect {
	return Rect{x = r.x + 10, y = r.y + 52 + i * 28, w = HELP_NAV_W - 4, h = 24}
}

// help_close_rect is the bottom-right Close button.
help_close_rect :: proc(r: Rect) -> Rect {
	return Rect{x = r.x + r.w - 92, y = r.y + r.h - 36, w = 82, h = 26}
}

// help_body_rect is the text column (clipped + scrolled).
help_body_rect :: proc(r: Rect) -> Rect {
	return Rect{x = r.x + HELP_NAV_W + 12, y = r.y + 52, w = r.w - HELP_NAV_W - 34, h = r.h - 52 - 44}
}

// help_click resolves one click inside the modal: section buttons, Close,
// or an outside click (which closes the panel). Focus owned by the Debug
// text box is dropped whenever the section changes or the modal closes, so
// keys can never land in a box that is no longer on screen.
help_click :: proc(ui: ^UI, app: ^App) {
	r := help_rect()
	close_r := help_close_rect(r)
	drop_focus :: proc(ui: ^UI, app: ^App) {
		if app.ui_focus == ID_REPORT_PATH {
			ui.focus = 0
			app.ui_focus = 0
		}
	}
	if point_in(mouse_pos_help(), close_r) {
		app.help_open = false
		drop_focus(ui, app)
		return
	}
	for i in 0 ..< len(HELP_SECTIONS) {
		if point_in(mouse_pos_help(), help_section_rect(r, i)) {
			if app.help_sel != i {
				drop_focus(ui, app)
			}
			app.help_sel = i
			app.help_scroll = 0
			return
		}
	}
	if help_update_click(app, r) {
		return
	}
	if !point_in(mouse_pos_help(), r) {
		app.help_open = false
		drop_focus(ui, app)
	}
}

// --- Help > Debug controls -------------------------------------------------
// Report-card settings live here (not on the main panel): they are debug
// outputs. The same widget procs run in the interactive pass (real mouse
// edges + keyboard, so clicks/typing work) and in the draw pass (parked
// mouse + modal keyboard, so they render on top with the current state).
help_debug_json_rect :: proc(r: Rect) -> Rect {
	br := help_body_rect(r)
	return Rect{x = br.x, y = br.y + br.h - 98, w = br.w, h = 20}
}

help_debug_html_rect :: proc(r: Rect) -> Rect {
	br := help_body_rect(r)
	return Rect{x = br.x, y = br.y + br.h - 72, w = br.w, h = 20}
}

help_debug_path_label_rect :: proc(r: Rect) -> Rect {
	br := help_body_rect(r)
	return Rect{x = br.x, y = br.y + br.h - 44, w = br.w, h = 18}
}

help_debug_path_rect :: proc(r: Rect) -> Rect {
	br := help_body_rect(r)
	return Rect{x = br.x, y = br.y + br.h - 24, w = br.w, h = 24}
}

help_debug_controls :: proc(ui: ^UI, app: ^App, r: Rect) {
	checkbox(ui, help_debug_json_rect(r), "Report card (JSON next to save)", &app.report_json,
		tip = "Debug output: write a JSON generation report card next to the save (stats, timings).")
	checkbox(ui, help_debug_html_rect(r), "Report card (HTML)", &app.report_html,
		tip = "Debug output: write a viewable HTML generation report card next to the save.")
	lab := help_debug_path_label_rect(r)
	draw_label("Report path (blank = next to save)", lab.x, lab.y, col_text_dim)
	tip_rect(ui, lab, "Base path for report card files; blank derives it next to the save.")
	_ = text_box(ui, ID_REPORT_PATH, help_debug_path_rect(r), &app.report_path, &app.report_cursor,
		tip = "Base path for report card files; blank derives it next to the save.")
}

// mouse_pos_help caches the pointer for the two help passes (the input pass
// runs before widgets read ui.mouse_pos).
mouse_pos_help :: proc() -> rl.Vector2 {
	return _help_mouse
}

_help_mouse: rl.Vector2

// help_panel runs one of the two passes. interactive = the input pass at
// the top of the frame; otherwise the draw pass at the end (with the mouse
// parked off-screen by the caller, so nothing hovers).
help_panel :: proc(ui: ^UI, app: ^App, interactive: bool) {
	_help_mouse = ui.mouse_pos
	r := help_rect()
	if interactive {
		// Help controls are custom-drawn in the deferred draw pass, so their
		// tooltips are registered here while the real pointer is available.
		tip_rect(ui, help_close_rect(r), "Close the Help panel (F1 or Esc).")
		for i in 0 ..< len(HELP_SECTIONS) {
			tip_rect(ui, help_section_rect(r, i), HELP_SECTION_TIPS[i])
		}
		if app.help_sel == int(Help_Section.Update) {
			tip_rect(ui, help_update_toggle_rect(r),
				"Toggle the opt-in update check: asks GitHub once per launch and remembers the choice.")
			if app.upd_out.newer {
				tip_rect(ui, help_update_open_rect(r), "Open the release page in your browser.")
				tip_rect(ui, help_update_copy_rect(r), "Copy the release link to the clipboard.")
			}
		}
		if ui.mouse_clicked {
			help_click(ui, app)
		}
		// Debug controls own their clicks/keys in this pass. The draw pass
		// below re-runs the same widgets with parked mouse/modal keyboard so
		// they paint on top and track state; the tooltip registered here is
		// the one tip_end draws.
		if app.help_open && app.help_sel == int(Help_Section.Debug) {
			help_debug_controls(ui, app, r)
		}
		// wheel scrolls the body
		if w := rl.GetMouseWheelMove(); w != 0 && point_in(ui.mouse_pos, help_body_rect(r)) {
			app.help_scroll -= w * 40
			if app.help_scroll < 0 {
				app.help_scroll = 0
			}
		}
		return
	}

	// --- draw pass -------------------------------------------------------
	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()
	rl.DrawRectangle(0, 0, c.int(sw), c.int(sh), rl.Color{0, 0, 0, 175})
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)
	draw_label("Help", r.x + 12, r.y + 12, col_white)
	draw_label("F1 or Esc closes", r.x + 62, r.y + 12, col_text_dim)
	rl.DrawRectangle(c.int(r.x + 10), c.int(r.y + 40), c.int(r.w - 20), 1, col_border)

	// section list
	for i in 0 ..< len(HELP_SECTIONS) {
		sr := help_section_rect(r, i)
		sel := app.help_sel == i
		bg := col_accent if sel else col_field_bg
		fg := col_white if sel else col_text
		if point_in(_help_mouse, sr) && !sel {
			bg = col_accent_hover
			fg = col_white
		}
		draw_rect(sr, bg)
		draw_rect_outline(sr, col_border)
		draw_text_centred(sr, HELP_SECTIONS[i], fg)
	}

	// body text (wrapped, clipped, scrolled)
	br := help_body_rect(r)
	rl.BeginScissorMode(c.int(br.x), c.int(br.y), c.int(br.w), c.int(br.h))
	y := br.y - int(app.help_scroll)
	sec := clamp(app.help_sel, 0, len(HELP_SECTIONS) - 1)
	if sec == int(Help_Section.Status_Log) {
		y = help_draw_status(app, br, y)
	} else if sec == int(Help_Section.Update) {
		y = help_draw_update(app, br, y)
	} else if sec == int(Help_Section.Addons) {
		y = help_draw_addons(app, br, y)
	} else {
		lines := HELP_QUICK[:]
		switch Help_Section(sec) {
		case .Quick_Start:
			lines = HELP_QUICK[:]
		case .Tabs:
			lines = HELP_TABS[:]
		case .Shortcuts:
			lines = HELP_SHORTCUTS[:]
		case .Selection:
			lines = HELP_SELECTION[:]
		case .Addons:
			lines = HELP_ADDONS[:]
		case .Troubleshooting:
			lines = HELP_TROUBLE[:]
		case .Update:
			lines = HELP_QUICK[:]
		case .Debug:
			lines = HELP_DEBUG[:]
		case .Status_Log:
			lines = HELP_QUICK[:]
		}
		for line in lines {
			col := col_white if line.head else col_text
			help_wrapped(&y, br.x, br.w, line.text, col)
		}
	}
	rl.EndScissorMode()

	// Debug controls draw after the clipped text so the field's own scissor
	// restore cannot interfere with the body clip. This pass has parked
	// mouse/modal keyboard, so widgets only paint current state.
	if sec == int(Help_Section.Debug) {
		help_debug_controls(ui, app, r)
	}

	// close button
	cr := help_close_rect(r)
	hover := point_in(_help_mouse, cr)
	draw_rect(cr, col_accent_hover if hover else col_field_bg)
	draw_rect_outline(cr, col_border)
	draw_text_centred(cr, "Close (Esc)", col_text)
}

// help_draw_status renders the status history: newest first.
help_draw_status :: proc(app: ^App, br: Rect, y: int) -> int {
	yy := y
	help_wrapped(&yy, br.x, br.w, "Recent status messages (newest first). The footer keeps only the latest line; this log keeps the previous ones, so an error stays readable after the next action.", col_text_dim)
	yy += 10
	if app.status_hist_n == 0 {
		help_wrapped(&yy, br.x, br.w, "(nothing yet)", col_text_dim)
		return yy
	}
	for i in 0 ..< app.status_hist_n {
		msg := app.status_hist[i]
		if len(msg) == 0 {
			continue
		}
		tag := fmt.tprintf("%d.", i + 1)
		draw_label(tag, br.x, yy, col_text_dim)
		old := yy
		help_wrapped(&yy, br.x + 24, br.w - 24, msg, col_text if i > 0 else col_white)
		if yy == old {
			yy += 20
		}
	}
	return yy
}

// help_wrapped draws text word-wrapped to width at x, advancing y past
// every rendered line. Long words are hard-broken so nothing is lost.
help_wrapped :: proc(y: ^int, x, width: int, text: string, color: rl.Color) {
	rest := text
	if len(rest) == 0 {
		y^ += 20
		return
	}
	for len(rest) > 0 {
		if measure_slice(rest) <= width {
			draw_label(rest, x, y^, color)
			y^ += 20
			return
		}
		// longest fitting prefix
		n := 1
		for n < len(rest) && measure_slice(rest[:n + 1]) <= width {
			n += 1
		}
		// prefer a space break
		cut := n
		for cut > 0 && rest[cut] != ' ' {
			cut -= 1
		}
		if cut > 0 {
			n = cut
		}
		draw_label(strings.trim_space(rest[:n]), x, y^, color)
		y^ += 20
		rest = rest[n:]
		for len(rest) > 0 && rest[0] == ' ' {
			rest = rest[1:]
		}
	}
}
