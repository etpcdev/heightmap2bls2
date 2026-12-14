package gui

import "core:c"
import "core:fmt"
import "core:strings"
import rl "vendor:raylib"
import hm "../utils"

// ---------------------------------------------------------------------------
// Undo timeline (labelled history with jump-to-state)
// ---------------------------------------------------------------------------
// Every mutating editor action records a readable label and the exact grids
// after it. Entries hold immutable, refcounted layer snapshots: heights
// (rgba + paired h16), File colours (cm_img), and the generated biome layer
// (bm_img + provenance caption). Unchanged layers share the previous entry's
// snapshot pointer, so a stroke costs one height snapshot, a colour stroke
// one colour snapshot, etc. Jumps share the target entry's pointers too.
//
// Memory policy: TIMELINE_MAX_ENTRIES (64) and TIMELINE_MAX_BYTES (64 MiB)
// cap the timeline's own snapshot budget (sum of the changed-layer
// snapshots each entry contributes; shared/alias pointers cost 0). Oldest
// entries are trimmed first, always keeping the newest entry even when a
// single large map snapshot exceeds the byte budget (one snapshot is the
// minimum needed to represent the current state). The existing per-layer
// undo stacks reuse these same refcounted snapshots, so there is no second
// copy of the same state; their own depths still bound redo/legacy history.
//
// Clicking an entry jumps to that exact state. A jump appends a "Jump: X"
// entry sharing the target state and pushes the pre-jump snapshots onto the
// per-layer undo stacks + a dedicated jump undo/redo stack, so Ctrl+Z
// immediately after a jump restores the full pre-jump state on any tab and
// Ctrl+Y reapplies the jump. Normal actions keep the existing per-layer
// Ctrl+Z/Ctrl+Y semantics.

TIMELINE_MAX_ENTRIES :: 64
TIMELINE_MAX_BYTES   :: 64 * 1024 * 1024

History_Layer :: enum {
	Height,
	Colour,
	Biome,
}

History_Layers :: bit_set[History_Layer]

History_Kind :: enum {
	Initial,
	Action,
	Jump,
}

// History_Snap is one immutable grid snapshot. refs counts every owner:
// timeline entries, history.current, per-layer undo/redo stacks, jump
// stacks and bm_backup. bytes is the stored pixel/caption allocation size.
History_Snap :: struct {
	refs:    int,
	bytes:   int,
	width:   int,
	height:  int,
	rgba:    []u8,
	h16:     []u16,
	caption: string, // biome provenance caption (owned, "" for other layers)
	hist:    ^History,
}

History_State :: struct {
	h:             ^History_Snap,
	c:             ^History_Snap,
	b:             ^History_Snap,
	colour_source: Colour_Source,
}

History_Entry :: struct {
	label:        string, // owned
	kind:         History_Kind,
	state:        History_State, // owned refs (complete post-action state)
	changed:      History_Layers,
	cost_bytes:   int, // snapshot bytes this entry contributed (shared = 0)
	jump_target:  int, // source entry index for .Jump, -1 otherwise
}

History_Jump :: struct {
	state:   History_State, // pre-jump state for undo, post-jump for redo
	changed: History_Layers,
}

History :: struct {
	entries:     [dynamic]History_Entry,
	current:     History_State, // snapshots matching the live App grids
	has_current: bool,
	snap_bytes:  int, // live bytes across all refcounted snapshots
	entry_bytes: int, // timeline-owned budget accounting
	max_entries: int,
	max_bytes:   int,
	jump_undo:   [dynamic]History_Jump,
	jump_redo:   [dynamic]History_Jump,
	// pending stroke label set at mouse press and consumed on release
	pending_label: string,
	// label override for the next async biome commit (ramp preview etc.)
	pending_make_idx: int,
	scroll: f32,
}

new_history :: proc() -> History {
	return History {
		max_entries = TIMELINE_MAX_ENTRIES,
		max_bytes = TIMELINE_MAX_BYTES,
		pending_make_idx = -1,
	}
}

history_ensure_config :: proc(h: ^History) {
	if h.max_entries <= 0 {
		h.max_entries = TIMELINE_MAX_ENTRIES
	}
	if h.max_bytes <= 0 {
		h.max_bytes = TIMELINE_MAX_BYTES
	}
}

// --- snapshots -------------------------------------------------------------

