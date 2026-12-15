package gui

import "core:c"
import "core:fmt"
import "core:math"
import rl "vendor:raylib"
import hm "../utils"

// ---------------------------------------------------------------------------
// Height curve editor (Height tab -> "Curve...", modal)
// ---------------------------------------------------------------------------
// Monotone levels remap over the height grid (utils/height_curve.odin):
// 3..7 draggable control points over input/output 0..1 (endpoints keep x
// fixed at 0/1; y stays non-decreasing). The modal follows the colorset
// editor's input/draw split: frame() captures this frame's mouse edges at
// the top (curve_modal_capture), swallows them for everything behind the
// modal, and runs curve_modal_panel at the END of the frame with those edges
// restored and ui.modal = false.
//
// Live preview: opening snapshots the current grid (rgba + paired h16) into
// App.curve_base_*; every drag/add/remove/reset re-derives the visible grid
// from that baseline through the working curve (never compounding), uploads
// the height texture and bumps paint_seq so the 2D pane + voxel worker
// follow. The modal also draws a compact live thumbnail + a histogram of
// the baseline input heights behind the curve. The colour grid is never
// touched.
//
// Apply commits as ONE undo step: the baseline is restored, paint_begin_stroke
// snapshots it (rgba + paired h16, like a brush stroke), then the curve is
// applied to the grid. paint_undo_op restores the exact pre-curve grid + h16.
// An identity curve (or off state) restores the baseline, bumps no undo step
// and leaves the output byte-identical. Cancel restores the baseline and the
// previous paint_seq/edited state.

CURVE_MODAL_W  :: 900
CURVE_MODAL_H  :: 620
CURVE_HEAD_H   :: 58
CURVE_FOOT_H   :: 48
CURVE_PANE_W   :: 250
CURVE_HANDLE_R :: f32(13.0)

// Frame mouse state captured for the modal pass (same contract as
// colorset_edit_capture).
_curve_mouse:    rl.Vector2
_curve_clicked:  bool
_curve_released: bool
_curve_down:     bool

curve_modal_capture :: proc(ui: ^UI) {
	_curve_mouse = ui.mouse_pos
	_curve_clicked = ui.mouse_clicked
	_curve_released = ui.mouse_released
	_curve_down = ui.mouse_down
	ui.mouse_clicked = false
	ui.mouse_released = false
	ui.mouse_down = false
}

curve_modal_rect :: proc() -> Rect {
	sw := int(rl.GetScreenWidth())
	sh := int(rl.GetScreenHeight())
	w := min(sw - 60, CURVE_MODAL_W)
	h := min(sh - 60, CURVE_MODAL_H)
	if w < 560 {
		w = sw
	}
	if h < 400 {
		h = sh
	}
	if w < 520 {
		w = 520
	}
	if h < 340 {
		h = 340
	}
	return Rect{x = (sw - w) / 2, y = (sh - h) / 2, w = w, h = h}
}

curve_graph_rect :: proc(r: Rect) -> Rect {
	return Rect {
		x = r.x + 14,
		y = r.y + CURVE_HEAD_H,
		w = r.w - 28 - CURVE_PANE_W - 14,
		h = r.h - CURVE_HEAD_H - CURVE_FOOT_H,
	}
}

curve_pane_rect :: proc(r: Rect) -> Rect {
	return Rect {
		x = r.x + r.w - 14 - CURVE_PANE_W,
		y = r.y + CURVE_HEAD_H,
		w = CURVE_PANE_W,
		h = r.h - CURVE_HEAD_H - CURVE_FOOT_H,
	}
}

// curve_plot_rect is the inner 0..1 plot square inside the graph box (room
// for axis labels left/bottom).
curve_plot_rect :: proc(g: Rect) -> Rect {
	return Rect{x = g.x + 34, y = g.y + 10, w = g.w - 48, h = g.h - 46}
}

curve_plot_to_screen :: proc(plot: Rect, x, y: f32) -> rl.Vector2 {
	return rl.Vector2 {
		f32(plot.x) + clamp(x, 0, 1) * f32(plot.w),
		f32(plot.y) + (1 - clamp(y, 0, 1)) * f32(plot.h),
	}
}

