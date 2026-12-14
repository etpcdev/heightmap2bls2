package gui

import "core:fmt"
import "core:strings"

// Colour-layer selection ops (Sel_Target.Colour via the select.odin
// wrappers, so File colormap vs generated Biome layer just works).
//
// Colour follows app.colour_source: sel_grid_ptr resolves .File -> cm_img
// and .Biome -> bm_img; sel_push_undo snapshots cm_undo (multi-level) or
// the single-level bm_backup; sel_reupload_rect / sel_bump_seq route the
// same way. All procs below refuse while app.bm_busy when the source is
// .Biome (single-level backup must not be clobbered by a doomed op).
//
// Mirrors the height-layer API (sel_height.odin): drag trio, capture
// (copy/cut), stamp, cancel, delete, nudge.

// sel_colour_history_layer/noun name the active colour target for timeline
// labels and snapshot accounting (File grid vs generated Biome layer).
sel_colour_history_layer :: proc(app: ^App) -> History_Layer {
	return .Biome if app.colour_source == .Biome else .Colour
}

sel_colour_history_noun :: proc(app: ^App) -> string {
	return "biome" if app.colour_source == .Biome else "colour"
}

// sel_c_refuse_busy reports whether the op must be refused because the
// biome worker is running on the active Biome source.
sel_c_refuse_busy :: proc(app: ^App) -> bool {
	if app.colour_source == .Biome && app.bm_busy {
		app.status = "biome paint running (Cancel first)"
		app.status_ok = false
		return true
	}
	return false
}

// sel_c_report sets the WxH status for the current mask (finish path).
sel_c_report :: proc(app: ^App) {
	s := &app.sel_c
	found, x0, y0, x1, y1 := sel_mask_bbox(s)
	if !found {
		app.status = "colour selection empty"
		app.status_ok = false
		return
	}
	app.status = strings.clone(fmt.tprintf("colour selection %dx%d", x1 - x0 + 1, y1 - y0 + 1))
	app.status_ok = true
}

// sel_c_drag_begin starts a colour drag select on the active source grid.
sel_c_drag_begin :: proc(app: ^App, x, y: int) {
	if sel_c_refuse_busy(app) {
		return
	}
	grid := sel_grid_ptr(app, .Colour)
	if grid == nil || grid.rgba == nil {
		app.status = "no colour grid — load a colormap or run Auto-biome"
		app.status_ok = false
		return
	}
	sel_drag_begin(&app.sel_c, grid.width, grid.height, x, y)
}

// sel_c_drag_update extends the live colour drag (no status: per-motion).
sel_c_drag_update :: proc(app: ^App, x, y: int) {
	if sel_c_refuse_busy(app) {
		return
	}
	grid := sel_grid_ptr(app, .Colour)
	if grid == nil || grid.rgba == nil {
		return
	}
	sel_drag_update(&app.sel_c, x, y)
}

// sel_c_drag_finish rasterizes the drag into the mask, then reports WxH.
sel_c_drag_finish :: proc(app: ^App) {
	if sel_c_refuse_busy(app) {
		return
	}
	grid := sel_grid_ptr(app, .Colour)
	if grid == nil || grid.rgba == nil {
		app.status = "no colour grid — load a colormap or run Auto-biome"
		app.status_ok = false
		return
	}
	sel_drag_finish(&app.sel_c)
	sel_c_report(app)
}

