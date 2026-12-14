package gui

import "base:runtime"
import "core:sync"
import "core:testing"
import "core:thread"
import hm "../utils"

// Headless regression proof for the Make Water-level bug: procgen_apply must
// preserve the user's Water level setting (Auto stays Auto, explicit stays
// explicit); the Sea slider only shapes terrain.
//
// The biome paint worker frees its job buffers from its own thread, so the
// test uses the default heap allocator for the whole run (the testing
// runner's per-thread tracking allocator is not cross-thread safe).

@(private)
make_water_test_run :: proc(t: ^testing.T, auto: bool, pct: int, label: string) {
	old_allocator := context.allocator
	context.allocator = runtime.heap_allocator()
	defer context.allocator = old_allocator

	app := App{}
	app.proc_size = 16
	app.proc_seed = 1234
	app.proc_scale = 1
	app.proc_octaves = 4
	app.proc_erosion = 12
	app.proc_age = 0
	app.proc_sea = 85
	app.proc_mask = .None
	app.biome_idx = 0
	app.water_auto = auto
	app.water_pct = pct

	procgen_apply(&app)
	testing.expectf(t, app.water_auto == auto && app.water_pct == pct,
		"%s: Make changed Water level to auto=%t pct=%d", label, app.water_auto, app.water_pct)

	// Join the async biome paint worker and release owned buffers.
	if app.bm_busy {
		if app.bm_job != nil {
			sync.atomic_store(&app.bm_job.cancel, true)
		}
		for !thread.is_done(app.bm_thread) {}
		biome_finish(&app)
	}
	if app.hm_img.rgba != nil {
		delete(app.hm_img.rgba)
	}
	if app.hm_img.h16 != nil {
		delete(app.hm_img.h16)
	}
	if app.bm_img.rgba != nil {
		delete(app.bm_img.rgba)
	}
	history_destroy(&app)
}

@(test)
test_make_preserves_water_level :: proc(t: ^testing.T) {
	make_water_test_run(t, true, hm.WATER_AUTO_DISPLAY_PCT, "Auto")
	make_water_test_run(t, false, 33, "explicit")
}
