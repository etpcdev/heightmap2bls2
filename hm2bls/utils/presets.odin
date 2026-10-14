package utils

import "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// Named JSON presets + last-session autosave. Files live in
// <base>/hm2bls/presets/ (mirroring resources/, resolved the same way),
// one flat version-tagged object per file. The GUI converts to/from App.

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
	print_name:    string,
	pv_shade:      bool,
	// Flora post-process (trees & rocks). Added without bumping
	// SETTINGS_VERSION: old files load with flora off.
	flora:         bool,
	// Flora density percent (1..100). Added without bumping
	// SETTINGS_VERSION: missing field loads as 0, mapped to 100 on apply.
	flora_density: int,
}

// presets_dir resolves the presets folder the same way res_path resolves
// resources: under the binary's base, bare-relative fallback otherwise.
presets_dir :: proc(base: string, allocator := context.allocator) -> string {
	if base == "" {
		p, _ := filepath.join({"hm2bls", "presets"}, allocator)
		return p
	}
	p, _ := filepath.join({base, "hm2bls", "presets"}, allocator)
	return p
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

preset_path :: proc(base, name: string, allocator := context.allocator) -> (string, bool) {
	if !preset_name_ok(name, true) {
		return "", false
	}
	dir := presets_dir(base, context.temp_allocator)
	p, _ := filepath.join({dir, strings.concatenate({name, ".json"}, context.temp_allocator)}, allocator)
	return p, true
}

settings_ensure_dir :: proc(base: string) -> bool {
	dir := presets_dir(base, context.temp_allocator)
	return mkdir_all(dir)
}

// mkdir_all creates dir and any missing parents (os.make_directory is
// single-level; presets/ hangs two below the base).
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
settings_save :: proc(base, name: string, s: Settings) -> bool {
	path, ok := preset_path(base, name, context.temp_allocator)
	if !ok {
		return false
	}
	if !settings_ensure_dir(base) {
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
settings_load :: proc(base, name: string, allocator := context.allocator) -> (s: Settings, ok: bool) {
	path, pok := preset_path(base, name, context.temp_allocator)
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
settings_list :: proc(base: string, allocator := context.allocator) -> [dynamic]string {
	out := make([dynamic]string, allocator)
	dir := presets_dir(base, context.temp_allocator)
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

settings_delete :: proc(base, name: string) -> bool {
	path, ok := preset_path(base, name, context.temp_allocator)
	if !ok {
		return false
	}
	return os.remove(path) == nil
}