curve_screen_to_plot :: proc(plot: Rect, p: rl.Vector2) -> (x, y: f32) {
	if plot.w > 0 {
		x = clamp((p.x - f32(plot.x)) / f32(plot.w), 0, 1)
	}
	if plot.h > 0 {
		y = clamp(1 - (p.y - f32(plot.y)) / f32(plot.h), 0, 1)
	}
	return
}

curve_base_free :: proc(app: ^App) {
	if app.curve_base_rgba != nil {
		delete(app.curve_base_rgba)
		app.curve_base_rgba = nil
	}
	if app.curve_base_h16 != nil {
		delete(app.curve_base_h16)
		app.curve_base_h16 = nil
	}
	app.curve_base_has_h16 = false
}

curve_base_restore_grid :: proc(app: ^App) {
	if app.curve_base_rgba == nil || app.hm_img.rgba == nil {
		return
	}
	if len(app.curve_base_rgba) == len(app.hm_img.rgba) {
		copy(app.hm_img.rgba, app.curve_base_rgba)
	}
	if app.hm_img.h16 != nil && app.curve_base_h16 != nil && len(app.hm_img.h16) == len(app.curve_base_h16) {
		copy(app.hm_img.h16, app.curve_base_h16)
	}
}

// curve_hist_build measures the baseline height distribution (64 bins) for
// the graph backdrop. Uses h16 when present, else R.
curve_hist_build :: proc(app: ^App) {
	counts: [64]int
	n := app.hm_img.width * app.hm_img.height
	if n > 0 {
		if app.curve_base_has_h16 && app.curve_base_h16 != nil && len(app.curve_base_h16) == n {
			for hv in app.curve_base_h16 {
				b := int((u32(hv) * 64) / 65536)
				counts[clamp(b, 0, 63)] += 1
			}
		} else if app.curve_base_rgba != nil && len(app.curve_base_rgba) >= n * 4 {
			for i in 0 ..< n {
				v := app.curve_base_rgba[i * 4]
				counts[clamp(int(v) / 4, 0, 63)] += 1
			}
		}
	}
	mx := 0
	for c in counts {
		if c > mx {
			mx = c
		}
	}
	for i in 0 ..< 64 {
		app.curve_hist[i] = 0
		if mx > 0 {
			app.curve_hist[i] = f32(counts[i]) / f32(mx)
		}
	}
}

// curve_modal_open snapshots the grid and shows the modal.
curve_modal_open :: proc(app: ^App) {
	if app.gen_busy {
		app.status = "generation running (Cancel first)"
		app.status_ok = false
		return
	}
	if app.hm_img.rgba == nil {
		app.status = "no heightmap loaded - load a heightmap or make one first"
		app.status_ok = false
		return
	}
	app.preset_menu_open = false
	app.biome_menu_open = false
	app.ui_focus = 0
	app.curve_edit = hm.height_curve_normalized(app.height_curve)
	app.curve_sel = clamp(2, 0, app.curve_edit.count - 1)
	app.curve_drag = false
	app.curve_drag_idx = -1
	app.curve_last_click_t = -100
	app.curve_last_click_x = 0
	app.curve_last_click_y = 0
	curve_base_free(app)
	n := app.hm_img.width * app.hm_img.height
	if n > 0 && len(app.hm_img.rgba) >= n * 4 {
		app.curve_base_rgba = make([]u8, len(app.hm_img.rgba))
		copy(app.curve_base_rgba, app.hm_img.rgba)
		if app.hm_img.h16 != nil && len(app.hm_img.h16) == n {
			app.curve_base_h16 = make([]u16, len(app.hm_img.h16))
			copy(app.curve_base_h16, app.hm_img.h16)
			app.curve_base_has_h16 = true
		} else {
			app.curve_base_has_h16 = false
		}
		app.curve_base_seq = app.paint_seq
		app.curve_base_edited = app.edited
		curve_hist_build(app)
	}
	app.curve_open = true
	app.status = "height curve: drag points, Apply commits one undo step"
	app.status_ok = true
}

