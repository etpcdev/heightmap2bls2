package gui

import "core:c"
import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:strings"
import "core:sync"
import "core:thread"
import rl "vendor:raylib"
import hm "../utils"

// Paintable heightmap editor: click-drag on the 2D heightmap pane raises /
// lowers terrain with a soft brush. Strokes mutate app.hm_img in place
// (native file size): the RGBA grid is the 8-bit display copy and h16
// (when present) is the u16 height truth — every writer updates BOTH via
// paint_set_h. Generate and the voxel worker consume the edited grid
// via the hm_override seam when paint_seq > 0. Undo is stroke-coalesced
// snapshots (push on stroke start, fixed depth, rgba + h16 paired);
// PNG export is Save-As.

PAINT_UNDO_DEPTH :: 30
PAINT_SIZE_MIN   :: 1
PAINT_SIZE_MAX   :: 3000 // 4033px maps need 1000px+ broad strokes
PAINT_STR_MIN    :: 1
PAINT_STR_MAX    :: 100

// paint_wheel_step scales wheel increments with brush size: +/-2 at
// small sizes (precise), up to +/-400 at huge sizes (reaching 1000+
// in ~25 notches instead of hundreds).
paint_wheel_step :: proc(size: int) -> int {
	return clamp(size / 5, 2, 400)
}

ID_PAINT_SIZE :: 20
ID_PAINT_STR  :: 21
ID_PAINT_FLAT :: 45 // unique: ID_PRESET owns 22
ID_SEL_FEATHER :: 28
ID_PROC_SEED  :: 23
ID_PROC_SCALE :: 24
ID_PROC_OCT   :: 25
ID_PROC_ER    :: 26
ID_PROC_SEA   :: 27
ID_PROC_AGE   :: 46
ID_BIOME_BLEND :: 47 // unique (29 is ID_CANVAS_OVERLAY)

PROC_SIZE_MIN :: 16
PROC_SIZE_MAX :: 1024
PROC_SEED_MAX :: 999999999
PROC_SCALE_MIN :: 1
PROC_SCALE_MAX :: 8
PROC_OCT_MIN  :: 1
PROC_OCT_MAX  :: 8
PROC_ER_MIN   :: 0
PROC_ER_MAX   :: 60
PROC_ER_DROPS :: 2000 // droplets per Erosion slider unit (max 120k)
PROC_AGE_MIN  :: 0
PROC_AGE_MAX  :: hm.PROC_FLOW_AGE_MAX
PROC_SEA_MIN  :: 0
PROC_SEA_MAX  :: 100

PAINT_FLAT_MIN :: 0
PAINT_FLAT_MAX :: 255

// Brush_Shape selects the dab footprint for the Height sculpt tools
// (Raise/Lower/Noise): Disc is the classic soft airbrush, Blob unions
// four per-stroke lobes, Ridge stretches along a per-stroke direction,
// Cluster fires a seeded scatter subset (patchy). Smudge/Flat stay
// circular (averaging kernel / plateau guarantee).
Brush_Shape :: enum {
	Disc,
	Blob,
	Ridge,
	Cluster,
}

// Paint_Mode selects the brush behaviour: Raise/Lower sculpt, Smudge
// smooths the terrain toward local averages, Noise roughens it with
// per-pixel random variation (the opposite of smudge), Flat stamps a
// constant brightness (Z/255 plateau, strength ignored).
Paint_Mode :: enum {
	Raise,
	Lower,
	Smudge,
	Noise,
	Flat,
}

// Paint_Target selects the editor tab: Height edits app.hm_img
// (terrain), Colour edits app.cm_img (biome colours), Make generates
// both grids from scratch (procedural, seeded), Flora holds the flora
// post-process options (trees & rocks on the terrain).
Paint_Target :: enum {
	Height,
	Colour,
	Make,
	Flora,
	Caves,
	History,
}

// Biome_Mode selects the colour dab behaviour: Scatter replaces pixels
// with weighted palette picks (patchy, density = strength), Solid lerps
// toward the biome's dominant colour (opaque base coat, opacity = strength).
Biome_Mode :: enum {
	Scatter,
	Solid,
}

// Colour_Source selects which colour grid feeds Generate + preview:
// File is the loaded (and brush-painted) colormap, Biome is the
// generated layer (auto-biome / Make tab). Explicit, never implicit.
Colour_Source :: enum {
	File,
	Biome,
}

// paint_clear drops all edit state. Called when a new heightmap loads and
// from app_free (stacks only; hm_img belongs to the texture path).
// A live paint job is asked to abort (its commit would be stale: the
// seq reset below already guarantees a discard at collection).
paint_clear :: proc(app: ^App) {
	biome_cancel(app)
	for s in app.paint_undo {
		history_snap_release(s)
	}
	clear(&app.paint_undo)
	for s in app.paint_redo {
		history_snap_release(s)
	}
	clear(&app.paint_redo)
	app.paint_seq = 0
	app.edited = false
	app.painting = false
	history_clear(app)
	biome_clear(app)
	bm_clear(app)
	cave_clear_all(app)
	sel_reset(&app.sel_h)
	sel_reset(&app.sel_c)
}

// biome_clear drops colour-layer edit state. Called from paint_clear and
// when a new colormap loads (stale colour undo must never resurrect).
biome_clear :: proc(app: ^App) {
	for s in app.cm_undo {
		history_snap_release(s)
	}
	clear(&app.cm_undo)
	for s in app.cm_redo {
		history_snap_release(s)
	}
	clear(&app.cm_redo)
	app.cm_seq = 0
	app.cm_edited = false
	app.cm_painting = false
	// A new colormap replaces the colour grid: old timeline states would
	// restore pixels belonging to the previous file, so drop the timeline
	// with the colour undo stacks (the height stacks stay as before).
	history_clear(app)
}

// biome_undo_depth caps colour undo memory with the same 64MB budget rule
// as the height layer, parameterized by image size.
biome_undo_depth :: proc(img: ^hm.ImageRGBA) -> int {
	px := img.width * img.height
	if px <= 0 {
		return PAINT_UNDO_DEPTH
	}
	return clamp(64 * 1024 * 1024 / (px * 4), 5, PAINT_UNDO_DEPTH)
}

// bm_reload_texture rebuilds the biome-layer GPU texture on wholesale
// replace (generation at a new size). Headless-safe like the rest.
bm_reload_texture :: proc(app: ^App) {
	if app.bm_img.rgba == nil || !rl.IsWindowReady() {
		return
	}
	if app.bm_tex.id != 0 {
		rl.UnloadTexture(app.bm_tex)
	}
	app.bm_tex = rl.LoadTextureFromImage(
		rl.Image{
			data = raw_data(app.bm_img.rgba),
			width = c.int(app.bm_img.width),
			height = c.int(app.bm_img.height),
			mipmaps = 1,
			format = rl.PixelFormat.UNCOMPRESSED_R8G8B8A8,
		},
	)
}

// bm_clear drops the biome layer + its single backup. Called when a new
// heightmap loads (a heights-derived layer must never outlive its grid)
// and from the Biome view's Clear button (which also flips to File).
bm_clear :: proc(app: ^App) {
	if app.bm_img.rgba != nil {
		delete(app.bm_img.rgba)
		app.bm_img = {}
	}
	if app.bm_tex.id != 0 {
		if rl.IsWindowReady() {
			rl.UnloadTexture(app.bm_tex)
		}
		app.bm_tex = {}
	}
	if app.bm_backup != nil {
		history_snap_release(app.bm_backup)
		app.bm_backup = nil
	}
	if len(app.bm_loaded) > 0 {
		delete(app.bm_loaded)
		app.bm_loaded = ""
	}
	app.bm_seq = 0
	app.bm_edited = false
}

// bm_clear_recorded is the UI "Clear biome layer" action: snapshot the
// pre-clear state in the timeline, clear, then record the nil-biome state.
bm_clear_recorded :: proc(app: ^App) {
	history_ensure_config(&app.history)
	history_ensure_initial(app)
	history_clear_jump_stacks(app)
	bm_clear(app)
	history_record(app, "Clear biome layer", {.Biome})
}

// bm_begin_gen snapshots the current biome grid (single-level undo:
// generations, not strokes).
bm_begin_gen :: proc(app: ^App) {
	if app.bm_img.rgba == nil {
		return
	}
	history_ensure_config(&app.history)
	history_ensure_initial(app)
	history_clear_jump_stacks(app)
	snap := history_retain_current_layer(app, .Biome)
	if app.bm_backup != nil {
		history_snap_release(app.bm_backup)
	}
	app.bm_backup = snap
}

// bm_undo_op restores the previous generation. Single level by design.
bm_undo_op :: proc(app: ^App) -> bool {
	if app.bm_backup == nil {
		return false
	}
	snap := app.bm_backup
	app.bm_backup = nil
	history_ensure_config(&app.history)
	if !app.history.has_current {
		history_ensure_initial(app)
	}
	history_apply_biome_snap(app, snap)
	history_set_current_layer(app, .Biome, snap)
	history_snap_release(snap)
	app.bm_seq += 1
	app.bm_edited = true
	return true
}

// bm_export offers Save-As for the biome layer (source files untouched).
bm_export :: proc(app: ^App) {
	if app.bm_img.rgba == nil {
		app.status = "nothing to export (no biome layer)"
		app.status_ok = false
		return
	}
	if sel, ok := browse_file("Export biome layer", app.cm_path, true); ok {
		if hm.save_image_png(sel, app.bm_img) {
			app.status = strings.clone(strings.concatenate({"exported ", sel}, context.temp_allocator))
			app.status_ok = true
		} else {
			app.status = strings.clone(strings.concatenate({"export failed: ", sel}, context.temp_allocator))
			app.status_ok = false
		}
	} else if dialog_tool() == .None {
		app.status = "no system file picker available — type or paste the path"
		app.status_ok = false
	}
}

// biome_reupload pushes the whole colour grid to the GPU (undo/redo paths).
biome_reupload :: proc(app: ^App) {
	if app.cm_img.rgba == nil || app.cm_tex.id == 0 {
		return
	}
	rl.UpdateTexture(app.cm_tex, raw_data(app.cm_img.rgba))
}

// biome_reupload_rect pushes only the dirty pixel bbox (colour strokes).
biome_reupload_rect :: proc(app: ^App, x0, y0, x1, y1: int) {
	img := &app.cm_img
	if img.rgba == nil || app.cm_tex.id == 0 {
		return
	}
	lo_x := clamp(min(x0, x1), 0, img.width - 1)
	hi_x := clamp(max(x0, x1), 0, img.width - 1)
	lo_y := clamp(min(y0, y1), 0, img.height - 1)
	hi_y := clamp(max(y0, y1), 0, img.height - 1)
	w := hi_x - lo_x + 1
	h := hi_y - lo_y + 1
	buf := make([]u8, w*h*4, context.temp_allocator)
	for y in 0 ..< h {
		src := ((lo_y + y) * img.width + lo_x) * 4
		copy(buf[y*w*4:], img.rgba[src:src + w*4])
	}
	rl.UpdateTextureRec(app.cm_tex, rl.Rectangle{f32(lo_x), f32(lo_y), f32(w), f32(h)}, raw_data(buf))
}

// biome_reload_texture rebuilds the GPU texture when the colour grid is
// replaced wholesale (auto-biome at a new size). UpdateTexture cannot
// change dimensions, so unload + recreate. Headless-safe (see above).
biome_reload_texture :: proc(app: ^App) {
	if app.cm_img.rgba == nil || !rl.IsWindowReady() {
		return
	}
	if app.cm_tex.id != 0 {
		rl.UnloadTexture(app.cm_tex)
	}
	app.cm_tex = rl.LoadTextureFromImage(
		rl.Image{
			data = raw_data(app.cm_img.rgba),
			width = c.int(app.cm_img.width),
			height = c.int(app.cm_img.height),
			mipmaps = 1,
			format = rl.PixelFormat.UNCOMPRESSED_R8G8B8A8,
		},
	)
}

// biome_begin_stroke snapshots the colour grid for undo (one push per
// stroke) and clears the redo stack.
biome_begin_stroke :: proc(app: ^App) {
	if app.cm_img.rgba == nil {
		return
	}
	history_ensure_config(&app.history)
	history_ensure_initial(app)
	history_clear_jump_stacks(app)
	snap := history_retain_current_layer(app, .Colour)
	if len(app.cm_undo) >= biome_undo_depth(&app.cm_img) {
		old := app.cm_undo[0]
		ordered_remove(&app.cm_undo, 0)
		history_snap_release(old)
	}
	append(&app.cm_undo, snap)
	for s in app.cm_redo {
		history_snap_release(s)
	}
	clear(&app.cm_redo)
	// Mirror colour scatter/noise needs a per-stroke seed; only drawn while
	// mirroring is on so the mirror-off random stream is untouched.
	if app.mirror_on {
		app.paint_stroke_seed = rand.int_range(0, 1 << 30)
	}
}

// biome_scatter_dab replaces pixels in the brush disc with weighted biome
// palette picks. Each pixel fires with probability falloff * strength, so
// low strength is patchy and repeat passes enrich the mix.
biome_scatter_dab :: proc(app: ^App, cx, cy: int) {
	img := &app.cm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	t := f32(clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)) / 100.0
	bi := clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)
	r2 := r * r
	den := f32(r + 1)
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			dsq := dx * dx + dy * dy
			if dsq > r2 {
				continue
			}
			w := 0.5 + 0.5 * math.cos(math.PI * f32(math.sqrt(f64(dsq))) / den)
			if rand.float32() > w * t {
				continue
			}
			pr, pg, pb := hm.biome_pick(bi, rand.int_range(0, 100))
			o := (y * img.width + x) * 4
			img.rgba[o] = pr
			img.rgba[o + 1] = pg
			img.rgba[o + 2] = pb
		}
	}
}

// biome_solid_dab lerps the brush disc toward the biome's dominant colour
// (opaque base coat). Strength scales the falloff-weighted mix.
biome_solid_dab :: proc(app: ^App, cx, cy: int) {
	img := &app.cm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	t := f32(clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)) / 100.0
	bi := clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)
	e := hm.BIOME_TABLE[bi]
	r2 := r * r
	den := f32(r + 1)
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			dsq := dx * dx + dy * dy
			if dsq > r2 {
				continue
			}
			w := (0.5 + 0.5 * math.cos(math.PI * f32(math.sqrt(f64(dsq))) / den)) * t
			if w <= 0 {
				continue
			}
			o := (y * img.width + x) * 4
			img.rgba[o] = u8(f32(img.rgba[o]) + (f32(e.sr) - f32(img.rgba[o])) * w)
			img.rgba[o + 1] = u8(f32(img.rgba[o + 1]) + (f32(e.sg) - f32(img.rgba[o + 1])) * w)
			img.rgba[o + 2] = u8(f32(img.rgba[o + 2]) + (f32(e.sb) - f32(img.rgba[o + 2])) * w)
		}
	}
}

biome_stamp :: proc(app: ^App, px, py: int) {
	if img_brush_active(app) {
		img_brush_stamp(app, px, py)
		return
	}
	if app.mirror_on {
		biome_stamp_mirror(app, px, py)
		return
	}
	if app.biome_mode == .Solid {
		biome_solid_dab(app, px, py)
	} else {
		biome_scatter_dab(app, px, py)
	}
}

biome_stamp_segment :: proc(app: ^App, x0, y0, x1, y1: int) {
	dx := x1 - x0
	dy := y1 - y0
	dist := math.sqrt(f64(dx * dx + dy * dy))
	step := max(1, app.paint_size / 3)
	first := 0
	if img_brush_active(app) {
		step = max(1, app.paint_size / 2)
		if dist > 0 {
			first = 1 // click already stamped the start cell
		}
	}
	n := max(1, int(dist / f64(step)))
	for i in first ..= n {
		t := f64(i) / f64(n)
		biome_stamp(app, x0 + int(math.round(f64(dx) * t)), y0 + int(math.round(f64(dy) * t)))
	}
}

// biome_undo_op / biome_redo_op restore colour snapshots and bump cm_seq
// so Generate and the voxel worker pick up the restored grid.
biome_undo_op :: proc(app: ^App) -> bool {
	if len(app.cm_undo) == 0 || app.cm_img.rgba == nil {
		return false
	}
	history_ensure_config(&app.history)
	if !app.history.has_current {
		history_ensure_initial(app)
	}
	cur := history_retain_current_layer(app, .Colour)
	append(&app.cm_redo, cur)
	snap := pop(&app.cm_undo)
	history_apply_colour_snap(app, snap)
	history_set_current_layer(app, .Colour, snap)
	history_snap_release(snap)
	app.cm_seq += 1
	app.cm_edited = true
	return true
}

biome_redo_op :: proc(app: ^App) -> bool {
	if len(app.cm_redo) == 0 || app.cm_img.rgba == nil {
		return false
	}
	history_ensure_config(&app.history)
	if !app.history.has_current {
		history_ensure_initial(app)
	}
	cur := history_retain_current_layer(app, .Colour)
	append(&app.cm_undo, cur)
	snap := pop(&app.cm_redo)
	history_apply_colour_snap(app, snap)
	history_set_current_layer(app, .Colour, snap)
	history_snap_release(snap)
	app.cm_seq += 1
	app.cm_edited = true
	return true
}

