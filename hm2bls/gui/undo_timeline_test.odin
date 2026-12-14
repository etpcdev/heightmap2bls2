package gui

import "core:testing"
import "core:strings"
import hm "../utils"

// ---------------------------------------------------------------------------
// Headless App-level proofs for the undo timeline (odin test hm2bls/gui).
// No window/GL is created: grids are real hm.ImageRGBA buffers, the same
// snapshot/restore/undo/jump code paths the GUI runs are called directly.
// ---------------------------------------------------------------------------

test_hash_bytes :: proc(seed: u64, data: []u8) -> u64 {
	h := seed
	for b in data {
		h = (h ~ u64(b)) * 1099511628211
	}
	return h
}

test_hash_grid :: proc(img: ^hm.ImageRGBA) -> u64 {
	h: u64 = 1469598103934665603
	if img.rgba == nil {
		return 0x9e3779b97f4a7c15
	}
	h = test_hash_bytes(h, img.rgba)
	h = (h ~ u64(img.width)) * 1099511628211
	h = (h ~ u64(img.height)) * 1099511628211
	if img.h16 != nil {
		for v in img.h16 {
			h = (h ~ u64(v & 0xff)) * 1099511628211
			h = (h ~ u64(v >> 8)) * 1099511628211
		}
	} else {
		h = (h ~ 0x5a) * 1099511628211
	}
	return h
}

test_make_img :: proc(w, h: int, seed: u8, with_h16: bool) -> hm.ImageRGBA {
	img := hm.ImageRGBA{width = w, height = h, pixel_bytes = 4, rgba = make([]u8, w * h * 4)}
	if with_h16 {
		img.h16 = make([]u16, w * h)
	}
	for i in 0 ..< w * h {
		v := u8((int(seed) + i * 7) % 256)
		o := i * 4
		img.rgba[o] = v
		img.rgba[o + 1] = u8((int(v) * 3 + 1) % 256)
		img.rgba[o + 2] = u8((int(v) * 5 + 2) % 256)
		img.rgba[o + 3] = 255
		if img.h16 != nil {
			img.h16[i] = u16((int(v) * 257 + i * 13) & 0xffff)
			g := u8((u32(img.h16[i]) * 255 + 32767) / 65535)
			img.rgba[o] = g
			img.rgba[o + 1] = g
			img.rgba[o + 2] = g
		}
	}
	return img
}

test_app :: proc(w, h: int, with_cm := true, with_bm := false) -> App {
	app := App{}
	app.history = new_history()
	app.paint_mode = .Raise
	app.paint_size = 4
	app.paint_strength = 10
	app.paint_flat = 128
	app.brush_shape = .Disc
	app.biome_idx = 2
	app.biome_mode = .Scatter
	app.colour_source = .File
	app.hm_img = test_make_img(w, h, 10, true)
	if with_cm {
		app.cm_img = test_make_img(w, h, 40, false)
	}
	if with_bm {
		app.bm_img = test_make_img(w, h, 80, false)
		app.bm_loaded = strings.clone("auto-biome (test)")
	}
	return app
}

test_free_app :: proc(app: ^App) {
	sel_reset(&app.sel_h)
	sel_reset(&app.sel_c)
	// Release every snapshot owner first, then the backing grid buffers.
	for s in app.paint_undo {
		history_snap_release(s)
	}
	clear(&app.paint_undo)
	for s in app.paint_redo {
		history_snap_release(s)
	}
	clear(&app.paint_redo)
	for s in app.cm_undo {
		history_snap_release(s)
	}
	clear(&app.cm_undo)
	for s in app.cm_redo {
		history_snap_release(s)
	}
	clear(&app.cm_redo)
	if app.bm_backup != nil {
		history_snap_release(app.bm_backup)
		app.bm_backup = nil
	}
	history_destroy(app)
	delete(app.paint_undo)
	delete(app.paint_redo)
	delete(app.cm_undo)
	delete(app.cm_redo)
	if app.hm_img.rgba != nil {
		delete(app.hm_img.rgba)
	}
	if app.hm_img.h16 != nil {
		delete(app.hm_img.h16)
	}
	if app.cm_img.rgba != nil {
		delete(app.cm_img.rgba)
	}
	if app.bm_img.rgba != nil {
		delete(app.bm_img.rgba)
	}
	if len(app.bm_loaded) > 0 {
		delete(app.bm_loaded)
	}
}

