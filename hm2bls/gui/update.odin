package gui

import "core:c"
import "core:fmt"
import "core:strings"
import "core:thread"
import rl "vendor:raylib"
import hm "../utils"

// ---------------------------------------------------------------------------
// Opt-in update check (first-boot consent, one background request, notice)
// ---------------------------------------------------------------------------
//
// Policy decisions (also in heightmap2bls/UPDATE_CHECK.md):
// - Unasked is the shipped state and is re-shown only when a config file has
//   no update_check field (fresh install, upgrade, factory Reset).
// - Dismissing the consent modal (Esc / outside click) is "No thanks": the
//   app stays off and never nags again. Enable it later in Help > Update.
// - Reset returns the setting to Unasked, so the prompt appears on the next
//   launch (factory semantics).
// - Enabled launches exactly one request per process, on a worker thread.
//   Unasked/Disabled never call the fetcher at all (unit-tested).
// - Any failure is silent: no status line, no modal, no retry.

UPDATE_PROMPT_W :: 620
UPDATE_PROMPT_H :: 300

Update_Job :: struct {
	mode:    hm.Update_Mode,
	current: string, // heap clone of app_version()
	out:     hm.Update_Outcome,
}

update_worker :: proc(data: rawptr) {
	job := cast(^Update_Job)data
	job.out = hm.update_check(job.mode, job.current)
}

// update_launch starts the single check this session is allowed. Called at
// startup when Enabled, or when the user enables it from the consent modal.
update_launch :: proc(app: ^App) {
	if !hm.update_should_start(app.update_mode, app.upd_started) || app.upd_busy {
		return
	}
	app.upd_started = true
	job := new(Update_Job)
	job.mode = app.update_mode
	job.current = strings.clone(hm.app_version())
	app.upd_job = job
	app.upd_busy = true
	app.upd_thread = thread.create_and_start_with_data(job, update_worker)
}

// update_poll collects a finished worker on the main thread.
update_poll :: proc(app: ^App) {
	if !app.upd_busy || !thread.is_done(app.upd_thread) {
		return
	}
	update_finish(app)
}

update_finish :: proc(app: ^App) {
	thread.join(app.upd_thread)
	thread.destroy(app.upd_thread)
	app.upd_thread = nil
	app.upd_busy = false
	if app.upd_job == nil {
		return
	}
	job := app.upd_job
	app.upd_job = nil
	defer {
		delete(job.current)
		free(job)
	}

	// Switching off mid-flight discards the response (no notice), keeping
	// "off" truly quiet.
	if app.update_mode != .Enabled {
		hm.update_outcome_destroy(&job.out)
		return
	}
	hm.update_outcome_destroy(&app.upd_out)
	app.upd_out = job.out
	job.out = {}
	app.upd_dismissed = false
	if app.upd_out.newer {
		app.status = strings.clone(fmt.tprintf(
			"update %s available - see Help > Update",
			app.upd_out.version), context.allocator)
		app.status_ok = true
	}
}

// update_free joins and frees on exit (same contract as the other workers).
update_free :: proc(app: ^App) {
	if app.upd_busy {
		for !thread.is_done(app.upd_thread) {}
		update_finish(app)
	}
	if app.upd_job != nil {
		delete(app.upd_job.current)
		hm.update_outcome_destroy(&app.upd_job.out)
		free(app.upd_job)
		app.upd_job = nil
	}
	hm.update_outcome_destroy(&app.upd_out)
}

// update_set_mode persists a new choice and launches a check when enabling.
update_set_mode :: proc(app: ^App, mode: hm.Update_Mode) {
	app.update_mode = mode
	app.update_open = false
	preset_save_last(app) // the answer survives restarts (last-session JSON)
	if mode == .Enabled {
		app.status = "update check on - checking GitHub once this launch"
		app.status_ok = true
		update_launch(app)
	} else if mode == .Disabled {
		app.status = "update check off - change it any time in Help > Update"
		app.status_ok = true
	}
}

// --- first-boot consent modal ---------------------------------------------

update_prompt_rect :: proc() -> Rect {
	sw := int(rl.GetScreenWidth())
	sh := int(rl.GetScreenHeight())
	w := min(sw - 80, UPDATE_PROMPT_W)
	h := min(sh - 80, UPDATE_PROMPT_H)
	if w < 420 {
		w = max(sw, 320)
	}
	if h < 240 {
		h = max(sh, 240)
	}
	return Rect{x = (sw - w) / 2, y = (sh - h) / 2, w = w, h = h}
}