// biome_export offers Save-As for the edited colours (source untouched).
biome_export :: proc(app: ^App) {
	if app.cm_img.rgba == nil {
		app.status = "nothing to export (no colormap)"
		app.status_ok = false
		return
	}
	if sel, ok := browse_file("Export edited colormap", app.cm_path, true); ok {
		if hm.save_image_png(sel, app.cm_img) {
			app.status = strings.clone(strings.concatenate({"exported ", sel}, context.temp_allocator))
			app.status_ok = true
		} else {
			app.status = strings.clone(strings.concatenate({"export failed: ", sel}, context.temp_allocator))
			app.status_ok = false
		}
	} else if dialog_tool() == .None {
		app.status = "no system file picker available — type or paste the path"
		app.status_ok = false
	}
}

// biome_handle runs the colour stroke state machine over a canvas rect.
// Mirrors paint_handle (movement-only stamping, resume on re-entry).
biome_handle :: proc(ui: ^UI, app: ^App, r: Rect) {
	if app.cm_img.rgba == nil {
		return
	}
	sel_track_cursor(ui, r, &app.cm_img, .Colour, app.cv_cm)
	// Stamp placement armed: canvas clicks paste the armed stamp at the
	// anchor instead of painting/selecting.
	if app.stamp_place_on {
		stamp_canvas_handle(ui, app, r, .Colour)
		return
	}
	// Selection tool armed: canvas drags select/move instead of painting.
	// First (brush Size/Str boxes must not gate selection).
	if app.sel_c.armed {
		sel_canvas_handle(ui, app, r, .Colour, app.cv_cm)
		return
	}
	if app.paint_size < PAINT_SIZE_MIN || app.paint_strength < PAINT_STR_MIN {
		return
	}
	inner := paint_canvas_inner(r)
	px, py, on_img := canvas_px_at(&app.cm_img, r, app.cv_cm, ui.mouse_pos.x, ui.mouse_pos.y)
	valid := on_img && point_in(ui.mouse_pos, inner)

	if ui.mouse_clicked && valid {
		if app.gen_busy {
			app.status = "generation running (Cancel first)"
			app.status_ok = false
			return
		}
		biome_begin_stroke(app)
		history_set_pending(app, history_colour_stroke_label(app))
		app.cm_painting = true
		app.cm_last_x = px
		app.cm_last_y = py
		app.cm_last_ok = true
		biome_stamp(app, px, py)
		sp := paint_brush_span(app)
		x0, y0, x1, y1 := hm.mirror_expand_bbox(app.cm_img.width, app.cm_img.height, app.mirror_axis, app.mirror_on, px - sp, py - sp, px + sp, py + sp)
		biome_reupload_rect(app, x0, y0, x1, y1)
	} else if ui.mouse_down && app.cm_painting && valid {
		lx, ly := app.cm_last_x, app.cm_last_y
		if !(app.cm_last_ok && px == lx && py == ly) {
			// Held still: no movement, no stamp (prevents 60fps buildup).
			if app.cm_last_ok {
				biome_stamp_segment(app, lx, ly, px, py)
			} else {
				biome_stamp(app, px, py)
			}
			app.cm_last_x = px
			app.cm_last_y = py
			app.cm_last_ok = true
			sp := paint_brush_span(app)
			x0, y0, x1, y1 := hm.mirror_expand_bbox(app.cm_img.width, app.cm_img.height, app.mirror_axis, app.mirror_on, min(lx, px) - sp, min(ly, py) - sp, max(lx, px) + sp, max(ly, py) + sp)
			biome_reupload_rect(app, x0, y0, x1, y1)
		}
	} else if ui.mouse_down && app.cm_painting && !valid {
		// dragged off the image: keep the stroke open, resume on re-entry
		app.cm_last_ok = false
	}
	if !ui.mouse_down && app.cm_painting {
		app.cm_painting = false
		app.cm_seq += 1
		app.cm_edited = true
		history_commit_pending(app, {.Colour})
		app.status = "painted - Generate uses edited colours"
		app.status_ok = true
	}
	// Same wheel bindings as the height brush (shared Size/Str rows).
	// Shift+wheel belongs to canvas zoom (canvas_nav_handle): both read the
	// same per-frame wheel value, so the modifier decides the owner.
	if point_in(ui.mouse_pos, r) {
		w := rl.GetMouseWheelMove()
		shift := rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT)
		if w != 0 && !shift {
			if rl.IsKeyDown(rl.KeyboardKey.LEFT_CONTROL) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_CONTROL) {
				app.paint_strength = clamp(app.paint_strength + int(w) * 2, PAINT_STR_MIN, PAINT_STR_MAX)
			} else {
				app.paint_size = clamp(app.paint_size + int(w) * paint_wheel_step(app.paint_size), PAINT_SIZE_MIN, PAINT_SIZE_MAX)
			}
		}
	}
}

// Biome_Kind tags which entry point owns a paint job (commit captions
// differ; the paint itself is the same zoned painter either way).
Biome_Kind :: enum {
	Auto, // Auto-biome button: live heights, fixed seed, theme caption
	Make, // Make-tab Generate: fresh heights, proc seed, seed caption
}

// Biome_Job carries one zoned paint across the worker thread boundary.
// The worker fills `out` from the cloned heights; the main thread
// (biome_finish) swaps it into the biome layer. Only plain data crosses:
// no App pointer, no GL calls — the GUI never blocks. paint_seq guards
// staleness: any heights change after launch (strokes, new load, new
// Make) moves it, and the commit discards instead of painting old
// heights over a new grid.
Biome_Job :: struct {
	kind:      Biome_Kind,
	w:         int,
	h:         int,
	base:      int,
	second:    int, // secondary blend theme index
	blend:     int, // blend band width percent (0 = off)
	seed:      int,
	theme:     string, // heap clone (Auto caption; Make ignores it)
	hs:        []f32, // heap-cloned heights (worker frees after paint)
	out:       []u8, // worker-filled RGBA (main frees on discard)
	height_ref:  f32, // painter height scale (app.hm_height_ref; 0 reads as 1)
	paint_seq: int, // app.paint_seq at launch (staleness guard)
	cancel:    bool, // GUI thread sets (atomically); worker polls per row
	cancelled: bool, // worker sets on abort (main reads after join)
}

// biome_launch snapshots undo + heights on the main thread and starts
// the paint worker. Caller checked !app.bm_busy and a loaded heightmap.
// The sync prelude (validation, undo snapshot) matches the old
// synchronous apply exactly; only the paint itself went async.
biome_launch :: proc(app: ^App, kind: Biome_Kind) {
	if app.gen_busy {
		app.status = "generation running (Cancel first)"
		app.status_ok = false
		return
	}
	w, h := app.hm_img.width, app.hm_img.height
	if w <= 0 || h <= 0 {
		return
	}
	// Capture the pre-action timeline state before the worker starts; the
	// timeline entry for the committed paint is appended on biome_finish.
	history_ensure_config(&app.history)
	history_ensure_initial(app)
	history_clear_jump_stacks(app)
	// Undo snapshot now (single-level, generations not strokes): the
	// backup belongs to the pre-launch grid whatever commits later.
	if app.bm_img.rgba != nil && app.bm_img.width == w && app.bm_img.height == h {
		bm_begin_gen(app)
	} else {
		if app.bm_img.rgba != nil {
			delete(app.bm_img.rgba)
			app.bm_img = {}
		}
		if app.bm_backup != nil {
			history_snap_release(app.bm_backup)
			app.bm_backup = nil
		}
	}
	job := new(Biome_Job)
	job.kind = kind
	job.w = w
	job.h = h
	job.base = clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)
	job.second = clamp(app.biome_sec, 0, hm.BIOME_COUNT - 1)
	job.blend = clamp(app.biome_blend, 0, hm.BIOME_BLEND_MAX)
	job.seed = app.proc_seed if kind == .Make else hm.BIOME_PAINT_SEED
	job.theme = strings.clone(hm.BIOME_TABLE[job.base].name)
	job.paint_seq = app.paint_seq
	job.height_ref = app.hm_height_ref
	job.hs = make([]f32, w*h)
	if hf, hf_ok := hm.heights_f32_from_image(app.hm_img); hf_ok {
		copy(job.hs, hf)
		delete(hf)
	}
	job.out = make([]u8, w*h*4)
	app.bm_job = job
	app.bm_thread = thread.create_and_start_with_data(job, biome_worker)
	app.bm_busy = true
	app.status = strings.clone("painting biome layer... (Cancel to abort)")
	app.status_ok = true
}

// biome_worker runs the zoned painter off the GUI thread. No App state,
// no GL calls; buffers are main-allocated and cross ownership on finish.
biome_worker :: proc(data: rawptr) {
	job := (^Biome_Job)(data)
	hm.biome_paint(job.hs, job.w, job.h, job.base, job.seed, job.out, &job.cancel, nil, job.height_ref,
		hm.Biome_Blend{secondary = job.second, width = job.blend})
	delete(job.hs)
	job.hs = nil
	if sync.atomic_load(&job.cancel) {
		// Aborted: the partial grid must never commit (determinism:
		// only whole paints land, so output is always byte-identical
		// to a synchronous run with the same inputs).
		delete(job.out)
		job.out = nil
		job.cancelled = true
	}
}

// biome_cancel asks a live job to abort at its next row boundary. The
// per-frame poll collects it; nothing blocks.
biome_cancel :: proc(app: ^App) {
	if app.bm_busy && app.bm_job != nil {
		sync.atomic_store(&app.bm_job.cancel, true)
	}
}

// biome_poll collects a finished worker (commit stays on the main
// thread). Called once per frame next to refresh_voxel.
biome_poll :: proc(app: ^App) {
	// Esc hierarchy for selection state (re-docks when it consumes the
	// key; see sel_esc_handle). Runs here because frame() owns Esc and
	// this is the earliest per-frame hook owned by this file.
	sel_esc_handle(app)
	if !app.bm_busy {
		return
	}
	if !thread.is_done(app.bm_thread) {
		return
	}
	biome_finish(app)
}

// biome_finish joins the worker and either commits the painted grid
// (whole, uncancelled, heights untouched since launch) or discards it.
// Main thread only; call after is_done (app_free joins first instead).
biome_finish :: proc(app: ^App) {
	thread.join(app.bm_thread)
	thread.destroy(app.bm_thread)
	app.bm_thread = nil
	app.bm_busy = false
	job := app.bm_job
	app.bm_job = nil
	stale := app.paint_seq != job.paint_seq ||
		app.hm_img.rgba == nil ||
		app.hm_img.width != job.w || app.hm_img.height != job.h
	if job.cancelled || stale {
		if job.out != nil {
			delete(job.out)
		}
		if job.hs != nil {
			delete(job.hs)
		}
		if job.cancelled {
			app.status = strings.clone("biome paint cancelled")
		} else {
			app.status = strings.clone("biome paint discarded (heights changed)")
		}
		app.status_ok = false
	} else {
		// Commit: the old grid was already backed up at launch, so the
		// swap is the whole undoable step. Sizes match by construction
		// (stale check above), no wholesale realloc needed.
		old_w, old_h := app.bm_img.width, app.bm_img.height
		if app.bm_img.rgba != nil {
			delete(app.bm_img.rgba)
		}
		app.bm_img = hm.ImageRGBA{width = job.w, height = job.h, pixel_bytes = 4, rgba = job.out}
		if old_w != job.w || old_h != job.h {
			app.cv_bm = hm.canvas_view_reset() // new size: fit the zoom again
		}
		job.out = nil // ownership moved to the layer
		bm_reload_texture(app)
		app.bm_seq += 1
		app.bm_edited = true
		app.colour_source = .Biome
		delete(app.bm_loaded)
		blended := job.blend > 0 && job.second != job.base
		sec_name := hm.BIOME_TABLE[clamp(job.second, 0, hm.BIOME_COUNT - 1)].name
		suffix := " - Biome layer feeds Generate" if app.gen_colour == .File else ""
		if job.kind == .Auto {
			if blended {
				app.bm_loaded = strings.clone(fmt.tprintf("auto-biome (%s + %s, %d%%)", job.theme, sec_name, job.blend))
				app.status = strings.clone(fmt.tprintf("auto-biome painted (%s + %s, %d%% band)%s", job.theme, sec_name, job.blend, suffix))
			} else {
				app.bm_loaded = strings.clone(fmt.tprintf("auto-biome (%s)", job.theme))
				app.status = strings.clone(fmt.tprintf("auto-biome painted (%s)%s", job.theme, suffix))
			}
			history_record(app, history_auto_biome_label(job.base, job.blend, job.second), {.Biome})
		} else {
			if blended {
				app.bm_loaded = strings.clone(fmt.tprintf("make (seed %d, %s + %s %d%%)", job.seed, job.theme, sec_name, job.blend))
				app.status = strings.clone(fmt.tprintf("biome layer painted (seed %d; %s + %s, %d%% band)%s", job.seed, job.theme, sec_name, job.blend, suffix))
			} else {
				app.bm_loaded = strings.clone(fmt.tprintf("make (seed %d)", job.seed))
				app.status = strings.clone(fmt.tprintf("biome layer painted (seed %d)%s", job.seed, suffix))
			}
			idx := app.history.pending_make_idx
			if idx >= 0 && idx == len(app.history.entries) - 1 {
				history_amend_entry_layer(app, idx, .Biome)
				app.history.pending_make_idx = -1
			} else {
				history_record(app, history_make_label(job.base, job.seed, job.blend, job.second), {.Biome})
				app.history.pending_make_idx = -1
			}
		}
		app.status_ok = true
	}
	delete(job.theme)
	if job.hs != nil {
		delete(job.hs)
	}
	free(job)
}

// autobiome_apply paints the SEPARATE biome layer (never the loaded
// colormap) from the live heights using the zoned painter, then selects
// the Biome source so Generate + preview follow it. One-undo revert
// via the single backup. Deterministic: fixed seed, same heights in.
// Async: returns immediately; the worker commits on completion.
autobiome_apply :: proc(app: ^App) {
	if app.gen_busy {
		app.status = "generation running (Cancel first)"
		app.status_ok = false
		return
	}
	if app.hm_img.rgba == nil {
		app.status = "auto-biome needs a heightmap"
		app.status_ok = false
		return
	}
	w, h := app.hm_img.width, app.hm_img.height
	if w <= 0 || h <= 0 {
		return
	}
	if app.bm_busy {
		app.status = "biome paint already running (Cancel first)"
		app.status_ok = false
		return
	}
	biome_launch(app, .Auto)
}

// paint_reload_texture rebuilds the height GPU texture when the grid is
// replaced wholesale (procedural generation at a new size). Mirrors
// biome_reload_texture: UpdateTexture cannot change dimensions.
// Headless-safe: no window means no GL upload (grids stay testable).
paint_reload_texture :: proc(app: ^App) {
	if app.hm_img.rgba == nil || !rl.IsWindowReady() {
		return
	}
	if app.hm_tex.id != 0 {
		rl.UnloadTexture(app.hm_tex)
	}
	app.hm_tex = rl.LoadTextureFromImage(
		rl.Image{
			data = raw_data(app.hm_img.rgba),
			width = c.int(app.hm_img.width),
			height = c.int(app.hm_img.height),
			mipmaps = 1,
			format = rl.PixelFormat.UNCOMPRESSED_R8G8B8A8,
		},
	)
}

// procgen_apply builds a heightmap + colormap from scratch: the selected
// biome's recipe (landforms) drives seeded fBm/ridged heights, droplet
// hydraulic erosion carves valleys, a talus finish stabilizes slopes,
// then themed auto-biome colours scatter from the proc seed. Both grids
// are undoable (one snapshot per layer). Deterministic: the same
// settings always yield the same grids (byte-identical saves).
procgen_apply :: proc(app: ^App) {
	if app.gen_busy {
		app.status = "generation running (Cancel first)"
		app.status_ok = false
		return
	}
	if app.bm_busy {
		app.status = "biome paint already running (Cancel first)"
		app.status_ok = false
		return
	}
	size := clamp(app.proc_size, PROC_SIZE_MIN, PROC_SIZE_MAX)
	history_ensure_config(&app.history)
	history_ensure_initial(app)
	history_clear_jump_stacks(app)
	recipe := hm.PROC_RECIPES[clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)]
	sea_user := (50 - f32(clamp(app.proc_sea, PROC_SEA_MIN, PROC_SEA_MAX))) / 50 * 0.2
	hs := hm.procgen_heights2(size, app.proc_seed, recipe, app.proc_octaves,
		f32(clamp(app.proc_scale, PROC_SCALE_MIN, PROC_SCALE_MAX)) / 3, sea_user)
	defer delete(hs)
	hm.proc_apply_continental_mask(hs, size, size, app.proc_mask, app.proc_seed, recipe.amp)
	hm.proc_erode_hydraulic(hs, size, size,
		clamp(app.proc_erosion, PROC_ER_MIN, PROC_ER_MAX),
		clamp(app.proc_age, PROC_AGE_MIN, PROC_AGE_MAX),
		u64(app.proc_seed + 1) * 0x9E3779B97F4A7C15 + 0x12345)
	hm.proc_erode(hs, size, size, 5)
	app.hm_height_ref = hm.procgen_stretch_peak(hs)
	// Make's Sea slider shaped the height field (sub-sea terrain clamps to
	// the floor); derive the explicit water level from the generated sea
	// line so flora/preview/plane match this map instead of a stale level.
	app.water_auto = false
	app.water_pct = hm.water_auto_pct_f32(hs)

	// Heights: snapshot the old grid when one exists, then swap.
	if app.hm_img.rgba != nil {
		paint_begin_stroke(app)
		delete(app.hm_img.rgba)
		if app.hm_img.h16 != nil {
			delete(app.hm_img.h16)
		}
	}
	app.hm_img = hm.ImageRGBA{width = size, height = size, pixel_bytes = 4, rgba = make([]u8, size*size*4), h16 = make([]u16, size*size)}
	for i in 0 ..< size * size {
		// Stretched field is the height truth: u16 first, the display
		// byte derives from it (pair never diverges).
		h := u16(clamp(hs[i], 0, 1) * 65535 + 0.5)
		paint_set_h(&app.hm_img, i, h)
		app.hm_img.rgba[i*4+3] = 255
	}
	paint_reload_texture(app)
	app.paint_seq += 1
	app.edited = true
	history_record(app, history_make_label(app.biome_idx, app.proc_seed, app.biome_blend, app.biome_sec), {.Height})
	app.history.pending_make_idx = len(app.history.entries) - 1

	// Colours: zoned biome paint over the new heights into the SEPARATE
	// biome layer (loaded colormap untouched), seeded from the proc seed.
	// Async like Auto-biome: the heights above are already swapped in,
	// the paint commits when the worker lands. (Entry guard above
	// guarantees no live job here.)
	biome_launch(app, .Make)
	app.status = fmt.tprintf("generated %dx%d map (seed %d) - painting biome layer...", size, size, app.proc_seed)
	app.status_ok = true
}

