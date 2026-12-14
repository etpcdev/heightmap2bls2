package utils

import "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// Named JSON presets + last-session autosave. Files live in the per-user
// presets folder (see paths.odin: <config>/hm2bls2/presets, override
// $HM2BLS_PRESETS_DIR), one flat version-tagged object per file. The GUI
// converts to/from App.

SETTINGS_VERSION :: 1
PRESET_LAST      :: "last" // reserved autosave name (hidden from listings)
PRESET_MAX_NAME  :: 48

Settings :: struct {
	version:       int,
	hm_path:       string,
	cm_path:       string,
	cs_path:       string,
	out_path:      string,
	target_w:      int,
	target_l:      int,
	max_z:         int,
	step:          int,
	bl_id:         int,
	ground:        bool,
	gapfill:       bool,
	optimize:      bool,
	write_owner:   bool,
	preset:        int, // Brick_Preset as int (range-checked on apply)
	modter_wedges: bool,
	modter_size:   int, // validated on apply
	// ModTer Full granularity (base cell studs 4/8/16/32/64). Added without
	// bumping SETTINGS_VERSION: old files load as 0 and apply maps it to the
	// finest granularity (4), which is the documented default.
	modter_gran:   int,
	// ModTer Full smoothing passes (0..20). Also added without a version
	// bump: old files load as 0 = no smoothing, the documented default.
	modter_smooth: int,
	print_name:    string,
	pv_shade:      bool,
	// Flora post-process (trees & rocks). Added without bumping
	// SETTINGS_VERSION: old files load with flora off.
	flora:         bool,
	// Flora density percent (1..100). Added without bumping
	// SETTINGS_VERSION: missing field loads as 0, mapped to 100 on apply.
	flora_density: int,
	// Make-tab continental mask (Proc_Mask as int: 0 = None/off) and flow
	// erosion age (0 = classic droplet engine, >0 = flow/river solver).
	// Added without bumping SETTINGS_VERSION: old files load as 0/0, which
	// is the documented off/default path (byte-identical old output).
	proc_mask:     int,
	proc_age:      int,
	// mtime of the last successful Generate (ns). Recognises the app's own
	// output across restarts, so reopening the app and pressing Generate
	// does not ask for an overwrite confirmation on our own file.
	last_out_ns: i64,
	// Optional colour features (appended at the end; old presets load as
	// false = legacy byte-identical output). Retired hillshade/slope_tint
	// keys in old files are ignored by json.unmarshal (unknown fields are
	// skipped without error) and are no longer written.
	perceptual_colour: bool,
	colour_dither:     bool,
	// Height curve control points (append-only field; added without bumping
	// SETTINGS_VERSION). Old files lack it and load as the zero curve, which
	// height_curve_normalized turns into the identity (off). Applying the
	// curve is an explicit height edit, never a pipeline step.
	height_curve: Height_Curve,
	// Generate colour source (0 File, 1 Auto-biome, 2 Auto-material; see
	// utils/pipeline.odin Colour_Source). Appended at the very end and added
	// without bumping SETTINGS_VERSION: old files load as 0 = File, the
	// classic behaviour. Out-of-range values are clamped to File on apply.
	colour_source: int,
	// Opt-in update check: 0 = never asked, 1 = enabled, 2 = disabled.
	// Appended last without a SETTINGS_VERSION bump: old files load as 0
	// (unasked) on purpose, so upgrading asks once for consent. The GUI
	// maps anything else to Unasked (see utils/update.odin).
	update_check: int,
	// Adaptive multi-size LOD for classic presets (large bricks on uniform
	// footprints, small on detail, chosen per region). Appended without a
	// SETTINGS_VERSION bump: old files load with LOD off (byte-identical
	// output). See utils/lod.odin.
	lod:           bool,
	// Brick-budget autopilot target brick count (0 = off). Appended the same
	// way: old files load 0 = off. See utils/budget.odin.
	budget:        int,
	// Biome transition blending (P3): secondary theme index and transition
	// band width percent (0 = off). Appended without bumping
	// SETTINGS_VERSION: old files load as 0/0 = blend off.
	biome_sec:   int,
	biome_blend: int,
	// Output extras (all default off; old presets load false/empty = legacy
	// bytes unchanged). no_collide_flora makes flora/decor bricks collision 0.
	no_collide_flora: bool,
	// Print-text signs (utils/signs.odin): the sign print token (default
	// "Letters/A"), landmark count, and enabled flag. Old files load false /
	// empty; apply maps empty to the default token and count 0 to 3.
	signs:      bool,
	sign_print: string,
	sign_count: int,
	// Generation report card (utils/report.odin): JSON and/or HTML next to
	// the save (report_path "" = derive from out_path). Old files load off.
	report_json: bool,
	report_html: bool,
	report_path: string,
	// Auto thumbnail: optional PNG next to the save (old files load off).
	thumbnail: bool,
	// Playability pass (appended last; old files load false = off, and
	// play_step 0 is mapped to PLAY_STEP_DEFAULT on apply). See
	// utils/playability.odin.
	playable:      bool,
	play_step:     int, // plates per stud (PLAY_STEP_DEFAULT = 3)
	// Water level map setting, appended after all wave3 fields without a
	// SETTINGS_VERSION bump: 0 = Auto (legacy 5% height-percentile water
	// table; old files load 0 and behave exactly as before); 1..101 =
	// explicit height-range percent (stored = pct + 1). See utils/water.odin.
	// Feeds the flora habitat gates, the live flora estimate and the 3D
	// preview water plane. Narrow public surface for later rivers/lakes
	// merge: encode/decode + water_level_for_grid.
	water_level:   int,
	// River networks + lake flooding (P3, append-only; old files load both
	// toggles false = byte-identical legacy output). lake_level = -1 means
	// auto (lake_level_pct, or the shared water_level setting when explicit).
	// See utils/hydro.odin.
	rivers:         bool,
	river_strength: int,
	river_width:    int,
	lakes:          bool,
	lake_level:     int,
	lake_level_pct: int,
}