update_prompt_yes_rect :: proc(r: Rect) -> Rect {
	return Rect{x = r.x + r.w - 120, y = r.y + r.h - 44, w = 108, h = 30}
}

update_prompt_no_rect :: proc(r: Rect) -> Rect {
	return Rect{x = r.x + r.w - 120 - 116, y = r.y + r.h - 44, w = 108, h = 30}
}

// update_prompt_panel uses the Help modal contract: interactive pass at the
// top of the frame (swallows mouse edges), draw pass at the very end.
update_prompt_panel :: proc(ui: ^UI, app: ^App, interactive: bool) {
	r := update_prompt_rect()
	_update_mouse = ui.mouse_pos
	if interactive {
		yes := update_prompt_yes_rect(r)
		no := update_prompt_no_rect(r)
		tip_rect(ui, yes, "Enable the update check: ask GitHub once per launch whether a newer release exists (remembered).")
		tip_rect(ui, no, "Keep the update check off; you can turn it on later in Help > Update.")
		if ui.mouse_released && point_in(ui.mouse_pos, yes) {
			update_set_mode(app, .Enabled)
			return
		}
		if ui.mouse_released && point_in(ui.mouse_pos, no) {
			update_set_mode(app, .Disabled)
			return
		}
		// Esc or an outside click counts as "No thanks": the safe default is
		// off, and the prompt must never become a recurring nag.
		if rl.IsKeyPressed(rl.KeyboardKey.ESCAPE) ||
			(ui.mouse_clicked && !point_in(ui.mouse_pos, r)) {
			update_set_mode(app, .Disabled)
		}
		return
	}

	rl.DrawRectangle(0, 0, c.int(rl.GetScreenWidth()), c.int(rl.GetScreenHeight()), rl.Color{0, 0, 0, 175})
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)
	draw_label("Check for updates?", r.x + 16, r.y + 14, col_white)
	draw_label("First launch only - your choice is remembered", r.x + 16, r.y + 34, col_text_dim)
	rl.DrawRectangle(c.int(r.x + 12), c.int(r.y + 56), c.int(r.w - 24), 1, col_border)

	y := r.y + 72
	help_wrapped(&y, r.x + 16, r.w - 32,
		"Allow heightmap2bls to ask GitHub once per launch whether a newer release exists?", col_text)
	y += 8
	help_wrapped(&y, r.x + 16, r.w - 32,
		fmt.tprintf("Nothing is sent except the request itself: GitHub sees your IP address and the User-Agent \"%s\". No account, token, usage data, or file contents are involved. This is off by default and can be changed later in Help > Update.", hm.update_user_agent(hm.app_version())), col_text_dim)

	yes := update_prompt_yes_rect(r)
	no := update_prompt_no_rect(r)
	hb := point_in(_update_mouse, yes)
	nb := point_in(_update_mouse, no)
	draw_rect(no, col_accent_hover if nb else col_field_bg)
	draw_rect_outline(no, col_border)
	draw_text_centred(no, "No thanks", col_text)
	draw_rect(yes, col_go_hover if hb else col_go)
	draw_rect_outline(yes, col_border)
	draw_text_centred(yes, "Enable", col_white)
	draw_label("Esc = No thanks", r.x + 16, r.y + r.h - 36, col_text_dim)
}

_update_mouse: rl.Vector2

// --- non-intrusive result banner ------------------------------------------

// update_banner draws a small strip over the bottom-right of the preview
// when a newer release was found. It never steals focus or interrupts a
// generation; Open/Copy are the only actions and X dismisses it for the
// session. The Help > Update section keeps the full text + URL.
update_banner :: proc(ui: ^UI, app: ^App, area: Rect) {
	if !app.upd_out.newer || app.upd_dismissed || len(app.upd_out.version) == 0 {
		return
	}
	w := min(area.w - 16, 430)
	if w < 280 || area.h < 60 {
		return
	}
	r := Rect{x = area.x + area.w - w - 8, y = area.y + area.h - 36, w = w, h = 28}
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)
	text := fmt.tprintf("Update %s available", app.upd_out.version)
	draw_label_fit(text, r.x + 8, r.y + 6, r.w - 150, col_ok)
	open_r := Rect{x = r.x + r.w - 128, y = r.y + 3, w = 58, h = 22}
	copy_r := Rect{x = r.x + r.w - 66, y = r.y + 3, w = 34, h = 22}
	x_r := Rect{x = r.x + r.w - 28, y = r.y + 3, w = 22, h = 22}
	if point_in(ui.mouse_pos, open_r) {
		if button(ui, open_r, "Open", col_accent, col_white) {
			rl.OpenURL(strings.clone_to_cstring(app.upd_out.url, context.temp_allocator))
		}
	} else {
		_ = button(ui, open_r, "Open", col_field_bg, col_text)
	}
	if point_in(ui.mouse_pos, copy_r) {
		if button(ui, copy_r, "Copy", col_accent, col_white) {
			rl.SetClipboardText(strings.clone_to_cstring(app.upd_out.url, context.temp_allocator))
		}
	} else {
		_ = button(ui, copy_r, "Copy", col_field_bg, col_text)
	}
	if button(ui, x_r, "x", col_field_bg, col_text) {
		app.upd_dismissed = true
	}
	tip_rect(ui, open_r, "Open the release page in your browser.")
	tip_rect(ui, copy_r, "Copy the release link to the clipboard.")
	tip_rect(ui, x_r, "Dismiss the update notice for this session.")
}