// procgen_undo reverts a generation in one press (heights then the
// biome layer: both snapshots belong to the same Generate call when
// nothing was painted in between).
procgen_undo :: proc(app: ^App) -> bool {
	h_ok := paint_undo_op(app)
	c_ok := bm_undo_op(app)
	return h_ok || c_ok
}

// biome_menu_rect anchors the theme dropdown under its button (2-column
// grid, one row per pair, clamped inside the window).
biome_menu_rect :: proc(app: ^App) -> Rect {
	b := app.biome_btn_rect
	rows := (hm.BIOME_COUNT + 1) / 2
	x := min(b.x, int(rl.GetScreenWidth()) - 2 * 160 - 8)
	y := min(b.y + b.h, int(rl.GetScreenHeight()) - rows * 26 - 8)
	return Rect{x = x, y = y, w = 2 * 160, h = rows * 26}
}

// biome_menu_draw renders the theme list last (on top).
// Selecting sets the shared theme (Colour tab grid mirrors it). Keyboard:
// arrows move the highlight (2-column grid: Up/Down step a row, Left/Right a
// column), Enter picks, Esc closes (frame handles Esc).
biome_menu_draw :: proc(ui: ^UI, app: ^App) {
	r := biome_menu_rect(app)
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)
	sel := clamp(app.biome_sel, 0, hm.BIOME_COUNT - 1)
	target_sec := app.biome_menu_sec
	cur_target := clamp(app.biome_sec if target_sec else app.biome_idx, 0, hm.BIOME_COUNT - 1)
	// 2-column grid: Up/Down move a row (±2), Left/Right a column (±1).
	// Clamped, not wrapped: a wrap would jump half the list in one key.
	if rl.IsKeyPressed(rl.KeyboardKey.DOWN) && sel + 2 < hm.BIOME_COUNT {
		sel = menu_step(sel, 2, hm.BIOME_COUNT)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.UP) && sel - 2 >= 0 {
		sel = menu_step(sel, -2, hm.BIOME_COUNT)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.RIGHT) && sel + 1 < hm.BIOME_COUNT {
		sel = menu_step(sel, 1, hm.BIOME_COUNT)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.LEFT) && sel - 1 >= 0 {
		sel = menu_step(sel, -1, hm.BIOME_COUNT)
	}
	app.biome_sel = sel
	if rl.IsKeyPressed(rl.KeyboardKey.ENTER) || rl.IsKeyPressed(rl.KeyboardKey.KP_ENTER) {
		if target_sec {
			app.biome_sec = sel
		} else {
			app.biome_idx = sel
		}
		app.biome_menu_open = false
		return
	}
	for i in 0 ..< hm.BIOME_COUNT {
		row := i / 2
		col := i % 2
		b := Rect{x = r.x + col * 160, y = r.y + row * 26, w = 160, h = 26}
		if point_in(ui.mouse_pos, b) {
			app.biome_sel = i
		}
		bg := col_field_bg
		fg := col_text_dim
		if cur_target == i {
			bg = col_accent
			fg = col_white
		}
		if button(ui, b, hm.BIOME_TABLE[i].name, bg, fg) {
			if target_sec {
				app.biome_sec = i
			} else {
				app.biome_idx = i
			}
			app.biome_menu_open = false
		}
		if i == app.biome_sel {
			draw_focus_ring(b) // keyboard highlight, same amber as the fields
		}
		rl.DrawRectangle(c.int(b.x + 5), c.int(b.y + 7), 12, 12,
			rl.Color{hm.BIOME_TABLE[i].sr, hm.BIOME_TABLE[i].sg, hm.BIOME_TABLE[i].sb, 255})
	}
}

// make_tab draws the procedural generator tab: theme dropdown, seed row
// with Dice, size buttons, Scale/Octaves/Erosion/Sea sliders, Generate.
make_tab :: proc(ui: ^UI, app: ^App, r: Rect, y0: int) {
	y := y0
	// Theme dropdown (modal list of all biomes, drawn last).
	draw_label("Theme", r.x + 8, y + 4, col_text_dim)
	cur := hm.BIOME_TABLE[clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)].name
	app.biome_btn_rect = Rect{x = r.x + 72, y = y, w = r.w - 72 - 8, h = 24}
	if button(ui, app.biome_btn_rect, cur,
		col_accent if app.biome_menu_open else col_field_bg,
		col_white if app.biome_menu_open else col_text) {
		app.biome_menu_open = !app.biome_menu_open
		app.biome_menu_sec = false
		if app.biome_menu_open {
			app.preset_menu_open = false
			app.biome_sel = clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)
		}
	}
	tip_rect(ui, app.biome_btn_rect, "Choose the Make/Auto-biome theme. Arrow keys move (Left/Right picks a column), Enter selects, Esc closes.")
	y += 30

	// Seed row: int_box + Dice (sliders are useless across 1e9 values).
	draw_label("Seed", r.x + 8, y + 4, col_text_dim)
	seed_box := Rect{x = r.x + 72, y = y, w = 130, h = 24}
	int_box(ui, ID_PROC_SEED, seed_box, &app.proc_seed, 0, PROC_SEED_MAX, true,
		tip = "Noise and colour seed. Same seed + sliders + mask = same map.")
	tip_rect(ui, Rect{x = r.x + 8, y = y, w = 64, h = 24}, "Noise and colour seed. Same seed + sliders + mask = same map.")
	if button(ui, Rect{x = r.x + 210, y = y, w = 80, h = 24}, "Dice", col_field_bg, col_text,
		tip = "Randomise the Make seed.") {
		app.proc_seed = rand.int_range(0, PROC_SEED_MAX + 1)
	}
	y += 30

	// Size buttons (square maps).
	draw_label("Size", r.x + 8, y + 4, col_text_dim)
	sizes := [3]int{256, 512, 1024}
	size_tips := [3]string{
		"Generate a 256x256 map (fastest, coarsest detail).",
		"Generate a 512x512 map (balanced default).",
		"Generate a 1024x1024 map (finest detail, heaviest).",
	}
	for i in 0 ..< 3 {
		b := Rect{x = r.x + 72 + i * 72, y = y, w = 68, h = 24}
		bg := col_field_bg
		fg := col_text_dim
		if app.proc_size == sizes[i] {
			bg = col_accent
			fg = col_white
		}
		if button(ui, b, fmt.tprintf("%d", sizes[i]), bg, fg, tip = size_tips[i]) {
			app.proc_size = sizes[i]
		}
	}
	y += 30

	// Continental mask menu: full 2-column grid of every preset (all names
	// fit the editor width; 8 rows for 15 entries). Selected slot is accent.
	draw_label("Mask", r.x + 8, y + 4, col_text_dim)
	mask_tips := [hm.PROC_MASK_COUNT]string{
		"Continental mask Off: no mask (free fBm landforms).",
		"Continental mask Island: one central island with a wide coastal shelf.",
		"Archipelago: seeded clumps of main islands plus satellite islets and open water.",
		"Coastline: land on one side of a wavy shoreline (was Peninsula).",
		"Continent: large landmass with bays, peninsulas and a river-like inlet.",
		"Atoll: broad ring island around a central lagoon.",
		"Twin Continents: two separated landmasses with a sea strait.",
		"Fjords: large landmass cut by broad sea inlets.",
		"Rift: a wide sea channel splitting the land in two.",
		"Inland Sea: outer land ring around a central inland sea.",
		"Scattered Isles: many varied-size islands, some loosely clustered, varied spacing.",
		"Mountain Range: forces a tall elongated mountain spine with several peaks across the map.",
		"Volcano: forces a tall conical volcano with a central crater depression and radial ridges.",
		"Canyon: high plateau carved by a deep winding canyon with steep walls.",
		"Mesas: flat-topped stepped mesas and plateaus with cliffs and terraces.",
	}
	mw := (r.w - 72 - 8 - 4) / 2
	for i in 0 ..< hm.PROC_MASK_COUNT {
		col := i % 2
		row := i / 2
		b := Rect{x = r.x + 72 + col * (mw + 4), y = y + row * 26, w = mw, h = 24}
		bg := col_field_bg
		fg := col_text_dim
		if int(app.proc_mask) == i {
			bg = col_accent
			fg = col_white
		}
		if button(ui, b, hm.PROC_MASK_NAMES[i], bg, fg, tip = mask_tips[i]) {
			app.proc_mask = hm.Proc_Mask(i)
		}
	}
	y += ((hm.PROC_MASK_COUNT + 1) / 2) * 26 + 4

	paint_slider_row(ui, "Scale", &app.proc_scale, ID_PROC_SCALE, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PROC_SCALE_MIN, PROC_SCALE_MAX, 72,
		tip = "Terrain feature scale 1-8 (larger = broader landforms).")
	y += 30
	paint_slider_row(ui, "Octaves", &app.proc_octaves, ID_PROC_OCT, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PROC_OCT_MIN, PROC_OCT_MAX, 72,
		tip = "fBm noise octaves 1-8 (more = finer detail).")
	y += 30
	paint_slider_row(ui, "Erosion", &app.proc_erosion, ID_PROC_ER, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PROC_ER_MIN, PROC_ER_MAX, 72,
		tip = "Hydraulic erosion strength 0-60.")
	y += 30
	paint_slider_row(ui, "Age", &app.proc_age, ID_PROC_AGE, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PROC_AGE_MIN, PROC_AGE_MAX, 72,
		tip = "Flow/river erosion age 0-60 (0 = classic droplets, >0 = rivers).")
	y += 30
	paint_slider_row(ui, "Sea", &app.proc_sea, ID_PROC_SEA, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PROC_SEA_MIN, PROC_SEA_MAX, 72,
		tip = "Water table 0-100 (50 neutral, 100 flooded).")
	y += 44 // room for the Water-level row's own label above its slider
	// Shared Water level control: Make derives it from Sea's generated map
	// on Generate map; it can also be overridden here like on the main panel.
	water_level_row(ui, app, ID_WATER_MAKE, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24})
	y += 34

	if button(ui, Rect{x = r.x + 8, y = y, w = 200, h = 28}, "Generate map" if !app.bm_busy else "Cancel", col_accent if !app.bm_busy else col_danger, col_white,
		tip = "Cancel the running Make generation." if app.bm_busy else "Generate height + biome grids from the Make settings (replaces both; single undo).") {
		if app.bm_busy {
			biome_cancel(app)
		} else {
			procgen_apply(app)
		}
	}
	y += 34
	if button(ui, Rect{x = r.x + 8, y = y, w = 80, h = 24}, "Undo", col_field_bg, col_text,
		tip = "Undo the last Make generation (heights + biome layer).") {
		if app.bm_busy {
			app.status = "biome paint running (Cancel first)"
			app.status_ok = false
		} else if !procgen_undo(app) {
			app.status = "nothing to undo"
			app.status_ok = false
		}
	}
	if app.edited || app.cm_edited {
		draw_label("*edited", r.x + 96, y + 4, col_warn)
	}
	y += 30
	draw_label("replaces height + colour grids", r.x + 8, y, col_text_dim)
	y += 20
	draw_label("same seed + sliders = same map", r.x + 8, y, col_text_dim)
	y += 20
	draw_label("Age 0 = classic droplets, >0 = rivers", r.x + 8, y, col_text_dim)
	y += 18
	if app.biome_blend > 0 {
		sec := clamp(app.biome_sec, 0, hm.BIOME_COUNT - 1)
		draw_label(fmt.tprintf("Blend: +%s (%d%%)", hm.BIOME_TABLE[sec].name, app.biome_blend), r.x + 8, y, col_text_dim)
	} else {
		draw_label("Blend: off (Colour tab)", r.x + 8, y, col_text_dim)
	}
}

// flora_tab holds the flora post-process options (trees & rocks): enable
// checkbox, Density slider (same slider+number row as the Make tab's
// Scale/Octaves rows), the shared Make-theme biome readout, the live
// flora estimate from the preview, and a short help pair.
flora_tab :: proc(ui: ^UI, app: ^App, r: Rect, y0: int) {
	y := y0
	checkbox(ui, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 20}, "Flora (trees & rocks)", &app.flora,
		tip = "Scatter brick-built trees and rocks on the generated terrain (runs after terrain edits).")
	y += 30
	checkbox(ui, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 20}, "No-collide decor (walk through)", &app.no_collide_flora,
		tip = "Emit flora/decor bricks with collision off so the player can walk through them.")
	y += 30

	paint_slider_row(ui, "Density", &app.flora_density, ID_FLORA_DENSITY, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, SLIDER_FLORA_DENSITY_MIN, SLIDER_FLORA_DENSITY_MAX, 72,
		tip = "Flora density percent 1-100 (lower thins the scattered trees and rocks).")
	y += 30

	cur := hm.BIOME_TABLE[clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)].name
	draw_label(fmt.tprintf("Biome: %s (Make theme)", cur), r.x + 8, y, col_text_dim)
	y += 20

	// Live flora estimate from the preview ("--" when flora is off or
	// the preview is unknown/stale: no model yet, a rebuild pending or
	// running). Stale reads pv_built_key vs pv_key, the same gate the
	// 3D pane's estimate text uses implicitly via refresh_voxel.
	fresh := app.flora && app.est_text != "" && !app.pv_busy && app.pv_built_key == app.pv_key
	if fresh {
		draw_label(fmt.tprintf("Flora: ~%d bricks", app.pv.est_flora), r.x + 8, y, col_text)
	} else {
		draw_label("Flora: --", r.x + 8, y, col_text)
	}
	y += 20
	if fresh && app.pv.est_flora > hm.FLORA_WARN_BRICKS {
		draw_label("heavy: lower density", r.x + 8, y, col_warn)
		y += 20
	}
	draw_label("scattered on the generated terrain;", r.x + 8, y, col_text_dim)
	y += 20
	draw_label("steep spots stay bare", r.x + 8, y, col_text_dim)
}
// preview_fit maps an image onto a pane's inner rect (same math as
// draw_preview): returns the uniform scale plus the letterbox origin.
preview_fit :: proc(img: ^hm.ImageRGBA, inner: Rect) -> (scale, ox, oy: f32) {
	fit_w := f32(inner.w) / f32(img.width)
	fit_h := f32(inner.h) / f32(img.height)
	scale = math.min(fit_w, fit_h)
	ox = f32(inner.x) + (f32(inner.w) - f32(img.width) * scale) / 2
	oy = f32(inner.y) + (f32(inner.h) - f32(img.height) * scale) / 2
	return scale, ox, oy
}

// paint_reupload pushes the whole grid to the GPU texture in place
// (undo/redo paths, where everything may have changed).
paint_reupload :: proc(app: ^App) {
	if app.hm_img.rgba == nil || app.hm_tex.id == 0 {
		return
	}
	rl.UpdateTexture(app.hm_tex, raw_data(app.hm_img.rgba))
}

// paint_reupload_rect pushes only the dirty pixel bbox (brush strokes).
// A full Unload/Load per dab churned a VRAM alloc + raylib log line every
// frame on large heightmaps; this uploads just the bbox, synchronously,
// from a temp row-gathered buffer.
paint_reupload_rect :: proc(app: ^App, x0, y0, x1, y1: int) {
	img := &app.hm_img
	if img.rgba == nil || app.hm_tex.id == 0 {
		return
	}
	lo_x := clamp(min(x0, x1), 0, img.width - 1)
	hi_x := clamp(max(x0, x1), 0, img.width - 1)
	lo_y := clamp(min(y0, y1), 0, img.height - 1)
	hi_y := clamp(max(y0, y1), 0, img.height - 1)
	w := hi_x - lo_x + 1
	h := hi_y - lo_y + 1
	buf := make([]u8, w*h*4, context.temp_allocator)
	for y in 0 ..< h {
		src := ((lo_y + y) * img.width + lo_x) * 4
		copy(buf[y*w*4:], img.rgba[src:src + w*4])
	}
	rl.UpdateTextureRec(app.hm_tex, rl.Rectangle{f32(lo_x), f32(lo_y), f32(w), f32(h)}, raw_data(buf))
}