history_snap_from_image :: proc(h: ^History, img: ^hm.ImageRGBA, is_height: bool, caption := "") -> ^History_Snap {
	if img == nil || img.rgba == nil || img.width <= 0 || img.height <= 0 {
		return nil
	}
	s := new(History_Snap)
	s.refs = 1
	s.hist = h
	s.width = img.width
	s.height = img.height
	s.rgba = make([]u8, len(img.rgba))
	copy(s.rgba, img.rgba)
	s.bytes = len(s.rgba)
	if is_height && img.h16 != nil && len(img.h16) == img.width * img.height {
		s.h16 = make([]u16, len(img.h16))
		copy(s.h16, img.h16)
		s.bytes += len(s.h16) * 2
	}
	if len(caption) > 0 {
		s.caption = strings.clone(caption)
		s.bytes += len(s.caption)
	}
	h.snap_bytes += s.bytes
	return s
}

history_snap_retain :: proc(s: ^History_Snap) -> ^History_Snap {
	if s != nil {
		s.refs += 1
	}
	return s
}

history_snap_release :: proc(s: ^History_Snap) {
	if s == nil {
		return
	}
	s.refs -= 1
	if s.refs > 0 {
		return
	}
	if s.hist != nil {
		s.hist.snap_bytes -= s.bytes
	}
	if s.rgba != nil {
		delete(s.rgba)
	}
	if s.h16 != nil {
		delete(s.h16)
	}
	if len(s.caption) > 0 {
		delete(s.caption)
	}
	s^ = {}
	free(s)
}

// --- states ----------------------------------------------------------------

history_state_retain :: proc(st: History_State) -> History_State {
	out := st
	history_snap_retain(out.h)
	history_snap_retain(out.c)
	history_snap_retain(out.b)
	return out
}

history_state_release :: proc(st: ^History_State) {
	history_snap_release(st.h)
	history_snap_release(st.c)
	history_snap_release(st.b)
	st^ = {}
}

history_state_assign :: proc(dst: ^History_State, src: History_State) {
	// Retain first so self-assignment / shared pointers stay valid.
	next := history_state_retain(src)
	history_state_release(dst)
	dst^ = next
}

history_state_bytes :: proc(st: History_State) -> int {
	n := 0
	if st.h != nil {
		n += st.h.bytes
	}
	if st.c != nil {
		n += st.c.bytes
	}
	if st.b != nil {
		n += st.b.bytes
	}
	return n
}

history_capture_layer :: proc(app: ^App, layer: History_Layer) -> ^History_Snap {
	switch layer {
	case .Height:
		return history_snap_from_image(&app.history, &app.hm_img, true)
	case .Colour:
		return history_snap_from_image(&app.history, &app.cm_img, false)
	case .Biome:
		return history_snap_from_image(&app.history, &app.bm_img, false, app.bm_loaded)
	}
	return nil
}

history_capture_all :: proc(app: ^App) -> History_State {
	st: History_State
	st.colour_source = app.colour_source
	st.h = history_capture_layer(app, .Height)
	st.c = history_capture_layer(app, .Colour)
	st.b = history_capture_layer(app, .Biome)
	return st
}

history_capture_changed :: proc(app: ^App, base: History_State, changed: History_Layers) -> (st: History_State, cost: int) {
	st.colour_source = app.colour_source
	if .Height in changed {
		st.h = history_capture_layer(app, .Height)
		if st.h != nil {
			cost += st.h.bytes
		}
	} else {
		st.h = history_snap_retain(base.h)
	}
	if .Colour in changed {
		st.c = history_capture_layer(app, .Colour)
		if st.c != nil {
			cost += st.c.bytes
		}
	} else {
		st.c = history_snap_retain(base.c)
	}
	if .Biome in changed {
		st.b = history_capture_layer(app, .Biome)
		if st.b != nil {
			cost += st.b.bytes
		}
	} else {
		st.b = history_snap_retain(base.b)
	}
	return
}

// --- clearing / initial state ---------------------------------------------

history_clear_jump_stacks :: proc(app: ^App) {
	for i in 0 ..< len(app.history.jump_undo) {
		history_state_release(&app.history.jump_undo[i].state)
	}
	clear(&app.history.jump_undo)
	for i in 0 ..< len(app.history.jump_redo) {
		history_state_release(&app.history.jump_redo[i].state)
	}
	clear(&app.history.jump_redo)
}

history_clear_pending :: proc(app: ^App) {
	if len(app.history.pending_label) > 0 {
		delete(app.history.pending_label)
		app.history.pending_label = ""
	}
}