// curve_preview_update re-derives the visible grid from the baseline through
// the working curve (never compounding), reuploads and bumps paint_seq so the
// 2D/3D previews follow.
curve_preview_update :: proc(app: ^App) {
	if app.curve_base_rgba == nil || app.hm_img.rgba == nil {
		return
	}
	norm := hm.height_curve_normalized(app.curve_edit)
	app.curve_edit = norm
	curve_base_restore_grid(app)
	if !hm.height_curve_is_identity(norm) {
		hm.height_curve_apply_image(&app.hm_img, norm)
	}
	paint_reupload(app)
	app.paint_seq += 1
}

// curve_modal_commit commits the working curve as one undo step. Returns
// true when a non-identity curve was applied. Identity restores the exact
// baseline and pushes no undo step (no-op when off).
curve_modal_commit :: proc(app: ^App) -> bool {
	if !app.curve_open {
		return false
	}
	norm := hm.height_curve_normalized(app.curve_edit)
	if app.curve_base_rgba == nil || app.hm_img.rgba == nil {
		app.height_curve = norm
		app.curve_open = false
		app.curve_drag = false
		curve_base_free(app)
		return false
	}
	if hm.height_curve_is_identity(norm) {
		curve_base_restore_grid(app)
		paint_reupload(app)
		app.paint_seq = app.curve_base_seq
		app.edited = app.curve_base_edited
		app.height_curve = norm
		curve_base_free(app)
		app.curve_open = false
		app.curve_drag = false
		app.status = "height curve is identity - heights unchanged"
		app.status_ok = true
		return false
	}
	// Undo snapshot must be the pre-curve grid: restore it first, snapshot,
	// then apply the curve to the current grid.
	curve_base_restore_grid(app)
	paint_begin_stroke(app)
	applied := hm.height_curve_apply_image(&app.hm_img, norm)
	if applied {
		paint_reupload(app)
		app.paint_seq += 1
		app.edited = true
		history_record(app, "Height curve", {.Height})
		app.height_curve = norm
		app.status = "applied height curve (Ctrl+Z to undo)"
		app.status_ok = true
	} else {
		app.status = "height curve apply failed (grid unchanged)"
		app.status_ok = false
	}
	curve_base_free(app)
	app.curve_open = false
	app.curve_drag = false
	return applied
}

// curve_modal_cancel restores the exact pre-open grid + seq/edited state and
// closes the modal with no undo entry.
curve_modal_cancel :: proc(app: ^App) {
	if app.curve_base_rgba != nil && app.hm_img.rgba != nil {
		curve_base_restore_grid(app)
		paint_reupload(app)
		app.paint_seq = app.curve_base_seq
		app.edited = app.curve_base_edited
	}
	curve_base_free(app)
	app.curve_open = false
	app.curve_drag = false
	app.curve_drag_idx = -1
	app.status = "height curve cancelled"
	app.status_ok = true
}

// curve_modal_abort drops modal state without touching the grid (used when
// the heightmap is replaced or the app frees).
curve_modal_abort :: proc(app: ^App) {
	curve_base_free(app)
	app.curve_open = false
	app.curve_drag = false
	app.curve_drag_idx = -1
}

curve_edit_equal :: proc(a, b: hm.Height_Curve) -> bool {
	if a.count != b.count {
		return false
	}
	for i in 0 ..< a.count {
		if a.xs[i] != b.xs[i] || a.ys[i] != b.ys[i] {
			return false
		}
	}
	return true
}

curve_selected_readout :: proc(app: ^App) -> (sel, count: int, x, y: f32) {
	count = clamp(app.curve_edit.count, hm.HEIGHT_CURVE_MIN_POINTS, hm.HEIGHT_CURVE_MAX_POINTS)
	sel = clamp(app.curve_sel, 0, count - 1)
	x = app.curve_edit.xs[sel]
	y = app.curve_edit.ys[sel]
	return
}