// paint_brush_span returns the brush radius expanded by one pixel (the
// maximum extent a dab centred at (px, py) can touch).
paint_brush_span :: proc(app: ^App) -> int {
	r := app.paint_size
	if r < PAINT_SIZE_MIN {
		r = PAINT_SIZE_MIN
	}
	if r > PAINT_SIZE_MAX {
		r = PAINT_SIZE_MAX
	}
	return r + 1
}

// paint_undo_depth caps undo memory: a 1024² canvas costs 4MB per
// snapshot (6MB with the paired h16), so big images get fewer
// (min 5, max PAINT_UNDO_DEPTH).
paint_undo_depth :: proc(app: ^App) -> int {
	px := app.hm_img.width * app.hm_img.height
	if px <= 0 {
		return PAINT_UNDO_DEPTH
	}
	bpp := 4
	if app.hm_img.h16 != nil {
		bpp = 6
	}
	return clamp(64 * 1024 * 1024 / (px * bpp), 5, PAINT_UNDO_DEPTH)
}

// paint_begin_stroke snapshots the grid for undo (stroke-coalesced: one
// push per stroke, not per dab) and clears the redo stack. Dabs are
// cumulative: every dab applies fully, even over just-painted pixels.
// It also rolls the per-stroke shape dice (ridge angle, blob lobe
// layout, cluster seed) so each stroke reads as fresh terrain.
paint_begin_stroke :: proc(app: ^App) {
	if app.hm_img.rgba == nil {
		return
	}
	history_ensure_config(&app.history)
	history_ensure_initial(app)
	history_clear_jump_stacks(app)
	snap := history_retain_current_layer(app, .Height)
	history_legacy_push_height(app, snap)
	history_snap_release(snap)
	app.paint_stroke_seed = rand.int_range(0, 1 << 30)
	app.paint_ridge_ang = rand.float32() * math.PI
	for k in 0 ..< 4 {
		a := rand.float32() * 2 * math.PI
		m := rand.float32() * 0.5
		app.paint_blob_fx[k] = math.cos(a) * m
		app.paint_blob_fy[k] = math.sin(a) * m
	}
}

// brush_weight returns the 0..1 dab multiplier at offset (dx, dy) inside
// radius r for the active shape. Disc is the cosine falloff; the others
// reshape it (all bounded by the disc, so the cursor ring stays honest).
brush_weight :: proc(app: ^App, dx, dy, r: int) -> f32 {
	den := f32(r + 1)
	dist := f32(math.sqrt(f64(dx * dx + dy * dy)))
	base := 0.5 + 0.5 * math.cos(math.PI * dist / den)
	switch app.brush_shape {
	case .Disc:
		return base
	case .Blob:
		best := f32(0)
		lr := 0.55 * f32(r) + 1
		for k in 0 ..< 4 {
			lx := f32(dx) - app.paint_blob_fx[k] * f32(r)
			ly := f32(dy) - app.paint_blob_fy[k] * f32(r)
			d := math.sqrt(lx * lx + ly * ly) / lr
			if d > 1 {
				continue
			}
			w := 0.5 + 0.5 * math.cos(math.PI * d)
			best = max(best, w)
		}
		return best
	case .Ridge:
		c := math.cos(app.paint_ridge_ang)
		s := math.sin(app.paint_ridge_ang)
		du := (f32(dx) * c + f32(dy) * s) / f32(r)
		dv := (-f32(dx) * s + f32(dy) * c) / (0.35 * f32(r) + 1)
		e := du * du + dv * dv
		if e > 1 {
			return 0
		}
		return 0.5 + 0.5 * math.cos(math.PI * math.sqrt(e))
	case .Cluster:
		if base <= 0 {
			return 0
		}
		h := u32(dx * 374761393 + dy * 668265263 + app.paint_stroke_seed * 974711)
		h = (h ~ (h >> 13)) * 1274126177
		t := f32(h & 0xffff) / 65535.0
		dens := 0.25 + 0.75 * f32(clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)) / 100.0
		if t < base * dens {
			return base
		}
		return 0
	}
	return base
}

// paint_set_h writes one height pixel from the u16 truth: h16 plus the
// derived 8-bit display copy (v = h*255/65535, rounded — exact for
// legacy v*257 values). Every height writer routes through here so the
// pair never diverges. On legacy grids (h16 == nil) it writes the
// display byte only.
paint_set_h :: proc(img: ^hm.ImageRGBA, idx: int, h: u16) {
	if img.h16 != nil && idx < len(img.h16) {
		img.h16[idx] = h
	}
	g := u8((u32(h) * 255 + 32767) / 65535)
	o := idx * 4
	img.rgba[o] = g
	img.rgba[o + 1] = g
	img.rgba[o + 2] = g
}

// paint_dab stamps the soft brush once at pixel (cx, cy). Cosine falloff,
// clamped to 0..255, RGB kept equal (grey) so height reads stay exact.
paint_dab :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := app.paint_size
	if r < PAINT_SIZE_MIN {
		r = PAINT_SIZE_MIN
	}
	if r > PAINT_SIZE_MAX {
		r = PAINT_SIZE_MAX
	}
	d := app.paint_strength
	if d < PAINT_STR_MIN || d > PAINT_STR_MAX {
		return
	}
	if app.paint_mode == .Lower {
		d = -d
	}
	r2 := r * r
	use16 := img.h16 != nil && len(img.h16) == img.width * img.height
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			dsq := dx * dx + dy * dy
			if dsq > r2 {
				continue
			}
			idx := y * img.width + x
			w := brush_weight(app, dx, dy, r)
			if w <= 0 {
				continue
			}
			if use16 {
				// Same float formula in 16-bit units: strength d is in
				// 255-scale plates, so d*w/255 of full range.
				cur := f32(img.h16[idx]) / 65535.0
				nv := cur + f32(d) * w / 255.0
				paint_set_h(img, idx, u16(clamp(nv, 0, 1) * 65535 + 0.5))
				continue
			}
			v := int(img.rgba[idx * 4]) + int(math.round(f32(d) * w))
			v = clamp(v, 0, 255)
			o := idx * 4
			img.rgba[o] = u8(v)
			img.rgba[o + 1] = u8(v)
			img.rgba[o + 2] = u8(v)
		}
	}
}

// smudge_dab smooths the terrain: every pixel in the brush disc moves
// toward its neighbourhood box average, mixed by strength (1..100) and
// the cosine falloff. Reads come from a snapshot of the region so the
// pass is order-independent (no directional streaking). The box blur is
// separable: a horizontal sliding-window pass, then a vertical combine
// with analytic counts (the box is the product of the two clamped 1D
// windows, so counts factor as hcnt*vcnt). Results are identical to the
// old per-pixel kernel, including the shrink at image edges, at O(region)
// instead of O(disc * kernel^2) (~20x faster at r=200, ~100x at r=500).
smudge_dab :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	t := f32(clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)) / 100.0
	k := clamp(r / 6, 1, 5)
	slo_x := max(0, cx - r - k)
	shi_x := min(img.width - 1, cx + r + k)
	slo_y := max(0, cy - r - k)
	shi_y := min(img.height - 1, cy + r + k)
	sw := shi_x - slo_x + 1
	if img.h16 != nil && len(img.h16) == img.width * img.height {
		// 16-bit path: identical math in h16 units (u16 region copy,
		// u32 window sums), same falloff-weighted mix, rounded;
		// writes pair h16 + display byte. Rand-free like the 8-bit
		// path, so strokes stay deterministic.
		smudge_dab_h16(app, cx, cy, r, t, k, slo_x, shi_x, slo_y, shi_y, sw)
		return
	}
	// Heap buffers: a r=3000 dab holds ~100MB transient, too much for
	// the temp allocator.
	snap := make([]u8, (shi_y - slo_y + 1) * sw)
	defer delete(snap)
	for y in slo_y ..= shi_y {
		for x in slo_x ..= shi_x {
			snap[(y - slo_y) * sw + (x - slo_x)] = img.rgba[(y * img.width + x) * 4]
		}
	}
	// Pass 1: horizontal window sums (u16 is exact: at most
	// (2k+1)*255 = 2805 with k <= 5). hcnt is analytic per column.
	hsum := make([]u16, len(snap))
	defer delete(hsum)
	hcnt := make([]int, sw)
	for x in slo_x ..= shi_x {
		hcnt[x - slo_x] = min(shi_x, x + k) - max(slo_x, x - k) + 1
	}
	for y in slo_y ..= shi_y {
		acc := 0
		lo_prev := slo_x
		hi_prev := slo_x - 1
		base := (y - slo_y) * sw
		for x in slo_x ..= shi_x {
			lo := max(slo_x, x - k)
			hi := min(shi_x, x + k)
			for i := hi_prev + 1; i <= hi; i += 1 {
				acc += int(snap[base + (i - slo_x)])
			}
			for i := lo_prev; i < lo; i += 1 {
				acc -= int(snap[base + (i - slo_x)])
			}
			lo_prev, hi_prev = lo, hi
			hsum[base + (x - slo_x)] = u16(acc)
		}
	}
	// Pass 2 + write: vertical sliding combine over the same clamped
	// window, then the falloff-weighted mix into the image.
	r2 := r * r
	den := f32(r + 1)
	lo_x := max(0, cx - r)
	hi_x := min(img.width - 1, cx + r)
	lo_y := max(0, cy - r)
	hi_y := min(img.height - 1, cy + r)
	vsum := make([]int, sw)
	defer delete(vsum)
	vlo_prev := slo_y
	vhi_prev := slo_y - 1
	for y in lo_y ..= hi_y {
		vlo := max(slo_y, y - k)
		vhi := min(shi_y, y + k)
		for yy := vhi_prev + 1; yy <= vhi; yy += 1 {
			row := (yy - slo_y) * sw
			for i in 0 ..< sw {
				vsum[i] += int(hsum[row + i])
			}
		}
		for yy := vlo_prev; yy < vlo; yy += 1 {
			row := (yy - slo_y) * sw
			for i in 0 ..< sw {
				vsum[i] -= int(hsum[row + i])
			}
		}
		vlo_prev, vhi_prev = vlo, vhi
		vcnt := vhi - vlo + 1
		for x in lo_x ..= hi_x {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			avg := vsum[x - slo_x] / (hcnt[x - slo_x] * vcnt)
			old := int(snap[(y - slo_y) * sw + (x - slo_x)])
			w := 0.5 + 0.5 * math.cos(math.PI*f32(math.sqrt(f64(dx*dx+dy*dy))) / den)
			v := old + int(math.round(f32(avg - old) * t * w))
			o := (y * img.width + x) * 4
			img.rgba[o] = u8(v)
			img.rgba[o + 1] = u8(v)
			img.rgba[o + 2] = u8(v)
		}
	}
}

// smudge_dab_h16 is the 16-bit twin of the box-blur pass inside
// smudge_dab: same separable sliding-window average over a u16 region
// copy, same falloff-weighted mix, rounded into paint_set_h. Kept as a
// separate proc so the 8-bit body above stays byte-identical.
smudge_dab_h16 :: proc(app: ^App, cx, cy, r: int, t: f32, k, slo_x, shi_x, slo_y, shi_y, sw: int) {
	img := &app.hm_img
	snap := make([]u16, (shi_y - slo_y + 1) * sw)
	defer delete(snap)
	for y in slo_y ..= shi_y {
		for x in slo_x ..= shi_x {
			snap[(y - slo_y) * sw + (x - slo_x)] = img.h16[y * img.width + x]
		}
	}
	// Pass 1: horizontal window sums (u32 is exact: at most
	// (2k+1)*65535 = 720885 with k <= 5). hcnt is analytic per column.
	hsum := make([]u32, len(snap))
	defer delete(hsum)
	hcnt := make([]int, sw)
	for x in slo_x ..= shi_x {
		hcnt[x - slo_x] = min(shi_x, x + k) - max(slo_x, x - k) + 1
	}
	for y in slo_y ..= shi_y {
		acc := 0
		lo_prev := slo_x
		hi_prev := slo_x - 1
		base := (y - slo_y) * sw
		for x in slo_x ..= shi_x {
			lo := max(slo_x, x - k)
			hi := min(shi_x, x + k)
			for i := hi_prev + 1; i <= hi; i += 1 {
				acc += int(snap[base + (i - slo_x)])
			}
			for i := lo_prev; i < lo; i += 1 {
				acc -= int(snap[base + (i - slo_x)])
			}
			lo_prev, hi_prev = lo, hi
			hsum[base + (x - slo_x)] = u32(acc)
		}
	}
	// Pass 2 + write: vertical sliding combine over the same clamped
	// window, then the falloff-weighted mix into the image.
	r2 := r * r
	den := f32(r + 1)
	lo_x := max(0, cx - r)
	hi_x := min(img.width - 1, cx + r)
	lo_y := max(0, cy - r)
	hi_y := min(img.height - 1, cy + r)
	vsum := make([]int, sw)
	defer delete(vsum)
	vlo_prev := slo_y
	vhi_prev := slo_y - 1
	for y in lo_y ..= hi_y {
		vlo := max(slo_y, y - k)
		vhi := min(shi_y, y + k)
		for yy := vhi_prev + 1; yy <= vhi; yy += 1 {
			row := (yy - slo_y) * sw
			for i in 0 ..< sw {
				vsum[i] += int(hsum[row + i])
			}
		}
		for yy := vlo_prev; yy < vlo; yy += 1 {
			row := (yy - slo_y) * sw
			for i in 0 ..< sw {
				vsum[i] -= int(hsum[row + i])
			}
		}
		vlo_prev, vhi_prev = vlo, vhi
		vcnt := vhi - vlo + 1
		for x in lo_x ..= hi_x {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			avg := vsum[x - slo_x] / (hcnt[x - slo_x] * vcnt)
			old := int(snap[(y - slo_y) * sw + (x - slo_x)])
			w := 0.5 + 0.5 * math.cos(math.PI*f32(math.sqrt(f64(dx*dx+dy*dy))) / den)
			v := old + int(math.round(f32(avg - old) * t * w))
			paint_set_h(img, y * img.width + x, u16(clamp(v, 0, 65535)))
		}
	}
}

// noise_dab roughens the terrain: every pixel in the brush disc gets an
// independent uniform offset in [-strength, +strength], scaled by the
// cosine falloff. The opposite of smudge (which pulls toward the average).
noise_dab :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	d := clamp(app.paint_strength, PAINT_STR_MIN, PAINT_STR_MAX)
	use16 := img.h16 != nil && len(img.h16) == img.width * img.height
	r2 := r * r
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			dsq := dx * dx + dy * dy
			if dsq > r2 {
				continue
			}
			w := brush_weight(app, dx, dy, r)
			if w <= 0 {
				continue
			}
			off := int(math.round(f32(rand.int_range(-d, d + 1)) * w))
			if off == 0 {
				continue
			}
			idx := y * img.width + x
			if use16 {
				// Same sampled offset (rand stream untouched), scaled
				// to 16-bit units: 8-bit step s == s*257 heights.
				paint_set_h(img, idx, u16(clamp(int(img.h16[idx]) + off * 257, 0, 65535)))
				continue
			}
			v := clamp(int(img.rgba[idx * 4]) + off, 0, 255)
			o := idx * 4
			img.rgba[o] = u8(v)
			img.rgba[o + 1] = u8(v)
			img.rgba[o + 2] = u8(v)
		}
	}
}

// flat_dab stamps a constant-brightness disc (Z/255 plateau): every
// pixel in the brush disc is set to the Flat value, no falloff, so
// overlapping dabs stay perfectly flat. RGB kept equal (grey).
flat_dab :: proc(app: ^App, cx, cy: int) {
	img := &app.hm_img
	if img.rgba == nil {
		return
	}
	r := clamp(app.paint_size, PAINT_SIZE_MIN, PAINT_SIZE_MAX)
	v := u8(clamp(app.paint_flat, PAINT_FLAT_MIN, PAINT_FLAT_MAX))
	use16 := img.h16 != nil && len(img.h16) == img.width * img.height
	h := u16(v) * 257 // exact legacy value in 16-bit units
	r2 := r * r
	for y := max(0, cy - r); y <= min(img.height - 1, cy + r); y += 1 {
		for x := max(0, cx - r); x <= min(img.width - 1, cx + r); x += 1 {
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > r2 {
				continue
			}
			if use16 {
				paint_set_h(img, y * img.width + x, h)
				continue
			}
			o := (y * img.width + x) * 4
			img.rgba[o] = v
			img.rgba[o + 1] = v
			img.rgba[o + 2] = v
		}
	}
}

