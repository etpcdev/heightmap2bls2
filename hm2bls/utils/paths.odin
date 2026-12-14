package utils

import "core:os"
import "core:path/filepath"
import "core:strings"

// Per-user locations for state that must survive moving or reinstalling the
// app (named presets, last-session autosave, default output). Kept in one
// place so the GUI and the CLI agree on every OS.
//
// Linux:   $XDG_CONFIG_HOME/hm2bls2/presets  (default ~/.config/hm2bls2/presets)
// Windows: %LOCALAPPDATA%\hm2bls2\presets
// macOS:   ~/Library/Application Support/hm2bls2/presets (not a target yet;
//          os.user_config_dir just does the right thing)
//
// Neither location is inside the repo or next to the binary: an installed
// app (e.g. C:\Program Files) must not need write access to its own folder.

APP_DIR          :: "hm2bls2"
PRESETS_DIR_ENV  :: "HM2BLS_PRESETS_DIR"

// presets_dir returns the presets folder, or $HM2BLS_PRESETS_DIR when set
// (headless tests, portable installs). Falls back to a bare relative path
// only when the OS refuses to name a config dir.
presets_dir :: proc(allocator := context.allocator) -> string {
	if env, ok := os.lookup_env(PRESETS_DIR_ENV, context.temp_allocator); ok && len(env) > 0 {
		return strings.clone(env, allocator)
	}
	cfg, err := os.user_config_dir(context.temp_allocator)
	if err != nil {
		return strings.clone("hm2bls2/presets", allocator)
	}
	p, _ := filepath.join({cfg, APP_DIR, "presets"}, allocator)
	return p
}

// stamps_dir is the named-stamp library folder inside the presets folder
// (see utils/stamp_library.odin). Respects $HM2BLS_PRESETS_DIR through
// presets_dir, so headless tests and portable installs stay isolated.
stamps_dir :: proc(allocator := context.allocator) -> string {
	base := presets_dir(context.temp_allocator)
	p, _ := filepath.join({base, "stamps"}, allocator)
	return p
}

// default_out_path is the GUI's factory output: <Documents>/hm2bls2/map.bls.
// The output field stays fully editable; this is only the starting value.
default_out_path :: proc(allocator := context.allocator) -> string {
	docs, err := os.user_documents_dir(context.temp_allocator)
	if err != nil {
		return strings.clone("map.bls", allocator)
	}
	p, _ := filepath.join({docs, APP_DIR, "map.bls"}, allocator)
	return p
}