test_touch_height :: proc(app: ^App, delta: int) {
	// Mutate a few pixels through the same paint_set_h helper the brushes use.
	w := app.hm_img.width
	for i in 0 ..< min(4, w * app.hm_img.height) {
		if app.hm_img.h16 != nil {
			v := int(app.hm_img.h16[i]) + delta * 137
			v = clamp(v, 0, 65535)
			paint_set_h(&app.hm_img, i, u16(v))
		} else {
			o := i * 4
			app.hm_img.rgba[o] = u8((int(app.hm_img.rgba[o]) + delta) & 0xff)
			app.hm_img.rgba[o + 1] = app.hm_img.rgba[o]
			app.hm_img.rgba[o + 2] = app.hm_img.rgba[o]
		}
	}
}

test_touch_colour :: proc(app: ^App, delta: int) {
	o := 0
	app.cm_img.rgba[o] = u8((int(app.cm_img.rgba[o]) + delta) & 0xff)
	app.cm_img.rgba[o + 1] = u8((int(app.cm_img.rgba[o + 1]) + delta * 3) & 0xff)
}

@(test)
test_timeline_labels_and_recording :: proc(t: ^testing.T) {
	app := test_app(16, 16)
	defer test_free_app(&app)

	// First real brush stroke path: snapshots at begin, label on press,
	// commit on release.
	app.paint_mode = .Raise
	app.paint_size = 3
	paint_begin_stroke(&app)
	history_set_pending(&app, history_height_stroke_label(&app))
	paint_dab(&app, 8, 8)
	history_commit_pending(&app, {.Height})
	testing.expect_value(t, len(app.history.entries), 2)
	testing.expect_value(t, app.history.entries[0].label, "Initial")
	testing.expect_value(t, app.history.entries[1].label, "Raise 3px")
	testing.expect(t, app.history.entries[1].kind == .Action)

	// Label vocabulary: mode+size, shape, mirror, stamp, colour, Make and
	// Auto-biome themes.
	app.paint_mode = .Lower
	app.paint_size = 300
	testing.expect_value(t, history_height_stroke_label(&app), "Lower 300px")
	app.brush_shape = .Blob
	testing.expect_value(t, history_height_stroke_label(&app), "Lower 300px Blob")
	app.brush_shape = .Disc
	app.mirror_on = true
	testing.expect_value(t, history_height_stroke_label(&app), "Lower 300px mirror")
	app.mirror_on = false
	app.stamp_on = true
	app.stamp_shape = .Crater
	app.paint_size = 12
	testing.expect_value(t, history_height_stroke_label(&app), "Stamp Crater 12px")
	app.stamp_on = false

	app.biome_idx = 0
	app.biome_mode = .Solid
	app.paint_size = 9
	cl := history_colour_stroke_label(&app)
	testing.expect(t, strings.contains(cl, "Biome"))
	testing.expect(t, strings.contains(cl, "Solid"))
	testing.expect(t, strings.contains(cl, "9px"))
	al := history_auto_biome_label(0)
	testing.expect(t, strings.has_prefix(al, "Auto-biome "))
	ml := history_make_label(0, 4242)
	testing.expect(t, strings.has_prefix(ml, "Make "))
	testing.expect(t, strings.contains(ml, "4242"))
	// Wave3 biome-blend labels carry the secondary theme + band percent.
	bl := history_auto_biome_label(0, 30, 1)
	testing.expect(t, strings.contains(bl, "+") && strings.contains(bl, "30%"))
	mbl := history_make_label(0, 4242, 25, 1)
	testing.expect(t, strings.contains(mbl, "+") && strings.contains(mbl, "25%") && strings.contains(mbl, "4242"))

	// Selection delete records its own labelled action via the real op.
	sel_select_all(&app.sel_h, 16, 16)
	ok := sel_h_delete(&app)
	testing.expect(t, ok)
	last := app.history.entries[len(app.history.entries) - 1]
	testing.expect(t, strings.contains(last.label, "Delete height 16x16"))
	// sel_h_delete set a heap status message; free it for clean leak checks.
	delete(app.status)
	app.status = ""
}

