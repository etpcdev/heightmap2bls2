package gui

import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import rl "vendor:raylib"
import hm "../utils"

// ---------------------------------------------------------------------------
// Generate: async job, cancel, overwrite guard, readiness + first-run hints
// ---------------------------------------------------------------------------
//
// Generating used to run synchronously on the GUI thread: a 512x512 ModTer
// map froze the window for seconds with no way out. It now runs the same
// pipeline on a worker (like the voxel preview and the biome paint), with a
// Cancel button, a live elapsed-time status, and a cooperative cancel flag
// threaded into hm.generate (Generate_Params.cancel).
//
// Everything the worker touches is snapshotted at launch: paths and the
// print name are heap clones and the painted grids are copied, so editing
// the panel (or painting) while a generation runs cannot race the worker.

// How long the overwrite confirmation stays armed (seconds).
OW_ARM_SECS :: 8.0

// Gen_Job carries one generation across the worker thread boundary. The
// worker fills times/status/ok; the main thread (gen_finish) reads them
// after the join and applies the panel updates.
Gen_Job :: struct {
	params: hm.Generate_Params,
	times:  hm.Gen_Times,

	// owned snapshot strings (freed in gen_finish)
	hm_path:    string,
	cm_path:    string,
	cs_path:    string,
	out_path:   string,
	print_name: string,
	sign_print: string,
	report_path: string,

	// owned override grids (painted heights / colours), nil when unused
	hm_rgba: []u8,
	hm_h16:  []u16,
	hm_w:    int,
	hm_h:    int,
	use_hm:  bool,
	cm_rgba: []u8,
	cm_w:    int,
	cm_h:    int,
	use_cm:  bool,
	use_biome: bool, // the biome layer fed the colour input
	cave_ops: []hm.Cave_Op, // owned snapshot when caves active on Full

	status:    string, // heap clone set by the worker
	ok:        bool,
	cancel:    bool, // GUI thread sets (atomically); pipeline polls
	cancelled: bool, // worker sets when the abort flag shortened the run
	addon_warn: string, // missing add-on warning snapshotted at launch (owned)
}

// output_mtime_ns returns path's modification time in Unix nanoseconds (0
// when the file is missing or unreadable).
output_mtime_ns :: proc(path: string) -> i64 {
	if path == "" {
		return 0
	}
	fi, err := os.stat(path, context.temp_allocator)
	if err != nil {
		return 0
	}
	return time.time_to_unix_nano(fi.modification_time)
}

// newest_input_ns is the newest mtime across the generation inputs; 0 when
// nothing can be stat'ed (then the guard makes no claim either way).
newest_input_ns :: proc(app: ^App, include_colour: bool) -> i64 {
	newest := i64(0)
	if t := output_mtime_ns(app.hm_path); t > newest {
		newest = t
	}
	if t := output_mtime_ns(app.cs_path); t > newest {
		newest = t
	}
	if include_colour {
		if t := output_mtime_ns(app.cm_path); t > newest {
			newest = t
		}
	}
	return newest
}

// overwrite_needs_confirm is the pure decision behind the output guard:
// warn only when the output already exists, is newer than every input (so
// it is not a stale leftover) and is not the file this session wrote last.
// Every "unknown" input (0) makes the guard stay quiet rather than nag.
overwrite_needs_confirm :: proc(has_out: bool, out_ns, newest_in_ns, own_ns: i64) -> bool {
	if !has_out || out_ns <= 0 {
		return false
	}
	if newest_in_ns <= 0 {
		return false
	}
	if out_ns <= own_ns {
		return false
	}
	return out_ns > newest_in_ns
}

// overwrite_armed reports whether the second press may proceed now.
overwrite_armed :: proc(app: ^App) -> bool {
	return app.ow_armed && app.ow_path == app.out_path && rl.GetTime() < app.ow_until
}

// overwrite_arm arms the guard for the next press of the same output.
overwrite_arm :: proc(app: ^App) {
	app.ow_armed = true
	delete(app.ow_path)
	app.ow_path = strings.clone(app.out_path)
	app.ow_until = rl.GetTime() + OW_ARM_SECS
}

// overwrite_disarm clears the arm (after a run starts or the path changes).
overwrite_disarm :: proc(app: ^App) {
	app.ow_armed = false
	delete(app.ow_path)
	app.ow_path = ""
	app.ow_until = 0
}

