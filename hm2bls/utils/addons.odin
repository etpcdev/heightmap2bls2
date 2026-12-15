package utils

import "core:os"
import "core:path/filepath"
import "core:strings"

// ---------------------------------------------------------------------------
// Blockland add-on dependency check (P3)
// ---------------------------------------------------------------------------
//
// Non-default brick presets rely on Blockland add-ons shipped in the release
// `addons/` folder (mirrored from `brickpacks/`). A save built with Mini or
// MiniTall silently drops every brick when the matching pack is not installed
// in the game, so the GUI/CLI can inspect the Blockland `Add-Ons/` folder and
// warn BEFORE the user loads the save.
//
// The check is advisory by design: a missing pack is a warning, never a hard
// block. It also stays silent whenever the Blockland root is unknown (the
// factory Colorset/Output paths are not inside a game folder), because warning
// on an unknown root would be noise.
//
// Detection is visible-files only and case-insensitive:
//   * `Add-Ons/<PackName>` (extracted folder) or `Add-Ons/<PackName>.zip`
//     (what the game ships/loads) both count as present;
//   * the `Add-Ons` directory itself is matched case-insensitively;
//   * ModTer is also considered present when the install has Blockland's
//     built-in `base/` directory (current Blockland ships ModTer built-in;
//     see README.md preset table), or an alternate family name in Add-Ons.
//
// Design + proofs live in heightmap2bls/ADDON_CHECK.md.

ADDON_ADDONS_DIR_NAME :: "Add-Ons"
ADDON_MAX_PACKS       :: 3

Addon_Pack_Def :: struct {
	zip_name:   string, // canonical release filename shown to the user
	short:      string, // compact label used in the one-line panel warning
	names:      [4]string, // accepted Add-Ons entry stems (case-insensitive)
	name_count: int,
}

Addon_Pack_Status :: struct {
	zip_name: string, // borrowed from the static preset table
	short:    string,
	found:    bool,
	built_in: bool,
	matched:  string, // owned clone of the actual Add-Ons entry name, if any
}

Addon_Report :: struct {
	preset:       Brick_Preset,
	root:         string, // owned clone, "" when unknown
	addons_dir:   string, // owned path (candidate <root>/Add-Ons even if missing)
	root_known:   bool,
	addons_found: bool,
	built_in:     bool, // ModTer satisfied by Blockland's built-in base/
	packs:        [ADDON_MAX_PACKS]Addon_Pack_Status,
	pack_count:   int,
}

// ModTer ships as three packs. The first name is the release zip; the
// no-`Brick_` spellings are accepted as documented alternates for installs
// that keep the packs under a shorter folder name.
@(private = "file")
defs_mini := [?]Addon_Pack_Def{
	Addon_Pack_Def{
		zip_name   = "Brick_4n8brickH.zip",
		short      = "Brick_4n8brickH.zip",
		names      = [4]string{"Brick_4n8brickH", "", "", ""},
		name_count = 1,
	},
}

@(private = "file")
defs_mini_tall := [?]Addon_Pack_Def{
	Addon_Pack_Def{
		zip_name   = "Brick_4n8brickT.zip",
		short      = "Brick_4n8brickT.zip",
		names      = [4]string{"Brick_4n8brickT", "", "", ""},
		name_count = 1,
	},
}

@(private = "file")
defs_modter := [?]Addon_Pack_Def{
	Addon_Pack_Def{
		zip_name   = "Brick_ModTer_BasicPack.zip",
		short      = "ModTer Basic",
		names      = [4]string{"Brick_ModTer_BasicPack", "ModTer_BasicPack", "", ""},
		name_count = 2,
	},
	Addon_Pack_Def{
		zip_name   = "Brick_ModTer_RampsPack.zip",
		short      = "Ramps",
		names      = [4]string{"Brick_ModTer_RampsPack", "ModTer_RampsPack", "", ""},
		name_count = 2,
	},
	Addon_Pack_Def{
		zip_name   = "Brick_ModTer_4xPack.zip",
		short      = "4x",
		names      = [4]string{"Brick_ModTer_4xPack", "ModTer_4xPack", "", ""},
		name_count = 2,
	},
}

// preset_addon_defs returns the packs a preset needs. The slice points at
// static package tables (never freed); Default returns nil.
preset_addon_defs :: proc(p: Brick_Preset) -> []Addon_Pack_Def {
	switch p {
	case .Default:
		return nil
	case .Mini:
		return defs_mini[:]
	case .Mini_Tall:
		return defs_mini_tall[:]
	case .ModTerLayered, .ModTerFull:
		return defs_modter[:]
	}
	return nil
}

// addon_strip_trailing_sep trims trailing path separators (both slash kinds
// are recognised so Settings files moved between Linux and Windows still
// derive roots correctly).
addon_strip_trailing_sep :: proc(p: string) -> string {
	s := p
	for len(s) > 1 && (s[len(s) - 1] == '/' || s[len(s) - 1] == '\\') {
		s = s[:len(s) - 1]
	}
	return s
}