@(test)
test_timeline_jump_exact_and_h16 :: proc(t: ^testing.T) {
	app := test_app(12, 10, true, false)
	defer test_free_app(&app)

	h0 := test_hash_grid(&app.hm_img)
	c0 := test_hash_grid(&app.cm_img)
	history_ensure_initial(&app)
	testing.expect_value(t, len(app.history.entries), 1)
	testing.expect(t, app.history.entries[0].kind == .Initial)

	// Action 1: height stroke incl. h16.
	paint_begin_stroke(&app)
	test_touch_height(&app, 3)
	app.paint_seq += 1
	history_set_pending(&app, "Raise 4px")
	history_commit_pending(&app, {.Height})
	h1 := test_hash_grid(&app.hm_img)
	testing.expect(t, h1 != h0)

	// Action 2: File colour stroke.
	biome_begin_stroke(&app)
	test_touch_colour(&app, 17)
	app.cm_seq += 1
	history_set_pending(&app, "Biome Grasslands Scatter 6px")
	history_commit_pending(&app, {.Colour})
	c1 := test_hash_grid(&app.cm_img)
	testing.expect(t, c1 != c0)

	// Action 3: biome layer generation (caption too).
	app.bm_img = test_make_img(12, 10, 99, false)
	if len(app.bm_loaded) > 0 {
		delete(app.bm_loaded)
	}
	app.bm_loaded = strings.clone("auto-biome (Jungle)")
	app.bm_seq += 1
	app.colour_source = .Biome
	history_record(&app, "Auto-biome Jungle", {.Biome})
	b3 := test_hash_grid(&app.bm_img)
	testing.expect(t, len(app.history.entries) == 4)

	// Jump to each entry and verify byte-exact grids + h16 + caption/source.
	ok := history_jump(&app, 1)
	testing.expect(t, ok)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h1)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c0)
	testing.expect(t, app.bm_img.rgba == nil)
	testing.expect(t, app.colour_source == .File)
	testing.expect(t, app.hm_img.h16 != nil)

	ok = history_jump(&app, 2)
	testing.expect(t, ok)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h1)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c1)
	testing.expect(t, app.bm_img.rgba == nil)

	ok = history_jump(&app, 3)
	testing.expect(t, ok)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h1)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c1)
	testing.expect_value(t, test_hash_grid(&app.bm_img), b3)
	testing.expect_value(t, app.bm_loaded, "auto-biome (Jungle)")
	testing.expect(t, app.colour_source == .Biome)

	ok = history_jump(&app, 0)
	testing.expect(t, ok)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h0)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c0)
	testing.expect(t, app.bm_img.rgba == nil)
	testing.expect(t, app.hm_img.h16 != nil)

	// Jump entry exists in the timeline and its label names the target.
	last := app.history.entries[len(app.history.entries) - 1]
	testing.expect(t, last.kind == .Jump)
	testing.expect_value(t, last.label, "Jump: Initial")

	// Dimension-changing state restores exactly too (Make-style size swap
	// and h16 loss).
	if app.hm_img.rgba != nil {
		delete(app.hm_img.rgba)
	}
	if app.hm_img.h16 != nil {
		delete(app.hm_img.h16)
	}
	app.hm_img = test_make_img(6, 5, 7, false)
	app.paint_seq += 1
	history_record(&app, "Make Small (seed 1)", {.Height})
	hsmall := test_hash_grid(&app.hm_img)
	ok = history_jump(&app, 0)
	testing.expect(t, ok)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h0)
	testing.expect(t, app.hm_img.width == 12 && app.hm_img.height == 10 && app.hm_img.h16 != nil)
	// Find the Make entry and jump forward to it.
	make_idx := -1
	for e, i in app.history.entries {
		if e.kind == .Action && strings.has_prefix(e.label, "Make Small") {
			make_idx = i
		}
	}
	testing.expect(t, make_idx >= 0)
	ok = history_jump(&app, make_idx)
	testing.expect(t, ok)
	testing.expect_value(t, test_hash_grid(&app.hm_img), hsmall)
	testing.expect(t, app.hm_img.width == 6 && app.hm_img.height == 5 && app.hm_img.h16 == nil)
}