// curve_graph_input handles click/drag/double-click on the plot. Returns
// true when the working curve changed.
curve_graph_input :: proc(app: ^App, plot: Rect, ui: ^UI) -> bool {
	changed := false
	count := app.curve_edit.count
	in_graph := point_in(ui.mouse_pos, Rect {
		x = plot.x - 8,
		y = plot.y - 8,
		w = plot.w + 16,
		h = plot.h + 16,
	})
	if ui.mouse_clicked && in_graph {
		best := -1
		best_d2 := CURVE_HANDLE_R * CURVE_HANDLE_R
		for i in 0 ..< count {
			sp := curve_plot_to_screen(plot, app.curve_edit.xs[i], app.curve_edit.ys[i])
			dx := ui.mouse_pos.x - sp.x
			dy := ui.mouse_pos.y - sp.y
			d2 := dx * dx + dy * dy
			if best < 0 || d2 < best_d2 {
				best = i
				best_d2 = d2
			}
		}
		if best >= 0 && best_d2 <= CURVE_HANDLE_R * CURVE_HANDLE_R {
			app.curve_sel = best
			app.curve_drag = true
			app.curve_drag_idx = best
			app.curve_last_click_t = -100
		} else if point_in(ui.mouse_pos, plot) {
			tnow := rl.GetTime()
			dxp := ui.mouse_pos.x - app.curve_last_click_x
			dyp := ui.mouse_pos.y - app.curve_last_click_y
			if tnow - app.curve_last_click_t <= 0.35 && math.abs(dxp) <= 6 && math.abs(dyp) <= 6 {
				nx, _ := curve_screen_to_plot(plot, ui.mouse_pos)
				nc, ok := hm.height_curve_add_point(app.curve_edit, nx)
				if ok {
					app.curve_edit = nc
					// select the inserted point (closest x to nx)
					best_i := 1
					best_d := f32(9)
					for i in 1 ..< nc.count - 1 {
						d := math.abs(nc.xs[i] - nx)
						if d < best_d {
							best_d = d
							best_i = i
						}
					}
					app.curve_sel = best_i
					changed = true
					app.status = "added control point"
					app.status_ok = true
				} else {
					app.status = "cannot add point here (min gap or 7 point max)"
					app.status_ok = false
				}
				app.curve_last_click_t = -100
			} else {
				app.curve_last_click_t = tnow
				app.curve_last_click_x = ui.mouse_pos.x
				app.curve_last_click_y = ui.mouse_pos.y
			}
		}
	}
	if app.curve_drag && ui.mouse_down {
		idx := app.curve_drag_idx
		if idx >= 0 && idx < app.curve_edit.count {
			nx, ny := curve_screen_to_plot(plot, ui.mouse_pos)
			old := app.curve_edit
			nc := hm.height_curve_set_point(app.curve_edit, idx, nx, ny)
			if !curve_edit_equal(old, nc) {
				app.curve_edit = nc
				changed = true
			}
			app.curve_sel = idx
		}
	} else if !ui.mouse_down {
		app.curve_drag = false
	}
	return changed
}

curve_add_widest_point :: proc(app: ^App) -> bool {
	count := app.curve_edit.count
	best_i := 0
	best_gap := f32(-1)
	for i in 0 ..< count - 1 {
		g := app.curve_edit.xs[i + 1] - app.curve_edit.xs[i]
		if g > best_gap {
			best_gap = g
			best_i = i
		}
	}
	x := (app.curve_edit.xs[best_i] + app.curve_edit.xs[best_i + 1]) * 0.5
	nc, ok := hm.height_curve_add_point(app.curve_edit, x)
	if !ok {
		app.status = "cannot add point (7 point max or too close)"
		app.status_ok = false
		return false
	}
	app.curve_edit = nc
	app.curve_sel = clamp(best_i + 1, 1, nc.count - 2)
	app.status = "added control point"
	app.status_ok = true
	return true
}

curve_remove_selected_point :: proc(app: ^App) -> bool {
	sel := clamp(app.curve_sel, 0, app.curve_edit.count - 1)
	nc, ok := hm.height_curve_remove_point(app.curve_edit, sel)
	if !ok {
		app.status = "cannot remove point (endpoints and 3 point minimum are protected)"
		app.status_ok = false
		return false
	}
	app.curve_edit = nc
	app.curve_sel = clamp(sel - 1, 0, nc.count - 1)
	app.status = "removed control point"
	app.status_ok = true
	return true
}