addon_basename :: proc(p: string) -> string {
	s := addon_strip_trailing_sep(p)
	for i := len(s) - 1; i >= 0; i -= 1 {
		if s[i] == '/' || s[i] == '\\' {
			return s[i + 1:]
		}
	}
	return s
}

addon_dirname :: proc(p: string) -> string {
	s := addon_strip_trailing_sep(p)
	for i := len(s) - 1; i >= 0; i -= 1 {
		if s[i] == '/' || s[i] == '\\' {
			if i == 0 {
				return s[:1]
			}
			return s[:i]
		}
	}
	return ""
}

// blockland_root_from_colorset recognises <root>/config/server/colorSet.txt
// (the path BL Root writes into the Colorset row).
blockland_root_from_colorset :: proc(cs_path: string) -> (string, bool) {
	cur := addon_strip_trailing_sep(cs_path)
	if len(cur) == 0 {
		return "", false
	}
	if !strings.equal_fold(addon_basename(cur), "colorSet.txt") {
		return "", false
	}
	cur = addon_dirname(cur)
	if !strings.equal_fold(addon_basename(cur), "server") {
		return "", false
	}
	cur = addon_dirname(cur)
	if !strings.equal_fold(addon_basename(cur), "config") {
		return "", false
	}
	root := addon_dirname(cur)
	if len(root) == 0 {
		return "", false
	}
	return root, true
}

// blockland_root_from_output recognises <root>/saves/<file> (the path BL Root
// writes into the Output row).
blockland_root_from_output :: proc(out_path: string) -> (string, bool) {
	cur := addon_strip_trailing_sep(out_path)
	if len(cur) == 0 {
		return "", false
	}
	if len(addon_basename(cur)) == 0 {
		return "", false
	}
	parent := addon_dirname(cur)
	if len(parent) == 0 {
		return "", false
	}
	if !strings.equal_fold(addon_basename(parent), "saves") {
		return "", false
	}
	root := addon_dirname(parent)
	if len(root) == 0 {
		return "", false
	}
	return root, true
}

@(private = "file")
_addon_is_dir :: proc(path: string) -> bool {
	fi, err := os.stat(path, context.temp_allocator)
	return err == nil && fi.type == .Directory
}

@(private = "file")
_find_child_dir_ci :: proc(parent, target: string, allocator := context.temp_allocator) -> (string, bool) {
	fis, err := os.read_all_directory_by_path(parent, context.temp_allocator)
	if err != nil {
		return "", false
	}
	defer os.file_info_slice_delete(fis, context.temp_allocator)
	for fi in fis {
		if fi.type == .Directory && strings.equal_fold(fi.name, target) {
			p, _ := filepath.join({parent, fi.name}, allocator)
			return p, true
		}
	}
	return "", false
}

// blockland_root_from_paths picks the Blockland root the app already knows
// from its Colorset and Output paths. The returned string is a slice of one
// of the inputs (no allocation). An unknown/moved root returns ("", false);
// callers stay quiet then instead of warning wrongly.
blockland_root_from_paths :: proc(cs_path, out_path: string) -> (string, bool) {
	cs_root, cs_ok := blockland_root_from_colorset(cs_path)
	cs_valid := cs_ok && _addon_is_dir(cs_root)
	out_root, out_ok := blockland_root_from_output(out_path)
	out_valid := out_ok && _addon_is_dir(out_root)
	if cs_valid && out_valid && cs_root != out_root {
		// Both look like real roots (e.g. a custom colorset from a second
		// install): prefer the one that actually has an Add-Ons folder.
		if _, ok := _find_child_dir_ci(cs_root, ADDON_ADDONS_DIR_NAME); ok {
			return cs_root, true
		}
		if _, ok := _find_child_dir_ci(out_root, ADDON_ADDONS_DIR_NAME); ok {
			return out_root, true
		}
	}
	if cs_valid {
		return cs_root, true
	}
	if out_valid {
		return out_root, true
	}
	return "", false
}

