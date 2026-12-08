package gui

import rl "vendor:raylib"
import hm "../utils"

// Selection-tools contract (branch feat/image-tools).
//
// File ownership (parallel workers — do NOT cross these lines):
//   select.odin     core worker ONLY (mask geometry + float math bodies)
//   sel_height.odin height worker ONLY (new file, Height-grid ops)
//   sel_colour.odin colour worker ONLY (new file, File + Biome grid ops)
//   paint.odin      UI worker ONLY (tool rows, canvas drags, overlay,
//                   shortcuts, Esc hierarchy)
//   gui.odin        main agent ONLY (App state — already landed below)
// Workers implement against these signatures; behaviour is verified at
// integration. Private helpers may be added inside the owned file only.
//
// Design decisions (fixed):
// - One Selection per paint target: sel_h (Height tab), sel_c (Colour
//   tab, operating on the active colour-source grid). Switching the
//   colour source clears sel_c (UI worker, in the source radio path).
// - Mask is full-image bytes (1 = selected), allocated on drag begin,
//   freed on deselect/clear/image change. All raster loops stay inside
//   the dirty bbox so 4033px canvases stay interactive.
// - Feather is baked into float weights at capture; the capture bbox is
//   grown by the feather radius so softening extends OUTWARD
//   Photoshop-style (rect floats gain a halo, not just an inner fade).
//   Moving Feather while floating regrows/re-bakes via sel_rebake; the
//   feather=0 path copies exact bytes (the lossless guarantee).
// - Float drag/nudge never touches the grid; stamp commits through the
//   baked weights. One undo snapshot per cut/stamp/delete (never per
//   nudge/drag). Cut/delete fill the hole with black (RGB zeroed, alpha
//   preserved) on every layer.
// - Ops are refused while bm_busy (mirror the existing pattern).

// Sel_Kind selects the selection tool (.None = brush mode, .Move drags
// the float without touching the mask).
Sel_Kind :: enum {
	None,
	Rect,
	Ellipse,
	Lasso,
	Move,
}

// Sel_Op selects how a new drag combines with the existing mask.
Sel_Op :: enum {
	Replace,
	Add,
	Subtract,
	Inter,
}

// Sel_Target selects which grid a selection operates on.
Sel_Target :: enum {
	Height,
	Colour,
}

// Selection holds the mask + float state for one paint target.
Selection :: struct {
	kind:     Sel_Kind,
	op:       Sel_Op,
	armed:    bool, // selection tool active (canvas drags select, not paint)
	active:   bool, // a committed mask exists
	img_w:    int, // image dims the mask was captured at
	img_h:    int,
	mask:     []u8, // full-image bytes, 1 = selected (nil when inactive)
	feather:  int, // edge softness in px, baked at float capture
	path:     [dynamic][2]int, // live lasso path in image coords
	floating: bool, // a float buffer exists (grid untouched until stamp)
	fw:       int, // float buffer size
	fh:       int,
	fx:       int, // float top-left placement in image coords
	fy:       int,
	float_px: []u8, // fw*fh*4 exact source pixels (zero where unmasked)
	float_w:  []u8, // fw*fh baked weights 0..255 (feather applied)
	float_m:  []u8, // fw*fh capture-time mask (re-bake source for Feather)
	float_h:  []u16, // fw*fh h16 heights (Height selections on h16 grids only; nil = 8-bit)
	cap_exp:  int, // feather expansion the float geometry was built with
	cap_seq:  int, // target seq at capture (grid-touched gate for regrowth)
	cap_sfx:  int, // float placement at capture (nudge-shift reference)
	cap_sfy:  int,
	cut_hole: bool, // source cleared on capture (cut) vs intact (copy)
}

// sel_reset drops all selection state including the armed tool.
sel_reset :: proc(s: ^Selection) {
	sel_deselect(s)
	s.armed = false
}

// sel_deselect drops the mask + float but keeps the tool prefs.
sel_deselect :: proc(s: ^Selection) {
	if s.mask != nil {
		delete(s.mask)
		s.mask = nil
	}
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
	if s.float_h != nil {
		delete(s.float_h)
		s.float_h = nil
	}
	if s.path != nil {
		delete(s.path)
		s.path = nil
	}
	s.active = false
	s.floating = false
	s.cut_hole = false
	s.fw = 0
	s.fh = 0
	s.fx = 0
	s.fy = 0
}