curve_draw_graph :: proc(app: ^App, g: Rect, plot: Rect) {
	draw_rect_outline(g, col_border)
	draw_rect(plot, col_bg)

	// histogram of baseline input heights (behind curve, subtle)
	for i in 0 ..< 64 {
		hgt := int(app.curve_hist[i] * f32(plot.h) * 0.55)
		if hgt <= 0 {
			continue
		}
		x0 := plot.x + (i * plot.w) / 64
		x1 := plot.x + ((i + 1) * plot.w) / 64
		w := max(1, x1 - x0 - 1)
		rl.DrawRectangle(c.int(x0), c.int(plot.y + plot.h - hgt), c.int(w), c.int(hgt), rl.Color{42, 60, 88, 255})
	}

	// quarter grid + labels
	for i in 0 ..= 4 {
		t := f32(i) / 4.0
		x := plot.x + int(math.round(f64(t * f32(plot.w))))
		y := plot.y + plot.h - int(math.round(f64(t * f32(plot.h))))
		rl.DrawLine(c.int(x), c.int(plot.y), c.int(x), c.int(plot.y + plot.h), rl.Color{42, 45, 52, 255})
		rl.DrawLine(c.int(plot.x), c.int(y), c.int(plot.x + plot.w), c.int(y), rl.Color{42, 45, 52, 255})
		draw_label(fmt.tprintf("%.2f", t), x - 12, plot.y + plot.h + 8, col_text_dim)
	}
	draw_label("1.0", plot.x - 30, plot.y - 2, col_text_dim)
	draw_label("0.0", plot.x - 30, plot.y + plot.h - 14, col_text_dim)
	draw_label_fit("input height (R / h16)  ->  output height", plot.x, plot.y + plot.h + 26, plot.w, col_text_dim)

	// identity diagonal reference
	a := curve_plot_to_screen(plot, 0, 0)
	b := curve_plot_to_screen(plot, 1, 1)
	rl.DrawLineEx(a, b, 1.0, rl.Color{82, 86, 96, 255})

	// monotone curve sampled densely
	steps := 180
	prev := curve_plot_to_screen(plot, 0, hm.height_curve_map_f32(app.curve_edit, 0))
	for k in 1 ..= steps {
		x := f32(k) / f32(steps)
		y := hm.height_curve_map_f32(app.curve_edit, x)
		p := curve_plot_to_screen(plot, x, y)
		rl.DrawLineEx(prev, p, 2.5, col_focus_ring)
		prev = p
	}

	// control point handles
	sel, count, _, _ := curve_selected_readout(app)
	for i in 0 ..< count {
		p := curve_plot_to_screen(plot, app.curve_edit.xs[i], app.curve_edit.ys[i])
		is_sel := i == sel
		rad := f32(7) if is_sel else f32(5)
		rl.DrawCircleV(p, rad + 2, col_panel)
		rl.DrawCircleV(p, rad, col_focus_ring if is_sel else col_white)
		if is_sel {
			rl.DrawCircleLinesV(p, rad + 4, col_accent)
		}
	}
}