// can_generate is the allocation-free readiness check behind the Generate
// button colour (green = ready, grey = not). preflight() is still the one
// that builds the reason text on press; this one never allocates, so it can
// run every frame.
can_generate :: proc(app: ^App) -> bool {
	if app.gen_busy || app.bm_busy {
		return false
	}
	if app.hm_path == "" || !os.exists(app.hm_path) {
		return false
	}
	if app.gen_colour == .File {
		if app.colour_source == .Biome {
			if app.bm_img.rgba == nil {
				return false
			}
		} else {
			if app.cm_path == "" && app.cm_seq == 0 {
				return false
			}
			if app.cm_path != "" && !os.exists(app.cm_path) {
				return false
			}
		}
	}
	if app.cs_path == "" || !os.exists(app.cs_path) {
		return false
	}
	if app.hm_img.rgba == nil {
		return false
	}
	w := app.target_w if app.target_w > 0 else app.hm_img.width
	h := app.target_l if app.target_l > 0 else app.hm_img.height
	if w <= 0 || h <= 0 || (w * h > hm.MAX_PIXELS && (app.budget <= 0 || app.preset == .ModTerFull)) {
		return false
	}
	if !app.pv_busy && app.pv_built_key == app.pv_key && app.pv.est_bricks > hm.MAX_BRICKS {
		return false
	}
	return true
}

// first_run_hint explains a broken setup in recovery terms instead of
// leaving only red status text: shipped resources missing next to the
// binary, or a game path that a fresh install never had. Empty = all good.
first_run_hint :: proc(app: ^App, allocator := context.allocator) -> string {
	// The shipped resources hang under <base>/hm2bls/resources. If they are
	// gone the binary was moved away from its install folder.
	probe := res_path(app.base_dir, "hm2bls", "resources", "colorset_default.txt", allocator = context.temp_allocator)
	if !os.exists(probe) {
		return strings.clone("resources missing - reinstall or run from the install folder", allocator)
	}
	// A game path the user picked that has since moved: point at the folder
	// that must contain the file, not just at the missing file.
	if len(app.cs_path) > 0 && !os.exists(app.cs_path) {
		return strings.clone("colorset missing - click BL Root, pick your game folder", allocator)
	}
	if len(app.hm_path) > 0 && !os.exists(app.hm_path) {
		return strings.clone("heightmap missing - pick it again in the Heightmap row", allocator)
	}
	if app.gen_colour == .File && app.colour_source != .Biome && len(app.cm_path) > 0 && !os.exists(app.cm_path) {
		return strings.clone("colormap missing - pick it again in the Colormap row", allocator)
	}
	if len(app.out_path) == 0 {
		return strings.clone("no output path - type one in the Output row", allocator)
	}
	// Advisory, not a setup failure: a non-default preset whose add-on pack
	// is not in Blockland's Add-Ons folder still generates, but its bricks
	// would be missing in game. Unknown roots stay silent.
	if w := hm.addon_warning(&app.addon, allocator); len(w) > 0 {
		return w
	}
	return ""
}