// preset_name_ok validates a user-visible preset name (no separators,
// no traversal, bounded length). allow_last admits the reserved autosave.
preset_name_ok :: proc(name: string, allow_last := false) -> bool {
	if len(name) == 0 || len(name) > PRESET_MAX_NAME {
		return false
	}
	if !allow_last && name == PRESET_LAST {
		return false
	}
	for r in name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' || r == ' '
		if !ok {
			return false
		}
	}
	if strings.contains(name, "..") {
		return false
	}
	return true
}

preset_path :: proc(name: string, allocator := context.allocator) -> (string, bool) {
	if !preset_name_ok(name, true) {
		return "", false
	}
	dir := presets_dir(context.temp_allocator)
	p, _ := filepath.join({dir, strings.concatenate({name, ".json"}, context.temp_allocator)}, allocator)
	return p, true
}

settings_ensure_dir :: proc() -> bool {
	dir := presets_dir(context.temp_allocator)
	return mkdir_all(dir)
}

// mkdir_all creates dir and any missing parents (os.make_directory is
// single-level; the presets folder hangs three levels below the root).
mkdir_all :: proc(dir: string) -> bool {
	if os.exists(dir) {
		return true
	}
	parent := dir
	if i := strings.last_index_byte(dir, '/'); i >= 0 {
		parent = dir[:i] if i > 0 else "/"
	} else if i := strings.last_index_byte(dir, '\\'); i >= 0 {
		parent = dir[:i] if i > 0 else "\\"
	} else {
		return false // relative single element: nothing above to make
	}
	if parent != dir {
		if !mkdir_all(parent) {
			return false
		}
	}
	return os.make_directory(dir) == nil
}

// settings_save marshals one pretty-printed JSON file. False on any
// failure (bad name, mkdir, marshal, write) — caller reports status.
settings_save :: proc(name: string, s: Settings) -> bool {
	path, ok := preset_path(name, context.temp_allocator)
	if !ok {
		return false
	}
	if !settings_ensure_dir() {
		return false
	}
	data, err := json.marshal(s, {pretty = true, use_spaces = true}, context.temp_allocator)
	if err != nil {
		return false
	}
	return os.write_entire_file(path, data) == nil
}