@(test)
test_timeline_jump_undo_redo_and_per_layer :: proc(t: ^testing.T) {
	app := test_app(10, 10)
	defer test_free_app(&app)

	history_ensure_initial(&app)
	h0 := test_hash_grid(&app.hm_img)
	c0 := test_hash_grid(&app.cm_img)

	paint_begin_stroke(&app)
	test_touch_height(&app, 1)
	history_record(&app, "Raise 4px", {.Height})
	h1 := test_hash_grid(&app.hm_img)

	biome_begin_stroke(&app)
	test_touch_colour(&app, 20)
	history_record(&app, "Biome Grasslands Scatter 4px", {.Colour})
	c1 := test_hash_grid(&app.cm_img)

	paint_begin_stroke(&app)
	test_touch_height(&app, 5)
	history_record(&app, "Lower 4px", {.Height})
	h2 := test_hash_grid(&app.hm_img)
	testing.expect(t, h2 != h1 && h2 != h0)

	// Jump back to after the first height action (height h1, colour still
	// the current colour c1, because the jump target entry 1's colour was c0
	// — the exact full state of that entry).
	ok := history_jump(&app, 1)
	testing.expect(t, ok)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h1)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c0)
	testing.expect_value(t, len(app.history.jump_undo), 1)
	testing.expect_value(t, len(app.history.jump_redo), 0)

	// Undo the jump: restores the full pre-jump state (h2, c1).
	ok = history_jump_undo(&app)
	testing.expect(t, ok)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h2)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c1)
	testing.expect_value(t, len(app.history.jump_redo), 1)

	// Redo the jump: back to entry 1's exact state.
	ok = history_jump_redo(&app)
	testing.expect(t, ok)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h1)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c0)

	// Undo again, then verify normal per-layer Ctrl+Z semantics are intact:
	// height undo only touches heights, colour undo only touches colours.
	testing.expect(t, history_jump_undo(&app))
	testing.expect_value(t, test_hash_grid(&app.hm_img), h2)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c1)

	testing.expect(t, paint_undo_op(&app)) // undo Lower (h2 -> h1)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h1)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c1) // colour untouched
	testing.expect(t, biome_undo_op(&app)) // undo colour stroke (c1 -> c0)
	testing.expect_value(t, test_hash_grid(&app.cm_img), c0)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h1)
	testing.expect(t, paint_redo_op(&app)) // redo Lower
	testing.expect_value(t, test_hash_grid(&app.hm_img), h2)
	testing.expect(t, biome_redo_op(&app)) // redo colour
	testing.expect_value(t, test_hash_grid(&app.cm_img), c1)
	testing.expect_value(t, test_hash_grid(&app.hm_img), h2)

	// A normal action after a jump clears the jump undo/redo stack and
	// records a new labelled entry.
	testing.expect(t, history_jump(&app, 0))
	testing.expect_value(t, len(app.history.jump_undo), 1)
	paint_begin_stroke(&app)
	test_touch_height(&app, 2)
	history_record(&app, "Raise 4px", {.Height})
	testing.expect_value(t, len(app.history.jump_undo), 0)
	testing.expect_value(t, len(app.history.jump_redo), 0)
	testing.expect_value(t, app.history.entries[len(app.history.entries) - 1].label, "Raise 4px")
}

