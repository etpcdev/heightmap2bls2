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
// - Feather is baked into float weights at capture; the feather=0 path
//   copies exact bytes (that path is the lossless guarantee).
// - Float drag/nudge never touches the grid; stamp commits through the
//   baked weights. One undo snapshot per cut/stamp/delete (never per
//   nudge/drag). Cut-hole fill is edge-extend (nearest unmasked pixel,
//   deterministic chamfer pass) on every layer.
// - Ops are refused while bm_busy (mirror the existing pattern).

// Sel_Kind selects the selection geometry tool (.None = brush mode).
Sel_Kind :: enum {
	None,
	Rect,
	Ellipse,
	Lasso,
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
}

// sel_drag_update extends the live drag (bbox corner or lasso point).
sel_drag_update :: proc(s: ^Selection, x, y: int) {
}

// sel_drag_finish closes the drag (lasso auto-closes) and rasterizes
// into the mask under the pending op, then sets active.
sel_drag_finish :: proc(s: ^Selection) {
}

// sel_invert flips the mask (selected <-> unselected).
sel_invert :: proc(s: ^Selection) {
}

// sel_mask_bbox recomputes the tight bbox of mask != 0.
sel_mask_bbox :: proc(s: ^Selection) -> (found: bool, x0, y0, x1, y1: int) {
	return false, 0, 0, 0, 0
}

// sel_weight returns feathered coverage 0..255 at image (x, y):
// 255 inside, 0 outside, box-falloff ramp over feather px at edges.
sel_weight :: proc(s: ^Selection, x, y: int) -> u8 {
	return 0
}

// sel_edge_fill fills masked rect pixels of px with the nearest
// unmasked pixel value (deterministic chamfer pass). x1/y1 exclusive.
sel_edge_fill :: proc(px: []u8, w, h: int, mask: []u8, mw, mh, x0, y0, x1, y1: int) {
}