// paint_stamp applies one dab of the active tool; paint_stamp_segment
// interpolates along a drag vector for solid lines at speed.
paint_stamp :: proc(app: ^App, px, py: int) {
	if img_brush_active(app) && app.paint_target == .Height {
		img_brush_stamp(app, px, py)
		return
	}
	if app.stamp_on {
		height_stamp_at(app, px, py)
		return
	}
	if app.mirror_on {
		paint_stamp_mirror(app, px, py)
		return
	}
	if app.paint_mode == .Smudge {
		smudge_dab(app, px, py)
	} else if app.paint_mode == .Noise {
		noise_dab(app, px, py)
	} else if app.paint_mode == .Flat {
		flat_dab(app, px, py)
	} else {
		paint_dab(app, px, py)
	}
}

paint_stamp_segment :: proc(app: ^App, x0, y0, x1, y1: int) {
	dx := x1 - x0
	dy := y1 - y0
	dist := math.sqrt(f64(dx * dx + dy * dy))
	step := max(1, app.paint_size / 3)
	first := 0
	if app.stamp_on || (img_brush_active(app) && app.paint_target == .Height) {
		step = max(1, app.paint_size / 2)
		if dist > 0 {
			first = 1 // click already stamped the start cell
		}
	}
	n := max(1, int(dist / f64(step)))
	for i in first ..= n {
		t := f64(i) / f64(n)
		paint_stamp(app, x0 + int(math.round(f64(dx) * t)), y0 + int(math.round(f64(dy) * t)))
	}
}

// paint_undo_op / paint_redo_op restore snapshots, re-upload, and bump the
// preview key. Return false when the stack is empty. Paired h16
// snapshots restore together (adopted buffer; nil clears the grid's
// h16, so undoing back past a generation drops 16-bit mode again).
paint_undo_op :: proc(app: ^App) -> bool {
	if len(app.paint_undo) == 0 || app.hm_img.rgba == nil {
		return false
	}
	history_ensure_config(&app.history)
	if !app.history.has_current {
		history_ensure_initial(app)
	}
	cur := history_retain_current_layer(app, .Height)
	append(&app.paint_redo, cur)
	snap := pop(&app.paint_undo)
	history_apply_height_snap(app, snap)
	history_set_current_layer(app, .Height, snap)
	history_snap_release(snap)
	app.paint_seq += 1
	app.edited = true
	return true
}

paint_redo_op :: proc(app: ^App) -> bool {
	if len(app.paint_redo) == 0 || app.hm_img.rgba == nil {
		return false
	}
	history_ensure_config(&app.history)
	if !app.history.has_current {
		history_ensure_initial(app)
	}
	cur := history_retain_current_layer(app, .Height)
	append(&app.paint_undo, cur)
	snap := pop(&app.paint_redo)
	history_apply_height_snap(app, snap)
	history_set_current_layer(app, .Height, snap)
	history_snap_release(snap)
	app.paint_seq += 1
	app.edited = true
	return true
}

// paint_export offers Save-As for the edited grid (source file untouched).
paint_export :: proc(app: ^App) {
	if app.hm_img.rgba == nil {
		app.status = "nothing to export (no heightmap)"
		app.status_ok = false
		return
	}
	if sel, ok := browse_file("Export edited heightmap", app.hm_path, true); ok {
		exported := false
		if app.hm_img.h16 != nil {
			// 16-bit truth present: lossless 16-bit PNG (png16.odin).
			exported = hm.save_image_png16(sel, app.hm_img)
		} else {
			exported = hm.save_image_png(sel, app.hm_img)
		}
		if exported {
			app.status = strings.clone(strings.concatenate({"exported ", sel}, context.temp_allocator))
			app.status_ok = true
		} else {
			app.status = strings.clone(strings.concatenate({"export failed: ", sel}, context.temp_allocator))
			app.status_ok = false
		}
	} else if dialog_tool() == .None {
		app.status = "no system file picker available — type or paste the path"
		app.status_ok = false
	}
}

// paint_canvas_inner is the drawable area inside a canvas rect (shared by
// the canvas painter, the stroke handler and the cursor overlay so all
// three agree on the mapping).
paint_canvas_inner :: proc(r: Rect) -> Rect {
	return Rect{x = r.x + 2, y = r.y + 2, w = r.w - 4, h = r.h - 4}
}

// paint_handle runs the stroke state machine over a canvas rect.
// Invalid brush values (cleared int_box while typing) simply don't paint.
paint_handle :: proc(ui: ^UI, app: ^App, r: Rect) {
	if app.hm_img.rgba == nil {
		return
	}
	sel_track_cursor(ui, r, &app.hm_img, .Height, app.cv_hm)
	// Stamp placement armed: canvas clicks paste the armed stamp at the
	// anchor instead of painting/selecting.
	if app.stamp_place_on {
		stamp_canvas_handle(ui, app, r, .Height)
		return
	}
	// Selection tool armed: canvas drags select/move instead of brush
	// stamps. First (brush Size/Str boxes must not gate selection).
	if app.sel_h.armed {
		sel_canvas_handle(ui, app, r, .Height, app.cv_hm)
		return
	}
	// Flat ignores strength (cleared Str box must not block it).
	if app.paint_size < PAINT_SIZE_MIN {
		return
	}
	if app.stamp_on {
		if app.paint_strength < PAINT_STR_MIN {
			return
		}
	} else if app.paint_mode != .Flat && app.paint_strength < PAINT_STR_MIN {
		return
	}
	inner := paint_canvas_inner(r)
	px, py, on_img := canvas_px_at(&app.hm_img, r, app.cv_hm, ui.mouse_pos.x, ui.mouse_pos.y)
	valid := on_img && point_in(ui.mouse_pos, inner)

	if ui.mouse_clicked && valid {
		if app.gen_busy {
			app.status = "generation running (Cancel first)"
			app.status_ok = false
			return
		}
		paint_begin_stroke(app)
		history_set_pending(app, history_height_stroke_label(app))
		app.painting = true
		app.paint_last_x = px
		app.paint_last_y = py
		app.paint_last_ok = true
		paint_stamp(app, px, py)
		sp := paint_brush_span(app)
		x0, y0, x1, y1 := hm.mirror_expand_bbox(app.hm_img.width, app.hm_img.height, app.mirror_axis, app.mirror_on, px - sp, py - sp, px + sp, py + sp)
		paint_reupload_rect(app, x0, y0, x1, y1)
	} else if ui.mouse_down && app.painting && valid {
		lx, ly := app.paint_last_x, app.paint_last_y
		if !(app.paint_last_ok && px == lx && py == ly) {
			// Held still: no movement, no stamp (prevents 60fps buildup).
			if app.paint_last_ok {
				paint_stamp_segment(app, lx, ly, px, py)
			} else {
				paint_stamp(app, px, py)
			}
			app.paint_last_x = px
			app.paint_last_y = py
			app.paint_last_ok = true
			sp := paint_brush_span(app)
			x0, y0, x1, y1 := hm.mirror_expand_bbox(app.hm_img.width, app.hm_img.height, app.mirror_axis, app.mirror_on, min(lx, px) - sp, min(ly, py) - sp, max(lx, px) + sp, max(ly, py) + sp)
			paint_reupload_rect(app, x0, y0, x1, y1)
		}
	} else if ui.mouse_down && app.painting && !valid {
		// dragged off the image: keep the stroke open, resume on re-entry
		app.paint_last_ok = false
	}
	if !ui.mouse_down && app.painting {
		app.painting = false
		app.paint_seq += 1
		app.edited = true
		history_commit_pending(app, {.Height})
		app.status = "painted - Generate uses edited heights"
		app.status_ok = true
	}
	// Mouse wheel over the canvas resizes the brush (up = bigger);
	// with Ctrl held it adjusts strength instead, with Alt (in Flat
	// mode) it adjusts the Altitude instead. Shift+wheel is canvas zoom
	// (canvas_nav_handle; both read the same per-frame wheel value).
	if point_in(ui.mouse_pos, r) {
		w := rl.GetMouseWheelMove()
		ctrl := rl.IsKeyDown(rl.KeyboardKey.LEFT_CONTROL) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_CONTROL)
		alt := rl.IsKeyDown(rl.KeyboardKey.LEFT_ALT) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_ALT)
		shift := rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT)
		if w != 0 && !shift {
			if alt && app.paint_mode == .Flat {
				app.paint_flat = clamp(app.paint_flat + int(w) * 5, PAINT_FLAT_MIN, PAINT_FLAT_MAX)
			} else if ctrl {
				app.paint_strength = clamp(app.paint_strength + int(w) * 2, PAINT_STR_MIN, PAINT_STR_MAX)
			} else {
				app.paint_size = clamp(app.paint_size + int(w) * paint_wheel_step(app.paint_size), PAINT_SIZE_MIN, PAINT_SIZE_MAX)
			}
		}
	}
}

// paint_set_open docks/undocks the editor column, growing the window to
// fit it (raylib is single-window: the editor lives in-process).
paint_set_open :: proc(app: ^App, open: bool) {
	if app.paint_open == open {
		return
	}
	app.paint_open = open
	w := int(rl.GetScreenWidth())
	h := int(rl.GetScreenHeight())
	if open {
		rl.SetWindowSize(c.int(w + EDITOR_W), c.int(h))
		rl.SetWindowMinSize(960, 480)
	} else {
		app.painting = false
		rl.SetWindowSize(c.int(max(w - EDITOR_W, 640)), c.int(h))
		rl.SetWindowMinSize(640, 480)
	}
}

// paint_slider_row: compact label + slider + int_box row for the editor
// column. The box stays authoritative (free typing, even transient 0);
// the slider thumb just clamps for display, like the map-dimension rows.
// label_w reserves the label gutter (wider for "Altitude").
paint_slider_row :: proc(ui: ^UI, label: string, value: ^int, id: int, r: Rect, lo, hi: int, label_w := 48, tip := "") {
	draw_label(label, r.x, r.y + (r.h - 16) / 2, col_text_dim)
	box_w := 56
	slider := Rect{x = r.x + label_w, y = r.y, w = r.w - label_w - 4 - box_w, h = r.h}
	box := Rect{x = slider.x + slider.w + 4, y = r.y, w = box_w, h = r.h}
	slider_int(ui, id, slider, value, lo, hi, false, tip = tip)
	int_box(ui, id, box, value, lo, hi, true, tip = tip)
	tip_rect(ui, r, tip)
}

// paint_canvas draws the editable heightmap fitted into the canvas rect
// (zoom/pan come from the canvas view; the pane is scissor-clipped so a
// zoomed image never spills onto neighbouring widgets).
paint_canvas :: proc(app: ^App, r: Rect) {
	draw_rect_outline(r, col_border)
	if app.hm_img.rgba == nil {
		draw_label("no heightmap", r.x + 8, r.y + 8, col_text_dim)
		return
	}
	canvas_begin(app, .Height, r)
	scale, ox, oy := canvas_fit(&app.hm_img, r, app.cv_hm)
	canvas_clip(r)
	rl.DrawTextureEx(app.hm_tex, rl.Vector2{ox, oy}, 0, scale, col_white)
	fw := int(math.floor(f32(app.hm_img.width) * scale))
	fh := int(math.floor(f32(app.hm_img.height) * scale))
	rl.DrawRectangleLines(c.int(ox), c.int(oy), c.int(fw), c.int(fh), col_border)
	sel_overlay(app, &app.hm_img, r, &app.sel_h, sel_h_drag, app.cv_hm)
	if app.stamp_place_on {
		stamp_place_overlay(&app.hm_img, r, app.cv_hm, &app.stamp_place, true)
	}
	canvas_clip_end()
}

// paint_cursor_overlay draws the brush ring around the mouse when it hovers
// the canvas (radius = brush size in image px, scaled to screen).
paint_cursor_overlay :: proc(ui: ^UI, app: ^App, r: Rect) {
	if app.hm_img.rgba == nil {
		return
	}
	// Stamp placement armed: footprint overlay is drawn by paint_canvas.
	if app.stamp_place_on {
		return
	}
	// Selection tool armed: no brush ring (drags select, not paint).
	if app.sel_h.armed {
		return
	}
	inner := paint_canvas_inner(r)
	scale, ox, oy := canvas_fit(&app.hm_img, r, app.cv_hm)
	px, py, valid := canvas_px_at(&app.hm_img, r, app.cv_hm, ui.mouse_pos.x, ui.mouse_pos.y)
	if !valid || !point_in(ui.mouse_pos, inner) {
		return
	}
	if img_brush_active(app) && app.paint_target == .Height {
		draw_image_brush_overlay(&app.hm_img, r, app.cv_hm, &app.img_brush_img, px, py, app.paint_size, app.mirror_on, app.mirror_axis)
		return
	}
	cx := ox + (f32(px) + 0.5) * scale
	cy := oy + (f32(py) + 0.5) * scale
	rad := f32(max(1, app.paint_size)) * scale
	if rad < 3 {
		rad = 3
	}
	canvas_brush_ring(cx, cy, rad, col_accent_hover)
	if app.mirror_on {
		canvas_mirror_rings(&app.hm_img, r, app.cv_hm, app.mirror_axis, px, py, rad, col_accent_hover)
	}
}

// bm_canvas draws the generated biome layer (view-only: regenerations
// land here, brush strokes stay on the File grid). The heightmap overlay
// rides on top as a translucent guide, so biomes can be picked against the
// landforms; neither grid is touched by it.
bm_canvas :: proc(app: ^App, r: Rect) {
	draw_rect_outline(r, col_border)
	if app.bm_img.rgba == nil {
		draw_label("no biome layer - Auto-biome creates one", r.x + 8, r.y + 8, col_text_dim)
		return
	}
	canvas_begin(app, .Colour_Biome, r)
	scale, ox, oy := canvas_fit(&app.bm_img, r, app.cv_bm)
	canvas_clip(r)
	rl.DrawTextureEx(app.bm_tex, rl.Vector2{ox, oy}, 0, scale, col_white)
	canvas_height_overlay(app, &app.bm_img, r, app.cv_bm)
	fw := int(math.floor(f32(app.bm_img.width) * scale))
	fh := int(math.floor(f32(app.bm_img.height) * scale))
	rl.DrawRectangleLines(c.int(ox), c.int(oy), c.int(fw), c.int(fh), col_border)
	if app.colour_source == .Biome {
		sel_overlay(app, &app.bm_img, r, &app.sel_c, sel_c_drag, app.cv_bm)
	}
	if app.stamp_place_on {
		stamp_place_overlay(&app.bm_img, r, app.cv_bm, &app.stamp_place, false)
	}
	canvas_clip_end()
}

// biome_canvas draws the editable colormap fitted into the canvas rect.
biome_canvas :: proc(app: ^App, r: Rect) {
	draw_rect_outline(r, col_border)
	if app.cm_img.rgba == nil {
		draw_label("no colormap - Auto-biome creates one", r.x + 8, r.y + 8, col_text_dim)
		return
	}
	canvas_begin(app, .Colour_File, r)
	scale, ox, oy := canvas_fit(&app.cm_img, r, app.cv_cm)
	canvas_clip(r)
	rl.DrawTextureEx(app.cm_tex, rl.Vector2{ox, oy}, 0, scale, col_white)
	canvas_height_overlay(app, &app.cm_img, r, app.cv_cm)
	fw := int(math.floor(f32(app.cm_img.width) * scale))
	fh := int(math.floor(f32(app.cm_img.height) * scale))
	rl.DrawRectangleLines(c.int(ox), c.int(oy), c.int(fw), c.int(fh), col_border)
	if app.colour_source == .File {
		sel_overlay(app, &app.cm_img, r, &app.sel_c, sel_c_drag, app.cv_cm)
	}
	if app.stamp_place_on {
		stamp_place_overlay(&app.cm_img, r, app.cv_cm, &app.stamp_place, false)
	}
	canvas_clip_end()
}

// biome_cursor_overlay draws the brush ring for the colour canvas.
biome_cursor_overlay :: proc(ui: ^UI, app: ^App, r: Rect) {
	if app.cm_img.rgba == nil {
		return
	}
	if app.stamp_place_on {
		return
	}
	// Selection tool armed: no brush ring (drags select, not paint).
	if app.sel_c.armed {
		return
	}
	inner := paint_canvas_inner(r)
	scale, ox, oy := canvas_fit(&app.cm_img, r, app.cv_cm)
	px, py, valid := canvas_px_at(&app.cm_img, r, app.cv_cm, ui.mouse_pos.x, ui.mouse_pos.y)
	if !valid || !point_in(ui.mouse_pos, inner) {
		return
	}
	if img_brush_active(app) {
		draw_image_brush_overlay(&app.cm_img, r, app.cv_cm, &app.img_brush_img, px, py, app.paint_size, app.mirror_on, app.mirror_axis)
		return
	}
	cx := ox + (f32(px) + 0.5) * scale
	cy := oy + (f32(py) + 0.5) * scale
	rad := f32(max(1, app.paint_size)) * scale
	if rad < 3 {
		rad = 3
	}
	canvas_brush_ring(cx, cy, rad, col_accent_hover)
	if app.mirror_on {
		canvas_mirror_rings(&app.cm_img, r, app.cv_cm, app.mirror_axis, px, py, rad, col_accent_hover)
	}
}

// biome_grid draws a 2-column button grid for biomes [lo, hi). Returns the
// y below the grid. The selected biome highlights; each button gets a
// solid-tone dot at its left edge.
// FOLIO groups for the Colour-tab biome list (collapsible folders).
FOLIO_NAMES := [3]string{"Natural", "Exotic", "Worlds"}
FOLIO_LO    := [3]int{0, 16, 28}