// sel_select_all selects the whole grid. Main-agent owned (trivial).
sel_select_all :: proc(s: ^Selection, img_w, img_h: int) {
	sel_deselect(s)
	if img_w <= 0 || img_h <= 0 {
		return
	}
	s.mask = make([]u8, img_w * img_h)
	for i in 0 ..< len(s.mask) {
		s.mask[i] = 1
	}
	s.img_w = img_w
	s.img_h = img_h
	s.active = true
}

// sel_grid_ptr resolves the grid a target operates on. Colour follows
// the active source (File = cm_img, Biome = bm_img). Main-agent owned.
sel_grid_ptr :: proc(app: ^App, t: Sel_Target) -> ^hm.ImageRGBA {
	if t == .Height {
		return &app.hm_img
	}
	if app.colour_source == .Biome {
		return &app.bm_img
	}
	return &app.cm_img
}

// sel_target_sel resolves the Selection for a target. Main-agent owned.
sel_target_sel :: proc(app: ^App, t: Sel_Target) -> ^Selection {
	if t == .Height {
		return &app.sel_h
	}
	return &app.sel_c
}

// sel_push_undo snapshots the target grid once per op (cut/stamp/
// delete). Biome layer reuses its single-level backup. Main-agent owned.
sel_push_undo :: proc(app: ^App, t: Sel_Target) {
	if t == .Height {
		paint_begin_stroke(app)
	} else if app.colour_source == .Biome {
		bm_begin_gen(app)
	} else {
		biome_begin_stroke(app)
	}
}

// sel_bm_reupload_rect pushes only the dirty bbox of the Biome-layer
// texture (mirrors biome_reupload_rect for cm). Main-agent owned.
sel_bm_reupload_rect :: proc(app: ^App, x0, y0, x1, y1: int) {
	img := &app.bm_img
	if img.rgba == nil || app.bm_tex.id == 0 {
		return
	}
	lo_x := clamp(min(x0, x1), 0, img.width - 1)
	hi_x := clamp(max(x0, x1), 0, img.width - 1)
	lo_y := clamp(min(y0, y1), 0, img.height - 1)
	hi_y := clamp(max(y0, y1), 0, img.height - 1)
	w := hi_x - lo_x + 1
	h := hi_y - lo_y + 1
	buf := make([]u8, w * h * 4, context.temp_allocator)
	for y in 0 ..< h {
		src := ((lo_y + y) * img.width + lo_x) * 4
		copy(buf[y * w * 4:], img.rgba[src:src + w * 4])
	}
	rl.UpdateTextureRec(app.bm_tex, rl.Rectangle{f32(lo_x), f32(lo_y), f32(w), f32(h)}, raw_data(buf))
}

// sel_reupload_rect pushes the dirty bbox to the target's texture.
// Main-agent owned.
sel_reupload_rect :: proc(app: ^App, t: Sel_Target, x0, y0, x1, y1: int) {
	if t == .Height {
		paint_reupload_rect(app, x0, y0, x1, y1)
	} else if app.colour_source == .Biome {
		sel_bm_reupload_rect(app, x0, y0, x1, y1)
	} else {
		biome_reupload_rect(app, x0, y0, x1, y1)
	}
}

// sel_bump_seq marks the target edited so Generate + preview consume
// the grid (preview_key watches these seqs). Main-agent owned.
sel_bump_seq :: proc(app: ^App, t: Sel_Target) {
	if t == .Height {
		app.paint_seq += 1
		app.edited = true
	} else if app.colour_source == .Biome {
		app.bm_seq += 1
		app.bm_edited = true
	} else {
		app.cm_seq += 1
		app.cm_edited = true
	}
}

// ---- core worker: mask geometry + float math (bodies are stubs) ----

// sel_drag_begin starts a drag select (rect/ellipse bbox anchor, lasso
// path start). Captures the image dims, (re)allocates the mask for
// .Replace or keeps it for Add/Subtract/Inter.
sel_drag_begin :: proc(s: ^Selection, img_w, img_h, x, y: int) {
	if s.kind == .None || s.kind == .Move {
		return
	}
	if img_w <= 0 || img_h <= 0 {
		return
	}
	cx := clamp(x, 0, img_w - 1)
	cy := clamp(y, 0, img_h - 1)
	s.img_w = img_w
	s.img_h = img_h
	need := img_w * img_h
	if s.op == .Replace {
		if s.mask == nil || len(s.mask) != need {
			if s.mask != nil {
				delete(s.mask)
				s.mask = nil
			}
			s.mask = make([]u8, need)
		} else {
			for i in 0 ..< len(s.mask) {
				s.mask[i] = 0
			}
		}
	} else if s.mask == nil || len(s.mask) != need {
		if s.mask != nil {
			delete(s.mask)
			s.mask = nil
		}
		s.mask = make([]u8, need)
	}
	if s.path != nil {
		clear(&s.path)
	}
	switch s.kind {
	case .Rect, .Ellipse:
		if s.path == nil {
			s.path = make([dynamic][2]int)
		}
		append(&s.path, [2]int{cx, cy})
		append(&s.path, [2]int{cx, cy})
	case .Lasso:
		if s.path == nil {
			s.path = make([dynamic][2]int)
		}
		append(&s.path, [2]int{cx, cy})
	case .None, .Move:
	}
}

