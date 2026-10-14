package gui

import "core:fmt"
import "core:strings"
import hm "../utils"

// Height-layer selection ops (height worker owned; see select.odin).
//
// All ops resolve the grid via sel_grid_ptr(app, .Height) and refuse on a
// nil grid (status + false / early return). Core geometry (sel_drag_*,
// sel_weight, sel_edge_fill, sel_mask_bbox) lives in select.odin; this file
// only sequences grid reads/writes, undo snapshots, reuploads and seq bumps.
//
// Conventions assumed (core bodies are stubs at the time of writing):
// - sel_mask_bbox returns INCLUSIVE bounds (x0, y0, x1, y1).
// - sel_edge_fill takes EXCLUSIVE x1/y1, so callers pass bbox + 1.
// If integration picks exclusive bbox instead, the +1/-1 spots are marked
// with BBOX below (capture alloc, black-fill calls, finish/stamp sizes).
//
// bm_busy policy: only the committing ops (cut-capture, stamp, delete) are
// refused while the biome worker runs, mirroring the existing "biome paint
// running (Cancel first)" pattern. Rationale: those bump paint_seq, which
// would silently stale a running (possibly minutes-long) biome job; brush
// dabs already do that by design, but a heavyweight op should not do it by
// accident. Pure-selection ops (drag, copy-capture, nudge, cancel) never
// touch the grid, so they stay available while busy.

// sel_h_grid resolves the Height grid. Nil (or unloaded) grid sets the
// status and returns nil; callers treat nil as failure.
@(private)
sel_h_grid :: proc(app: ^App) -> ^hm.ImageRGBA {
	grid := sel_grid_ptr(app, .Height)
	if grid == nil || grid.rgba == nil {
		app.status = "no heightmap loaded"
		app.status_ok = false
		return nil
	}
	return grid
}

// sel_h_commit_ok refuses grid-mutating ops while the biome worker runs
// (its result snapshots heights at launch; a commit here would stale it).
@(private)
sel_h_commit_ok :: proc(app: ^App) -> bool {
	if app.bm_busy {
		app.status = "biome paint running (Cancel first)"
		app.status_ok = false
		return false
	}
	return true
}

// sel_h_span validates the mask against the grid and returns the tight
// bbox (INCLUSIVE, see BBOX note above), clamped to the grid. Failure sets
// the status and returns ok = false.
@(private)
sel_h_span :: proc(app: ^App, s: ^Selection, grid: ^hm.ImageRGBA) -> (x0, y0, x1, y1: int, ok: bool) {
	if !s.active || s.mask == nil {
		app.status = "nothing selected"
		app.status_ok = false
		return 0, 0, 0, 0, false
	}
	found, bx0, by0, bx1, by1 := sel_mask_bbox(s)
	if !found {
		app.status = "nothing selected"
		app.status_ok = false
		return 0, 0, 0, 0, false
	}
	if s.img_w != grid.width || s.img_h != grid.height {
		app.status = "selection out of date (image changed)"
		app.status_ok = false
		return 0, 0, 0, 0, false
	}
	if len(s.mask) != s.img_w * s.img_h {
		app.status = "selection out of date (image changed)"
		app.status_ok = false
		return 0, 0, 0, 0, false
	}
	x0 = clamp(bx0, 0, grid.width - 1)
	y0 = clamp(by0, 0, grid.height - 1)
	x1 = clamp(bx1, 0, grid.width - 1)
	y1 = clamp(by1, 0, grid.height - 1)
	if x0 > x1 || y0 > y1 {
		app.status = "nothing selected"
		app.status_ok = false
		return 0, 0, 0, 0, false
	}
	return x0, y0, x1, y1, true
}

// sel_h_drag_begin starts a Height drag-select at image coords (x, y).
sel_h_drag_begin :: proc(app: ^App, x, y: int) -> bool {
	grid := sel_h_grid(app)
	if grid == nil {
		return false
	}
	sel_drag_begin(&app.sel_h, grid.width, grid.height, x, y)
	return true
}

// sel_h_drag_update extends the live Height drag-select.
sel_h_drag_update :: proc(app: ^App, x, y: int) -> bool {
	grid := sel_h_grid(app)
	if grid == nil {
		return false
	}
	sel_drag_update(&app.sel_h, x, y)
	return true
}

