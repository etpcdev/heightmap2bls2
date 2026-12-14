package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import hm "../utils"

// addoncheck: inspect a Blockland root's Add-Ons folder against the preset's
// brick-pack requirements (see utils/addons.odin + heightmap2bls/ADDON_CHECK.md).
//
// Usage:
//   hm2bls-cli addoncheck --root DIR --preset NAME
//   hm2bls-cli addoncheck --cs COLORFILE --out SAVE.bls --preset NAME
//   hm2bls-cli addoncheck --selftest
//
// Exit codes: 0 = no warning (packs present, built-in, Default, or unknown
// root), 1 = missing pack warning, 2 = usage error.

addoncheck_usage :: proc() {
	fmt.println("Usage: hm2bls-cli addoncheck [--root DIR] [--preset NAME]")
	fmt.println("       hm2bls-cli addoncheck --cs COLORFILE --out SAVE.bls [--preset NAME]")
	fmt.println("       hm2bls-cli addoncheck --selftest")
	fmt.println("  --root DIR    Blockland install folder (contains Add-Ons/)")
	fmt.println("  --cs FILE     derive the root from .../config/server/colorSet.txt")
	fmt.println("  --out FILE    derive the root from .../saves/<name>.bls")
	fmt.println("  --preset NAME default|mini|minitall|layered|full (default: default)")
	fmt.println("  --selftest    run fake-root acceptance checks in a temp directory")
	fmt.println("Exit: 0 ok/unknown root, 1 missing pack warning, 2 usage.")
}

run_addoncheck :: proc(args: []string) -> int {
	root := ""
	cs := ""
	out := ""
	preset := hm.Brick_Preset.Default
	selftest := false

	i := 0
	for i < len(args) {
		a := args[i]
		switch a {
		case "--root":
			if i + 1 >= len(args) {
				fmt.println("error: --root needs a value")
				return 2
			}
			root = args[i + 1]
			i += 2
		case "--cs":
			if i + 1 >= len(args) {
				fmt.println("error: --cs needs a value")
				return 2
			}
			cs = args[i + 1]
			i += 2
		case "--out":
			if i + 1 >= len(args) {
				fmt.println("error: --out needs a value")
				return 2
			}
			out = args[i + 1]
			i += 2
		case "--preset":
			if i + 1 >= len(args) {
				fmt.println("error: --preset needs a value")
				return 2
			}
			p, ok := parse_preset(args[i + 1])
			if !ok {
				fmt.printf("error: unknown preset '%s'\n", args[i + 1])
				return 2
			}
			preset = p
			i += 2
		case "--selftest":
			selftest = true
			i += 1
		case "--help", "-h":
			addoncheck_usage()
			return 0
		case:
			fmt.printf("error: unknown addoncheck flag '%s'\n", a)
			return 2
		}
	}
	if selftest {
		return run_addoncheck_selftest()
	}

	if len(root) == 0 && (len(cs) > 0 || len(out) > 0) {
		if derived, ok := hm.blockland_root_from_paths(cs, out); ok {
			root = derived
		}
	}

	rep := hm.addon_check(root, preset, context.allocator)
	defer hm.addon_report_destroy(&rep)

	fmt.printf("preset: %s\n", hm.addon_preset_label(preset))
	if rep.pack_count == 0 {
		fmt.println("required: none (Default uses base game bricks)")
	} else {
		fmt.print("required:")
		for idx in 0 ..< rep.pack_count {
			fmt.printf(" %s", rep.packs[idx].zip_name)
		}
		fmt.println()
	}
	if !rep.root_known {
		fmt.println("root: unknown (pass --root or paths under config/server/ and saves/)")
	} else {
		fmt.printf("root: %s\n", rep.root)
		fmt.printf("Add-Ons: %s (%s)\n", rep.addons_dir,
			"found" if rep.addons_found else "missing")
		if rep.built_in {
			fmt.println("built-in: base/ found - ModTer family supplied by the game")
		}
		for idx in 0 ..< rep.pack_count {
			p := rep.packs[idx]
			if p.built_in {
				fmt.printf("pack %s: built-in\n", p.zip_name)
			} else if p.found {
				fmt.printf("pack %s: present (%s)\n", p.zip_name, p.matched)
			} else {
				fmt.printf("pack %s: MISSING\n", p.zip_name)
			}
		}
	}
	warn := hm.addon_warning(&rep, context.temp_allocator)
	if len(warn) > 0 {
		fmt.printf("warning: %s\n", warn)
		return 1
	}
	fmt.println("addoncheck: ok")
	return 0
}