// sel_drag_update extends the live drag (bbox corner or lasso point).
sel_drag_update :: proc(s: ^Selection, x, y: int) {
	if s.kind == .None || s.kind == .Move {
		return
	}
	if s.img_w <= 0 || s.img_h <= 0 {
		return
	}
	cx := clamp(x, 0, s.img_w - 1)
	cy := clamp(y, 0, s.img_h - 1)
	switch s.kind {
	case .Rect, .Ellipse:
		if s.path == nil || len(s.path) < 2 {
			return
		}
		s.path[1] = [2]int{cx, cy}
	case .Lasso:
		if s.path == nil {
			s.path = make([dynamic][2]int)
		}
		n := len(s.path)
		if n > 0 {
			last := s.path[n - 1]
			if last[0] == cx && last[1] == cy {
				return
			}
		}
		append(&s.path, [2]int{cx, cy})
	case .None, .Move:
	}
}

// sel_drag_finish closes the drag (lasso auto-closes) and rasterizes
// into the mask under the pending op, then sets active.
sel_drag_finish :: proc(s: ^Selection) {
	switch s.kind {
	case .Rect:
		if len(s.path) >= 2 && selcore_ensure_mask(s) {
			if s.op == .Replace {
				for i in 0 ..< len(s.mask) {
					s.mask[i] = 0
				}
			}
			x0 := s.path[0][0]
			y0 := s.path[0][1]
			x1 := s.path[1][0]
			y1 := s.path[1][1]
			lo_x := clamp(min(x0, x1), 0, s.img_w - 1)
			hi_x := clamp(max(x0, x1), 0, s.img_w - 1)
			lo_y := clamp(min(y0, y1), 0, s.img_h - 1)
			hi_y := clamp(max(y0, y1), 0, s.img_h - 1)
			if s.op == .Inter {
				selcore_clear_outside(s, lo_x, lo_y, hi_x, hi_y)
			}
			for y in lo_y ..= hi_y {
				base := y * s.img_w
				for x in lo_x ..= hi_x {
					selcore_combine_px(s, base + x, true)
				}
			}
		}
		selcore_free_path(s)
		s.active = selcore_mask_any(s)
	case .Ellipse:
		if len(s.path) >= 2 && selcore_ensure_mask(s) {
			if s.op == .Replace {
				for i in 0 ..< len(s.mask) {
					s.mask[i] = 0
				}
			}
			x0 := s.path[0][0]
			y0 := s.path[0][1]
			x1 := s.path[1][0]
			y1 := s.path[1][1]
			w := s.img_w
			lo_x := clamp(min(x0, x1), 0, w - 1)
			hi_x := clamp(max(x0, x1), 0, w - 1)
			lo_y := clamp(min(y0, y1), 0, s.img_h - 1)
			hi_y := clamp(max(y0, y1), 0, s.img_h - 1)
			if s.op == .Inter {
				selcore_clear_outside(s, lo_x, lo_y, hi_x, hi_y)
			}
			cx := (f64(x0) + f64(x1)) * 0.5
			cy := (f64(y0) + f64(y1)) * 0.5
			rx := f64(abs(x1 - x0)) * 0.5
			ry := f64(abs(y1 - y0)) * 0.5
			if rx == 0 && ry == 0 {
				selcore_combine_px(s, lo_y * w + lo_x, true)
			} else if rx == 0 {
				for y in lo_y ..= hi_y {
					selcore_combine_px(s, y * w + lo_x, true)
				}
			} else if ry == 0 {
				base := lo_y * w
				for x in lo_x ..= hi_x {
					selcore_combine_px(s, base + x, true)
				}
			} else {
				for y in lo_y ..= hi_y {
					base := y * w
					for x in lo_x ..= hi_x {
						dx := (f64(x) - cx) / rx
						dy := (f64(y) - cy) / ry
						selcore_combine_px(s, base + x, dx * dx + dy * dy <= 1.0)
					}
				}
			}
		}
		selcore_free_path(s)
		s.active = selcore_mask_any(s)
	case .Lasso:
		if len(s.path) >= 3 && selcore_ensure_mask(s) {
			n := len(s.path)
			plo_x := s.path[0][0]
			plo_y := s.path[0][1]
			phi_x := plo_x
			phi_y := plo_y
			for i in 1 ..< n {
				p := s.path[i]
				if p[0] < plo_x {
					plo_x = p[0]
				}
				if p[0] > phi_x {
					phi_x = p[0]
				}
				if p[1] < plo_y {
					plo_y = p[1]
				}
				if p[1] > phi_y {
					phi_y = p[1]
				}
			}
			plo_x = clamp(plo_x, 0, s.img_w - 1)
			phi_x = clamp(phi_x, 0, s.img_w - 1)
			plo_y = clamp(plo_y, 0, s.img_h - 1)
			phi_y = clamp(phi_y, 0, s.img_h - 1)
			bw := phi_x - plo_x + 1
			bh := phi_y - plo_y + 1
			cov := make([]u8, bw * bh, context.temp_allocator)
			xs := make([dynamic]f64, context.temp_allocator)
			for y in plo_y ..= phi_y {
				clear(&xs)
				for i in 0 ..< n {
					j := (i + 1) % n
					ax := s.path[i][0]
					ay := s.path[i][1]
					bx := s.path[j][0]
					by := s.path[j][1]
					if ay == by {
						continue
					}
					if (ay <= y && y < by) || (by <= y && y < ay) {
						t := f64(y - ay) / f64(by - ay)
						xi := f64(ax) + t * f64(bx - ax)
						append(&xs, xi)
					}
				}
				for i in 1 ..< len(xs) {
					key := xs[i]
					j := i - 1
					for j >= 0 && xs[j] > key {
						xs[j + 1] = xs[j]
						j -= 1
					}
					xs[j + 1] = key
				}
				k := 0
				for k + 1 < len(xs) {
					sx := int(xs[k])
					if f64(sx) < xs[k] {
						sx += 1
					}
					ex := int(xs[k + 1])
					if sx < plo_x {
						sx = plo_x
					}
					if ex > phi_x {
						ex = phi_x
					}
					if sx <= ex {
						for x in sx ..= ex {
							cov[(y - plo_y) * bw + (x - plo_x)] = 1
						}
					}
					k += 2
				}
			}
			for i in 0 ..< n {
				j := (i + 1) % n
				selcore_lasso_mark(cov, plo_x, plo_y, bw, bh, s.path[i][0], s.path[i][1], s.path[j][0], s.path[j][1])
			}
			if s.op == .Replace {
				for i in 0 ..< len(s.mask) {
					s.mask[i] = 0
				}
			} else if s.op == .Inter {
				selcore_clear_outside(s, plo_x, plo_y, phi_x, phi_y)
			}
			w := s.img_w
			for y in plo_y ..= phi_y {
				base := y * w
				crow := (y - plo_y) * bw
				for x in plo_x ..= phi_x {
					selcore_combine_px(s, base + x, cov[crow + (x - plo_x)] != 0)
				}
			}
		}
		selcore_free_path(s)
		s.active = selcore_mask_any(s)
	case .None, .Move:
		// Brush mode / Move tool: nothing to rasterize (Move drags the
		// float at the canvas level).
		selcore_free_path(s)
		s.active = selcore_mask_any(s)
	}
}