@(test)
test_timeline_memory_cap_and_sharing :: proc(t: ^testing.T) {
	// Entry-count cap.
	app := test_app(8, 8)
	defer test_free_app(&app)
	app.history.max_entries = 5
	history_ensure_initial(&app)
	for i in 0 ..< 20 {
		paint_begin_stroke(&app)
		test_touch_height(&app, 1)
		history_record(&app, "Raise 4px", {.Height})
	}
	testing.expect_value(t, len(app.history.entries), 5)
	testing.expect_value(t, app.history.entries[len(app.history.entries) - 1].label, "Raise 4px")
	// Current matches the newest entry and can still be jumped to.
	cur := app.history.current
	testing.expect(t, app.history.entries[len(app.history.entries) - 1].state.h == cur.h)
	ok := history_jump(&app, len(app.history.entries) - 2)
	testing.expect(t, ok)
	testing.expect(t, history_jump_undo(&app))
	// One height snapshot is 8*8*4 rgba + 8*8*2 h16 = 384 bytes; sharing
	// with legacy stacks/current means live snapshot bytes are bounded by
	// the retained entries + legacy depth (legacy depth for 8x8 is 30, so
	// verify timeline-owned entry bytes stayed bounded to 5 snapshots).
	one_snap := 8 * 8 * 4 + 8 * 8 * 2
	testing.expect(t, app.history.entry_bytes <= 5 * one_snap)

	// Byte-budget cap configured smaller than one snapshot: only the newest
	// entry is kept (bounded to a single snapshot, never unbounded growth).
	app2 := test_app(8, 8)
	defer test_free_app(&app2)
	app2.history.max_bytes = 100
	history_ensure_initial(&app2)
	for i in 0 ..< 6 {
		paint_begin_stroke(&app2)
		test_touch_height(&app2, 1)
		history_record(&app2, "Raise 4px", {.Height})
	}
	testing.expect_value(t, len(app2.history.entries), 1)
	testing.expect_value(t, app2.history.entries[0].label, "Raise 4px")
	testing.expect(t, app2.history.snap_bytes <= 2 * one_snap + 4096)

	// Unchanged layers share snapshot pointers; a jump adds a zero-cost
	// entry sharing the target state.
	app3 := test_app(8, 8, true, true)
	defer test_free_app(&app3)
	history_ensure_initial(&app3)
	paint_begin_stroke(&app3)
	test_touch_height(&app3, 2)
	history_record(&app3, "Raise 4px", {.Height})
	// Colour snapshot pointer is shared with Initial.
	testing.expect(t, app3.history.entries[1].state.c == app3.history.entries[0].state.c)
	bytes_before := app3.history.snap_bytes
	entry_bytes_before := app3.history.entry_bytes
	testing.expect(t, history_jump(&app3, 0))
	testing.expect_value(t, app3.history.snap_bytes, bytes_before)
	testing.expect_value(t, app3.history.entry_bytes, entry_bytes_before)
	last := app3.history.entries[len(app3.history.entries) - 1]
	testing.expect_value(t, last.cost_bytes, 0)
	testing.expect(t, last.state.h == app3.history.entries[0].state.h)
}