history_clear :: proc(app: ^App) {
	for &e in app.history.entries {
		history_state_release(&e.state)
		if len(e.label) > 0 {
			delete(e.label)
		}
	}
	clear(&app.history.entries)
	history_state_release(&app.history.current)
	app.history.has_current = false
	history_clear_jump_stacks(app)
	history_clear_pending(app)
	app.history.entry_bytes = 0
	app.history.pending_make_idx = -1
	app.history.scroll = 0
}

history_destroy :: proc(app: ^App) {
	history_clear(app)
	delete(app.history.entries)
	delete(app.history.jump_undo)
	delete(app.history.jump_redo)
}

history_trim :: proc(app: ^App) {
	h := &app.history
	history_ensure_config(h)
	for len(h.entries) > 1 && (len(h.entries) > h.max_entries || h.entry_bytes > h.max_bytes) {
		e := h.entries[0]
		ordered_remove(&h.entries, 0)
		h.entry_bytes -= e.cost_bytes
		history_state_release(&e.state)
		if len(e.label) > 0 {
			delete(e.label)
		}
	}
}

// history_seed_initial captures the current grids as entry 0 with a readable
// label (image imports use "Load heightmap ..."). No-op when state already
// exists or every grid is empty.
history_seed_initial :: proc(app: ^App, label: string) {
	history_ensure_config(&app.history)
	if app.history.has_current {
		return
	}
	if app.hm_img.rgba == nil && app.cm_img.rgba == nil && app.bm_img.rgba == nil {
		return
	}
	app.history.current = history_capture_all(app)
	app.history.has_current = true
	cost := history_state_bytes(app.history.current)
	entry := History_Entry {
		label = strings.clone(label),
		kind = .Initial,
		state = history_state_retain(app.history.current),
		changed = {},
		cost_bytes = cost,
		jump_target = -1,
	}
	append(&app.history.entries, entry)
	app.history.entry_bytes += cost
	history_trim(app)
}

// history_ensure_initial captures the pre-action grids as entry 0 the first
// time an action runs. Must be called BEFORE a mutation.
history_ensure_initial :: proc(app: ^App) {
	history_ensure_config(&app.history)
	if app.history.has_current {
		return
	}
	history_seed_initial(app, "Initial")
}

// --- recording -------------------------------------------------------------

// history_record appends a labelled action entry with exact post-action
// grids. changed names the layers this action mutated; the others reuse the
// previous snapshot pointers (zero copy).
history_record :: proc(app: ^App, label: string, changed: History_Layers) {
	history_ensure_config(&app.history)
	if !app.history.has_current {
		history_ensure_initial(app)
	}
	history_clear_jump_stacks(app)
	old_current := app.history.current
	next, cost := history_capture_changed(app, old_current, changed)
	app.history.current = next
	history_state_release(&old_current)
	entry := History_Entry {
		label = strings.clone(label),
		kind = .Action,
		state = history_state_retain(app.history.current),
		changed = changed,
		cost_bytes = cost,
		jump_target = -1,
	}
	append(&app.history.entries, entry)
	app.history.entry_bytes += cost
	history_trim(app)
}

history_set_pending :: proc(app: ^App, label: string) {
	history_clear_pending(app)
	if len(label) > 0 {
		app.history.pending_label = strings.clone(label)
	}
}

history_commit_pending :: proc(app: ^App, changed: History_Layers) {
	label := app.history.pending_label
	if len(label) == 0 {
		label = "Edit"
	}
	history_record(app, label, changed)
	history_clear_pending(app)
}

// history_amend_entry_layer updates one layer (and colour_source) of an
// existing entry from the current App grids. Used when Make swaps heights
// synchronously but its biome paint commits asynchronously later: the single
// "Make ..." entry gains the biome layer when the worker lands.
history_amend_entry_layer :: proc(app: ^App, idx: int, layer: History_Layer) {
	if idx < 0 || idx >= len(app.history.entries) {
		return
	}
	snap := history_capture_layer(app, layer)
	add := 0
	if snap != nil {
		add = snap.bytes
	}
	// current layer
	old_c: ^History_Snap
	switch layer {
	case .Height:
		old_c = app.history.current.h
		app.history.current.h = history_snap_retain(snap)
	case .Colour:
		old_c = app.history.current.c
		app.history.current.c = history_snap_retain(snap)
	case .Biome:
		old_c = app.history.current.b
		app.history.current.b = history_snap_retain(snap)
	}
	app.history.current.colour_source = app.colour_source
	history_snap_release(old_c)
	// entry state layer
	e := &app.history.entries[idx]
	old_e: ^History_Snap
	switch layer {
	case .Height:
		old_e = e.state.h
		e.state.h = history_snap_retain(snap)
	case .Colour:
		old_e = e.state.c
		e.state.c = history_snap_retain(snap)
	case .Biome:
		old_e = e.state.b
		e.state.b = history_snap_retain(snap)
	}
	e.state.colour_source = app.colour_source
	history_snap_release(old_e)
	e.changed |= {layer}
	e.cost_bytes += add
	app.history.entry_bytes += add
	history_snap_release(snap)
	history_trim(app)
}