// sel_h_drag_finish closes the Height drag-select and reports the bbox.
sel_h_drag_finish :: proc(app: ^App) -> bool {
	grid := sel_h_grid(app)
	if grid == nil {
		return false
	}
	sel_drag_finish(&app.sel_h)
	if !app.sel_h.active {
		app.status = "empty selection"
		app.status_ok = false
		return false
	}
	found, x0, y0, x1, y1 := sel_mask_bbox(&app.sel_h)
	if !found {
		app.status = "empty selection"
		app.status_ok = false
		return false
	}
	w := x1 - x0 + 1 // BBOX: assumes inclusive bounds
	h := y1 - y0 + 1
	if w <= 0 || h <= 0 {
		app.status = "empty selection"
		app.status_ok = false
		return false
	}
	app.status = strings.clone(fmt.tprintf("selected %dx%d", w, h))
	app.status_ok = true
	return true
}

// sel_h_capture bakes the masked bbox into the float buffer (fw/fh size,
// fx/fy origin): float_px holds exact source RGBA bytes where the mask is
// set (zero elsewhere), float_w holds sel_weight per pixel (feather baked
// here). Re-capture replaces any existing float. When cut is true the hole
// is zeroed to black (one undo snapshot taken FIRST); a copy leaves the grid,
// undo stack and seq untouched.
sel_h_capture :: proc(app: ^App, cut: bool) -> bool {
	grid := sel_h_grid(app)
	if grid == nil {
		return false
	}
	s := &app.sel_h
	x0, y0, x1, y1, ok := sel_h_span(app, s, grid)
	if !ok {
		return false
	}
	if cut && !sel_h_commit_ok(app) {
		return false
	}
	fw := x1 - x0 + 1 // BBOX: assumes inclusive bounds
	fh := y1 - y0 + 1
	if fw <= 0 || fh <= 0 {
		app.status = "nothing selected"
		app.status_ok = false
		return false
	}
	if s.float_px != nil {
		delete(s.float_px)
		s.float_px = nil
	}
	if s.float_w != nil {
		delete(s.float_w)
		s.float_w = nil
	}
	fpx := make([]u8, fw * fh * 4)
	fwt := make([]u8, fw * fh)
	for ly in 0 ..< fh {
		for lx in 0 ..< fw {
			gx := x0 + lx
			gy := y0 + ly
			mi := gy * s.img_w + gx
			fwt[ly * fw + lx] = sel_weight(s, gx, gy)
			if s.mask[mi] != 0 {
				si := (ly * fw + lx) * 4
				di := (gy * grid.width + gx) * 4
				fpx[si] = grid.rgba[di]
				fpx[si + 1] = grid.rgba[di + 1]
				fpx[si + 2] = grid.rgba[di + 2]
				fpx[si + 3] = grid.rgba[di + 3]
			}
		}
	}
	if cut {
		sel_push_undo(app, .Height)
		// Cut to black (RGB zeroed, alpha preserved).
		sel_black_fill(grid.rgba, grid.width, grid.height, s.mask, s.img_w, s.img_h, x0, y0, x1, y1)
		sel_reupload_rect(app, .Height, x0, y0, x1, y1)
		sel_bump_seq(app, .Height)
	}
	s.fw = fw
	s.fh = fh
	s.fx = x0
	s.fy = y0
	s.float_px = fpx
	s.float_w = fwt
	s.floating = true
	s.cut_hole = cut
	if cut {
		app.status = strings.clone(fmt.tprintf("cut %dx%d", fw, fh))
	} else {
		app.status = strings.clone(fmt.tprintf("copied %dx%d", fw, fh))
	}
	app.status_ok = true
	return true
}