// gen_launch snapshots the settings and starts the worker. The caller has
// already run preflight + the overwrite guard.
gen_launch :: proc(app: ^App) {
	job := new(Gen_Job)
	job.hm_path = strings.clone(app.hm_path)
	job.cm_path = strings.clone(app.cm_path)
	job.cs_path = strings.clone(app.cs_path)
	job.out_path = strings.clone(app.out_path)
	job.print_name = strings.clone(app.print_name)
	job.addon_warn = hm.addon_warning(&app.addon, context.allocator)
	job.sign_print = strings.clone(app.sign_print)
	job.report_path = strings.clone(app.report_path)
	job.params = hm.Generate_Params{
		hm_path       = job.hm_path,
		cm_path       = job.cm_path,
		cs_path       = job.cs_path,
		out_path      = job.out_path,
		target_w      = app.target_w,
		target_l      = app.target_l,
		max_z         = app.max_z,
		step          = app.step,
		bl_id         = app.bl_id,
		do_ground     = app.ground,
		do_gapfill    = app.gapfill,
		do_optimize   = app.optimize,
		lod           = app.lod,
		budget        = app.budget,
		no_collide_flora = app.no_collide_flora,
		signs         = app.signs,
		sign_print    = job.sign_print,
		sign_count    = app.sign_count,
		report_json   = app.report_json,
		report_html   = app.report_html,
		report_path   = job.report_path,
		thumbnail     = app.thumbnail,
		preset        = app.preset,
		write_owner   = app.write_owner,
		modter_wedges = app.modter_wedges,
		modter_size   = app.modter_size,
		modter_gran   = app.modter_gran,
		modter_smooth = app.modter_smooth,
		print_name    = job.print_name,
		flora         = app.flora,
		flora_biome   = app.biome_idx,
		flora_seed    = hm.flora_seed(app.proc_seed),
		flora_density = clamp(f32(app.flora_density) / 100, 0.01, 1),
		water_level   = hm.water_level_encode(app.water_auto, app.water_pct),
		perceptual_colour = app.perceptual_colour,
		colour_dither     = app.colour_dither,
		playable          = app.playable,
		play_step         = app.play_step,
		rivers            = app.rivers,
		river_strength    = app.river_strength,
		river_width       = app.river_width,
		lakes             = app.lakes,
		lake_level        = app.lake_level,
		lake_level_pct    = app.lake_level_pct,
		colour_source = app.gen_colour,
		colour_theme  = app.biome_idx,
		colour_seed   = 0, // fixed Auto-biome seed (BIOME_PAINT_SEED)
	}
	if app.cave_on && app.preset == .ModTerFull {
		if len(app.cave_pts) > 0 {
			job.cave_ops = cave_snapshot_ops(app)
			job.params.cave_ops = job.cave_ops
		}
		if app.cave_auto {
			job.params.cave_auto = cave_auto_cfg(app)
		}
	}
	// Painted edits feed generation from copies: the worker must never read
	// a grid the editor can mutate mid-run (that race is why this is a
	// snapshot and not a pointer).
	if app.paint_seq > 0 && app.hm_img.rgba != nil {
		job.use_hm = true
		job.hm_w = app.hm_img.width
		job.hm_h = app.hm_img.height
		job.hm_rgba = make([]u8, len(app.hm_img.rgba))
		copy(job.hm_rgba, app.hm_img.rgba)
		if app.hm_img.h16 != nil {
			job.hm_h16 = make([]u16, len(app.hm_img.h16))
			copy(job.hm_h16, app.hm_img.h16)
		}
	}
	// Colour snapshot only feeds Generate for the File source; the auto
	// sources paint their own grid in the pipeline (no colormap input).
	if app.gen_colour == .File {
		if app.colour_source == .Biome && app.bm_img.rgba != nil {
			job.use_cm = true
			job.use_biome = true
			job.cm_w = app.bm_img.width
			job.cm_h = app.bm_img.height
			job.cm_rgba = make([]u8, len(app.bm_img.rgba))
			copy(job.cm_rgba, app.bm_img.rgba)
		} else if app.cm_seq > 0 && app.cm_img.rgba != nil {
			job.use_cm = true
			job.cm_w = app.cm_img.width
			job.cm_h = app.cm_img.height
			job.cm_rgba = make([]u8, len(app.cm_img.rgba))
			copy(job.cm_rgba, app.cm_img.rgba)
		}
	}
	app.gen_job = job
	app.gen_thread = thread.create_and_start_with_data(job, gen_worker)
	app.gen_busy = true
	app.gen_started = time.now()
	app.status = strings.clone("generating... (Cancel to abort)")
	app.status_ok = true
	overwrite_disarm(app)
}

// gen_worker runs the pipeline off the GUI thread. It touches no App state
// and makes no GL calls; the default thread context gives it the heap
// allocator plus a per-thread temp allocator, so utils procs are safe.
gen_worker :: proc(data: rawptr) {
	job := (^Gen_Job)(data)
	p := job.params
	p.times = &job.times
	p.cancel = &job.cancel
	if job.use_hm && job.hm_rgba != nil {
		p.use_hm_override = true
		p.hm_override = hm.ImageRGBA{
			width = job.hm_w,
			height = job.hm_h,
			pixel_bytes = 4,
			rgba = job.hm_rgba,
			h16 = job.hm_h16,
		}
	}
	if job.use_cm && job.cm_rgba != nil {
		p.use_cm_override = true
		p.cm_override = hm.ImageRGBA{
			width = job.cm_w,
			height = job.cm_h,
			pixel_bytes = 4,
			rgba = job.cm_rgba,
		}
	}
	status, ok := hm.generate(p)
	job.status = strings.clone(status)
	job.ok = ok
	job.cancelled = !ok && sync.atomic_load(&job.cancel)
}