curve_draw_pane :: proc(ui: ^UI, app: ^App, pn: Rect) -> bool {
	changed := false
	sel, count, sx, sy := curve_selected_readout(app)
	draw_label(fmt.tprintf("Control point %d / %d", sel + 1, count), pn.x, pn.y, col_white)
	draw_label(fmt.tprintf("in  %.3f", sx), pn.x, pn.y + 22, col_text)
	draw_label(fmt.tprintf("out %.3f", sy), pn.x, pn.y + 42, col_text)
	endpoint := sel == 0 || sel == count - 1
	draw_label("x fixed at edge" if endpoint else "drag x/y on graph", pn.x, pn.y + 62, col_text_dim)

	by := pn.y + 88
	bw := (pn.w - 6) / 2
	if button(ui, Rect{x = pn.x, y = by, w = bw, h = 24}, "+ Point", col_field_bg, col_text,
		tip = "Add a control point in the widest gap (double-clicking the graph also adds one).") {
		if curve_add_widest_point(app) {
			changed = true
		}
	}
	if button(ui, Rect{x = pn.x + bw + 6, y = by, w = bw, h = 24}, "- Point", col_field_bg, col_text,
		tip = "Remove the selected control point (Del/Backspace).") {
		if curve_remove_selected_point(app) {
			changed = true
		}
	}
	draw_label_fit("dbl-click: add point", pn.x, by + 32, pn.w, col_text_dim)
	draw_label_fit("Del/Backspace: remove point", pn.x, by + 50, pn.w, col_text_dim)
	draw_label_fit("L/R select, U/D nudge y", pn.x, by + 68, pn.w, col_text_dim)

	sep_y := by + 96
	draw_rect(Rect{x = pn.x, y = sep_y, w = pn.w, h = 1}, col_border)

	py := sep_y + 10
	active := !hm.height_curve_is_identity(app.curve_edit)
	draw_label_fit("Live preview (unapplied)" if active else "Preview: identity (no-op)", pn.x, py, pn.w, col_warn if active else col_text_dim)
	py += 22
	box_h := 150
	if pn.y + pn.h - py < box_h + 70 {
		box_h = max(80, pn.y + pn.h - py - 70)
	}
	pbox := Rect{x = pn.x, y = py, w = pn.w, h = box_h}
	draw_rect(pbox, col_bg)
	draw_rect_outline(pbox, col_border)
	if app.hm_img.rgba != nil && app.hm_tex.id != 0 {
		scale := math.min(
			f32(pbox.w - 4) / f32(max(1, app.hm_img.width)),
			f32(pbox.h - 4) / f32(max(1, app.hm_img.height)),
		)
		dw := f32(app.hm_img.width) * scale
		dh := f32(app.hm_img.height) * scale
		ox := f32(pbox.x) + (f32(pbox.w) - dw) * 0.5
		oy := f32(pbox.y) + (f32(pbox.h) - dh) * 0.5
		rl.DrawTextureEx(app.hm_tex, rl.Vector2{ox, oy}, 0, scale, col_white)
	}
	py += box_h + 10
	draw_label_fit(fmt.tprintf("grid %dx%d  %s", app.hm_img.width, app.hm_img.height, "h16" if app.curve_base_has_h16 else "8-bit"), pn.x, py, pn.w, col_text_dim)
	py += 18
	draw_label_fit(fmt.tprintf("points %d..%d  curve %s", hm.HEIGHT_CURVE_MIN_POINTS, hm.HEIGHT_CURVE_MAX_POINTS, "active" if active else "identity"), pn.x, py, pn.w, col_text_dim)
	py += 18
	draw_label_fit("monotone levels remap 0..1", pn.x, py, pn.w, col_text_dim)
	py += 18
	draw_label_fit("Enter apply / Esc cancel", pn.x, py, pn.w, col_text_dim)
	return changed
}

curve_modal_keys :: proc(app: ^App) -> bool {
	// Returns false when the modal was closed (commit), so the panel stops.
	sel, count, _, _ := curve_selected_readout(app)
	if rl.IsKeyPressed(rl.KeyboardKey.LEFT) {
		app.curve_sel = clamp(sel - 1, 0, count - 1)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.RIGHT) {
		app.curve_sel = clamp(sel + 1, 0, count - 1)
	}
	sel, _, _, _ = curve_selected_readout(app)
	if rl.IsKeyPressed(rl.KeyboardKey.UP) || rl.IsKeyPressed(rl.KeyboardKey.DOWN) {
		dir: f32 = 1 if rl.IsKeyPressed(rl.KeyboardKey.UP) else -1
		shift := rl.IsKeyDown(rl.KeyboardKey.LEFT_SHIFT) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_SHIFT)
		step: f32 = 0.05 if shift else 0.01
		old := app.curve_edit
		nc := hm.height_curve_set_point(app.curve_edit, sel, app.curve_edit.xs[sel], app.curve_edit.ys[sel] + dir * step)
		if !curve_edit_equal(old, nc) {
			app.curve_edit = nc
			curve_preview_update(app)
		}
	}
	if rl.IsKeyPressed(rl.KeyboardKey.DELETE) || rl.IsKeyPressed(rl.KeyboardKey.BACKSPACE) {
		if curve_remove_selected_point(app) {
			curve_preview_update(app)
		}
	}
	if rl.IsKeyPressed(rl.KeyboardKey.ENTER) || rl.IsKeyPressed(rl.KeyboardKey.KP_ENTER) {
		curve_modal_commit(app)
		return false
	}
	return true
}