// sel_h_stamp blends the float buffer through its baked weights at (fx,
// fy), clipped to the grid (weight 255 copies exact bytes: the lossless
// path). One undo snapshot, reupload of the clipped stamp rect, seq bump.
// The float PERSISTS afterward so multi-stamp works; move it with
// sel_h_nudge and stamp again, or drop it with sel_h_cancel.
sel_h_stamp :: proc(app: ^App) -> bool {
	grid := sel_h_grid(app)
	if grid == nil {
		return false
	}
	s := &app.sel_h
	if !s.floating || s.float_px == nil || s.float_w == nil || s.fw <= 0 || s.fh <= 0 {
		app.status = "nothing to stamp (capture first)"
		app.status_ok = false
		return false
	}
	if len(s.float_px) != s.fw * s.fh * 4 || len(s.float_w) != s.fw * s.fh {
		app.status = "float buffer mismatch (capture again)"
		app.status_ok = false
		return false
	}
	if !sel_h_commit_ok(app) {
		return false
	}
	cx0 := max(s.fx, 0)
	cy0 := max(s.fy, 0)
	cx1 := min(s.fx + s.fw - 1, grid.width - 1) // BBOX: fw/fh are inclusive spans
	cy1 := min(s.fy + s.fh - 1, grid.height - 1)
	if cx0 > cx1 || cy0 > cy1 {
		app.status = "float is off-grid (nudge it back)"
		app.status_ok = false
		return false
	}
	sel_push_undo(app, .Height)
	for gy in cy0 ..= cy1 {
		ly := gy - s.fy
		for gx in cx0 ..= cx1 {
			lx := gx - s.fx
			w8 := s.float_w[ly * s.fw + lx]
			if w8 == 0 {
				continue
			}
			di := (gy * grid.width + gx) * 4
			si := (ly * s.fw + lx) * 4
			if w8 == 255 {
				grid.rgba[di] = s.float_px[si]
				grid.rgba[di + 1] = s.float_px[si + 1]
				grid.rgba[di + 2] = s.float_px[si + 2]
				grid.rgba[di + 3] = s.float_px[si + 3]
			} else {
				w := int(w8)
				iw := 255 - w
				for c in 0 ..< 4 {
					sv := int(s.float_px[si + c])
					dv := int(grid.rgba[di + c])
					grid.rgba[di + c] = u8((sv * w + dv * iw + 127) / 255)
				}
			}
		}
	}
	sel_reupload_rect(app, .Height, cx0, cy0, cx1, cy1)
	sel_bump_seq(app, .Height)
	app.status = strings.clone(fmt.tprintf("stamped %dx%d at %d,%d", cx1 - cx0 + 1, cy1 - cy0 + 1, s.fx, s.fy))
	app.status_ok = true
	return true
}

// sel_h_merge stamps the float with a soft edge: interior pixels replace
// exactly; within feather px of the float border the weight follows a
// smoothstep ramp (no kink at either end), and a low-pass band
// straddling the seam melts the joint so terrain flows into the merge.
// feather = 0 behaves exactly like stamp. One undo, union reupload,
// seq bump; the float persists.
sel_h_merge :: proc(app: ^App) -> bool {
	grid := sel_h_grid(app)
	if grid == nil {
		return false
	}
	s := &app.sel_h
	if !s.floating || s.float_px == nil || s.float_w == nil || s.fw <= 0 || s.fh <= 0 {
		app.status = "nothing to merge (capture first)"
		app.status_ok = false
		return false
	}
	if len(s.float_px) != s.fw * s.fh * 4 || len(s.float_w) != s.fw * s.fh {
		app.status = "float buffer mismatch (capture again)"
		app.status_ok = false
		return false
	}
	if !sel_h_commit_ok(app) {
		return false
	}
	cx0 := max(s.fx, 0)
	cy0 := max(s.fy, 0)
	cx1 := min(s.fx + s.fw - 1, grid.width - 1)
	cy1 := min(s.fy + s.fh - 1, grid.height - 1)
	if cx0 > cx1 || cy0 > cy1 {
		app.status = "float is off-grid (nudge it back)"
		app.status_ok = false
		return false
	}
	sel_push_undo(app, .Height)
	for gy in cy0 ..= cy1 {
		ly := gy - s.fy
		for gx in cx0 ..= cx1 {
			lx := gx - s.fx
			w8 := s.float_w[ly * s.fw + lx]
			if w8 == 0 {
				continue
			}
			di := (gy * grid.width + gx) * 4
			si := (ly * s.fw + lx) * 4
			// Soft edge: smoothstep ramp to 0 within feather px of the
			// float border (C1 at both ends, no visible kink).
			eff := int(w8)
			f := s.feather
			if f > 0 {
				d := lx
				if ly < d {
					d = ly
				}
				if s.fw - 1 - lx < d {
					d = s.fw - 1 - lx
				}
				if s.fh - 1 - ly < d {
					d = s.fh - 1 - ly
				}
				ramp := 255
				if d < f {
					den := f * f * f
					ramp = (d * d * (3 * f - 2 * d) * 255 + den / 2) / den
				}
				eff = (eff * ramp + 127) / 255
			}
			if eff == 0 {
				continue
			}
			if eff == 255 {
				grid.rgba[di] = s.float_px[si]
				grid.rgba[di + 1] = s.float_px[si + 1]
				grid.rgba[di + 2] = s.float_px[si + 2]
				grid.rgba[di + 3] = s.float_px[si + 3]
			} else {
				ie := 255 - eff
				for c in 0 ..< 4 {
					sv := int(s.float_px[si + c])
					dv := int(grid.rgba[di + c])
					grid.rgba[di + c] = u8((sv * eff + dv * ie + 127) / 255)
				}
			}
		}
	}
	sel_seam_blur(grid.rgba, grid.width, grid.height, s.fx, s.fy, s.fw, s.fh, s.feather / 2)
	sel_reupload_rect(app, .Height, cx0 - s.feather / 2, cy0 - s.feather / 2, cx1 + s.feather / 2, cy1 + s.feather / 2)
	sel_bump_seq(app, .Height)
	app.status = strings.clone(fmt.tprintf("merged %dx%d at %d,%d", cx1 - cx0 + 1, cy1 - cy0 + 1, s.fx, s.fy))
	app.status_ok = true
	return true
}