// sel_invert flips the mask (selected <-> unselected).
sel_invert :: proc(s: ^Selection) {
	if s.mask == nil {
		if s.img_w <= 0 || s.img_h <= 0 {
			s.active = true
			return
		}
		s.mask = make([]u8, s.img_w * s.img_h)
		for i in 0 ..< len(s.mask) {
			s.mask[i] = 1
		}
		s.active = true
		return
	}
	for i in 0 ..< len(s.mask) {
		if s.mask[i] != 0 {
			s.mask[i] = 0
		} else {
			s.mask[i] = 1
		}
	}
	s.active = true
}

// sel_mask_bbox recomputes the tight bbox of mask != 0. x1/y1 are
// inclusive so the result feeds sel_reupload_rect directly.
sel_mask_bbox :: proc(s: ^Selection) -> (found: bool, x0, y0, x1, y1: int) {
	if s.mask == nil || s.img_w <= 0 || s.img_h <= 0 {
		return false, 0, 0, 0, 0
	}
	if len(s.mask) != s.img_w * s.img_h {
		return false, 0, 0, 0, 0
	}
	w := s.img_w
	h := s.img_h
	lo_x := w
	lo_y := h
	hi_x := -1
	hi_y := -1
	for y in 0 ..< h {
		base := y * w
		for x in 0 ..< w {
			if s.mask[base + x] != 0 {
				if x < lo_x {
					lo_x = x
				}
				if x > hi_x {
					hi_x = x
				}
				if y < lo_y {
					lo_y = y
				}
				if y > hi_y {
					hi_y = y
				}
			}
		}
	}
	if hi_x < 0 {
		return false, 0, 0, 0, 0
	}
	return true, lo_x, lo_y, hi_x, hi_y
}