// settings_load parses one preset file; strings use allocator (temp +
// clone at the call site is the usual pattern). Version mismatch fails.
settings_load :: proc(name: string, allocator := context.allocator) -> (s: Settings, ok: bool) {
	path, pok := preset_path(name, context.temp_allocator)
	if !pok {
		return {}, false
	}
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil {
		return {}, false
	}
	if uerr := json.unmarshal(data, &s, allocator = allocator); uerr != nil {
		return {}, false
	}
	if s.version != SETTINGS_VERSION {
		return {}, false
	}
	return s, true
}

// settings_list returns sorted preset stems (*.json minus the reserved
// autosave). Caller owns the strings; empty (non-nil) when none/absent.
settings_list :: proc(allocator := context.allocator) -> [dynamic]string {
	out := make([dynamic]string, allocator)
	dir := presets_dir(context.temp_allocator)
	d, oerr := os.open(dir)
	if oerr != nil {
		return out
	}
	defer os.close(d)
	fis, rerr := os.read_dir(d, -1, context.temp_allocator)
	if rerr != nil {
		return out
	}
	defer os.file_info_slice_delete(fis, context.temp_allocator)
	for fi in fis {
		if fi.type != .Regular {
			continue
		}
		name := fi.name
		if !strings.has_suffix(name, ".json") {
			continue
		}
		stem := name[:len(name)-5]
		if stem == PRESET_LAST {
			continue
		}
		if !preset_name_ok(stem) {
			continue
		}
		append(&out, strings.clone(stem, allocator))
	}
	slice.sort(out[:])
	return out
}

settings_delete :: proc(name: string) -> bool {
	path, ok := preset_path(name, context.temp_allocator)
	if !ok {
		return false
	}
	return os.remove(path) == nil
}

// presets_migrate_legacy imports <base>/hm2bls/presets/*.json (the pre-user-
// folder location) into the per-user folder once: only while that folder has
// no JSON files of its own, so nothing is ever overwritten. The legacy folder
// is left untouched. Returns the number of files copied.
presets_migrate_legacy :: proc(base: string) -> (copied: int) {
	if len(base) == 0 {
		return 0
	}
	legacy, _ := filepath.join({base, "hm2bls", "presets"}, context.temp_allocator)
	if !os.exists(legacy) {
		return 0
	}
	dst := presets_dir(context.temp_allocator)

	// Destination already has presets: treat it as the source of truth.
	if d, oerr := os.open(dst); oerr == nil {
		fis, rerr := os.read_dir(d, -1, context.temp_allocator)
		os.close(d)
		if rerr == nil {
			has := false
			for fi in fis {
				if fi.type == .Regular && strings.has_suffix(fi.name, ".json") {
					has = true
					break
				}
			}
			os.file_info_slice_delete(fis, context.temp_allocator)
			if has {
				return 0
			}
		}
	}

	d, oerr := os.open(legacy)
	if oerr != nil {
		return 0
	}
	defer os.close(d)
	fis, rerr := os.read_dir(d, -1, context.temp_allocator)
	if rerr != nil {
		return 0
	}
	defer os.file_info_slice_delete(fis, context.temp_allocator)
	if !settings_ensure_dir() {
		return 0
	}
	for fi in fis {
		if fi.type != .Regular || !strings.has_suffix(fi.name, ".json") {
			continue
		}
		src, _ := filepath.join({legacy, fi.name}, context.temp_allocator)
		data, derr := os.read_entire_file(src, context.temp_allocator)
		if derr != nil {
			continue
		}
		path, pok := preset_path(fi.name[:len(fi.name)-5], context.temp_allocator)
		if !pok {
			continue // e.g. last.json passes; junk names are skipped
		}
		if os.write_entire_file(path, data) == nil {
			copied += 1
		}
	}
	return copied
}