// --- applying snapshots to live grids -------------------------------------

history_copy_image :: proc(dst: ^hm.ImageRGBA, snap: ^History_Snap, is_height: bool) -> bool {
	if snap == nil {
		if dst.rgba != nil {
			delete(dst.rgba)
		}
		if dst.h16 != nil {
			delete(dst.h16)
		}
		dst^ = {}
		return true
	}
	dims_changed := dst.rgba == nil || dst.width != snap.width || dst.height != snap.height || len(dst.rgba) != len(snap.rgba)
	if dims_changed {
		if dst.rgba != nil {
			delete(dst.rgba)
		}
		dst.rgba = make([]u8, len(snap.rgba))
	}
	copy(dst.rgba, snap.rgba)
	if is_height {
		if snap.h16 != nil {
			if dst.h16 == nil || len(dst.h16) != len(snap.h16) {
				if dst.h16 != nil {
					delete(dst.h16)
				}
				dst.h16 = make([]u16, len(snap.h16))
			}
			copy(dst.h16, snap.h16)
		} else if dst.h16 != nil {
			delete(dst.h16)
			dst.h16 = nil
		}
	} else if dst.h16 != nil {
		delete(dst.h16)
		dst.h16 = nil
	}
	dst.width = snap.width
	dst.height = snap.height
	dst.pixel_bytes = 4
	return dims_changed
}

history_unload_texture :: proc(tex: ^rl.Texture2D) {
	if tex.id != 0 {
		if rl.IsWindowReady() {
			rl.UnloadTexture(tex^)
		}
		tex^ = {}
	}
}

history_apply_height_snap :: proc(app: ^App, snap: ^History_Snap) -> bool {
	had := app.hm_img.rgba != nil
	dims_changed := history_copy_image(&app.hm_img, snap, true)
	if snap == nil {
		history_unload_texture(&app.hm_tex)
	} else if dims_changed || !had {
		paint_reload_texture(app)
	} else {
		paint_reupload(app)
	}
	if dims_changed {
		sel_reset(&app.sel_h)
	}
	return dims_changed
}

history_apply_colour_snap :: proc(app: ^App, snap: ^History_Snap) -> bool {
	had := app.cm_img.rgba != nil
	dims_changed := history_copy_image(&app.cm_img, snap, false)
	if snap == nil {
		history_unload_texture(&app.cm_tex)
	} else if dims_changed || !had {
		biome_reload_texture(app)
	} else {
		biome_reupload(app)
	}
	if dims_changed {
		sel_reset(&app.sel_c)
	}
	return dims_changed
}

history_apply_biome_snap :: proc(app: ^App, snap: ^History_Snap) -> bool {
	had := app.bm_img.rgba != nil
	if snap == nil {
		if app.bm_img.rgba != nil {
			delete(app.bm_img.rgba)
		}
		app.bm_img = {}
		history_unload_texture(&app.bm_tex)
		if len(app.bm_loaded) > 0 {
			delete(app.bm_loaded)
			app.bm_loaded = ""
		}
		return true
	}
	dims_changed := history_copy_image(&app.bm_img, snap, false)
	if len(app.bm_loaded) > 0 {
		delete(app.bm_loaded)
		app.bm_loaded = ""
	}
	if len(snap.caption) > 0 {
		app.bm_loaded = strings.clone(snap.caption)
	}
	if dims_changed || !had {
		bm_reload_texture(app)
	} else if app.bm_tex.id != 0 && rl.IsWindowReady() {
		rl.UpdateTexture(app.bm_tex, raw_data(app.bm_img.rgba))
	}
	if dims_changed {
		sel_reset(&app.sel_c)
	}
	return dims_changed
}