// sel_bake_weights (re)computes float_w from the capture-time mask
// float_m under the LIVE feather radius: separable sliding box blur
// (edges replicated, full-area divide, so select-all stays 255 at any
// feather). Called at capture and whenever Feather moves while a float
// is pending — the slider visibly softens the live float instead of
// doing nothing until the next cut. Main-agent owned.
sel_bake_weights :: proc(s: ^Selection) {
	if s.float_m == nil || s.float_w == nil || s.fw <= 0 || s.fh <= 0 {
		return
	}
	if len(s.float_m) != s.fw * s.fh || len(s.float_w) != s.fw * s.fh {
		return
	}
	fw := s.fw
	fh := s.fh
	f := s.feather
	if f <= 0 {
		for i in 0 ..< len(s.float_m) {
			if s.float_m[i] != 0 {
				s.float_w[i] = 255
			} else {
				s.float_w[i] = 0
			}
		}
		return
	}
	area := (2 * f + 1) * (2 * f + 1)
	tmp := make([]int, fw * fh, context.temp_allocator)
	for y in 0 ..< fh {
		sum := 0
		for k in -f ..= f {
			xx := x_clamp(k, fw)
			if s.float_m[y * fw + xx] != 0 {
				sum += 1
			}
		}
		for x in 0 ..< fw {
			tmp[y * fw + x] = sum
			if s.float_m[y * fw + x_clamp(x - f, fw)] != 0 {
				sum -= 1
			}
			if s.float_m[y * fw + x_clamp(x + f + 1, fw)] != 0 {
				sum += 1
			}
		}
	}
	for x in 0 ..< fw {
		sum := 0
		for k in -f ..= f {
			yy := y_clamp(k, fh)
			sum += tmp[yy * fw + x]
		}
		for y in 0 ..< fh {
			s.float_w[y * fw + x] = u8((sum * 255 + area / 2) / area)
			sum -= tmp[y_clamp(y - f, fh) * fw + x]
			sum += tmp[y_clamp(y + f + 1, fh) * fw + x]
		}
	}
}

// sel_seq reports the edit counter of a target grid (capture stamps it;
// a mismatch means the grid moved on without the float).
sel_seq :: proc(app: ^App, t: Sel_Target) -> int {
	if t == .Height {
		return app.paint_seq
	}
	if app.colour_source == .Biome {
		return app.bm_seq
	}
	return app.cm_seq
}