// ---------------------------------------------------------------------------
// Self-test: fake Blockland roots (present/absent/mixed-case/zip/folder/
// built-in/root derivation/unknown root). No generation: proves the check
// itself and that it only reads names.
// ---------------------------------------------------------------------------

ac_checks: int
ac_fails: int

ac_check :: proc(cond: bool, name: string) {
	ac_checks += 1
	if cond {
		fmt.printf("ok: %s\n", name)
	} else {
		fmt.printf("FAIL: %s\n", name)
		ac_fails += 1
	}
}

ac_mkdir :: proc(base, rel: string) -> string {
	p, _ := filepath.join({base, rel}, context.temp_allocator)
	_ = os.make_directory_all(p)
	return p
}

ac_file :: proc(base, rel: string) -> string {
	p, _ := filepath.join({base, rel}, context.temp_allocator)
	_ = os.write_entire_file(p, "x")
	return p
}

ac_warn_has :: proc(rep: ^hm.Addon_Report, needle: string) -> bool {
	w := hm.addon_warning(rep, context.temp_allocator)
	return strings.contains(w, needle)
}

run_addoncheck_selftest :: proc() -> int {
	ac_checks = 0
	ac_fails = 0
	base_tmp, terr := os.temp_directory(context.temp_allocator)
	if terr != nil {
		fmt.println("FAIL: no temp directory")
		return 1
	}
	base, _ := filepath.join({base_tmp, "hm2bls_addoncheck_selftest"}, context.temp_allocator)
	_ = os.remove_all(base)
	if err := os.make_directory_all(base); err != nil {
		fmt.println("FAIL: cannot create temp selftest dir")
		return 1
	}
	defer os.remove_all(base)

	// 1. root exists, no Add-Ons dir: Default quiet, Mini warns.
	r_none := ac_mkdir(base, "no_addons")
	{
		rep := hm.addon_check(r_none, .Default, context.temp_allocator)
		ac_check(rep.root_known && !rep.addons_found, "root known, Add-Ons missing detected")
		ac_check(rep.pack_count == 0, "Default needs no packs")
		ac_check(len(hm.addon_warning(&rep, context.temp_allocator)) == 0, "Default never warns")
	}
	{
		rep := hm.addon_check(r_none, .Mini, context.temp_allocator)
		ac_check(hm.addon_missing_count(&rep) == 1, "Mini reports one missing pack")
		ac_check(ac_warn_has(&rep, "Add-Ons folder missing"), "missing Add-Ons folder warned")
	}

	// 2. Mini zip exact name present.
	r_mini_zip := ac_mkdir(base, "mini_zip")
	_ = ac_mkdir(r_mini_zip, "Add-Ons")
	_ = ac_file(r_mini_zip, "Add-Ons/Brick_4n8brickH.zip")
	{
		rep := hm.addon_check(r_mini_zip, .Mini, context.temp_allocator)
		ac_check(rep.addons_found && rep.packs[0].found, "Mini zip present detected")
		ac_check(rep.packs[0].matched == "Brick_4n8brickH.zip", "zip entry name recorded")
		ac_check(len(hm.addon_warning(&rep, context.temp_allocator)) == 0, "Mini with pack does not warn")
	}
	{
		rep := hm.addon_check(r_mini_zip, .Mini_Tall, context.temp_allocator)
		ac_check(ac_warn_has(&rep, "Brick_4n8brickT.zip"), "MiniTall still warns when only Mini pack present")
	}

	// 3. Folder form, mixed case; wrong extension ignored.
	r_mini_dir := ac_mkdir(base, "mini_dir")
	_ = ac_mkdir(r_mini_dir, "Add-Ons/brick_4N8BRICKh")
	{
		rep := hm.addon_check(r_mini_dir, .Mini, context.temp_allocator)
		ac_check(rep.packs[0].found && rep.packs[0].matched == "brick_4N8BRICKh", "Mini mixed-case folder detected")
	}
	_ = os.remove_all(ac_mkdir(base, "mini_dir/Add-Ons/brick_4N8BRICKh"))
	_ = ac_file(r_mini_dir, "Add-Ons/Brick_4n8brickH.txt")
	{
		rep := hm.addon_check(r_mini_dir, .Mini, context.temp_allocator)
		ac_check(!rep.packs[0].found, "non-zip file with right stem is ignored")
	}

	// 4. Mixed-case extension + mixed-case preset.
	r_tall := ac_mkdir(base, "mini_tall")
	_ = ac_mkdir(r_tall, "Add-Ons")
	_ = ac_file(r_tall, "Add-Ons/BRICK_4N8BRICKt.ZIP")
	{
		rep := hm.addon_check(r_tall, .Mini_Tall, context.temp_allocator)
		ac_check(rep.packs[0].found, "MiniTall uppercase .ZIP detected")
		ac_check(len(hm.addon_warning(&rep, context.temp_allocator)) == 0, "MiniTall present quiet")
	}

	// 5. ModTer: mixed case, folder + zip + alternate no-Brick name; lower-case add-ons dir.
	r_modter := ac_mkdir(base, "modter_all")
	_ = ac_mkdir(r_modter, "add-ons")
	_ = ac_file(r_modter, "add-ons/brick_modter_basicpack.ZIP")
	_ = ac_mkdir(r_modter, "add-ons/ModTer_RampsPack")
	_ = ac_file(r_modter, "add-ons/BRICK_MODTER_4XPACK.zip")
	{
		rep := hm.addon_check(r_modter, .ModTerLayered, context.temp_allocator)
		ac_check(rep.addons_found, "lower-case add-ons dir matched case-insensitively")
		ac_check(rep.pack_count == 3 && hm.addon_missing_count(&rep) == 0, "all 3 ModTer packs detected")
		ac_check(len(hm.addon_warning(&rep, context.temp_allocator)) == 0, "ModTer with all packs quiet")
	}
	{
		rep := hm.addon_check(r_modter, .ModTerFull, context.temp_allocator)
		ac_check(hm.addon_missing_count(&rep) == 0, "ModTer Full uses same three packs")
	}

	// 6. ModTer partial: missing one pack warns with its zip name.
	r_modter_partial := ac_mkdir(base, "modter_partial")
	_ = ac_mkdir(r_modter_partial, "Add-Ons")
	_ = ac_file(r_modter_partial, "Add-Ons/Brick_ModTer_BasicPack.zip")
	_ = ac_file(r_modter_partial, "Add-Ons/Brick_ModTer_RampsPack.zip")
	{
		rep := hm.addon_check(r_modter_partial, .ModTerFull, context.temp_allocator)
		ac_check(hm.addon_missing_count(&rep) == 1, "ModTer partial reports one missing")
		ac_check(ac_warn_has(&rep, "Brick_ModTer_4xPack.zip"), "missing 4x pack named in warning")
	}

	// 7. ModTer built-in: base/ marker satisfies ModTer without Add-Ons packs;
	// Mini is never built-in.
	r_builtin := ac_mkdir(base, "builtin")
	_ = ac_mkdir(r_builtin, "Add-Ons")
	_ = ac_mkdir(r_builtin, "base")
	{
		rep := hm.addon_check(r_builtin, .ModTerFull, context.temp_allocator)
		ac_check(rep.built_in && hm.addon_missing_count(&rep) == 0, "base/ marks ModTer built-in")
		ac_check(len(hm.addon_warning(&rep, context.temp_allocator)) == 0, "built-in ModTer does not warn")
	}
	{
		rep := hm.addon_check(r_builtin, .Mini, context.temp_allocator)
		ac_check(!rep.built_in && hm.addon_missing_count(&rep) == 1, "Mini ignores ModTer base/ built-in")
		ac_check(ac_warn_has(&rep, "Brick_4n8brickH.zip"), "Mini warns even with base/ present")
	}

	// 8. Built-in marker alone (no Add-Ons dir) still quiet for ModTer.
	r_builtin2 := ac_mkdir(base, "builtin_no_addons")
	_ = ac_mkdir(r_builtin2, "BASE")
	{
		rep := hm.addon_check(r_builtin2, .ModTerLayered, context.temp_allocator)
		ac_check(rep.built_in && !rep.addons_found, "case-insensitive BASE/ built-in without Add-Ons")
		ac_check(len(hm.addon_warning(&rep, context.temp_allocator)) == 0, "built-in quiet without Add-Ons dir")
	}

	// 9. Unknown root is graceful: no warning, root_known=false.
	{
		rep := hm.addon_check("", .Mini, context.temp_allocator)
		ac_check(!rep.root_known, "empty root stays unknown")
		ac_check(rep.pack_count == 1, "unknown root still knows Mini requires one pack")
		ac_check(len(hm.addon_warning(&rep, context.temp_allocator)) == 0, "unknown root does not warn")
	}
	{
		rep := hm.addon_check("", .ModTerFull, context.temp_allocator)
		ac_check(len(hm.addon_warning(&rep, context.temp_allocator)) == 0, "unknown root ModTer quiet")
	}

	// 10. Root derivation from Colorset and Output paths (mixed-case folders).
	r_derive := ac_mkdir(base, "derive")
	_ = ac_mkdir(r_derive, "Config/Server")
	_ = ac_mkdir(r_derive, "Saves")
	_ = ac_mkdir(r_derive, "Add-Ons")
	cs_path := ac_file(r_derive, "Config/Server/colorSet.txt")
	out_path := ac_file(r_derive, "Saves/map.bls")
	_ = ac_file(r_derive, "Add-Ons/brick_4n8brickh.zip")
	{
		r1, ok := hm.blockland_root_from_colorset(cs_path)
		ac_check(ok && r1 == r_derive, "root derived from config/server/colorSet.txt (case-insensitive)")
		r2, ok2 := hm.blockland_root_from_output(out_path)
		ac_check(ok2 && r2 == r_derive, "root derived from saves/map.bls (case-insensitive)")
		rp, okp := hm.blockland_root_from_paths(cs_path, out_path)
		ac_check(okp && rp == r_derive, "combined root resolution")
		rep := hm.addon_check(rp, .Mini, context.temp_allocator)
		ac_check(rep.packs[0].found && len(hm.addon_warning(&rep, context.temp_allocator)) == 0,
			"derived root resolves Mini pack")
	}
	{
		// Output-only root (colorset from elsewhere).
		fake_cs, _ := filepath.join({base, "not_blockland", "colorset_default.txt"}, context.temp_allocator)
		rp, okp := hm.blockland_root_from_paths(fake_cs, out_path)
		ac_check(okp && rp == r_derive, "output-only root derivation")
		_, bad := hm.blockland_root_from_paths(fake_cs, fake_cs)
		ac_check(!bad, "unrelated paths yield unknown root")
	}
	{
		// Structural path but root directory does not exist -> unknown.
		ghost, _ := filepath.join({base, "ghost_root"}, context.temp_allocator)
		gcs, _ := filepath.join({ghost, "config", "server", "colorSet.txt"}, context.temp_allocator)
		_, ok := hm.blockland_root_from_paths(gcs, "")
		ac_check(!ok, "missing root dir stays unknown (no false warning)")
	}

	fmt.println()
	if ac_fails == 0 {
		fmt.printf("addoncheck selftest: PASSED (%d checks)\n", ac_checks)
		return 0
	}
	fmt.printf("addoncheck selftest: FAILED (%d/%d)\n", ac_fails, ac_checks)
	return 1
}