// history_restore_state writes every layer and the colour-source selection
// from a snapshot state into the live App. Exact bytes (rgba + h16) are
// copied; seqs bump so the 3D preview and Generate pick the restored grids.
history_restore_state :: proc(app: ^App, st: History_State) {
	if st.h == nil {
		history_apply_height_snap(app, nil)
	} else {
		history_apply_height_snap(app, st.h)
	}
	if st.c == nil {
		history_apply_colour_snap(app, nil)
	} else {
		history_apply_colour_snap(app, st.c)
	}
	if st.b == nil {
		history_apply_biome_snap(app, nil)
	} else {
		history_apply_biome_snap(app, st.b)
	}
	if app.colour_source != st.colour_source {
		sel_deselect(&app.sel_c)
		sel_stop_drag(.Colour)
		app.colour_source = st.colour_source
	}
	app.paint_seq += 1
	app.edited = true
	app.cm_seq += 1
	app.cm_edited = true
	if app.bm_img.rgba != nil {
		app.bm_seq += 1
		app.bm_edited = true
	}
}

// --- live current-state bookkeeping for legacy per-layer stacks ------------

history_retain_current_layer :: proc(app: ^App, layer: History_Layer) -> ^History_Snap {
	if !app.history.has_current {
		history_ensure_initial(app)
	}
	s: ^History_Snap
	switch layer {
	case .Height:
		s = app.history.current.h
	case .Colour:
		s = app.history.current.c
	case .Biome:
		s = app.history.current.b
	}
	if s == nil {
		// Current state was not captured for this layer yet; sync it now.
		s = history_capture_layer(app, layer)
		switch layer {
		case .Height:
			app.history.current.h = s
		case .Colour:
			app.history.current.c = s
		case .Biome:
			app.history.current.b = s
		}
		return history_snap_retain(s)
	}
	return history_snap_retain(s)
}

history_set_current_layer :: proc(app: ^App, layer: History_Layer, snap: ^History_Snap) {
	next := history_snap_retain(snap)
	old: ^History_Snap
	switch layer {
	case .Height:
		old = app.history.current.h
		app.history.current.h = next
	case .Colour:
		old = app.history.current.c
		app.history.current.c = next
	case .Biome:
		old = app.history.current.b
		app.history.current.b = next
	}
	history_snap_release(old)
}

// --- per-layer legacy stack helpers (snapshot-backed) ----------------------

history_legacy_push_height :: proc(app: ^App, snap: ^History_Snap) {
	if snap == nil {
		return
	}
	if len(app.paint_undo) >= paint_undo_depth(app) {
		old := app.paint_undo[0]
		ordered_remove(&app.paint_undo, 0)
		history_snap_release(old)
	}
	append(&app.paint_undo, history_snap_retain(snap))
	for s in app.paint_redo {
		history_snap_release(s)
	}
	clear(&app.paint_redo)
}

history_legacy_push_colour :: proc(app: ^App, snap: ^History_Snap) {
	if snap == nil {
		return
	}
	if len(app.cm_undo) >= biome_undo_depth(&app.cm_img) {
		old := app.cm_undo[0]
		ordered_remove(&app.cm_undo, 0)
		history_snap_release(old)
	}
	append(&app.cm_undo, history_snap_retain(snap))
	for s in app.cm_redo {
		history_snap_release(s)
	}
	clear(&app.cm_redo)
}

history_legacy_push_biome :: proc(app: ^App, snap: ^History_Snap) {
	if app.bm_backup != nil {
		history_snap_release(app.bm_backup)
		app.bm_backup = nil
	}
	if snap != nil {
		app.bm_backup = history_snap_retain(snap)
	}
}

history_legacy_pop_height_if :: proc(app: ^App, snap: ^History_Snap) {
	if snap == nil || len(app.paint_undo) == 0 {
		return
	}
	if app.paint_undo[len(app.paint_undo) - 1] == snap {
		s := pop(&app.paint_undo)
		history_snap_release(s)
	}
}

history_legacy_pop_colour_if :: proc(app: ^App, snap: ^History_Snap) {
	if snap == nil || len(app.cm_undo) == 0 {
		return
	}
	if app.cm_undo[len(app.cm_undo) - 1] == snap {
		s := pop(&app.cm_undo)
		history_snap_release(s)
	}
}

history_legacy_pop_biome_if :: proc(app: ^App, snap: ^History_Snap) {
	if snap == nil || app.bm_backup != snap {
		return
	}
	history_snap_release(app.bm_backup)
	app.bm_backup = nil
}