// sel_rebake rebuilds float_w under the LIVE feather radius so the
// slider softens (or hardens) the pending float after cut/copy:
// - shrink/equal: weights recomputed in place (exact);
// - growth: the float geometry regrows around its current placement and
//   the new ring pulls source pixels from the grid when it is untouched
//   since capture (cap_seq match), else zeros (status notes the fringe
//   risk; recapture to fully refresh).
// Beyond the capture mask the value is 0 by tight-bbox construction, so
// regrowth never needs the live mask. Silent on success.
sel_rebake :: proc(app: ^App, t: Sel_Target) -> bool {
	s := sel_target_sel(app, t)
	g := sel_grid_ptr(app, t)
	if !s.floating || s.float_m == nil || s.float_w == nil || s.float_px == nil {
		return false
	}
	if g.rgba == nil || s.img_w != g.width || s.img_h != g.height {
		return false
	}
	if s.fw <= 0 || s.fh <= 0 || len(s.float_m) != s.fw * s.fh {
		return false
	}
	f := s.feather
	if f < 0 {
		f = 0
	}
	if f <= s.cap_exp {
		sel_bake_weights(s)
		return true
	}
	d := f - s.cap_exp
	w := g.width
	h := g.height
	nx0 := max(s.fx - d, 0)
	ny0 := max(s.fy - d, 0)
	nx1 := min(s.fx + s.fw - 1 + d, w - 1)
	ny1 := min(s.fy + s.fh - 1 + d, h - 1)
	nfw := nx1 - nx0 + 1
	nfh := ny1 - ny0 + 1
	if nfw <= 0 || nfh <= 0 {
		return false
	}
	nm := make([]u8, nfw * nfh)
	np := make([]u8, nfw * nfh * 4)
	nw := make([]u8, nfw * nfh)
	// h16 follows the float only when the capture carried it AND the
	// grid still has it (a fresh 8-bit load drops the pair to rgba).
	keep_h := s.float_h != nil && len(s.float_h) == s.fw * s.fh && g.h16 != nil && len(g.h16) == w * h
	nh: []u16
	if keep_h {
		nh = make([]u16, nfw * nfh)
	}
	shx := s.fx - s.cap_sfx
	shy := s.fy - s.cap_sfy
	grid_ok := sel_seq(app, t) == s.cap_seq
	ofw := s.fw
	ofh := s.fh
	for ly in 0 ..< nfh {
		for lx in 0 ..< nfw {
			olx := lx + nx0 - s.fx
			oly := ly + ny0 - s.fy
			di := ly * nfw + lx
			if olx >= 0 && oly >= 0 && olx < ofw && oly < ofh {
				oi := oly * ofw + olx
				nm[di] = s.float_m[oi]
				npx := oi * 4
				nnp := di * 4
				np[nnp] = s.float_px[npx]
				np[nnp + 1] = s.float_px[npx + 1]
				np[nnp + 2] = s.float_px[npx + 2]
				np[nnp + 3] = s.float_px[npx + 3]
				if keep_h {
					nh[di] = s.float_h[oi]
				}
			} else if grid_ok {
				sx := clamp(nx0 + lx - shx, 0, w - 1)
				sy := clamp(ny0 + ly - shy, 0, h - 1)
				gi := (sy * w + sx) * 4
				nnp := di * 4
				np[nnp] = g.rgba[gi]
				np[nnp + 1] = g.rgba[gi + 1]
				np[nnp + 2] = g.rgba[gi + 2]
				np[nnp + 3] = g.rgba[gi + 3]
				if keep_h {
					nh[di] = g.h16[sy * w + sx]
				}
			}
		}
	}
	delete(s.float_m)
	delete(s.float_px)
	delete(s.float_w)
	if s.float_h != nil {
		delete(s.float_h)
		s.float_h = nil
	}
	s.float_m = nm
	s.float_px = np
	s.float_w = nw
	if keep_h {
		s.float_h = nh
	}
	s.fw = nfw
	s.fh = nfh
	s.fx = nx0
	s.fy = ny0
	s.cap_exp = f
	if !grid_ok {
		app.status = "grid changed - feather widened from stored mask (recapture to refresh)"
		app.status_ok = false
	}
	sel_bake_weights(s)
	return true
}

// x_clamp / y_clamp fold an out-of-range blur tap back onto the edge
// (replicated border, so full masks stay full).
x_clamp :: proc(x, w: int) -> int {
	return clamp(x, 0, w - 1)
}

y_clamp :: proc(y, h: int) -> int {
	return clamp(y, 0, h - 1)
}