// biome_folders draws the grouped biome picker in a fixed-height,
// wheel-scrollable region (scissor-clipped like the left panel), so the
// preview canvas below always keeps its room. Headers toggle their
// folder; rows reuse biome_grid. Returns the y below the region.
biome_folders :: proc(ui: ^UI, app: ^App, r: Rect, y: int, list_h: int) -> int {
	los := [3]int{FOLIO_LO[0], FOLIO_LO[1], FOLIO_LO[2]}
	his := [3]int{FOLIO_LO[1], FOLIO_LO[2], hm.BIOME_COUNT}
	content := 0
	for g in 0 ..< 3 {
		content += 26
		if app.folio_open[g] {
			content += ((his[g] - los[g] + 1) / 2) * (24 + 4)
		}
	}
	view := Rect{x = r.x, y = y, w = r.w, h = list_h}
	max_s := max(f32(0), f32(content - list_h))
	if w := rl.GetMouseWheelMove(); w != 0 && point_in(ui.mouse_pos, view) {
		app.folio_scroll = clamp(app.folio_scroll - w * 36, 0, max_s)
	}
	app.folio_scroll = clamp(app.folio_scroll, 0, max_s)
	draw_rect(view, col_panel)
	rl.BeginScissorMode(c.int(view.x), c.int(view.y), c.int(view.w), c.int(view.h))
	ui.clip_on = true
	ui.clip = view
	yy := y - int(app.folio_scroll)
	folder_tips := [3]string{
		"Collapse/expand the Natural biome group.",
		"Collapse/expand the Exotic biome group.",
		"Collapse/expand the Worlds biome group.",
	}
	for g in 0 ..< 3 {
		mark := "-" if app.folio_open[g] else "+"
		hbg := col_accent if app.folio_open[g] else col_field_bg
		hfg := col_white if app.folio_open[g] else col_text_dim
		if button(ui, Rect{x = r.x + 8, y = yy, w = r.w - 16, h = 24},
			fmt.tprintf("[%s] %s (%d)", mark, FOLIO_NAMES[g], his[g] - los[g]),
			hbg, hfg, tip = folder_tips[g]) {
			app.folio_open[g] = !app.folio_open[g]
		}
		yy += 26
		if app.folio_open[g] {
			yy = biome_grid(ui, app, r, yy, los[g], his[g])
		}
	}
	ui.clip_on = false
	rl.EndScissorMode()
	return y + list_h
}

biome_grid :: proc(ui: ^UI, app: ^App, r: Rect, y: int, lo, hi: int) -> int {
	row_h := 24
	col_w := (r.w - 16 - 8) / 2
	yy := y
	x0 := r.x + 8
	for i := lo; i < hi; i += 2 {
		for k in 0 ..< 2 {
			bi := i + k
			if bi >= hi {
				break
			}
			e := hm.BIOME_TABLE[bi]
			b := Rect{x = x0 + k * (col_w + 8), y = yy, w = col_w, h = row_h}
			bg := col_field_bg
			fg := col_text_dim
			if app.biome_idx == bi {
				bg = col_accent
				fg = col_white
			}
			if button(ui, b, e.name, bg, fg,
				tip = "Select this biome theme for colour painting, Auto-biome and Make.") {
				app.biome_idx = bi
			}
			rl.DrawRectangle(c.int(b.x + 5), c.int(b.y + 6), 12, 12,
				rl.Color{e.sr, e.sg, e.sb, 255})
		}
		yy += row_h + 4
	}
	return yy
}
// ---------------------------------------------------------------------------
// Selection editor (roadmap "Image editing tools"; contract in select.odin)
// ---------------------------------------------------------------------------
// UI worker owns the tool block, canvas drag routing, overlay and
// shortcuts below. The sel_h_*/sel_c_* grid ops live in sel_height.odin
// / sel_colour.odin (undo snapshot, cut-hole fill, texture reupload and
// seq bump all happen inside the real ops). Drags route into the core
// mask geometry in select.odin.

SEL_FEATHER_MAX :: 64 // edge softness in px, baked into float weights at capture
SEL_CANVAS_RESERVE :: 220 // colour-tab canvas reserve: controls scroll above it

// Per-target canvas drag state (file-local: the App struct is main-agent
// owned, so live drag/move flags live here, one set per paint target).
sel_h_drag: bool
sel_h_move: bool
sel_h_grab_dx: int // press offset into the float (move keeps the grab point)
sel_h_grab_dy: int
sel_c_drag: bool
sel_c_move: bool
sel_c_grab_dx: int
sel_c_grab_dy: int
sel_frame: int // overlay animation counter (marching-ants phase source)
sel_prev_open: bool // editor open last frame (Esc undock-edge detector)
sel_h_cur_x: int // last on-canvas cursor pixel (paste-at-cursor target)
sel_h_cur_y: int
sel_c_cur_x: int
sel_c_cur_y: int

// (real sel_h_* grid ops live in sel_height.odin)

// (real sel_c_* grid ops live in sel_colour.odin)

// sel_stop_drag clears live canvas state for a target (tool switch, source
// switch, Esc disarm).
sel_stop_drag :: proc(t: Sel_Target) {
	if t == .Height {
		sel_h_drag = false
		sel_h_move = false
	} else {
		sel_c_drag = false
		sel_c_move = false
	}
}

// sel_float_at reports whether image point (x, y) lands inside the float.
sel_float_at :: proc(s: ^Selection, x, y: int) -> bool {
	if !s.floating {
		return false
	}
	return x >= s.fx && x < s.fx + s.fw && y >= s.fy && y < s.fy + s.fh
}

// sel_track_cursor records the last on-canvas pixel per target so Paste
// can drop the float at the cursor even from brush mode (armed handlers
// may never run). Clamped on use; per-target so Height/Colour never mix.
sel_track_cursor :: proc(ui: ^UI, r: Rect, g: ^hm.ImageRGBA, t: Sel_Target, v: hm.Canvas_View) {
	if g.rgba == nil {
		return
	}
	inner := paint_canvas_inner(r)
	px, py, ok := canvas_px_at(g, r, v, ui.mouse_pos.x, ui.mouse_pos.y)
	if !ok || !point_in(ui.mouse_pos, inner) {
		return
	}
	if t == .Height {
		sel_h_cur_x = px
		sel_h_cur_y = py
	} else {
		sel_c_cur_x = px
		sel_c_cur_y = py
	}
}

// sel_guard reports whether a selection op may run: the grid must exist,
// and colour ops are refused while the biome worker runs (mirrors the
// Auto-biome "biome paint running (Cancel first)" pattern). Sets status.
sel_guard :: proc(app: ^App, t: Sel_Target) -> bool {
	g := sel_grid_ptr(app, t)
	if g.rgba == nil {
		if t == .Height {
			app.status = "selection needs a heightmap"
		} else if app.colour_source == .Biome {
			app.status = "selection needs a biome layer (Auto-biome first)"
		} else {
			app.status = "selection needs a colormap"
		}
		app.status_ok = false
		return false
	}
	if t == .Colour && app.bm_busy {
		app.status = "biome paint running (Cancel first)"
		app.status_ok = false
		return false
	}
	return true
}

sel_do_capture :: proc(app: ^App, t: Sel_Target, cut: bool) {
	if !sel_guard(app, t) {
		return
	}
	ok := sel_h_capture(app, cut) if t == .Height else sel_c_capture(app, cut)
	if ok {
		if cut {
			app.status = "cut - drag inside float to move, Enter stamps"
		} else {
			app.status = "copied - drag inside float to move, Enter stamps"
		}
		app.status_ok = true
	} else {
		app.status = "nothing selected - drag a selection first"
		app.status_ok = false
	}
}

sel_do_stamp :: proc(app: ^App, t: Sel_Target) {
	if !sel_guard(app, t) {
		return
	}
	ok := sel_h_stamp(app) if t == .Height else sel_c_stamp(app)
	if ok {
		app.status = "stamped - Generate uses edited grid"
		app.status_ok = true
	} else {
		app.status = "nothing to stamp (cut/copy first)"
		app.status_ok = false
	}
}

sel_do_delete :: proc(app: ^App, t: Sel_Target) {
	if !sel_guard(app, t) {
		return
	}
	ok := sel_h_delete(app) if t == .Height else sel_c_delete(app)
	if ok {
		app.status = "selection deleted"
		app.status_ok = true
	} else {
		app.status = "nothing selected - drag a selection first"
		app.status_ok = false
	}
}

// sel_do_cancel drops the float but keeps the mask (Esc step 1); with no
// float it clears the mask (Esc step 2), so the button always converges.
sel_do_cancel :: proc(app: ^App, t: Sel_Target) {
	s := sel_target_sel(app, t)
	if s.floating {
		if t == .Height {
			sel_h_cancel(app)
		} else {
			sel_c_cancel(app)
		}
		app.status = "float cancelled (mask kept)"
		app.status_ok = true
	} else if s.active {
		sel_deselect(s)
		app.status = "selection cleared"
		app.status_ok = true
	} else {
		app.status = "nothing to cancel"
		app.status_ok = false
	}
}

// sel_do_paste drops the existing float at the cursor and arms the Move
// tool, so pasting is always visible (a copy held in place over identical
// content otherwise reads as "nothing happened"). Floats live in-app
// only, never touch the clipboard.
sel_do_paste :: proc(app: ^App, t: Sel_Target) {
	if !sel_guard(app, t) {
		return
	}
	s := sel_target_sel(app, t)
	g := sel_grid_ptr(app, t)
	if s.floating && s.fw > 0 && s.fh > 0 {
		cx := sel_h_cur_x if t == .Height else sel_c_cur_x
		cy := sel_h_cur_y if t == .Height else sel_c_cur_y
		s.fx = clamp(cx - s.fw / 2, -s.fw + 1, g.width - 1)
		s.fy = clamp(cy - s.fh / 2, -s.fh + 1, g.height - 1)
		s.kind = .Move
		s.armed = true
		sel_stop_drag(t)
		app.status = "pasted at cursor - drag to move, Enter stamps"
		app.status_ok = true
	} else {
		app.status = "nothing to paste"
		app.status_ok = false
	}
}

sel_do_all :: proc(app: ^App, t: Sel_Target) {
	if !sel_guard(app, t) {
		return
	}
	g := sel_grid_ptr(app, t)
	s := sel_target_sel(app, t)
	sel_select_all(s, g.width, g.height)
	app.status = "selected all"
	app.status_ok = true
}

sel_do_invert :: proc(app: ^App, t: Sel_Target) {
	if !sel_guard(app, t) {
		return
	}
	s := sel_target_sel(app, t)
	if !s.active {
		app.status = "nothing to invert"
		app.status_ok = false
		return
	}
	sel_invert(s)
	app.status = "selection inverted"
	app.status_ok = true
}

sel_do_none :: proc(app: ^App, t: Sel_Target) {
	s := sel_target_sel(app, t)
	if !s.active && !s.floating {
		app.status = "nothing selected"
		app.status_ok = false
		return
	}
	sel_deselect(s)
	app.status = "selection cleared"
	app.status_ok = true
}

// sel_tool_block draws the Select section for one tab (Height drives
// sel_h_*, Colour drives sel_c_* on the active source grid). Returns the y
// below the block. 24px rows on the 30px rhythm + a 20px status line.
sel_tool_block :: proc(ui: ^UI, app: ^App, r: Rect, y: int, t: Sel_Target) -> int {
	yy := y
	s := sel_target_sel(app, t)
	draw_label("Select", r.x + 8, yy + 4, col_text_dim)
	yy += 20

	// Tool row: Box / Ellipse / Lasso / Move arm the tool, Brush disarms.
	tool_names := [5]string{"Box", "Ellipse", "Lasso", "Move", "Brush"}
	tool_tips := [5]string{
		"Box selection (M): drag a rectangular region on the canvas.",
		"Ellipse selection: drag an elliptical region on the canvas.",
		"Lasso selection (L): draw a freehand region on the canvas.",
		"Move selection/float (V): drag inside the pending float.",
		"Brush mode: selection tools off; drag paints on the canvas.",
	}
	tool_w := (r.w - 16 - 16) / 5
	for i in 0 ..< 5 {
		b := Rect{x = r.x + 8 + i * (tool_w + 4), y = yy, w = tool_w, h = 24}
		on := false
		if i < 4 {
			on = s.armed && s.kind == Sel_Kind(i + 1)
		} else {
			on = !s.armed
		}
		bg := col_accent if on else col_field_bg
		fg := col_white if on else col_text_dim
		if button(ui, b, tool_names[i], bg, fg, tip = tool_tips[i]) {
			if i < 4 {
				s.kind = Sel_Kind(i + 1)
				s.armed = true
				sel_stop_drag(t)
				if Sel_Kind(i + 1) == .Move {
					app.status = "move - drag inside the float (V)"
				} else {
					app.status = strings.clone(fmt.tprintf("select: %s - drag on the canvas", tool_names[i]))
				}
				app.status_ok = true
			} else {
				s.kind = .None
				s.armed = false
				sel_stop_drag(t)
				app.status = "brush mode - drag paints"
				app.status_ok = true
			}
		}
	}
	yy += 30

	// Mode row: how the next drag combines with the existing mask.
	op_names := [4]string{"Replace", "Add", "Sub", "Inter"}
	op_tips := [4]string{
		"Replace the existing selection with the new region.",
		"Add the new region to the existing selection.",
		"Subtract the new region from the existing selection.",
		"Intersect: keep only the overlap with the existing selection.",
	}
	for i in 0 ..< 4 {
		b := Rect{x = r.x + 8 + i * (tool_w + 4), y = yy, w = tool_w, h = 24}
		on := s.op == Sel_Op(i)
		bg := col_accent if on else col_field_bg
		fg := col_white if on else col_text_dim
		if button(ui, b, op_names[i], bg, fg, tip = op_tips[i]) {
			s.op = Sel_Op(i)
		}
	}
	yy += 30

	old_feather := s.feather
	paint_slider_row(ui, "Feather", &s.feather, ID_SEL_FEATHER, Rect{x = r.x + 8, y = yy, w = r.w - 16, h = 24}, 0, SEL_FEATHER_MAX, 64,
		tip = "Soften selection edges by this many pixels (also re-softens a pending float).")
	if s.feather != old_feather && s.floating && s.float_m != nil {
		// Live re-soften: the pending float (re)grows under the new
		// radius, so Feather visibly works after cut/copy too.
		sel_rebake(app, t)
	}
	yy += 30

	// Action rows: Cut / Copy / Paste, then Stamp / Cancel / Delete.
	act_names := [3]string{"Cut", "Copy", "Paste"}
	act_tips := [3]string{
		"Cut the selected pixels into the clipboard float (Ctrl+X).",
		"Copy the selected pixels into the clipboard float (Ctrl+C).",
		"Paste the clipboard float at the cursor (Ctrl+V).",
	}
	act_w := (r.w - 16 - 8) / 3
	for i in 0 ..< 3 {
		b := Rect{x = r.x + 8 + i * (act_w + 4), y = yy, w = act_w, h = 24}
		if button(ui, b, act_names[i], col_field_bg, col_text, tip = act_tips[i]) {
			if i == 0 {
				sel_do_capture(app, t, true)
			} else if i == 1 {
				sel_do_capture(app, t, false)
			} else {
				sel_do_paste(app, t)
			}
		}
	}
	yy += 30
	fin_names := [3]string{"Stamp", "Cancel", "Delete"}
	fin_tips := [3]string{
		"Stamp the pending selection float into the grid (Enter).",
		"Cancel the pending float, keeping the selection mask (Esc).",
		"Delete the selected pixels from the active grid.",
	}
	for i in 0 ..< 3 {
		b := Rect{x = r.x + 8 + i * (act_w + 4), y = yy, w = act_w, h = 24}
		// Stamp glows orange while a float is pending (paste/cut) so
		// the next step is obvious.
		hilite := i == 0 && s.floating
		bg := col_warn if hilite else col_field_bg
		fg := col_white if hilite else col_text
		if button(ui, b, fin_names[i], bg, fg, tip = fin_tips[i]) {
			if i == 0 {
				sel_do_stamp(app, t)
			} else if i == 1 {
				sel_do_cancel(app, t)
			} else {
				sel_do_delete(app, t)
			}
		}
	}
	yy += 30

	// All / Invert / None row.
	set_names := [3]string{"All", "Invert", "None"}
	set_tips := [3]string{
		"Select the whole active grid (Ctrl+A).",
		"Invert the current selection mask.",
		"Deselect everything (Ctrl+D).",
	}
	for i in 0 ..< 3 {
		b := Rect{x = r.x + 8 + i * (act_w + 4), y = yy, w = act_w, h = 24}
		if button(ui, b, set_names[i], col_field_bg, col_text, tip = set_tips[i]) {
			if i == 0 {
				sel_do_all(app, t)
			} else if i == 1 {
				sel_do_invert(app, t)
			} else {
				sel_do_none(app, t)
			}
		}
	}
	yy += 30

	// Stamp library row: capture the active selection or open the library.
	stamp_w := (r.w - 16 - 8) / 2
	if button(ui, Rect{x = r.x + 8, y = yy, w = stamp_w, h = 24}, "Save as stamp...", col_field_bg, col_text,
		tip = "Save the active selection (heights+h16+colour) as a named stamp in the library.") {
		stamp_modal_open(app, ui, true)
	}
	if button(ui, Rect{x = r.x + 8 + stamp_w + 8, y = yy, w = stamp_w, h = 24}, "Stamps...", col_field_bg, col_text,
		tip = "Open the stamp library: preview, rename, delete, and Place on canvas to paste at an anchor.") {
		stamp_modal_open(app, ui, false)
	}
	yy += 30

	// Status line: selection WxH + float size/offset.
	found, x0, y0, x1, y1 := sel_mask_bbox(s)
	if s.floating {
		if found {
			draw_label(fmt.tprintf("sel %dx%d - float %dx%d at %d,%d", x1 - x0 + 1, y1 - y0 + 1, s.fw, s.fh, s.fx, s.fy), r.x + 8, yy, col_text)
		} else {
			draw_label(fmt.tprintf("float %dx%d at %d,%d", s.fw, s.fh, s.fx, s.fy), r.x + 8, yy, col_text)
		}
	} else if found {
		draw_label(fmt.tprintf("sel %dx%d", x1 - x0 + 1, y1 - y0 + 1), r.x + 8, yy, col_text)
	} else if s.active {
		draw_label("sel active (empty)", r.x + 8, yy, col_text_dim)
	} else {
		draw_label("no selection", r.x + 8, yy, col_text_dim)
	}
	yy += 20
	if app.stamp_place_on {
		draw_label_fit(fmt.tprintf("placing '%s' - click canvas anchor, Esc cancels", app.stamp_place_name), r.x + 8, yy, r.w - 16, col_warn)
	} else {
		draw_label_fit("V move - M box - L lasso - Enter stamp - arrows nudge", r.x + 8, yy, r.w - 16, col_text_dim)
	}
	yy += 16
	return yy
}