// --- jump-to-state + jump undo/redo ---------------------------------------

history_match_entry :: proc(app: ^App) -> int {
	if !app.history.has_current {
		return -1
	}
	cur := app.history.current
	for i := len(app.history.entries) - 1; i >= 0; i -= 1 {
		e := app.history.entries[i]
		if e.state.h == cur.h && e.state.c == cur.c && e.state.b == cur.b &&
			e.state.colour_source == cur.colour_source {
			return i
		}
	}
	return -1
}

history_jump_guard :: proc(app: ^App) -> bool {
	if app.gen_busy {
		app.status = "generation running (Cancel first)"
		app.status_ok = false
		return false
	}
	if app.bm_busy {
		app.status = "biome paint running (Cancel first)"
		app.status_ok = false
		return false
	}
	return true
}

history_jump :: proc(app: ^App, idx: int) -> bool {
	history_ensure_config(&app.history)
	if !history_jump_guard(app) {
		return false
	}
	if idx < 0 || idx >= len(app.history.entries) {
		app.status = "no such history entry"
		app.status_ok = false
		return false
	}
	if !app.history.has_current {
		history_ensure_initial(app)
		if idx >= len(app.history.entries) {
			return false
		}
	}
	target := app.history.entries[idx].state // value copy; refs owned by entry
	cur := app.history.current
	changed: History_Layers
	if cur.h != target.h {
		changed |= {.Height}
	}
	if cur.c != target.c {
		changed |= {.Colour}
	}
	if cur.b != target.b {
		changed |= {.Biome}
	}
	if card(changed) == 0 && cur.colour_source == target.colour_source {
		app.status = strings.clone(fmt.tprintf("already at: %s", app.history.entries[idx].label))
		app.status_ok = true
		return true
	}
	// Pre-jump state: retain for jump undo + legacy stacks.
	pre := history_state_retain(cur)
	history_clear_jump_stacks(app)
	append(&app.history.jump_undo, History_Jump{state = pre, changed = changed})
	// Push pre-jump snapshots onto per-layer undo stacks so per-layer
	// semantics stay coherent if a normal action runs after the jump.
	if .Height in changed {
		history_legacy_push_height(app, pre.h)
	}
	if .Colour in changed {
		history_legacy_push_colour(app, pre.c)
	}
	if .Biome in changed {
		history_legacy_push_biome(app, pre.b)
	}
	// Restore target grids/state.
	history_restore_state(app, target)
	history_state_assign(&app.history.current, target)
	// Record the jump itself as a timeline entry (shares target pointers).
	jump_label := fmt.tprintf("Jump: %s", app.history.entries[idx].label)
	jump_entry := History_Entry {
		label = strings.clone(jump_label),
		kind = .Jump,
		state = history_state_retain(target),
		changed = changed,
		cost_bytes = 0,
		jump_target = idx,
	}
	append(&app.history.entries, jump_entry)
	history_trim(app)
	// If trimming removed the target before we read its label we already
	// cloned it above; entries remain coherent.
	app.status = "jumped - Ctrl+Z undoes"
	app.status_ok = true
	return true
}

history_jump_undo :: proc(app: ^App) -> bool {
	if len(app.history.jump_undo) == 0 {
		return false
	}
	if !history_jump_guard(app) {
		return false
	}
	ju := pop(&app.history.jump_undo)
	// Current (post-jump) state goes to jump_redo.
	post := history_state_retain(app.history.current)
	append(&app.history.jump_redo, History_Jump{state = post, changed = ju.changed})
	// Remove the pre-jump snapshots the jump pushed onto per-layer stacks.
	if .Height in ju.changed {
		history_legacy_pop_height_if(app, ju.state.h)
	}
	if .Colour in ju.changed {
		history_legacy_pop_colour_if(app, ju.state.c)
	}
	if .Biome in ju.changed {
		history_legacy_pop_biome_if(app, ju.state.b)
	}
	history_restore_state(app, ju.state)
	history_state_assign(&app.history.current, ju.state)
	history_state_release(&ju.state)
	app.status = "undid jump"
	app.status_ok = true
	return true
}