// gen_cancel asks a live run to abort at its next poll point.
gen_cancel :: proc(app: ^App) {
	if app.gen_busy && app.gen_job != nil {
		sync.atomic_store(&app.gen_job.cancel, true)
		app.status = strings.clone("cancelling generation...")
		app.status_ok = false
	}
}

// gen_poll collects a finished worker (panel updates stay on the main
// thread). Called once per frame next to refresh_voxel/biome_poll.
gen_poll :: proc(app: ^App) {
	if !app.gen_busy {
		return
	}
	if !thread.is_done(app.gen_thread) {
		return
	}
	gen_finish(app)
}

// gen_free_job releases a job's owned snapshots (never the borrowed ones).
gen_free_job :: proc(job: ^Gen_Job) {
	delete(job.hm_path)
	delete(job.cm_path)
	delete(job.cs_path)
	delete(job.out_path)
	delete(job.print_name)
	if len(job.addon_warn) > 0 {
		delete(job.addon_warn)
	}
	delete(job.sign_print)
	delete(job.report_path)
	if job.hm_rgba != nil {
		delete(job.hm_rgba)
	}
	if job.hm_h16 != nil {
		delete(job.hm_h16)
	}
	if job.cm_rgba != nil {
		delete(job.cm_rgba)
	}
	if job.cave_ops != nil {
		delete(job.cave_ops)
	}
	delete(job.status)
	free(job)
}

// gen_finish joins the worker and applies its result to the panel: timings,
// status line (with the (biome)/(edited) proof suffix), save size, and the
// timestamp the overwrite guard uses to recognise its own output.
gen_finish :: proc(app: ^App) {
	thread.join(app.gen_thread)
	thread.destroy(app.gen_thread)
	app.gen_thread = nil
	app.gen_busy = false
	job := app.gen_job
	app.gen_job = nil

	secs := time.duration_seconds(time.since(app.gen_started))
	app.gen_secs = secs
	app.gen_ok = job.ok
	app.gen_times = job.times

	// Status shows the file name only; full paths would overrun the panel.
	short, _ := strings.replace(job.status, job.out_path, filepath.base(job.out_path), 1, context.temp_allocator)
	if job.cancelled {
		short = "generation cancelled (nothing written)"
	} else if job.params.colour_source == .Auto_Biome {
		short = strings.concatenate({short, " (auto-biome)"}, context.temp_allocator)
	} else if job.params.colour_source == .Auto_Material {
		short = strings.concatenate({short, " (auto-material)"}, context.temp_allocator)
	} else if job.use_biome {
		short = strings.concatenate({short, " (biome)"}, context.temp_allocator)
	} else if job.use_hm || job.use_cm {
		short = strings.concatenate({short, " (edited)"}, context.temp_allocator)
	}
	// A successful run with a missing add-on pack keeps the warning first in
	// the status line so it is not lost (amber, not a hard failure).
	warn_ok := job.ok
	if job.ok && len(job.addon_warn) > 0 {
		short = strings.concatenate({job.addon_warn, " - ", short}, context.temp_allocator)
		warn_ok = false
	}
	app.status = strings.clone(short)
	app.status_ok = warn_ok

	// Actual save size (exact, unlike the live "~" estimate in the 3D pane).
	delete(app.size_text)
	if job.ok {
		if fi, err := os.stat(job.out_path, context.temp_allocator); err == nil {
			parts := strings.split(job.status, " ", context.temp_allocator)
			nbricks := parts[0] if len(parts) > 0 else "?"
			app.size_text = strings.clone(fmt.tprintf("Save: %s · %s (%s bricks)",
				filepath.base(job.out_path), hm.format_bytes(int(fi.size), context.temp_allocator), nbricks))
		} else {
			app.size_text = strings.clone("Save: wrote, size unknown")
		}
		// Remember the file we just wrote: the overwrite guard must not ask
		// to confirm our own output on the very next press, and the mtime
		// rides the last-session autosave so a restart does not nag either.
		delete(app.gen_wrote_path)
		app.gen_wrote_path = strings.clone(job.out_path)
		app.gen_wrote_ns = output_mtime_ns(job.out_path)
		preset_save_last(app)
	} else {
		app.size_text = strings.clone("Save: failed")
	}
	log.infof("generate: ok=%v %s (%.2fs)", job.ok, job.status, secs)
	gen_free_job(job)
}