// sel_c_capture bakes the mask into the float buffer, EXPANDED by the
// feather radius on each side (clamped) so Feather softens outward:
// float_px holds exact source bytes (zero where unmasked), float_m the
// mask over the expanded region, float_w the separable-blur weights.
// cut clears the hole to black (undo + black-fill + reupload + seq
// bump); copy leaves the grid alone. Re-capture replaces the float.
sel_c_capture :: proc(app: ^App, cut: bool) -> bool {
	if sel_c_refuse_busy(app) {
		return false
	}
	grid := sel_grid_ptr(app, .Colour)
	if grid == nil || grid.rgba == nil {
		app.status = "no colour grid — load a colormap or run Auto-biome"
		app.status_ok = false
		return false
	}
	s := &app.sel_c
	if !s.active || s.mask == nil {
		app.status = "no colour selection"
		app.status_ok = false
		return false
	}
	w := grid.width
	h := grid.height
	if s.img_w != w || s.img_h != h || len(s.mask) != w * h {
		app.status = "colour selection stale (image changed)"
		app.status_ok = false
		return false
	}
	found, x0, y0, x1, y1 := sel_mask_bbox(s)
	if !found {
		app.status = "colour selection empty"
		app.status_ok = false
		return false
	}
	f := s.feather
	if f < 0 {
		f = 0
	}
	ex0 := max(x0 - f, 0)
	ey0 := max(y0 - f, 0)
	ex1 := min(x1 + f, w - 1)
	ey1 := min(y1 + f, h - 1)
	fw := ex1 - ex0 + 1
	fh := ey1 - ey0 + 1
	if s.float_px != nil {
		delete(s.float_px)
		s.float_px = nil
	}
	if s.float_w != nil {
		delete(s.float_w)
		s.float_w = nil
	}
	if s.float_m != nil {
		delete(s.float_m)
		s.float_m = nil
	}
	px := make([]u8, fw * fh * 4)
	wt := make([]u8, fw * fh)
	mm := make([]u8, fw * fh)
	for j in 0 ..< fh {
		gy := ey0 + j
		for i in 0 ..< fw {
			gx := ex0 + i
			mm[j * fw + i] = s.mask[gy * w + gx]
			if s.mask[gy * w + gx] == 0 {
				continue
			}
			src := (gy * w + gx) * 4
			dst := (j * fw + i) * 4
			px[dst] = grid.rgba[src]
			px[dst + 1] = grid.rgba[src + 1]
			px[dst + 2] = grid.rgba[src + 2]
			px[dst + 3] = grid.rgba[src + 3]
		}
	}
	s.float_px = px
	s.float_w = wt
	s.float_m = mm
	sel_bake_weights(s)
	s.cap_exp = f
	s.cap_sfx = ex0
	s.cap_sfy = ey0
	s.fw = fw
	s.fh = fh
	s.fx = ex0
	s.fy = ey0
	s.floating = true
	s.cut_hole = cut
	if cut {
		sel_push_undo(app, .Colour)
		// Cut to black (RGB zeroed, alpha preserved).
		sel_black_fill(grid.rgba, w, h, s.mask, s.img_w, s.img_h, x0, y0, x1, y1)
		sel_reupload_rect(app, .Colour, x0, y0, x1, y1)
		sel_bump_seq(app, .Colour)
		history_record(app, fmt.tprintf("Cut %s %dx%d", sel_colour_history_noun(app), x1 - x0 + 1, y1 - y0 + 1), {sel_colour_history_layer(app)})
		app.status = strings.clone(fmt.tprintf("colour cut %dx%d (Ctrl+Z restores)", fw, fh))
	} else {
		app.status = strings.clone(fmt.tprintf("colour copied %dx%d", fw, fh))
	}
	app.status_ok = true
	s.cap_seq = sel_seq(app, .Colour)
	return true
}

// sel_c_stamp blends the float onto the grid through the baked weights
// at (fx, fy), clipped to the grid. w == 255 copies exact bytes (the
// lossless path); otherwise per-channel lerp. One undo, union reupload,
// seq bump. The float persists for multi-stamp.
sel_c_stamp :: proc(app: ^App) -> bool {
	if sel_c_refuse_busy(app) {
		return false
	}
	grid := sel_grid_ptr(app, .Colour)
	if grid == nil || grid.rgba == nil {
		app.status = "no colour grid — load a colormap or run Auto-biome"
		app.status_ok = false
		return false
	}
	s := &app.sel_c
	if !s.floating || s.float_px == nil || s.float_w == nil {
		app.status = "nothing to stamp"
		app.status_ok = false
		return false
	}
	w := grid.width
	h := grid.height
	if s.img_w != w || s.img_h != h || len(s.float_px) != s.fw * s.fh * 4 || len(s.float_w) != s.fw * s.fh {
		app.status = "float stale (image changed)"
		app.status_ok = false
		return false
	}
	ux0 := 0
	uy0 := 0
	ux1 := 0
	uy1 := 0
	hit := false
	for j in 0 ..< s.fh {
		gy := s.fy + j
		if gy < 0 || gy >= h {
			continue
		}
		for i in 0 ..< s.fw {
			gx := s.fx + i
			if gx < 0 || gx >= w {
				continue
			}
			if s.float_w[j * s.fw + i] == 0 {
				continue
			}
			if !hit {
				ux0 = gx
				uy0 = gy
				ux1 = gx
				uy1 = gy
				hit = true
			} else {
				ux0 = min(ux0, gx)
				uy0 = min(uy0, gy)
				ux1 = max(ux1, gx)
				uy1 = max(uy1, gy)
			}
		}
	}
	if !hit {
		app.status = "float is off-grid (nudge it back)"
		app.status_ok = false
		return false
	}
	sel_push_undo(app, .Colour)
	for j in 0 ..< s.fh {
		gy := s.fy + j
		if gy < 0 || gy >= h {
			continue
		}
		for i in 0 ..< s.fw {
			gx := s.fx + i
			if gx < 0 || gx >= w {
				continue
			}
			a := s.float_w[j * s.fw + i]
			if a == 0 {
				continue
			}
			src := (j * s.fw + i) * 4
			dst := (gy * w + gx) * 4
			if a == 255 {
				grid.rgba[dst] = s.float_px[src]
				grid.rgba[dst + 1] = s.float_px[src + 1]
				grid.rgba[dst + 2] = s.float_px[src + 2]
				grid.rgba[dst + 3] = s.float_px[src + 3]
			} else {
				ia := int(a)
				ib := 255 - ia
				for c in 0 ..< 4 {
					v := int(s.float_px[src + c]) * ia + int(grid.rgba[dst + c]) * ib + 127
					grid.rgba[dst + c] = u8(v / 255)
				}
			}
		}
	}
	sel_reupload_rect(app, .Colour, ux0, uy0, ux1, uy1)
	sel_bump_seq(app, .Colour)
	history_record(app, fmt.tprintf("Stamp float %s %dx%d", sel_colour_history_noun(app), ux1 - ux0 + 1, uy1 - uy0 + 1), {sel_colour_history_layer(app)})
	app.status = strings.clone(fmt.tprintf("colour stamped %dx%d", ux1 - ux0 + 1, uy1 - uy0 + 1))
	app.status_ok = true
	return true
}