// sel_edge_fill fills masked rect pixels of px with the nearest
// unmasked pixel value (deterministic chamfer pass). x1/y1 exclusive.
sel_edge_fill :: proc(px: []u8, w, h: int, mask: []u8, mw, mh, x0, y0, x1, y1: int) {
	if px == nil || mask == nil {
		return
	}
	if w <= 0 || h <= 0 || mw <= 0 || mh <= 0 {
		return
	}
	if len(px) < w * h * 4 {
		return
	}
	cx0 := clamp(x0, 0, w)
	cx1 := clamp(x1, 0, w)
	cy0 := clamp(y0, 0, h)
	cy1 := clamp(y1, 0, h)
	if cx0 >= cx1 || cy0 >= cy1 {
		return
	}
	hole := false
	for y in cy0 ..< cy1 {
		for x in cx0 ..< cx1 {
			if selcore_fill_masked(mask, mw, mh, x, y) {
				hole = true
				break
			}
		}
		if hole {
			break
		}
	}
	if !hole {
		return
	}
	src := false
	for y in 0 ..< h {
		for x in 0 ..< w {
			if !selcore_fill_masked(mask, mw, mh, x, y) {
				src = true
				break
			}
		}
		if src {
			break
		}
	}
	if !src {
		return
	}
	bw := cx1 - cx0
	bh := cy1 - cy0
	dist := make([]i32, bw * bh, context.temp_allocator)
	for y in cy0 ..< cy1 {
		for x in cx0 ..< cx1 {
			if selcore_fill_masked(mask, mw, mh, x, y) {
				dist[(y - cy0) * bw + (x - cx0)] = i32(1 << 30)
			} else {
				dist[(y - cy0) * bw + (x - cx0)] = 0
			}
		}
	}
	ortho := i32(3)
	diag := i32(4)
	for y in cy0 ..< cy1 {
		for x in cx0 ..< cx1 {
			if !selcore_fill_masked(mask, mw, mh, x, y) {
				continue
			}
			selcore_fill_relax(px, w, h, mask, mw, mh, dist, cx0, cy0, bw, bh, x, y, x - 1, y - 1, diag)
			selcore_fill_relax(px, w, h, mask, mw, mh, dist, cx0, cy0, bw, bh, x, y, x, y - 1, ortho)
			selcore_fill_relax(px, w, h, mask, mw, mh, dist, cx0, cy0, bw, bh, x, y, x + 1, y - 1, diag)
			selcore_fill_relax(px, w, h, mask, mw, mh, dist, cx0, cy0, bw, bh, x, y, x - 1, y, ortho)
		}
	}
	for y := cy1 - 1; y >= cy0; y -= 1 {
		for x := cx1 - 1; x >= cx0; x -= 1 {
			if !selcore_fill_masked(mask, mw, mh, x, y) {
				continue
			}
			selcore_fill_relax(px, w, h, mask, mw, mh, dist, cx0, cy0, bw, bh, x, y, x + 1, y, ortho)
			selcore_fill_relax(px, w, h, mask, mw, mh, dist, cx0, cy0, bw, bh, x, y, x - 1, y + 1, diag)
			selcore_fill_relax(px, w, h, mask, mw, mh, dist, cx0, cy0, bw, bh, x, y, x, y + 1, ortho)
			selcore_fill_relax(px, w, h, mask, mw, mh, dist, cx0, cy0, bw, bh, x, y, x + 1, y + 1, diag)
		}
	}
}

// sel_black_fill zeroes RGB inside the masked bbox (alpha preserved):
// cut/delete semantics ("cut to black", user verdict 2026-10-14). x1/y1
// inclusive.
sel_black_fill :: proc(px: []u8, w, h: int, mask: []u8, mw, mh, x0, y0, x1, y1: int) {
	if px == nil || mask == nil {
		return
	}
	if w <= 0 || h <= 0 || mw <= 0 || mh <= 0 {
		return
	}
	if len(px) < w * h * 4 || len(mask) < mw * mh {
		return
	}
	lo_x := clamp(min(x0, x1), 0, mw - 1)
	hi_x := clamp(max(x0, x1), 0, mw - 1)
	lo_y := clamp(min(y0, y1), 0, mh - 1)
	hi_y := clamp(max(y0, y1), 0, mh - 1)
	for y in lo_y ..= hi_y {
		for x in lo_x ..= hi_x {
			if mask[y * mw + x] != 0 {
				o := (y * w + x) * 4
				px[o] = 0
				px[o + 1] = 0
				px[o + 2] = 0
			}
		}
	}
}

// ---- core worker private helpers (selcore_ prefix: package-shared
// namespace, must not collide with height/colour/UI worker helpers) ----

// selcore_ensure_mask makes sure s.mask matches the captured dims.
selcore_ensure_mask :: proc(s: ^Selection) -> bool {
	if s.img_w <= 0 || s.img_h <= 0 {
		return false
	}
	need := s.img_w * s.img_h
	if s.mask == nil || len(s.mask) != need {
		if s.mask != nil {
			delete(s.mask)
			s.mask = nil
		}
		s.mask = make([]u8, need)
	}
	return true
}

// selcore_free_path drops the live drag path after finish/cancel.
selcore_free_path :: proc(s: ^Selection) {
	if s.path != nil {
		delete(s.path)
		s.path = nil
	}
}