@(test)
test_timeline_make_amend_and_clear :: proc(t: ^testing.T) {
	app := test_app(16, 16, true, false)
	defer test_free_app(&app)
	history_seed_initial(&app, "Load heightmap test.png")
	pre_h := test_hash_grid(&app.hm_img)
	pre_c := test_hash_grid(&app.cm_img)

	// Make swaps heights synchronously, then its async biome paint commits
	// later and amends the same entry (no duplicate entry).
	if app.hm_img.rgba != nil {
		delete(app.hm_img.rgba)
	}
	if app.hm_img.h16 != nil {
		delete(app.hm_img.h16)
	}
	app.hm_img = test_make_img(8, 8, 5, true)
	app.paint_seq += 1
	history_record(&app, history_make_label(2, 4242), {.Height})
	make_idx := len(app.history.entries) - 1
	testing.expect_value(t, app.history.entries[make_idx].label, history_make_label(2, 4242))
	testing.expect(t, .Height in app.history.entries[make_idx].changed)
	testing.expect(t, !(.Biome in app.history.entries[make_idx].changed))
	after_h := test_hash_grid(&app.hm_img)

	// Biome worker commit (equivalent state update) amends entry state.
	app.bm_img = test_make_img(8, 8, 55, false)
	app.bm_loaded = strings.clone("make (seed 4242)")
	app.bm_seq += 1
	app.colour_source = .Biome
	history_amend_entry_layer(&app, make_idx, .Biome)
	testing.expect_value(t, len(app.history.entries), 2)
	me := app.history.entries[make_idx]
	testing.expect(t, .Height in me.changed && .Biome in me.changed)
	after_b := test_hash_grid(&app.bm_img)

	// Jump to the Make entry restores both grids + caption; jump back to
	// the seeded import baseline restores pre-Make heights/colours and
	// drops the generated biome layer.
	testing.expect(t, history_jump(&app, 0))
	testing.expect_value(t, test_hash_grid(&app.hm_img), pre_h)
	testing.expect_value(t, test_hash_grid(&app.cm_img), pre_c)
	testing.expect(t, app.bm_img.rgba == nil)
	testing.expect(t, app.colour_source == .File)
	testing.expect(t, history_jump_undo(&app))
	testing.expect_value(t, test_hash_grid(&app.hm_img), after_h)
	testing.expect_value(t, test_hash_grid(&app.bm_img), after_b)
	testing.expect_value(t, app.bm_loaded, "make (seed 4242)")
	testing.expect(t, app.colour_source == .Biome)

	// Clear biome layer is a labelled undoable timeline action too.
	history_ensure_initial(&app)
	app.colour_source = .File
	bm_clear_recorded(&app)
	last := app.history.entries[len(app.history.entries) - 1]
	testing.expect_value(t, last.label, "Clear biome layer")
	testing.expect(t, .Biome in last.changed)
	testing.expect(t, app.bm_img.rgba == nil)
	testing.expect(t, history_jump(&app, make_idx))
	testing.expect(t, app.bm_img.rgba != nil)
	testing.expect_value(t, test_hash_grid(&app.bm_img), after_b)
}

@(test)
test_timeline_stamp_library_label :: proc(t: ^testing.T) {
	app := test_app(8, 8)
	defer test_free_app(&app)
	mask := make([]u8, 4)
	hpx := make([]u8, 16)
	hh := make([]u16, 4)
	for i in 0 ..< 4 {
		mask[i] = 1
		hh[i] = 40000
	}
	for i in 0 ..< 4 {
		hpx[i*4] = 155
		hpx[i*4 + 1] = 155
		hpx[i*4 + 2] = 155
		hpx[i*4 + 3] = 255
	}
	app.stamp_place = hm.Stamp{
		name = "test",
		width = 2,
		height = 2,
		mask = mask,
		mask_count = 4,
		has_height = true,
		height_rgba = hpx,
		has_h16 = true,
		height_h16 = hh,
	}
	app.stamp_place_name = strings.clone("rocks")
	app.stamp_place_on = true
	ok := stamp_place_apply(&app, .Height, 2, 2)
	testing.expect(t, ok)
	last := app.history.entries[len(app.history.entries) - 1]
	testing.expect(t, strings.has_prefix(last.label, "Stamp library 'rocks' height 2x2"))
	testing.expect(t, .Height in last.changed)
	delete(app.status)
	app.status = ""
	testing.expect(t, history_jump(&app, 0))
	testing.expect(t, history_jump_undo(&app))
	delete(mask)
	delete(hpx)
	delete(hh)
	delete(app.stamp_place_name)
}