// sel_c_cancel discards the float without touching the grid. A prior cut
// stays cut (undo restores it) — the status says so. Mask stays active.
sel_c_cancel :: proc(app: ^App) {
	s := &app.sel_c
	if !s.floating {
		app.status = "nothing to cancel"
		app.status_ok = false
		return
	}
	was_cut := s.cut_hole
	if s.float_px != nil {
		delete(s.float_px)
		s.float_px = nil
	}
	if s.float_w != nil {
		delete(s.float_w)
		s.float_w = nil
	}
	if s.float_m != nil {
		delete(s.float_m)
		s.float_m = nil
	}
	s.floating = false
	s.cut_hole = false
	s.fw = 0
	s.fh = 0
	s.fx = 0
	s.fy = 0
	if was_cut {
		app.status = "float discarded (grid stays cut — Ctrl+Z restores)"
	} else {
		app.status = "float discarded"
	}
	app.status_ok = true
}

// sel_c_delete zeroes the masked area to black (one undo, reupload, seq
// bump). The selection stays active.
sel_c_delete :: proc(app: ^App) -> bool {
	if sel_c_refuse_busy(app) {
		return false
	}
	grid := sel_grid_ptr(app, .Colour)
	if grid == nil || grid.rgba == nil {
		app.status = "no colour grid — load a colormap or run Auto-biome"
		app.status_ok = false
		return false
	}
	s := &app.sel_c
	if !s.active || s.mask == nil {
		app.status = "no colour selection"
		app.status_ok = false
		return false
	}
	w := grid.width
	h := grid.height
	if s.img_w != w || s.img_h != h || len(s.mask) != w * h {
		app.status = "colour selection stale (image changed)"
		app.status_ok = false
		return false
	}
	found, x0, y0, x1, y1 := sel_mask_bbox(s)
	if !found {
		app.status = "colour selection empty"
		app.status_ok = false
		return false
	}
	sel_push_undo(app, .Colour)
	// Delete to black (RGB zeroed, alpha preserved).
	sel_black_fill(grid.rgba, w, h, s.mask, s.img_w, s.img_h, x0, y0, x1, y1)
	sel_reupload_rect(app, .Colour, x0, y0, x1, y1)
	sel_bump_seq(app, .Colour)
	history_record(app, fmt.tprintf("Delete %s %dx%d", sel_colour_history_noun(app), x1 - x0 + 1, y1 - y0 + 1), {sel_colour_history_layer(app)})
	app.status = strings.clone(fmt.tprintf("colour deleted %dx%d (Ctrl+Z restores)", x1 - x0 + 1, y1 - y0 + 1))
	app.status_ok = true
	return true
}

// sel_c_nudge moves the float placement, clamped on-grid. No grid
// change, no undo, no reupload.
sel_c_nudge :: proc(app: ^App, dx, dy: int) {
	s := &app.sel_c
	if !s.floating {
		app.status = "nothing to nudge"
		app.status_ok = false
		return
	}
	grid := sel_grid_ptr(app, .Colour)
	if grid == nil || grid.rgba == nil {
		app.status = "no colour grid — load a colormap or run Auto-biome"
		app.status_ok = false
		return
	}
	s.fx = clamp(s.fx + dx, min(0, grid.width - s.fw), max(0, grid.width - s.fw))
	s.fy = clamp(s.fy + dy, min(0, grid.height - s.fh), max(0, grid.height - s.fh))
}