// sel_h_cancel discards the float buffer (multi-stamp over). The grid is
// untouched: pixels removed by an earlier cut STAY removed (Ctrl+Z the cut
// op itself to get them back). The mask selection stays active.
sel_h_cancel :: proc(app: ^App) {
	s := &app.sel_h
	if !s.floating {
		app.status = "nothing floating"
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
	s.floating = false
	s.cut_hole = false
	s.fw = 0
	s.fh = 0
	s.fx = 0
	s.fy = 0
	if was_cut {
		app.status = "float discarded (cut pixels stay - Ctrl+Z to undo)"
	} else {
		app.status = "float discarded"
	}
	app.status_ok = true
}

// sel_h_delete zeroes the masked area to black (one undo snapshot, reupload of
// the bbox, seq bump). The selection stays active and no float is created
// or touched.
sel_h_delete :: proc(app: ^App) -> bool {
	grid := sel_h_grid(app)
	if grid == nil {
		return false
	}
	s := &app.sel_h
	x0, y0, x1, y1, ok := sel_h_span(app, s, grid)
	if !ok {
		return false
	}
	if !sel_h_commit_ok(app) {
		return false
	}
	sel_push_undo(app, .Height)
	// Delete to black (RGB zeroed, alpha preserved).
	sel_black_fill(grid.rgba, grid.width, grid.height, s.mask, s.img_w, s.img_h, x0, y0, x1, y1)
	sel_reupload_rect(app, .Height, x0, y0, x1, y1)
	sel_bump_seq(app, .Height)
	app.status = strings.clone(fmt.tprintf("deleted %dx%d", x1 - x0 + 1, y1 - y0 + 1))
	app.status_ok = true
	return true
}

// sel_h_nudge moves the float placement by (dx, dy), clamped so the float
// stays on-grid. Grid, undo stack and seq are untouched (repositioning is
// free until the next stamp commits).
sel_h_nudge :: proc(app: ^App, dx, dy: int) {
	grid := sel_h_grid(app)
	if grid == nil {
		return
	}
	s := &app.sel_h
	if !s.floating {
		app.status = "nothing floating (capture first)"
		app.status_ok = false
		return
	}
	s.fx = clamp(s.fx + dx, 0, max(grid.width - s.fw, 0))
	s.fy = clamp(s.fy + dy, 0, max(grid.height - s.fh, 0))
	app.status = strings.clone(fmt.tprintf("float at %d,%d", s.fx, s.fy))
	app.status_ok = true
}