history_jump_redo :: proc(app: ^App) -> bool {
	if len(app.history.jump_redo) == 0 {
		return false
	}
	if !history_jump_guard(app) {
		return false
	}
	jr := pop(&app.history.jump_redo)
	pre := history_state_retain(app.history.current)
	append(&app.history.jump_undo, History_Jump{state = pre, changed = jr.changed})
	// Re-push pre-jump snapshots onto per-layer stacks (mirror the jump).
	if .Height in jr.changed {
		history_legacy_push_height(app, pre.h)
	}
	if .Colour in jr.changed {
		history_legacy_push_colour(app, pre.c)
	}
	if .Biome in jr.changed {
		history_legacy_push_biome(app, pre.b)
	}
	history_restore_state(app, jr.state)
	history_state_assign(&app.history.current, jr.state)
	history_state_release(&jr.state)
	app.status = "redid jump"
	app.status_ok = true
	return true
}

// --- labels ----------------------------------------------------------------

history_stamp_name :: proc(sh: hm.Stamp_Shape) -> string {
	names := [5]string{"Crater", "Ridge", "Cliff", "Plateau", "Archipelago"}
	i := clamp(int(sh), 0, 4)
	return names[i]
}

history_brush_shape_name :: proc(sh: Brush_Shape) -> string {
	names := [4]string{"Disc", "Blob", "Ridge", "Cluster"}
	return names[clamp(int(sh), 0, 3)]
}

history_paint_mode_name :: proc(mode: Paint_Mode) -> string {
	names := [5]string{"Raise", "Lower", "Smudge", "Noise", "Flat"}
	return names[clamp(int(mode), 0, 4)]
}

history_height_stroke_label :: proc(app: ^App) -> string {
	if img_brush_active(app) {
		name := "image"
		if len(app.img_brush_path) > 0 {
			name = app.img_brush_path
			slash := strings.last_index_byte(name, '/')
			bslash := strings.last_index_byte(name, '\\')
			cut := max(slash, bslash)
			if cut >= 0 && cut + 1 < len(name) {
				name = name[cut + 1:]
			}
		}
		return fmt.tprintf("Image brush %s %dpx", name, app.paint_size)
	}
	if app.stamp_on {
		return fmt.tprintf("Stamp %s %dpx", history_stamp_name(app.stamp_shape), app.paint_size)
	}
	mode := history_paint_mode_name(app.paint_mode)
	if app.brush_shape != .Disc {
		return fmt.tprintf("%s %dpx %s", mode, app.paint_size, history_brush_shape_name(app.brush_shape))
	}
	if app.mirror_on {
		return fmt.tprintf("%s %dpx mirror", mode, app.paint_size)
	}
	return fmt.tprintf("%s %dpx", mode, app.paint_size)
}

history_colour_stroke_label :: proc(app: ^App) -> string {
	if img_brush_active(app) {
		return fmt.tprintf("Image brush colour %dpx", app.paint_size)
	}
	bi := clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)
	theme := hm.BIOME_TABLE[bi].name
	mode := "Scatter" if app.biome_mode == .Scatter else "Solid"
	if app.mirror_on {
		return fmt.tprintf("Biome %s %s %dpx mirror", theme, mode, app.paint_size)
	}
	return fmt.tprintf("Biome %s %s %dpx", theme, mode, app.paint_size)
}

history_auto_biome_label :: proc(theme_idx: int, blend := 0, second_idx := 0) -> string {
	bi := clamp(theme_idx, 0, hm.BIOME_COUNT - 1)
	si := clamp(second_idx, 0, hm.BIOME_COUNT - 1)
	if blend > 0 && si != bi {
		return fmt.tprintf("Auto-biome %s + %s %d%%", hm.BIOME_TABLE[bi].name, hm.BIOME_TABLE[si].name, blend)
	}
	return fmt.tprintf("Auto-biome %s", hm.BIOME_TABLE[bi].name)
}

history_make_label :: proc(theme_idx, seed: int, blend := 0, second_idx := 0) -> string {
	bi := clamp(theme_idx, 0, hm.BIOME_COUNT - 1)
	si := clamp(second_idx, 0, hm.BIOME_COUNT - 1)
	if blend > 0 && si != bi {
		return fmt.tprintf("Make %s + %s %d%% (seed %d)", hm.BIOME_TABLE[bi].name, hm.BIOME_TABLE[si].name, blend, seed)
	}
	return fmt.tprintf("Make %s (seed %d)", hm.BIOME_TABLE[bi].name, seed)
}

// --- UI: History tab -------------------------------------------------------