// addon_check inspects a Blockland root against a preset's pack requirements.
// root == "" means unknown (root_known stays false, no packs are resolved).
// All owned strings in the returned report use `allocator`; free with
// addon_report_destroy.
addon_check :: proc(root: string, preset: Brick_Preset, allocator := context.allocator) -> Addon_Report {
	rep := Addon_Report{preset = preset}
	defs := preset_addon_defs(preset)
	rep.pack_count = len(defs)
	for i in 0 ..< rep.pack_count {
		rep.packs[i].zip_name = defs[i].zip_name
		rep.packs[i].short = defs[i].short
	}
	if len(root) == 0 {
		return rep
	}
	clean_root := addon_strip_trailing_sep(root)
	if len(clean_root) == 0 {
		return rep
	}
	rep.root = strings.clone(clean_root, allocator)
	rep.root_known = true

	addons_path, found_addons := _find_child_dir_ci(clean_root, ADDON_ADDONS_DIR_NAME, context.temp_allocator)
	if found_addons {
		rep.addons_found = true
		rep.addons_dir = strings.clone(addons_path, allocator)
	} else {
		cand, _ := filepath.join({clean_root, ADDON_ADDONS_DIR_NAME}, allocator)
		rep.addons_dir = cand
	}

	// Current Blockland ships ModTer built-in. Its shipped base-game content
	// lives under <root>/base; treat that as satisfying the ModTer family so
	// modern installs are not warned wrongly. Mini/MiniTall are never
	// built-in, so they always check Add-Ons.
	if preset_is_modter(preset) {
		if _, ok := _find_child_dir_ci(clean_root, "base", context.temp_allocator); ok {
			rep.built_in = true
			for i in 0 ..< rep.pack_count {
				rep.packs[i].built_in = true
				rep.packs[i].found = true
			}
			return rep
		}
	}
	if !rep.addons_found {
		return rep
	}

	fis, err := os.read_all_directory_by_path(rep.addons_dir, context.temp_allocator)
	if err != nil {
		return rep
	}
	defer os.file_info_slice_delete(fis, context.temp_allocator)
	for fi in fis {
		stem := ""
		switch fi.type {
		case .Directory:
			stem = fi.name
		case .Regular:
			if len(fi.name) > 4 &&
				strings.equal_fold(fi.name[len(fi.name) - 4:], ".zip") {
				stem = fi.name[:len(fi.name) - 4]
			}
		case .Symlink, .Undetermined, .Named_Pipe, .Socket, .Block_Device, .Character_Device:
			// Only real directories and .zip archives count as installed packs.
		}
		if len(stem) == 0 {
			continue
		}
		for i in 0 ..< rep.pack_count {
			if rep.packs[i].found {
				continue
			}
			def := defs[i]
			for j in 0 ..< def.name_count {
				if strings.equal_fold(stem, def.names[j]) {
					rep.packs[i].found = true
					rep.packs[i].matched = strings.clone(fi.name, allocator)
					break
				}
			}
		}
	}
	return rep
}

// addon_missing_count is the number of required packs not found/built-in.
addon_missing_count :: proc(rep: ^Addon_Report) -> int {
	n := 0
	for i in 0 ..< rep.pack_count {
		if !rep.packs[i].found {
			n += 1
		}
	}
	return n
}

// addon_warning returns the advisory one-line warning for the GUI/status,
// or "" when nothing should be shown (Default, unknown root, built-in
// ModTer, or every pack present). Owned string with `allocator` when non-empty.
addon_warning :: proc(rep: ^Addon_Report, allocator := context.allocator) -> string {
	if rep.pack_count == 0 {
		return ""
	}
	if !rep.root_known || rep.built_in {
		return ""
	}
	if !rep.addons_found {
		return strings.clone("Add-Ons folder missing - point BL Root at Blockland", allocator)
	}
	n := addon_missing_count(rep)
	if n == 0 {
		return ""
	}
	b := strings.builder_make(allocator)
	if n == 1 {
		strings.write_string(&b, "add-on missing: ")
		for i in 0 ..< rep.pack_count {
			if !rep.packs[i].found {
				strings.write_string(&b, rep.packs[i].zip_name)
				break
			}
		}
		return strings.to_string(b)
	}
	strings.write_string(&b, "add-ons missing: ")
	shown := 0
	for i in 0 ..< rep.pack_count {
		if rep.packs[i].found {
			continue
		}
		if shown > 0 {
			strings.write_string(&b, "+")
		}
		strings.write_string(&b, rep.packs[i].short)
		shown += 1
	}
	return strings.to_string(b)
}

// addon_report_destroy frees the report's owned strings and resets it.
addon_report_destroy :: proc(rep: ^Addon_Report) {
	if len(rep.root) > 0 {
		delete(rep.root)
	}
	if len(rep.addons_dir) > 0 {
		delete(rep.addons_dir)
	}
	for i in 0 ..< rep.pack_count {
		if len(rep.packs[i].matched) > 0 {
			delete(rep.packs[i].matched)
		}
	}
	rep^ = {}
}

// addon_preset_label is the user-facing preset name used by CLI output and
// the Help section.
addon_preset_label :: proc(p: Brick_Preset) -> string {
	switch p {
	case .Default:
		return "Default"
	case .Mini:
		return "Mini"
	case .Mini_Tall:
		return "MiniTall"
	case .ModTerLayered:
		return "ModTer Layered"
	case .ModTerFull:
		return "ModTer Full"
	}
	return "Default"
}