// sel_canvas_handle runs one frame of the canvas selection state machine
// over r for target t (Height tab calls it from paint_handle, Colour tab
// from biome_handle / the Biome view). Press-inside-float moves it (fx/fy
// live, no grid writes); press outside discards the float with a status
// note and starts a new selection drag; release closes the drag.
sel_canvas_handle :: proc(ui: ^UI, app: ^App, r: Rect, t: Sel_Target, v: hm.Canvas_View) {
	g := sel_grid_ptr(app, t)
	if g.rgba == nil {
		return
	}
	s := sel_target_sel(app, t)
	inner := paint_canvas_inner(r)
	px, py, on_img := canvas_px_at(g, r, v, ui.mouse_pos.x, ui.mouse_pos.y)
	valid := on_img && point_in(ui.mouse_pos, inner)
	dragging := &sel_h_drag if t == .Height else &sel_c_drag
	moving := &sel_h_move if t == .Height else &sel_c_move
	if valid {
		if t == .Height {
			sel_h_cur_x = px
			sel_h_cur_y = py
		} else {
			sel_c_cur_x = px
			sel_c_cur_y = py
		}
	}

	if ui.mouse_clicked && valid {
		if s.armed && s.kind == .Move {
			// Move tool: only the float is draggable; anything else is
			// a no-op so the float is never lost to a stray click.
			if sel_float_at(s, px, py) {
				moving^ = true
				if t == .Height {
					sel_h_grab_dx = px - s.fx
					sel_h_grab_dy = py - s.fy
				} else {
					sel_c_grab_dx = px - s.fx
					sel_c_grab_dy = py - s.fy
				}
			} else {
				app.status = "Move: drag inside the float (Esc drops it)"
				app.status_ok = false
			}
			return
		}
		if t == .Colour && app.bm_busy {
			app.status = "biome paint running (Cancel first)"
			app.status_ok = false
			return
		}
		if sel_float_at(s, px, py) {
			moving^ = true
			if t == .Height {
				sel_h_grab_dx = px - s.fx
				sel_h_grab_dy = py - s.fy
			} else {
				sel_c_grab_dx = px - s.fx
				sel_c_grab_dy = py - s.fy
			}
		} else {
			if s.floating {
				if t == .Height {
					sel_h_cancel(app)
				} else {
					sel_c_cancel(app)
				}
				app.status = "float discarded - new selection started"
				app.status_ok = true
			}
			if t == .Height {
				sel_h_drag_begin(app, px, py)
			} else {
				sel_c_drag_begin(app, px, py)
			}
			dragging^ = true
		}
	} else if ui.mouse_down && (dragging^ || moving^) {
		cx := clamp(px, 0, g.width - 1)
		cy := clamp(py, 0, g.height - 1)
		if moving^ {
			gdx := sel_h_grab_dx if t == .Height else sel_c_grab_dx
			gdy := sel_h_grab_dy if t == .Height else sel_c_grab_dy
			s.fx = clamp(cx - gdx, -s.fw + 1, g.width - 1)
			s.fy = clamp(cy - gdy, -s.fh + 1, g.height - 1)
		} else {
			if t == .Height {
				sel_h_drag_update(app, cx, cy)
			} else {
				sel_c_drag_update(app, cx, cy)
			}
		}
	}
	if !ui.mouse_down && (dragging^ || moving^) {
		was_drag := dragging^
		dragging^ = false
		moving^ = false
		if was_drag {
			if t == .Height {
				sel_h_drag_finish(app)
			} else {
				sel_c_drag_finish(app)
			}
			found, x0, y0, x1, y1 := sel_mask_bbox(s)
			if found {
				app.status = strings.clone(fmt.tprintf("selected %dx%d (cut/copy to float)", x1 - x0 + 1, y1 - y0 + 1))
				app.status_ok = true
			} else {
				app.status = "selection empty"
				app.status_ok = false
			}
		}
	}
}

// sel_dash_h / sel_dash_v draw one dashed edge (marching ants). bbox-only:
// O(perimeter), never a full-mask trace, so 4033px canvases stay cheap.
sel_dash_h :: proc(x0, x1, y, phase: int, color: rl.Color) {
	DASH :: 7
	GAP :: 5
	PER := DASH + GAP
	if x1 < x0 {
		return
	}
	x := x0 - phase % PER
	for x < x1 {
		s0 := max(x, x0)
		s1 := min(x + DASH, x1)
		if s1 > s0 {
			rl.DrawRectangle(c.int(s0), c.int(y - 1), c.int(s1 - s0), 2, color)
		}
		x += PER
	}
}

sel_dash_v :: proc(x0, y0, y1, phase: int, color: rl.Color) {
	DASH :: 7
	GAP :: 5
	PER := DASH + GAP
	if y1 < y0 {
		return
	}
	y := y0 - phase % PER
	for y < y1 {
		s0 := max(y, y0)
		s1 := min(y + DASH, y1)
		if s1 > s0 {
			rl.DrawRectangle(c.int(x0 - 1), c.int(s0), 2, c.int(s1 - s0), color)
		}
		y += PER
	}
}

// sel_overlay draws the selection indication over a canvas: animated
// dashed bbox (white), the live drag outline while dragging (rect /
// ellipse / lasso each draw their own shape), and the float ghost at
// (fx, fy) (warm dashes, distinct from the mask). Everything is
// bbox-limited for perf. Callers gate on the visible source grid.
// (No dimmed exterior: dimming the unselected area read as the preview
// shrinking — user verdict.)
sel_overlay :: proc(app: ^App, img: ^hm.ImageRGBA, r: Rect, s: ^Selection, live: bool, v: hm.Canvas_View) {
	if img.rgba == nil {
		return
	}
	if !s.active && !s.floating && !live {
		return
	}
	sel_frame += 1
	phase := sel_frame / 4 % 12
	scale, ox, oy := canvas_fit(img, r, v)
	found, x0, y0, x1, y1 := sel_mask_bbox(s)
	if found {
		bx0 := int(ox + f32(x0) * scale)
		by0 := int(oy + f32(y0) * scale)
		bx1 := int(ox + f32(x1 + 1) * scale)
		by1 := int(oy + f32(y1 + 1) * scale)
		sel_dash_h(bx0, bx1, by0, phase, col_white)
		sel_dash_h(bx0, bx1, by1, phase, col_white)
		sel_dash_v(bx0, by0, by1, phase, col_white)
		sel_dash_v(bx1, by0, by1, phase, col_white)
	}
	if live && len(s.path) > 1 {
		if s.kind == .Lasso {
			for i in 1 ..< len(s.path) {
				ax := int(ox + (f32(s.path[i-1][0]) + 0.5) * scale)
				ay := int(oy + (f32(s.path[i-1][1]) + 0.5) * scale)
				bx := int(ox + (f32(s.path[i][0]) + 0.5) * scale)
				by := int(oy + (f32(s.path[i][1]) + 0.5) * scale)
				rl.DrawLine(c.int(ax), c.int(ay), c.int(bx), c.int(by), col_white)
			}
		} else {
			// Rect / Ellipse: anchor is path[0], cursor is path[1].
			ax0 := min(s.path[0][0], s.path[1][0])
			ay0 := min(s.path[0][1], s.path[1][1])
			ax1 := max(s.path[0][0], s.path[1][0])
			ay1 := max(s.path[0][1], s.path[1][1])
			lx0 := int(ox + f32(ax0) * scale)
			ly0 := int(oy + f32(ay0) * scale)
			lx1 := int(ox + f32(ax1 + 1) * scale)
			ly1 := int(oy + f32(ay1 + 1) * scale)
			if s.kind == .Ellipse {
				// Polygonal ellipse outline through the drag bbox.
				cx := (f32(lx0) + f32(lx1)) / 2
				cy := (f32(ly0) + f32(ly1)) / 2
				rx := (f32(lx1) - f32(lx0)) / 2
				ry := (f32(ly1) - f32(ly0)) / 2
				segs := 48
				px := cx + rx
				py := cy
				for i in 1 ..= segs {
					a := 2 * math.PI * f64(i) / f64(segs)
					qx := cx + rx * f32(math.cos(a))
					qy := cy + ry * f32(math.sin(a))
					rl.DrawLine(c.int(px), c.int(py), c.int(qx), c.int(qy), col_white)
					px = qx
					py = qy
				}
			} else {
				sel_dash_h(lx0, lx1, ly0, phase, col_white)
				sel_dash_h(lx0, lx1, ly1, phase, col_white)
				sel_dash_v(lx0, ly0, ly1, phase, col_white)
				sel_dash_v(lx1, ly0, ly1, phase, col_white)
			}
		}
	}
	if s.floating && s.fw > 0 && s.fh > 0 {
		fx0 := int(ox + f32(s.fx) * scale)
		fy0 := int(oy + f32(s.fy) * scale)
		fx1 := int(ox + f32(s.fx + s.fw) * scale)
		fy1 := int(oy + f32(s.fy + s.fh) * scale)
		sel_dash_h(fx0, fx1, fy0, phase, col_warn)
		sel_dash_h(fx0, fx1, fy1, phase, col_warn)
		sel_dash_v(fx0, fy0, fy1, phase, col_warn)
		sel_dash_v(fx1, fy0, fy1, phase, col_warn)
	}
}

// sel_shortcuts polls the selection keys for the visible tab. Runs
// alongside the existing frame() shortcuts (Ctrl+Z/Y untouched here) and
// never while a text box is focused (typing wins). Make tab has no
// selection: ignored there.
sel_shortcuts :: proc(ui: ^UI, app: ^App) {
	// A focused box or the Help modal owns the keyboard.
	if ui.focus != 0 || ui.modal {
		return
	}
	if app.paint_target == .Make || app.paint_target == .Caves || app.paint_target == .History {
		return
	}
	t := Sel_Target.Height if app.paint_target == .Height else .Colour
	s := sel_target_sel(app, t)
	ctrl := rl.IsKeyDown(rl.KeyboardKey.LEFT_CONTROL) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_CONTROL)
	if ctrl {
		if rl.IsKeyPressed(rl.KeyboardKey.X) {
			sel_do_capture(app, t, true)
		} else if rl.IsKeyPressed(rl.KeyboardKey.C) {
			sel_do_capture(app, t, false)
		} else if rl.IsKeyPressed(rl.KeyboardKey.V) {
			sel_do_paste(app, t)
		} else if rl.IsKeyPressed(rl.KeyboardKey.D) {
			sel_do_none(app, t)
		} else if rl.IsKeyPressed(rl.KeyboardKey.A) {
			sel_do_all(app, t)
		}
		return
	}
	alt := rl.IsKeyDown(rl.KeyboardKey.LEFT_ALT) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_ALT)
	if alt {
		return
	}
	if rl.IsKeyPressed(rl.KeyboardKey.ENTER) {
		sel_do_stamp(app, t)
	} else if rl.IsKeyPressed(rl.KeyboardKey.V) {
		s.kind = .Move
		s.armed = true
		sel_stop_drag(t)
		app.status = "move - drag inside the float"
		app.status_ok = true
	} else if rl.IsKeyPressed(rl.KeyboardKey.M) {
		s.kind = .Rect
		s.armed = true
		sel_stop_drag(t)
		app.status = "select: Box - drag on the canvas"
		app.status_ok = true
	} else if rl.IsKeyPressed(rl.KeyboardKey.L) {
		s.kind = .Lasso
		s.armed = true
		sel_stop_drag(t)
		app.status = "select: Lasso - drag on the canvas"
		app.status_ok = true
	} else if s.floating {
		if !sel_guard(app, t) {
			return
		}
		shift := rl.IsKeyDown(rl.KeyboardKey.LEFT_SHIFT) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_SHIFT)
		step := 10 if shift else 1
		if rl.IsKeyPressed(rl.KeyboardKey.LEFT) {
			if t == .Height {
				sel_h_nudge(app, -step, 0)
			} else {
				sel_c_nudge(app, -step, 0)
			}
		} else if rl.IsKeyPressed(rl.KeyboardKey.RIGHT) {
			if t == .Height {
				sel_h_nudge(app, step, 0)
			} else {
				sel_c_nudge(app, step, 0)
			}
		} else if rl.IsKeyPressed(rl.KeyboardKey.UP) {
			if t == .Height {
				sel_h_nudge(app, 0, -step)
			} else {
				sel_c_nudge(app, 0, -step)
			}
		} else if rl.IsKeyPressed(rl.KeyboardKey.DOWN) {
			if t == .Height {
				sel_h_nudge(app, 0, step)
			} else {
				sel_c_nudge(app, 0, step)
			}
		}
	}
}

// sel_esc_handle implements the Esc hierarchy for selection state: cancel
// float -> deselect -> disarm, and ONLY then does the undock stand.
// frame() (gui.odin, not owned here) processes Esc before the editor pane
// runs, so this is called from biome_poll: when Esc just undocked the
// editor while selection state existed, one hierarchy step is consumed and
// the editor re-docks (both resizes land in the same frame: no flicker).
// Dropdowns keep precedence: their Esc closes the menu, the editor stays
// open, no undock happens, and this sees nothing to do.
sel_esc_handle :: proc(app: ^App) {
	was_open := sel_prev_open
	sel_prev_open = app.paint_open
	if !rl.IsKeyPressed(rl.KeyboardKey.ESCAPE) {
		return
	}
	if !was_open || app.paint_open {
		return
	}
	if app.stamp_place_on {
		stamp_cancel_place(app)
		paint_set_open(app, true)
		sel_prev_open = true
		return
	}
	tt := [2]Sel_Target{.Height, .Colour}
	if app.paint_target != .Height {
		tt[0], tt[1] = tt[1], tt[0]
	}
	for i in 0 ..< 2 {
		s := sel_target_sel(app, tt[i])
		if s.floating {
			if tt[i] == .Height {
				sel_h_cancel(app)
			} else {
				sel_c_cancel(app)
			}
			app.status = "float cancelled (mask kept)"
			app.status_ok = true
			paint_set_open(app, true)
			sel_prev_open = true
			return
		}
	}
	for i in 0 ..< 2 {
		s := sel_target_sel(app, tt[i])
		if s.active {
			sel_deselect(s)
			app.status = "selection cleared"
			app.status_ok = true
			paint_set_open(app, true)
			sel_prev_open = true
			return
		}
	}
	for i in 0 ..< 2 {
		s := sel_target_sel(app, tt[i])
		if s.armed {
			s.armed = false
			s.kind = .None
			sel_stop_drag(tt[i])
			app.status = "select tool off (brush mode)"
			app.status_ok = true
			paint_set_open(app, true)
			sel_prev_open = true
			return
		}
	}
}