// selcore_mask_any reports whether any mask byte is set.
selcore_mask_any :: proc(s: ^Selection) -> bool {
	if s.mask == nil {
		return false
	}
	for i in 0 ..< len(s.mask) {
		if s.mask[i] != 0 {
			return true
		}
	}
	return false
}

// selcore_combine_px folds one covered/uncovered pixel into the mask
// under the pending op. Replace pre-zeroes, so covered always sets.
selcore_combine_px :: proc(s: ^Selection, idx: int, covered: bool) {
	switch s.op {
	case .Replace:
		if covered {
			s.mask[idx] = 1
		}
	case .Add:
		if covered {
			s.mask[idx] = 1
		}
	case .Subtract:
		if covered {
			s.mask[idx] = 0
		}
	case .Inter:
		if !covered {
			s.mask[idx] = 0
		}
	}
}

// selcore_clear_outside zeroes the mask outside the inclusive keep box
// (used by .Inter, whose new shape is empty out there).
selcore_clear_outside :: proc(s: ^Selection, lo_x: int, lo_y: int, hi_x: int, hi_y: int) {
	w := s.img_w
	h := s.img_h
	ax := clamp(lo_x, 0, w - 1)
	bx := clamp(hi_x, 0, w - 1)
	ay := clamp(lo_y, 0, h - 1)
	by := clamp(hi_y, 0, h - 1)
	for y in 0 ..< h {
		base := y * w
		if y < ay || y > by {
			for x in 0 ..< w {
				s.mask[base + x] = 0
			}
		} else {
			for x in 0 ..< ax {
				s.mask[base + x] = 0
			}
			for x in bx + 1 ..< w {
				s.mask[base + x] = 0
			}
		}
	}
}

// selcore_lasso_mark rasterizes one polygon edge into the coverage
// buffer (integer Bresenham, deterministic, auto-close caller-side).
selcore_lasso_mark :: proc(cov: []u8, plo_x: int, plo_y: int, bw: int, bh: int, x0: int, y0: int, x1: int, y1: int) {
	dx := abs(x1 - x0)
	dy := abs(y1 - y0)
	sx := 1
	if x0 > x1 {
		sx = -1
	}
	sy := 1
	if y0 > y1 {
		sy = -1
	}
	err := dx - dy
	x := x0
	y := y0
	for {
		if x >= plo_x && x < plo_x + bw && y >= plo_y && y < plo_y + bh {
			cov[(y - plo_y) * bw + (x - plo_x)] = 1
		}
		if x == x1 && y == y1 {
			break
		}
		e2 := 2 * err
		if e2 > -dy {
			err -= dy
			x += sx
		}
		if e2 < dx {
			err += dx
			y += sy
		}
	}
}

// selcore_fill_masked reads the fill mask with out-of-range treated as
// unmasked (a valid colour source outside the mask dims).
selcore_fill_masked :: proc(mask: []u8, mw: int, mh: int, x: int, y: int) -> bool {
	if x < 0 || y < 0 || x >= mw || y >= mh {
		return false
	}
	idx := y * mw + x
	if idx < 0 || idx >= len(mask) {
		return false
	}
	return mask[idx] != 0
}

// selcore_fill_relax improves pixel (x, y) from neighbour (nx, ny) at
// chamfer cost c. Neighbours outside the bbox contribute distance 0
// when unmasked (their px bytes are untouched originals); unreachable
// neighbours are skipped so sourceless holes keep original values.
selcore_fill_relax :: proc(px: []u8, w: int, h: int, mask: []u8, mw: int, mh: int, dist: []i32, bx0: int, by0: int, bw: int, bh: int, x: int, y: int, nx: int, ny: int, c: i32) {
	nd: i32
	src: int
	if nx >= bx0 && nx < bx0 + bw && ny >= by0 && ny < by0 + bh {
		nd = dist[(ny - by0) * bw + (nx - bx0)]
		src = (ny * w + nx) * 4
	} else if nx >= 0 && ny >= 0 && nx < w && ny < h && !selcore_fill_masked(mask, mw, mh, nx, ny) {
		nd = 0
		src = (ny * w + nx) * 4
	} else {
		return
	}
	di := (y - by0) * bw + (x - bx0)
	cand := nd + c
	if cand < dist[di] {
		dist[di] = cand
		dst := (y * w + x) * 4
		px[dst] = px[src]
		px[dst + 1] = px[src + 1]
		px[dst + 2] = px[src + 2]
		px[dst + 3] = px[src + 3]
	}
}