// --- Help > Update section -------------------------------------------------

help_update_toggle_rect :: proc(r: Rect) -> Rect {
	br := help_body_rect(r)
	return Rect{x = br.x, y = br.y + br.h - 32, w = 220, h = 26}
}

help_update_open_rect :: proc(r: Rect) -> Rect {
	br := help_body_rect(r)
	return Rect{x = br.x + 228, y = br.y + br.h - 32, w = 104, h = 26}
}

help_update_copy_rect :: proc(r: Rect) -> Rect {
	br := help_body_rect(r)
	return Rect{x = br.x + 340, y = br.y + br.h - 32, w = 100, h = 26}
}

help_update_click :: proc(app: ^App, r: Rect) -> bool {
	if app.help_sel != int(Help_Section.Update) {
		return false
	}
	if point_in(_help_mouse, help_update_toggle_rect(r)) {
		update_set_mode(app, .Disabled if app.update_mode == .Enabled else .Enabled)
		return true
	}
	if app.upd_out.newer {
		if point_in(_help_mouse, help_update_open_rect(r)) {
			rl.OpenURL(strings.clone_to_cstring(app.upd_out.url, context.temp_allocator))
			return true
		}
		if point_in(_help_mouse, help_update_copy_rect(r)) {
			rl.SetClipboardText(strings.clone_to_cstring(app.upd_out.url, context.temp_allocator))
			app.status = "release link copied"
			app.status_ok = true
			return true
		}
	}
	return false
}

help_draw_update :: proc(app: ^App, br: Rect, y: int) -> int {
	yy := y
	for line in HELP_UPDATE {
		col := col_white if line.head else col_text
		help_wrapped(&yy, br.x, br.w, line.text, col)
	}
	yy += 8
	mode := "Ask again on next launch" if app.update_mode == .Unasked else "On" if app.update_mode == .Enabled else "Off"
	help_wrapped(&yy, br.x, br.w, fmt.tprintf("Current setting: %s", mode), col_text)

	if app.upd_busy {
		help_wrapped(&yy, br.x, br.w, "Checking GitHub now...", col_text_dim)
	} else if app.update_mode == .Enabled && app.upd_out.attempted {
		if !app.upd_out.reachable {
			help_wrapped(&yy, br.x, br.w, "Last check: no response (failures stay silent).", col_text_dim)
		} else if app.upd_out.newer {
			help_wrapped(&yy, br.x, br.w, fmt.tprintf(
				"Update available: %s (this build: %s).", app.upd_out.version, hm.app_version()), col_ok)
			help_wrapped(&yy, br.x, br.w, app.upd_out.url, col_text_dim)
		} else {
			help_wrapped(&yy, br.x, br.w, fmt.tprintf("Up to date (this build: %s).", hm.app_version()), col_text_dim)
		}
	}

	r := help_rect()
	tr := help_update_toggle_rect(r)
	label := "Turn update check on" if app.update_mode != .Enabled else "Turn update check off"
	hover := point_in(_help_mouse, tr)
	draw_rect(tr, col_accent_hover if hover else col_field_bg)
	draw_rect_outline(tr, col_border)
	draw_text_centred(tr, label, col_text)
	if app.upd_out.newer {
		or := help_update_open_rect(r)
		cr := help_update_copy_rect(r)
		draw_rect(or, col_accent_hover if point_in(_help_mouse, or) else col_field_bg)
		draw_rect_outline(or, col_border)
		draw_text_centred(or, "Open page", col_text)
		draw_rect(cr, col_accent_hover if point_in(_help_mouse, cr) else col_field_bg)
		draw_rect_outline(cr, col_border)
		draw_text_centred(cr, "Copy link", col_text)
	}
	return yy
}