paint_editor_pane :: proc(ui: ^UI, app: ^App, r: Rect) {
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)

	draw_label("Paint editor", r.x + 8, r.y + 6, col_white)
	close_r := Rect{x = r.x + r.w - 36, y = r.y + 4, w = 28, h = 22}
	if button(ui, close_r, "X", col_field_bg, col_text,
		tip = "Close the paint editor column (Esc also undocks when nothing else is open).") {
		paint_set_open(app, false)
		return
	}

	y := r.y + 34
	// Height | Colour | Make | Flora | Caves | History tabs (Height/Colour
	// share Size/Str rows; Make/Flora/Caves/History draw their content below).
	tab_names := [6]string{"Height", "Colour", "Make", "Flora", "Caves", "History"}
	tab_tips := [6]string{
		"Height tab: sculpt the heightmap with brushes, stamps, mirror, image brush and the height curve.",
		"Colour tab: paint the colormap or generate the biome layer, colorset tools and selection.",
		"Make tab: procedural height + colour map generator with theme, mask, erosion and sea.",
		"Flora tab: scatter brick-built trees and rocks on the terrain.",
		"Caves tab: ModTer Full tunnel/portal/arch carving tools (not saved to presets).",
		"History tab: labelled undo timeline with click-to-jump state restore.",
	}
	tw := (r.w - 16 - 5 * 4) / 6
	for i in 0 ..< 6 {
		b := Rect{x = r.x + 8 + i * (tw + 4), y = y, w = tw, h = 24}
		bg := col_field_bg
		fg := col_text_dim
		if app.paint_target == Paint_Target(i) {
			bg = col_accent
			fg = col_white
		}
		if button(ui, b, tab_names[i], bg, fg, tip = tab_tips[i]) {
			app.paint_target = Paint_Target(i)
		}
	}
	y += 30
	// Selection shortcuts for the visible tab (Ctrl+X/C/V/D/A, Enter,
	// arrows; no-op on Make/History, silent while a text box is focused).
	sel_shortcuts(ui, app)
	if app.paint_target == .Make {
		make_tab(ui, app, r, y)
		return
	}
	if app.paint_target == .Flora {
		flora_tab(ui, app, r, y)
		return
	}
	if app.paint_target == .Caves {
		caves_tab(ui, app, r, y)
		return
	}
	if app.paint_target == .History {
		history_tab(ui, app, r, y)
		return
	}
	paint_slider_row(ui, "Size", &app.paint_size, ID_PAINT_SIZE, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PAINT_SIZE_MIN, PAINT_SIZE_MAX, 48,
		tip = "Brush radius in image pixels (the mouse wheel over the canvas also changes size).")
	y += 30
	paint_slider_row(ui, "Str", &app.paint_strength, ID_PAINT_STR, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PAINT_STR_MIN, PAINT_STR_MAX, 48,
		tip = "Brush strength: plates per dab at the centre (Ctrl+wheel over canvas; Flat ignores it).")
	y += 30

	if app.paint_target == .Height {
		mode_names := [5]string{"Raise", "Lower", "Smudge", "Noise", "Flat"}
		mode_tips := [5]string{
			"Raise heights under the brush.",
			"Lower heights under the brush.",
			"Smudge heights toward the local average along the stroke.",
			"Noise: add random height variation under the brush.",
			"Flat: stamp a constant brightness toward the Altitude target (strength ignored).",
		}
		mode_w := (r.w - 16 - 16) / 5
		for i in 0 ..< 5 {
			b := Rect{x = r.x + 8 + i * (mode_w + 4), y = y, w = mode_w, h = 24}
			bg := col_field_bg
			fg := col_text_dim
			if app.paint_mode == Paint_Mode(i) {
				bg = col_accent
				fg = col_white
			}
			if button(ui, b, mode_names[i], bg, fg, tip = mode_tips[i]) {
				app.paint_mode = Paint_Mode(i)
			}
		}
		y += 30

		// Footprint shapes for Raise/Lower/Noise (Smudge/Flat stay round).
		shape_names := [4]string{"Disc", "Blob", "Ridge", "Clust"}
		shape_tips := [4]string{
			"Disc footprint: classic round soft airbrush.",
			"Blob footprint: union of four per-stroke lobes.",
			"Ridge footprint: elongated along a per-stroke direction.",
			"Clust footprint: seeded scatter of small lobes (patchy).",
		}
		shape_w := (r.w - 16 - 12) / 4
		for i in 0 ..< 4 {
			b := Rect{x = r.x + 8 + i * (shape_w + 4), y = y, w = shape_w, h = 24}
			bg := col_field_bg
			fg := col_text_dim
			if app.brush_shape == Brush_Shape(i) {
				bg = col_accent
				fg = col_white
			}
			if button(ui, b, shape_names[i], bg, fg, tip = shape_tips[i]) {
				app.brush_shape = Brush_Shape(i)
			}
		}
		y += 30
		y = draw_stamp_row(ui, app, r, y)

		if app.paint_mode == .Flat {
			paint_slider_row(ui, "Altitude", &app.paint_flat, ID_PAINT_FLAT, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, PAINT_FLAT_MIN, PAINT_FLAT_MAX, 84,
				tip = "Target brightness 0-255 for Flat mode (Z/255 plateau).")
			y += 30
		}
		y = draw_mirror_row(ui, app, r, y)
		y = draw_image_brush_row(ui, app, r, y)

		if button(ui, Rect{x = r.x + 8, y = y, w = 80, h = 24}, "Undo", col_field_bg, col_text,
			tip = "Undo the last height stroke or edit (Ctrl+Z).") {
			if !paint_undo_op(app) {
				app.status = "nothing to undo"
				app.status_ok = false
			}
		}
		if button(ui, Rect{x = r.x + 92, y = y, w = 80, h = 24}, "Redo", col_field_bg, col_text,
			tip = "Redo the last undone height edit (Ctrl+Y or Ctrl+Shift+Z).") {
			if !paint_redo_op(app) {
				app.status = "nothing to redo"
				app.status_ok = false
			}
		}
		y += 30

		if button(ui, Rect{x = r.x + 8, y = y, w = 110, h = 24}, "Export PNG", col_field_bg, col_text,
			tip = "Save the edited heightmap and its paired height data as a PNG.") {
			paint_export(app)
		}
		if button(ui, Rect{x = r.x + 126, y = y, w = 84, h = 24}, "Curve...", col_field_bg, col_text,
			tip = "Open the height curve editor to remap heights (monotone 0..1; Apply = one undo step).") {
			curve_modal_open(app)
		}
		if app.edited {
			draw_label("*edited", r.x + 218, y + 4, col_warn)
		}
		y += 30
		if img_brush_active(app) {
			draw_label("image stamp: Size=footprint, wheel=size", r.x + 8, y, col_text_dim)
		} else if app.stamp_on {
			draw_label("stamp: Size=radius, Str=height, drag places", r.x + 8, y, col_text_dim)
		} else if app.paint_mode == .Flat {
			draw_label("drag to paint - wheel: size, alt+wheel: alt", r.x + 8, y, col_text_dim)
		} else {
			draw_label("drag to paint - wheel: size, ctrl+wheel: str", r.x + 8, y, col_text_dim)
		}
		y += 20
		// Armed hint row is always drawn (empty when disarmed) so arming a
		// tool never shifts the canvas below.
		draw_label("sel: X cut C copy V paste Enter stamp D none A all" if app.sel_h.armed else "", r.x + 8, y, col_text_dim)
		y += 20
		y = sel_tool_block(ui, app, r, y, .Height)
		y = canvas_zoom_row(ui, app, r, y, .Height)

		canvas := Rect{x = r.x + 8, y = y, w = r.w - 16, h = r.y + r.h - 8 - y}
		if canvas.h < 100 {
			return
		}
		canvas_nav_handle(ui, app, .Height, canvas)
		paint_canvas(app, canvas)
		paint_handle(ui, app, canvas)
		paint_cursor_overlay(ui, app, canvas)
		return
	}

	// --- Colour tab: File grid (load + brush) vs Biome layer (generate)
	// The source radio picks which grid Generate + preview consume.
	src_names := [2]string{"File", "Biome"}
	src_tips := [2]string{
		"Colour source File: edit the loaded colormap grid with the brush and selection tools.",
		"Colour source Biome: the generated auto-biome layer (Auto-biome/Make fills it; selection works).",
	}
	for i in 0 ..< 2 {
		b := Rect{x = r.x + 8 + i * 88, y = y, w = 84, h = 24}
		bg := col_field_bg
		fg := col_text_dim
		if app.colour_source == Colour_Source(i) {
			bg = col_accent
			fg = col_white
		}
		if button(ui, b, src_names[i], bg, fg, tip = src_tips[i]) {
			// Switching grids drops the colour selection (contract: one
			// Selection per source; a File-space mask must never stamp
			// Biome pixels or vice versa).
			if app.colour_source != Colour_Source(i) {
				sel_deselect(&app.sel_c)
				sel_stop_drag(.Colour)
				app.colour_source = Colour_Source(i)
			}
		}
	}
	y += 30

	// Colorset generation (spec heightmap2bls/COLORSET_GEN.md): 55 curated
	// base colours + 9 sampled from the active colour grid, saved via the
	// native Save-As dialog (or the typed path when no picker exists).
	// Button-only: generating never swaps the loaded colourset.
	y = colorset_gen_row(ui, app, r, y)
	// Canvas view controls shared by both Colour canvases: zoom (- / + /
	// Fit, shift+wheel at the cursor, mmb drag pans) and the heightmap
	// overlay opacity. View state only — neither grid is touched.
	y = canvas_zoom_row(ui, app, r, y, canvas_slot_active(app))
	y = canvas_overlay_row(ui, app, r, y)

	if app.colour_source == .Biome {
		// --- Biome view: theme, Auto-biome, single undo, Clear, export
		if button(ui, Rect{x = r.x + 8, y = y, w = 110, h = 24}, "Cancel" if app.bm_busy else "Auto-biome", col_danger if app.bm_busy else col_field_bg, col_white if app.bm_busy else col_text,
			tip = "Cancel the running biome paint." if app.bm_busy else "Generate the biome layer from heights using the selected Make theme.") {
			if app.bm_busy {
				biome_cancel(app)
			} else {
				autobiome_apply(app)
			}
		}
		if button(ui, Rect{x = r.x + 126, y = y, w = 80, h = 24}, "Undo", col_field_bg, col_text,
			tip = "Undo the last biome layer change (Ctrl+Z).") {
			if app.bm_busy {
				app.status = "biome paint running (Cancel first)"
				app.status_ok = false
			} else if !bm_undo_op(app) {
				app.status = "nothing to undo"
				app.status_ok = false
			}
		}
		if arm_button(ui, &app.arm, ID_ARM_BIOME_CLEAR, Rect{x = r.x + 214, y = y, w = 80, h = 24}, "Clear", "Clear?",
			tip = "Clear the biome layer and return Colour source to File (press twice to confirm).") {
			if app.bm_busy {
				app.status = "biome paint running (Cancel first)"
				app.status_ok = false
			} else {
				history_ensure_initial(app)
				app.colour_source = .File
				bm_clear_recorded(app)
				app.status = "biome layer cleared - File feeds Generate" if app.gen_colour == .File else "biome layer cleared"
				app.status_ok = true
			}
		}
		y += 30

		if button(ui, Rect{x = r.x + 8, y = y, w = 110, h = 24}, "Export PNG", col_field_bg, col_text,
			tip = "Save the generated biome layer as a PNG.") {
			if app.bm_busy {
				app.status = "biome paint running (Cancel first)"
				app.status_ok = false
			} else {
				bm_export(app)
			}
		}
		ramp_lbl := "Ramp... *" if hm.biome_ramp_override_active(app.biome_idx) else "Ramp..."
		if button(ui, Rect{x = r.x + 126, y = y, w = 88, h = 24}, ramp_lbl, col_field_bg, col_warn if hm.biome_ramp_override_active(app.biome_idx) else col_text,
			tip = "Open the colour-ramp editor for the selected theme (session override; * = active).") {
			ramp_edit_show(app)
		}
		if app.bm_edited {
			draw_label("*edited", r.x + 222, y + 4, col_warn)
		}
		y += 30

		// --- Biome transition blend (P3): primary theme paints the
		// lowlands, secondary theme the highlands, mixed continuously
		// across an altitude band (Band % = 0 keeps single-theme output).
		draw_label("Blend", r.x + 8, y + 4, col_text_dim)
		sec := clamp(app.biome_sec, 0, hm.BIOME_COUNT - 1)
		app.biome_btn_rect = Rect{x = r.x + 72, y = y, w = r.w - 72 - 8, h = 24}
		if button(ui, app.biome_btn_rect, hm.BIOME_TABLE[sec].name,
			col_accent if app.biome_menu_open && app.biome_menu_sec else col_field_bg,
			col_white if app.biome_menu_open && app.biome_menu_sec else col_text) {
			app.biome_menu_open = !app.biome_menu_open
			app.biome_menu_sec = true
			if app.biome_menu_open {
				app.preset_menu_open = false
				app.biome_sel = sec
			}
		}
		tip_rect(ui, app.biome_btn_rect,
			"Choose the secondary highland theme for altitude blending (Band % > 0 enables it).")
		y += 30
		paint_slider_row(ui, "Band %", &app.biome_blend, ID_BIOME_BLEND, Rect{x = r.x + 8, y = y, w = r.w - 16, h = 24}, 0, hm.BIOME_BLEND_MAX, 72,
			tip = "Altitude band width percent for blending the primary theme (lowlands) to the secondary theme (highlands); 0 = off.")
		y += 30
		draw_label("band 0 = off; lowland primary -> highland secondary", r.x + 8, y, col_text_dim)
		y += 20

		// Theme folders in a small fixed scroll view; the select block
		// and canvas are static below with exact reserves, so nothing
		// moves and the canvas can never leave the window.
		bavail := r.y + r.h - 8 - y
		// Static stack below folders: select 266 + armed line 20.
		y = biome_folders(ui, app, r, y, max(100, bavail - 286 - SEL_CANVAS_RESERVE))
		y += 5 // breathing room between the folder scroll and the tools
		y = sel_tool_block(ui, app, r, y, .Colour)
		draw_label("sel: X cut C copy V paste Enter stamp D none A all" if app.sel_c.armed else "", r.x + 8, y, col_text_dim)
		y += 20

		canvas := Rect{x = r.x + 8, y = y, w = r.w - 16, h = r.y + r.h - 8 - y}
		if canvas.h < 60 {
			return
		}
		canvas_nav_handle(ui, app, .Colour_Biome, canvas)
		bm_canvas(app, canvas)
		// Armed: drags on the Biome layer select/move instead of painting;
		// stamp placement takes precedence and pastes on click.
		if app.stamp_place_on {
			stamp_canvas_handle(ui, app, canvas, .Colour)
		} else if app.sel_c.armed {
			sel_canvas_handle(ui, app, canvas, .Colour, app.cv_bm)
		}
		return
	}

	// --- File view: Scatter/Solid brush on the loaded colormap --------
	y = draw_mirror_row(ui, app, r, y)
	y = draw_image_brush_row(ui, app, r, y)
	bmode_names := [2]string{"Scatter", "Solid"}
	bmode_tips := [2]string{
		"Scatter: patchy biome dabs blended with the theme palette and neighbours.",
		"Solid: flat opaque base coat of the selected biome colour.",
	}
	for i in 0 ..< 2 {
		b := Rect{x = r.x + 8 + i * 88, y = y, w = 84, h = 24}
		bg := col_field_bg
		fg := col_text_dim
		if app.biome_mode == Biome_Mode(i) {
			bg = col_accent
			fg = col_white
		}
		if button(ui, b, bmode_names[i], bg, fg, tip = bmode_tips[i]) {
			app.biome_mode = Biome_Mode(i)
		}
	}
	y += 30

	// Biome folders in a small fixed scroll view; brush rows, select
	// block and canvas are static below with exact reserves, so nothing
	// moves and the canvas can never leave the window.
	favail := r.y + r.h - 8 - y
	// Static stack below folders: undo 30 + hint 20 + armed 20 + select 282.
	y = biome_folders(ui, app, r, y, max(100, favail - 352 - SEL_CANVAS_RESERVE))
	y += 5 // breathing room between the folder scroll and Undo row

	if button(ui, Rect{x = r.x + 8, y = y, w = 80, h = 24}, "Undo", col_field_bg, col_text,
		tip = "Undo the last colour stroke or edit (Ctrl+Z).") {
		if !biome_undo_op(app) {
			app.status = "nothing to undo"
			app.status_ok = false
		}
	}
	if button(ui, Rect{x = r.x + 92, y = y, w = 80, h = 24}, "Redo", col_field_bg, col_text,
		tip = "Redo the last undone colour edit (Ctrl+Y or Ctrl+Shift+Z).") {
		if !biome_redo_op(app) {
			app.status = "nothing to redo"
			app.status_ok = false
		}
	}
	if button(ui, Rect{x = r.x + 180, y = y, w = 110, h = 24}, "Export PNG", col_field_bg, col_text,
		tip = "Save the edited colormap as a PNG.") {
		biome_export(app)
	}
	if app.cm_edited {
		draw_label("*edited", r.x + 298, y + 4, col_warn)
	}
	y += 30
	if img_brush_active(app) {
		draw_label("image stamp: Size=footprint, wheel=size", r.x + 8, y, col_text_dim)
	} else {
		draw_label("drag to paint - wheel: size, ctrl+wheel: str", r.x + 8, y, col_text_dim)
	}
	y += 20
	draw_label("sel: X cut C copy V paste Enter stamp D none A all" if app.sel_c.armed else "", r.x + 8, y, col_text_dim)
	y += 20
	y = sel_tool_block(ui, app, r, y, .Colour)

	canvas := Rect{x = r.x + 8, y = y, w = r.w - 16, h = r.y + r.h - 8 - y}
	if canvas.h < 60 {
		return
	}
	canvas_nav_handle(ui, app, .Colour_File, canvas)
	biome_canvas(app, canvas)
	biome_handle(ui, app, canvas)
	biome_cursor_overlay(ui, app, canvas)
	return
}