// curve_modal_panel is the modal's single input+draw pass, run last in the
// frame with captured mouse edges and ui.modal = false.
curve_modal_panel :: proc(ui: ^UI, app: ^App) {
	r := curve_modal_rect()
	if ui.mouse_clicked && !point_in(ui.mouse_pos, r) {
		curve_modal_cancel(app)
		ui.focus = 0
		app.ui_focus = 0
		num_cancel_session()
		return
	}
	if ui.focus == 0 {
		if !curve_modal_keys(app) {
			ui.focus = 0
			app.ui_focus = 0
			num_cancel_session()
			return
		}
	}

	// dim backdrop + panel
	sw := rl.GetScreenWidth()
	sh := rl.GetScreenHeight()
	rl.DrawRectangle(0, 0, c.int(sw), c.int(sh), rl.Color{0, 0, 0, 175})
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)

	// header
	draw_label("Height curve", r.x + 14, r.y + 12, col_white)
	active := !hm.height_curve_is_identity(app.curve_edit)
	caption := "monotone 0..1 remap - drag points; double-click adds; Apply commits one undo step; Esc cancels"
	draw_label_fit(caption, r.x + 14, r.y + 32, r.w - 28, col_text_dim)
	draw_rect(Rect{x = r.x + 14, y = r.y + CURVE_HEAD_H - 8, w = r.w - 28, h = 1}, col_border)

	g := curve_graph_rect(r)
	plot := curve_plot_rect(g)
	pn := curve_pane_rect(r)

	changed := curve_graph_input(app, plot, ui)
	if changed {
		curve_preview_update(app)
	}
	tip_rect(ui, Rect{x = plot.x - 8, y = plot.y - 8, w = plot.w + 16, h = plot.h + 16},
		"Height curve graph: drag points; double-click adds; Left/Right selects, Up/Down nudges, Del removes.")
	curve_draw_graph(app, g, plot)
	if curve_draw_pane(ui, app, pn) {
		curve_preview_update(app)
	}

	// footer: status + Reset / Cancel / Apply
	fy := r.y + r.h - CURVE_FOOT_H
	draw_rect(Rect{x = r.x + 14, y = fy, w = r.w - 28, h = 1}, col_border)
	draw_label_fit(app.status, r.x + 14, fy + 16, r.w - 306, col_ok if app.status_ok else col_warn)

	apply_r := Rect{x = r.x + r.w - 14 - 92, y = fy + 10, w = 92, h = 26}
	reset_r := Rect{x = apply_r.x - 8 - 76, y = fy + 10, w = 76, h = 26}
	cancel_r := Rect{x = reset_r.x - 8 - 92, y = fy + 10, w = 92, h = 26}

	if button(ui, reset_r, "Reset", col_field_bg, col_text,
		tip = "Reset the working curve to identity (not applied until Apply).") {
		app.curve_edit = hm.height_curve_default()
		app.curve_sel = 2
		app.curve_drag = false
		curve_preview_update(app)
		app.status = "curve reset to identity (not applied)"
		app.status_ok = true
	}
	if button(ui, cancel_r, "Cancel", col_field_bg, col_text,
		tip = "Cancel and restore the pre-open height grid (Esc).") {
		curve_modal_cancel(app)
		ui.focus = 0
		app.ui_focus = 0
		num_cancel_session()
		return
	}
	if button(ui, apply_r, "Apply", col_go if active else col_field_bg, col_white if active else col_text_dim, col_go_hover if active else col_accent_hover,
		tip = "Apply the curve to the heightmap as one undo step (Enter).") {
		curve_modal_commit(app)
		ui.focus = 0
		app.ui_focus = 0
		num_cancel_session()
		return
	}
}