history_row_label :: proc(h: ^App, i: int) -> string {
	// Plain formatting allocates in temp; caller draws immediately.
	e := h.history.entries[i]
	badges := ""
	if .Height in e.changed {
		badges = strings.concatenate({badges, "H"}, context.temp_allocator)
	}
	if .Colour in e.changed {
		badges = strings.concatenate({badges, "C"}, context.temp_allocator)
	}
	if .Biome in e.changed {
		badges = strings.concatenate({badges, "B"}, context.temp_allocator)
	}
	if len(badges) > 0 {
		return fmt.tprintf("%02d  %s  [%s]", i, e.label, badges)
	}
	return fmt.tprintf("%02d  %s", i, e.label)
}

history_format_bytes :: proc(n: int) -> string {
	if n >= 1024 * 1024 {
		return fmt.tprintf("%.1f MiB", f32(n) / (1024.0 * 1024.0))
	}
	if n >= 1024 {
		return fmt.tprintf("%.1f KiB", f32(n) / 1024.0)
	}
	return fmt.tprintf("%d B", n)
}

history_tab :: proc(ui: ^UI, app: ^App, r: Rect, y0: int) {
	history_ensure_config(&app.history)
	y := y0
	draw_label("Timeline", r.x + 8, y, col_white)
	draw_label_fit(
		fmt.tprintf("%d entries · %s snap · cap %s/%d", len(app.history.entries),
			history_format_bytes(app.history.snap_bytes),
			history_format_bytes(app.history.max_bytes), app.history.max_entries),
		r.x + 90, y, r.w - 98, col_text_dim,
	)
	y += 22
	if len(app.history.jump_undo) > 0 || len(app.history.jump_redo) > 0 {
		if button(ui, Rect{x = r.x + 8, y = y, w = 112, h = 24}, "Undo jump", col_field_bg, col_text) {
			if !history_jump_undo(app) {
				app.status = "nothing to undo"
				app.status_ok = false
			}
		}
		if button(ui, Rect{x = r.x + 126, y = y, w = 112, h = 24}, "Redo jump", col_field_bg, col_text) {
			if !history_jump_redo(app) {
				app.status = "nothing to redo"
				app.status_ok = false
			}
		}
		draw_label("Ctrl+Z/Ctrl+Y also undo/redo a jump", r.x + 246, y + 4, col_text_dim)
		y += 30
	} else {
		draw_label("click an entry to jump; jumps are undoable", r.x + 8, y + 4, col_text_dim)
		y += 24
	}
	view := Rect{x = r.x + 8, y = y, w = r.w - 16, h = r.y + r.h - 8 - y}
	if view.h < 60 {
		return
	}
	draw_rect(view, col_panel)
	draw_rect_outline(view, col_border)
	row_h := 26
	n := len(app.history.entries)
	if n == 0 {
		draw_label("no history yet - edit heights/colours or run Make", view.x + 8, view.y + 8, col_text_dim)
		return
	}
	// Newest first so the current state is always at the top of the list.
	content_h := f32(n * row_h)
	max_scroll := max(f32(0), content_h - f32(view.h))
	if w := rl.GetMouseWheelMove(); w != 0 && point_in(ui.mouse_pos, view) {
		app.history.scroll = clamp(app.history.scroll - w * f32(row_h), 0, max_scroll)
	}
	app.history.scroll = clamp(app.history.scroll, 0, max_scroll)
	match := history_match_entry(app)
	rl.BeginScissorMode(c.int(view.x), c.int(view.y), c.int(view.w), c.int(view.h))
	ui.clip_on = true
	ui.clip = view
	for k in 0 ..< n {
		i := n - 1 - k // newest first
		row := Rect{x = view.x + 2, y = view.y + 2 + int(f32(k) * f32(row_h) - app.history.scroll), w = view.w - 4, h = row_h - 2}
		if row.y + row.h < view.y || row.y > view.y + view.h {
			continue
		}
		hover := point_in(ui.mouse_pos, row) && ui_live(ui, row)
		e := app.history.entries[i]
		bg := col_field_bg
		fg := col_text
		if e.kind == .Initial {
			fg = col_text_dim
		}
		if e.kind == .Jump {
			fg = col_warn
		}
		if i == match {
			bg = col_accent
			fg = col_white
		} else if hover {
			bg = rl.Color{42, 46, 56, 255}
		}
		draw_rect(row, bg)
		draw_rect_outline(row, col_border)
		draw_label_fit(history_row_label(app, i), row.x + 8, row.y + 4, row.w - 16, fg)
		if hover && ui.mouse_released {
			history_jump(app, i)
		}
	}
	ui.clip_on = false
	rl.EndScissorMode()
}
