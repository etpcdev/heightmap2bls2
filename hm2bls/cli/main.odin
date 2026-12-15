// hm2bls-cli: headless driver for the heightmap2bls pipeline (no GUI,
// no raylib). Every flag mirrors a GUI setting with the same factory
// defaults, so CLI output is byte-identical to GUI Generate given the
// same inputs. Built for scriptable perf tuning + regression: one binary
// runs headless anywhere (CI, Windows smoke) with no display.
//
// Usage:
//   hm2bls-cli gen --hm H --cm C --cs S --out O [options]
//   hm2bls-cli make --cs S --out O [--theme NAME] [make opts] [gen opts]
//   hm2bls-cli paint --hm H --out PNG [--theme NAME] [--seed N]
//   hm2bls-cli colorset --out TXT [--cm C] [--theme NAME] [make opts]
//   hm2bls-cli biomes
//   hm2bls-cli fuzz [--iters N] [--seed S] [--size N] [--skip K] [--flags N] [--keep] [--verbose]
//   hm2bls-cli --version
package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import hm "../utils"

// Gen_Opts mirrors Generate_Params + the Make-tab knobs. Defaults are the
// GUI factory defaults (gui.odin apply_factory_defaults / new_app).
Gen_Opts :: struct {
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
	flora:         bool, // flora post-process (trees & rocks)
	flora_density: int, // flora density percent 1..100
	water_auto:    bool, // water level Auto: gen = legacy 5% percentile; make = derive from Sea
	water_pct:     int, // explicit water level percent of height range 0..100
	perceptual_colour: bool, // nearest colour in CIELAB
	colour_dither:     bool, // blue-noise threshold dither
	preset:        hm.Brick_Preset,
	modter_wedges: bool,
	modter_size:   int,
	modter_gran:   int, // ModTer Full granularity (base cell studs)
	modter_smooth: int, // ModTer Full smoothing passes (0..20)
	print_name:    string,
	times:         bool,
	lod:           bool, // adaptive multi-size LOD (classic presets)
	budget:        int, // brick-budget autopilot target (0 = off)
	no_collide_flora: bool, // flora/decor bricks emit collision 0
	signs:         bool, // print-text signposts
	sign_print:    string, // sign print texture token
	sign_count:    int, // landmark sign count
	sign_at_set:   bool, // --sign-at chosen location
	sign_at_x:     int,
	sign_at_y:     int,
	report_json:   bool, // generation report card (JSON)
	report_html:   bool, // generation report card (HTML)
	report_path:   string, // report base path ("" = next to save)
	thumbnail:     bool, // auto thumbnail PNG next to save
	playable:      bool, // playability pass (carved stair route + cliff report)
	play_step:     int, // playability climb limit, plates per stud
	// make-mode knobs (gui.odin new_app defaults)
	theme:         int,
	theme2:        int, // secondary theme for biome transition blending
	blend_width:   int, // blend band width percent (0 = off)
	proc_size:     int,
	proc_seed:     int,
	proc_scale:    int,
	proc_octaves:  int,
	proc_erosion:  int,
	proc_age:      int, // flow erosion age 0..60 (0 = legacy droplet engine)
	proc_sea:      int,
	proc_mask:     hm.Proc_Mask, // continental mask (default none/off)
	hm_out:        string,
	cm_out:        string,
	from_save:     string, // colorset subcommand: extract palette from a .bls
	solve:         bool, // colorset subcommand: 64-colour per-map solver
	paint_seed:    int, // paint-mode seed (default = fixed Auto-biome seed)
	// Generate colour source: File (default; --cm or default colourmap) or
	// the two height-driven auto modes (no --cm needed). Appended last.
	colour_source: hm.Colour_Source,
	// named-preset plumbing: --settings loads a GUI Settings JSON as the
	// base (explicit flags win); --save-settings writes the final opts.
	load_settings: string,
	save_settings: string,
	// GUI Settings round-trip (the curve is an editor setting here, not a
	// pipeline step: gen never applies it automatically).
	height_curve:  hm.Height_Curve,
	// Optional cave/arch ops (ModTer Full only; parsed from repeated
	// --cave-tunnel / --cave-portal / --cave-ring flags).
	cave_ops:      [dynamic]hm.Cave_Op,
	// Heightmap-aware auto caves (ModTer Full only; --cave-auto).
	cave_auto:       bool,
	cave_auto_count: int,
	cave_auto_depth: int,
	cave_auto_seed:  int,
	// River networks + lake flooding (P3; appended last, default off).
	rivers:         bool,
	river_strength: int,
	river_width:    int,
	lakes:          bool,
	lake_level:     int,
	lake_level_pct: int,
	// crop mode: region in generation-grid cells (game orientation; pixels
	// for classic/Layered, base cells for Full) + exact-brick crop output.
	// Appended last so earlier fields keep their order.
	crop_x:        int,
	crop_y:        int,
	crop_w:        int,
	crop_h:        int,
	has_crop:      bool,
}

default_opts :: proc() -> Gen_Opts {
	return Gen_Opts{
		target_w = 250,
		target_l = 250,
		max_z = 300,
		step = 1,
		bl_id = 999999,
		ground = false,
		gapfill = true,
		optimize = false,
		write_owner = false,
		flora = false,
		flora_density = 100,
		water_auto = true,
		water_pct = hm.WATER_AUTO_DISPLAY_PCT,
		perceptual_colour = false,
		colour_dither = false,
		preset = .Default,
		modter_wedges = true,
		modter_size = 8,
		modter_gran = 4,
		modter_smooth = 0,
		print_name = "Letters/-space",
		times = false,
		lod = false,
		budget = 0,
		no_collide_flora = false,
		signs = false,
		sign_print = "Letters/A",
		sign_count = 3,
		sign_at_set = false,
		sign_at_x = 0,
		sign_at_y = 0,
		report_json = false,
		report_html = false,
		report_path = "",
		thumbnail = false,
		playable = false,
		play_step = hm.PLAY_STEP_DEFAULT,
		theme = 0,
		theme2 = 0,
		blend_width = 0,
		proc_size = 512,
		proc_seed = 1234,
		proc_scale = 1,
		proc_octaves = 4,
		proc_erosion = 12,
		proc_age = 0,
		proc_sea = 50,
		proc_mask = .None,
		hm_out = "",
		cm_out = "",
		from_save = "",
		solve = false,
		paint_seed = hm.BIOME_PAINT_SEED,
		colour_source = .File,
		load_settings = "",
		save_settings = "",
		height_curve = hm.height_curve_default(),
		cave_auto = false,
		cave_auto_count = hm.CAVE_AUTO_COUNT_DEF,
		cave_auto_depth = hm.CAVE_AUTO_DEPTH_DEF,
		cave_auto_seed = hm.CAVE_AUTO_SEED_DEF,
		rivers = false,
		river_strength = hm.HYDRO_RIVER_STRENGTH_DEFAULT,
		river_width = hm.HYDRO_RIVER_WIDTH_DEFAULT,
		lakes = false,
		lake_level = hm.HYDRO_LAKE_LEVEL_AUTO,
		lake_level_pct = hm.HYDRO_LAKE_PCT_DEFAULT,
	}
}

// cli_base_dir mirrors the GUI probe (exe folder then its parent, whichever
// holds hm2bls/resources): preset NAMEs resolve to the same folder the GUI
// uses, no matter the launch CWD.
cli_base_dir :: proc(allocator := context.allocator) -> string {
	if len(os.args) == 0 {
		return ""
	}
	abs, err := filepath.abs(os.args[0], context.temp_allocator)
	if err != nil {
		return ""
	}
	exe_dir := filepath.dir(abs)
	cand, _ := filepath.join({exe_dir, "hm2bls", "resources"}, context.temp_allocator)
	if os.exists(cand) {
		return strings.clone(exe_dir, allocator)
	}
	par := filepath.dir(exe_dir)
	cand, _ = filepath.join({par, "hm2bls", "resources"}, context.temp_allocator)
	if os.exists(cand) {
		return strings.clone(par, allocator)
	}
	return strings.clone(exe_dir, allocator)
}

// settings_ref_is_path: values naming a file (separator or .json suffix)
// load/save directly; anything else is a GUI preset NAME.
settings_ref_is_path :: proc(ref: string) -> bool {
	return strings.contains(ref, "/") ||
		strings.contains(ref, "\\") ||
		strings.has_suffix(ref, ".json")
}

load_settings_ref :: proc(ref: string) -> (hm.Settings, bool) {
	if settings_ref_is_path(ref) {
		data, rerr := os.read_entire_file(ref, context.temp_allocator)
		if rerr != nil {
			return {}, false
		}
		s: hm.Settings
		if json.unmarshal(data, &s) != nil {
			return {}, false
		}
		if s.version != hm.SETTINGS_VERSION {
			return {}, false
		}
		return s, true
	}
	return hm.settings_load(ref)
}

// apply_settings_to_opts lays a Settings file under the CLI opts. Unlike
// the GUI (which preserves loaded images on preset switches), headless
// runs take everything including hm/cm paths — explicit flags still win
// via the two-pass parse in gen/make dispatch.
apply_settings_to_opts :: proc(o: ^Gen_Opts, s: hm.Settings) {
	o.hm_path = s.hm_path
	o.cm_path = s.cm_path
	o.cs_path = s.cs_path
	o.out_path = s.out_path
	o.target_w = s.target_w
	o.target_l = s.target_l
	o.max_z = s.max_z
	o.step = s.step
	o.bl_id = s.bl_id
	o.ground = s.ground
	o.gapfill = s.gapfill
	o.optimize = s.optimize
	o.write_owner = s.write_owner
	o.flora = s.flora
	o.perceptual_colour = s.perceptual_colour
	o.colour_dither = s.colour_dither
	if s.flora_density >= 1 && s.flora_density <= 100 {
		o.flora_density = s.flora_density
	} else {
		o.flora_density = 100
	}
	wl := hm.water_level_decode(s.water_level)
	o.water_auto = wl.auto
	o.water_pct = wl.pct
	if s.preset >= 0 && s.preset <= 4 {
		o.preset = hm.Brick_Preset(s.preset)
	}
	o.modter_wedges = s.modter_wedges
	o.modter_size = hm.modter_valid_size(s.modter_size)
	o.modter_gran = hm.modter_gran_valid(s.modter_gran)
	o.modter_smooth = hm.modter_smooth_valid(s.modter_smooth)
	o.print_name = s.print_name
	o.proc_mask = hm.Proc_Mask(clamp(s.proc_mask, 0, hm.PROC_MASK_COUNT - 1))
	o.proc_age = clamp(s.proc_age, 0, hm.PROC_FLOW_AGE_MAX)
	o.height_curve = hm.height_curve_normalized(s.height_curve)
	o.colour_source = hm.colour_source_from_int(s.colour_source)
	o.lod = s.lod
	o.budget = s.budget
	if s.biome_sec >= 0 && s.biome_sec < hm.BIOME_COUNT {
		o.theme2 = s.biome_sec
	} else {
		o.theme2 = 0
	}
	o.blend_width = clamp(s.biome_blend, 0, 100)
	o.no_collide_flora = s.no_collide_flora
	o.signs = s.signs
	if len(s.sign_print) > 0 {
		o.sign_print = s.sign_print
	}
	if s.sign_count > 0 {
		o.sign_count = clamp(s.sign_count, 1, hm.SIGN_COUNT_MAX)
	}
	o.report_json = s.report_json
	o.report_html = s.report_html
	o.report_path = s.report_path
	o.thumbnail = s.thumbnail
	o.playable = s.playable
	o.play_step = hm.play_step_valid(s.play_step)
	o.rivers = s.rivers
	o.river_strength = hm.HYDRO_RIVER_STRENGTH_DEFAULT if s.river_strength <= 0 else s.river_strength
	o.river_width = hm.HYDRO_RIVER_WIDTH_DEFAULT if s.river_width <= 0 else s.river_width
	o.lakes = s.lakes
	o.lake_level = s.lake_level if (s.lakes && s.lake_level >= 0) else hm.HYDRO_LAKE_LEVEL_AUTO
	o.lake_level_pct = s.lake_level_pct if (s.lake_level_pct >= 0 && s.lake_level_pct <= 100) else hm.HYDRO_LAKE_PCT_DEFAULT
}

opts_to_settings :: proc(o: Gen_Opts) -> hm.Settings {
	return hm.Settings{
		version = hm.SETTINGS_VERSION,
		hm_path = o.hm_path,
		cm_path = o.cm_path,
		cs_path = o.cs_path,
		out_path = o.out_path,
		target_w = o.target_w,
		target_l = o.target_l,
		max_z = o.max_z,
		step = o.step,
		bl_id = o.bl_id,
		ground = o.ground,
		gapfill = o.gapfill,
		optimize = o.optimize,
		write_owner = o.write_owner,
		flora = o.flora,
		flora_density = o.flora_density,
		water_level = hm.water_level_encode(o.water_auto, o.water_pct),
		perceptual_colour = o.perceptual_colour,
		colour_dither = o.colour_dither,
		preset = int(o.preset),
		modter_wedges = o.modter_wedges,
		modter_size = o.modter_size,
		modter_gran = o.modter_gran,
		modter_smooth = o.modter_smooth,
		print_name = o.print_name,
		proc_mask = int(o.proc_mask),
		proc_age = clamp(o.proc_age, 0, hm.PROC_FLOW_AGE_MAX),
		pv_shade = true,
		height_curve = o.height_curve,
		colour_source = int(o.colour_source),
		lod = o.lod,
		budget = o.budget,
		biome_sec = o.theme2,
		biome_blend = o.blend_width,
		no_collide_flora = o.no_collide_flora,
		signs = o.signs,
		sign_print = o.sign_print,
		sign_count = o.sign_count,
		report_json = o.report_json,
		report_html = o.report_html,
		report_path = o.report_path,
		thumbnail = o.thumbnail,
		playable = o.playable,
		play_step = o.play_step,
		rivers = o.rivers,
		river_strength = o.river_strength,
		river_width = o.river_width,
		lakes = o.lakes,
		lake_level = o.lake_level,
		lake_level_pct = o.lake_level_pct,
	}
}

save_settings_ref :: proc(ref: string, s: hm.Settings) -> bool {
	if settings_ref_is_path(ref) {
		data, err := json.marshal(s, {pretty = true, use_spaces = true}, context.temp_allocator)
		if err != nil {
			return false
		}
		return os.write_entire_file(ref, data) == nil
	}
	return hm.settings_save(ref, s)
}

// strip_settings_args removes the --settings/--save-settings pairs so the
// main flag parse (pass 2) never sees them; pass 1 extracts them first.
strip_settings_args :: proc(
	args: []string,
	load, save: ^string,
	allocator := context.allocator,
) -> []string {
	out := make([dynamic]string, allocator)
	i := 0
	for i < len(args) {
		if (args[i] == "--settings" || args[i] == "--save-settings") && i + 1 < len(args) {
			if args[i] == "--settings" {
				load^ = args[i+1]
			} else {
				save^ = args[i+1]
			}
			i += 2
			continue
		}
		append(&out, args[i])
		i += 1
	}
	return out[:]
}

usage :: proc() {
	fmt.println("hm2bls-cli: headless heightmap2bls driver (byte-identical to GUI Generate)")
	fmt.println("Usage:")
	fmt.println("  hm2bls-cli gen --hm H [--cm C | --colour-source biome|material] --cs S --out O [options]")
	fmt.println("  hm2bls-cli crop --hm H [--cm C | --colour-source biome|material] --cs S --out O --crop X Y W H [options]")
	fmt.println("  hm2bls-cli make --cs S --out O [--theme NAME] [make opts] [gen opts]")
	fmt.println("  hm2bls-cli paint --hm H --out PNG [--theme NAME] [--theme2 NAME] [--blend N] [--seed N] [--times]")
	fmt.println("  hm2bls-cli colorset --out TXT [--cm C | --from-save FILE.bls] [--solve] [--theme NAME] [make opts]")
	fmt.println("  hm2bls-cli biomes")
	fmt.println("  hm2bls-cli floracheck [--size N] [--seed N] [--z N] [--cs S]")
	fmt.println("  hm2bls-cli modtercheck (Full piece census + coverage proof, synthetic fields)")
	fmt.println("  hm2bls-cli cavecheck   (Full cave/tunnel/arch walkability + shell proofs, synthetic fields)")
	fmt.println("  hm2bls-cli makecheck [--size N] [--seed N] [--theme NAME] [make opts]")
	fmt.println("  hm2bls-cli playcheck [--cs S] [--seed N] [--play-step N] (playability sweep)")
	fmt.println("  hm2bls-cli curvecheck (height curve proofs: monotonicity, identity, JSON, h16)")
	fmt.println("  hm2bls-cli watercheck (water level proofs: encoding, tree/coral gates, preview==save, Make Sea, settings)")
	fmt.println("  hm2bls-cli editorcheck (mirror/image-brush/stamp deterministic proofs)")
	fmt.println("  hm2bls-cli addoncheck [--root DIR] [--cs FILE --out FILE] [--preset NAME] [--selftest]")
	fmt.println("  hm2bls-cli stampcheck (named stamp library round-trip/paste proofs)")
	fmt.println("  hm2bls-cli materialcheck [--cs S] [--out PNG] (material rules proof, synthetic fields)")
	fmt.println("  hm2bls-cli hydrocheck [--size N] [--seed N] [--cs S] (rivers+lakes proofs)")
	fmt.println("  hm2bls-cli fuzz [--iters N] [--seed S] [--size N] [--skip K] [--flags N] [--keep] [--verbose]")
	fmt.println("  hm2bls-cli --version")
	fmt.println("Gen options (factory defaults shown):")
	fmt.println("  --colour-source file|biome|material (file; biome = themed zoned painter over")
	fmt.println("    the heights using --theme; material = theme-free physical rules; neither")
	fmt.println("    needs --cm)")
	fmt.println("  --w N --l N (250 250, 0 = native)  --z N (300, 0 = no rescale)")
	fmt.println("  --step N (1)  --blid N (999999)  --print NAME (Letters/-space)")
	fmt.println("  --preset default|mini|minitall|layered|full (default)")
	fmt.println("  --ground/--no-ground  --gapfill/--no-gapfill (on)  --optimize/--no-optimize")
	fmt.println("  --owner/--no-owner  --wedges/--no-wedges (on)  --cell 4|8|16|32|64 (8; Layered cell)")
	fmt.println("  --gran 4|8|16|32|64 (4; Full base cell + min brick footprint, --cell is an alias)")
	fmt.println("  --smooth N (0; Full smoothing passes 0..20 over the cell surface)")
	fmt.println("  --lod/--no-lod (off; adaptive multi-size LOD for classic presets)")
	fmt.println("  --budget N (0 = off; brick-budget autopilot: lowers effective resolution to fit N)")
	fmt.println("  --playable/--no-playable (off; carve shore-to-peak stair route + cliff report)")
	fmt.println("  --play-step N (3; climb limit in plates per stud; 3 = one standard brick/stud)")
	fmt.println("  --flora/--no-flora (off; trees & rocks on the terrain, theme as biome)")
	fmt.println("  --flora-density PCT (1..100, default 100; flora thinning)")
	fmt.println("  --no-collide-flora/--collide-flora (off; flora/decor bricks emit collision 0)")
	fmt.println("  --signs/--no-signs (off; print-text signposts at terrain peaks)")
	fmt.println("  --sign-print NAME (Letters/A; print token on the 1x1 Print sign board)")
	fmt.println("  --sign-count N (3; landmark signs, 1..64)")
	fmt.println("  --sign-at X,Y (optional chosen source-image pixel location; one sign)")
	fmt.println("  --report/--no-report (off; write <save>.report.json next to the save)")
	fmt.println("  --report-html/--no-report-html (off; also write <save>.report.html)")
	fmt.println("  --report-path PATH (report base path; .json/.html suffix picks that file)")
	fmt.println("  --thumbnail/--no-thumbnail (off; write <save>.png preview next to the save)")
	fmt.println("  --water PCT | auto (auto; explicit water level = percent of height range;")
	fmt.println("    trees denied at/below it, underwater-only coral denied above it;")
	fmt.println("    gen default auto = legacy 5% percentile, make default derives from Sea)")
	fmt.println("  --perceptual/--no-perceptual (off; CIELAB nearest colour instead of RGBA)")
	fmt.println("  --dither/--no-dither (off; blue-noise threshold dither between two nearest slots)")
	fmt.println("  --rivers/--no-rivers (off; flow-accumulation channels + bank colours + reeds)")
	fmt.println("  --river-strength N (12; plates carved at channel centre 1..60)")
	fmt.println("  --river-width N (2; channel width in cells 1..9)")
	fmt.println("  --lakes/--no-lakes (off; flatten basins below water plane to water bricks)")
	fmt.println("  --lake-level N (-1 = auto; water plane in plates, -1 = --lake-pct / --water)")
	fmt.println("  --lake-pct N (15; auto water plane percentile 0..100 when --water Auto)")
	fmt.println("  --crop X Y W H (crop/precise-preview region in generation cells, game grid; writes only that region's bricks)")
	fmt.println("  --times (stage breakdown)")
	fmt.println("  --settings REF (load GUI preset NAME or .json path as the base; explicit flags win)")
	fmt.println("  --save-settings REF (write final opts as a GUI preset NAME or .json path)")
	fmt.println("floracheck options: --size N (160)  --seed N (1234)  --z N (300)  --cs S (shipped default)")
	fmt.println("Make options: --theme NAME|N (Grasslands)  --theme2 NAME|N (secondary blend theme)")
	fmt.println("  --blend N (0..100 band width % of height range; 0 = off)  --size N (512)  --seed N (1234)")
	fmt.println("  --scale 1..8 (1)  --octaves 1..8 (4)  --erosion 0..60 (12)  --sea 0..100 (50)")
	fmt.println("  --age 0..60 (0; flow/river hydraulic erosion age; 0 = classic droplets)")
	fmt.println("  --mask none|island|archipelago|coastline|continent|atoll|twins|fjords|rift|inlandsea|isles (none)")
	fmt.println("  --hm-out PNG --cm-out PNG (optional grid exports)")
	fmt.println("Colorset options: --out TXT (required)  --cm C (sample this colour map)")
	fmt.println("  --from-save FILE.BLS (extract the save's embedded 64-colour palette)")
	fmt.println("  --solve (k-means 64-colour palette minimising mapping error on the grid)")
	fmt.println("  --theme NAME|N (fallback palette + synthesised map theme)")
	fmt.println("  make opts above synthesise a colour map when --cm is omitted")
	fuzz_usage()
}

parse_preset :: proc(s: string) -> (hm.Brick_Preset, bool) {
	low := strings.to_lower(s, context.temp_allocator)
	switch low {
	case "default":
		return .Default, true
	case "mini":
		return .Mini, true
	case "minitall", "mini-tall", "minitall30", "tall":
		return .Mini_Tall, true
	case "layered", "modterlayered", "modter-layered", "modter":
		return .ModTerLayered, true
	case "full", "modterfull", "modter-full":
		return .ModTerFull, true
	}
	return .Default, false
}

parse_theme :: proc(s: string) -> (int, bool) {
	if n, ok := strconv.parse_int(s); ok {
		if n >= 0 && n < hm.BIOME_COUNT {
			return n, true
		}
		return 0, false
	}
	low := strings.to_lower(s, context.temp_allocator)
	for i in 0 ..< hm.BIOME_COUNT {
		name := strings.to_lower(hm.BIOME_TABLE[i].name, context.temp_allocator)
		if name == low {
			return i, true
		}
	}
	return 0, false
}

parse_mask :: proc(s: string) -> (hm.Proc_Mask, bool) {
	low := strings.to_lower(s, context.temp_allocator)
	switch low {
	case "none", "off", "0":
		return .None, true
	case "island", "1":
		return .Island, true
	case "archipelago", "arch", "2":
		return .Archipelago, true
	case "coastline", "coast", "peninsula", "penin", "3":
		return .Coastline, true
	case "continent", "cont", "4":
		return .Continent, true
	case "atoll", "5":
		return .Atoll, true
	case "twins", "twin", "twincontinents", "twin-continents", "twin_continents", "6":
		return .Twin_Continents, true
	case "fjords", "fjord", "7":
		return .Fjords, true
	case "rift", "ridge", "8":
		return .Rift, true
	case "inlandsea", "inland-sea", "inland_sea", "inland", "9":
		return .Inland_Sea, true
	case "isles", "scattered", "scatteredisles", "scattered-isles", "scattered_isles", "10":
		return .Scattered_Isles, true
	}
	return .None, false
}

// parse_colour_source accepts the three Generate colour sources plus their
// hyphen/underscore "auto-" spellings.
parse_colour_source :: proc(s: string) -> (hm.Colour_Source, bool) {
	low := strings.to_lower(strings.trim_space(s), context.temp_allocator)
	switch low {
	case "file", "cm", "colormap":
		return .File, true
	case "biome", "auto-biome", "auto_biome", "autobiome":
		return .Auto_Biome, true
	case "material", "auto-material", "auto_material", "automaterial", "mat":
		return .Auto_Material, true
	}
	return .File, false
}

parse_int_flag :: proc(dst: ^int, name, val: string) -> bool {
	n, ok := strconv.parse_int(val)
	if !ok {
		fmt.printf("error: %s needs an integer (got '%s')\n", name, val)
		return false
	}
	dst^ = n
	return true
}

// parse_gen_flags consumes --flags shared by gen + make. Returns false on
// any usage error (message already printed).
parse_gen_flags :: proc(args: []string, o: ^Gen_Opts) -> bool {
	i := 0
	for i < len(args) {
		a := args[i]
		if a == "--crop" {
			if i + 4 >= len(args) {
				fmt.println("error: --crop needs 4 integers: X Y W H")
				return false
			}
			if !parse_int_flag(&o.crop_x, "--crop X", args[i+1]) {
				return false
			}
			if !parse_int_flag(&o.crop_y, "--crop Y", args[i+2]) {
				return false
			}
			if !parse_int_flag(&o.crop_w, "--crop W", args[i+3]) {
				return false
			}
			if !parse_int_flag(&o.crop_h, "--crop H", args[i+4]) {
				return false
			}
			o.has_crop = true
			i += 5
			continue
		}
		need_val := a == "--hm" || a == "--cm" || a == "--cs" || a == "--out" ||
			a == "--w" || a == "--l" || a == "--z" || a == "--step" ||
			a == "--blid" || a == "--preset" || a == "--cell" || a == "--gran" ||
			a == "--print" || a == "--smooth" ||
			a == "--sign-print" || a == "--sign-count" || a == "--sign-at" ||
			a == "--report-path" ||
			a == "--theme" || a == "--theme2" || a == "--blend" ||
			a == "--size" || a == "--seed" || a == "--scale" ||
			a == "--octaves" || a == "--erosion" || a == "--age" ||
			a == "--mask" || a == "--sea" ||
			a == "--hm-out" || a == "--cm-out" || a == "--flora-density" ||
			a == "--water" ||
			a == "--from-save" ||
			a == "--colour-source" ||
			a == "--budget" || a == "--play-step" ||
			a == "--cave-tunnel" || a == "--cave-portal" || a == "--cave-ring" ||
			a == "--cave-auto-count" || a == "--cave-auto-depth" || a == "--cave-auto-seed" ||
			a == "--river-strength" || a == "--river-width" ||
			a == "--lake-level" || a == "--lake-pct" ||
			a == "--settings" || a == "--save-settings"
		val := ""
		if need_val {
			if i + 1 >= len(args) {
				fmt.printf("error: %s needs a value\n", a)
				return false
			}
			val = args[i+1]
		}
		switch a {
		case "--hm":
			o.hm_path = val
		case "--cm":
			o.cm_path = val
		case "--cs":
			o.cs_path = val
		case "--out":
			o.out_path = val
		case "--from-save":
			o.from_save = val
		case "--solve":
			o.solve = true
		case "--w":
			if !parse_int_flag(&o.target_w, a, val) {
				return false
			}
		case "--l":
			if !parse_int_flag(&o.target_l, a, val) {
				return false
			}
		case "--z":
			if !parse_int_flag(&o.max_z, a, val) {
				return false
			}
		case "--step":
			if !parse_int_flag(&o.step, a, val) {
				return false
			}
		case "--blid":
			if !parse_int_flag(&o.bl_id, a, val) {
				return false
			}
		case "--preset":
			p, ok := parse_preset(val)
			if !ok {
				fmt.printf("error: unknown preset '%s'\n", val)
				return false
			}
			o.preset = p
		case "--cell", "--gran":
			// --cell is the pre-granularity name: for Full it now means the
			// base cell (= granularity), for Layered the cube size.
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: %s needs an integer (got '%s')\n", a, val)
				return false
			}
			o.modter_size = n
			o.modter_gran = n
		case "--smooth":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --smooth needs an integer (got '%s')\n", val)
				return false
			}
			if n < 0 || n > hm.MODTER_SMOOTH_MAX {
				fmt.printf("error: --smooth needs 0..%d (got '%s')\n", hm.MODTER_SMOOTH_MAX, val)
				return false
			}
			o.modter_smooth = n
		case "--print":
			o.print_name = val
		case "--sign-print":
			o.sign_print = val
		case "--report-path":
			o.report_path = val
		case "--sign-count":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --sign-count needs an integer (got '%s')\n", val)
				return false
			}
			if n < 1 || n > hm.SIGN_COUNT_MAX {
				fmt.printf("error: --sign-count needs 1..%d (got '%s')\n", hm.SIGN_COUNT_MAX, val)
				return false
			}
			o.sign_count = n
		case "--sign-at":
			comma := strings.index_byte(val, ',')
			if comma <= 0 || comma >= len(val) - 1 {
				fmt.printf("error: --sign-at needs X,Y (got '%s')\n", val)
				return false
			}
			xv, xok := strconv.parse_int(val[:comma])
			yv, yok := strconv.parse_int(val[comma+1:])
			if !xok || !yok {
				fmt.printf("error: --sign-at needs X,Y integers (got '%s')\n", val)
				return false
			}
			o.sign_at_set = true
			o.sign_at_x = xv
			o.sign_at_y = yv
		case "--theme":
			t, ok := parse_theme(val)
			if !ok {
				fmt.printf("error: unknown theme '%s' (try: hm2bls-cli biomes)\n", val)
				return false
			}
			o.theme = t
		case "--theme2":
			t, ok := parse_theme(val)
			if !ok {
				fmt.printf("error: unknown secondary theme '%s' (try: hm2bls-cli biomes)\n", val)
				return false
			}
			o.theme2 = t
		case "--blend":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --blend needs an integer (got '%s')\n", val)
				return false
			}
			if n < 0 || n > hm.BIOME_BLEND_MAX {
				fmt.printf("error: --blend needs 0..%d (got '%s')\n", hm.BIOME_BLEND_MAX, val)
				return false
			}
			o.blend_width = n
		case "--size":
			if !parse_int_flag(&o.proc_size, a, val) {
				return false
			}
		case "--seed":
			if !parse_int_flag(&o.proc_seed, a, val) {
				return false
			}
		case "--scale":
			if !parse_int_flag(&o.proc_scale, a, val) {
				return false
			}
		case "--octaves":
			if !parse_int_flag(&o.proc_octaves, a, val) {
				return false
			}
		case "--erosion":
			if !parse_int_flag(&o.proc_erosion, a, val) {
				return false
			}
		case "--age":
			if !parse_int_flag(&o.proc_age, a, val) {
				return false
			}
		case "--mask":
			m, ok := parse_mask(val)
			if !ok {
				fmt.printf("error: unknown mask '%s' (try: none, island, archipelago, coastline, continent, atoll, twins, fjords, rift, inlandsea, isles)\n", val)
				return false
			}
			o.proc_mask = m
		case "--sea":
			if !parse_int_flag(&o.proc_sea, a, val) {
				return false
			}
		case "--water":
			low := strings.to_lower(val, context.temp_allocator)
			if low == "auto" {
				o.water_auto = true
				o.water_pct = hm.WATER_AUTO_DISPLAY_PCT
			} else {
				n, ok := strconv.parse_int(val)
				if !ok {
					fmt.printf("error: --water needs an integer 0..100 or auto (got '%s')\n", val)
					return false
				}
				if n < 0 || n > hm.WATER_LEVEL_PCT_MAX {
					fmt.printf("error: --water needs 0..%d (got '%s')\n", hm.WATER_LEVEL_PCT_MAX, val)
					return false
				}
				o.water_auto = false
				o.water_pct = n
			}
		case "--water-auto":
			o.water_auto = true
			o.water_pct = hm.WATER_AUTO_DISPLAY_PCT
		case "--hm-out":
			o.hm_out = val
		case "--cm-out":
			o.cm_out = val
		case "--colour-source":
			cs, ok := parse_colour_source(val)
			if !ok {
				fmt.printf("error: unknown --colour-source '%s' (try: file, biome, material)\n", val)
				return false
			}
			o.colour_source = cs
		case "--settings":
			o.load_settings = val
		case "--save-settings":
			o.save_settings = val
		case "--ground":
			o.ground = true
		case "--no-ground":
			o.ground = false
		case "--gapfill":
			o.gapfill = true
		case "--no-gapfill":
			o.gapfill = false
		case "--optimize":
			o.optimize = true
		case "--no-optimize":
			o.optimize = false
		case "--owner":
			o.write_owner = true
		case "--no-owner":
			o.write_owner = false
		case "--flora":
			o.flora = true
		case "--no-flora":
			o.flora = false
		case "--no-collide-flora":
			o.no_collide_flora = true
		case "--collide-flora":
			o.no_collide_flora = false
		case "--signs":
			o.signs = true
		case "--no-signs":
			o.signs = false
		case "--report":
			o.report_json = true
		case "--no-report":
			o.report_json = false
		case "--report-html":
			o.report_html = true
		case "--no-report-html":
			o.report_html = false
		case "--thumbnail":
			o.thumbnail = true
		case "--no-thumbnail":
			o.thumbnail = false
		case "--perceptual":
			o.perceptual_colour = true
		case "--no-perceptual":
			o.perceptual_colour = false
		case "--dither":
			o.colour_dither = true
		case "--no-dither":
			o.colour_dither = false
		case "--flora-density":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --flora-density needs an integer (got '%s')\n", val)
				return false
			}
			if n < 1 || n > 100 {
				fmt.printf("error: --flora-density needs 1..100 (got '%s')\n", val)
				return false
			}
			o.flora_density = n
		case "--lod":
			o.lod = true
		case "--no-lod":
			o.lod = false
		case "--budget":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --budget needs an integer (got '%s')\n", val)
				return false
			}
			if n < 0 {
				fmt.printf("error: --budget needs >= 0 (got '%s')\n", val)
				return false
			}
			o.budget = n
		case "--cave-tunnel", "--cave-portal", "--cave-ring":
			op, ook := parse_cave_op_flag(a, val)
			if !ook {
				fmt.printf("error: bad %s value '%s'\n", a, val)
				return false
			}
			append(&o.cave_ops, op)
		case "--cave-auto":
			o.cave_auto = true
		case "--no-cave-auto":
			o.cave_auto = false
		case "--cave-auto-count":
			n, ok := strconv.parse_int(val)
			if !ok || n < 1 || n > hm.CAVE_AUTO_COUNT_MAX {
				fmt.printf("error: --cave-auto-count needs 1..%d (got '%s')\n", hm.CAVE_AUTO_COUNT_MAX, val)
				return false
			}
			o.cave_auto = true
			o.cave_auto_count = n
		case "--cave-auto-depth":
			n, ok := strconv.parse_int(val)
			if !ok || n < 0 {
				fmt.printf("error: --cave-auto-depth needs >= 0 plates (got '%s')\n", val)
				return false
			}
			o.cave_auto = true
			o.cave_auto_depth = n
		case "--cave-auto-seed":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --cave-auto-seed needs an integer (got '%s')\n", val)
				return false
			}
			o.cave_auto = true
			o.cave_auto_seed = n
		case "--wedges":
			o.modter_wedges = true
		case "--no-wedges":
			o.modter_wedges = false
		case "--playable":
			o.playable = true
		case "--no-playable":
			o.playable = false
		case "--play-step":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --play-step needs an integer (got '%s')\n", val)
				return false
			}
			if n < hm.PLAY_STEP_MIN || n > hm.PLAY_STEP_MAX {
				fmt.printf("error: --play-step needs %d..%d plates/stud (got '%s')\n", hm.PLAY_STEP_MIN, hm.PLAY_STEP_MAX, val)
				return false
			}
			o.play_step = n
		case "--rivers":
			o.rivers = true
		case "--no-rivers":
			o.rivers = false
		case "--river-strength":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --river-strength needs an integer (got '%s')\n", val)
				return false
			}
			if n < hm.HYDRO_RIVER_STRENGTH_MIN || n > hm.HYDRO_RIVER_STRENGTH_MAX {
				fmt.printf("error: --river-strength needs %d..%d (got '%s')\n", hm.HYDRO_RIVER_STRENGTH_MIN, hm.HYDRO_RIVER_STRENGTH_MAX, val)
				return false
			}
			o.river_strength = n
		case "--river-width":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --river-width needs an integer (got '%s')\n", val)
				return false
			}
			if n < hm.HYDRO_RIVER_WIDTH_MIN || n > hm.HYDRO_RIVER_WIDTH_MAX {
				fmt.printf("error: --river-width needs %d..%d (got '%s')\n", hm.HYDRO_RIVER_WIDTH_MIN, hm.HYDRO_RIVER_WIDTH_MAX, val)
				return false
			}
			o.river_width = n
		case "--lakes":
			o.lakes = true
		case "--no-lakes":
			o.lakes = false
		case "--lake-level":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --lake-level needs an integer (got '%s')\n", val)
				return false
			}
			if n < -1 {
				fmt.printf("error: --lake-level needs >= -1 (-1 = auto percentile; got '%s')\n", val)
				return false
			}
			o.lake_level = n
		case "--lake-pct":
			n, ok := strconv.parse_int(val)
			if !ok {
				fmt.printf("error: --lake-pct needs an integer (got '%s')\n", val)
				return false
			}
			if n < 0 || n > 100 {
				fmt.printf("error: --lake-pct needs 0..100 (got '%s')\n", val)
				return false
			}
			o.lake_level_pct = n
		case "--times":
			o.times = true
		case:
			fmt.printf("error: unknown flag '%s'\n", a)
			return false
		}
		if need_val {
			i += 2
		} else {
			i += 1
		}
	}
	return true
}

report_times :: proc(t: ^hm.Gen_Times, wall: time.Duration) {
	fmt.printf(
		"times: load %.2fs mapping %.2fs emit %.2fs write %.2fs wall %.2fs\n",
		t.load,
		t.mapping,
		t.emit,
		t.write,
		time.duration_seconds(wall),
	)
}

// gen_params_from_opts maps CLI opts onto the pipeline params (shared by
// run_gen, run_crop and the fuzz harness so all drive the exact same path).
gen_params_from_opts :: proc(o: Gen_Opts) -> hm.Generate_Params {
	return hm.Generate_Params{
		hm_path = o.hm_path,
		cm_path = o.cm_path,
		cs_path = o.cs_path,
		out_path = o.out_path,
		target_w = o.target_w,
		target_l = o.target_l,
		max_z = o.max_z,
		step = o.step,
		bl_id = o.bl_id,
		do_ground = o.ground,
		do_gapfill = o.gapfill,
		do_optimize = o.optimize,
		preset = o.preset,
		write_owner = o.write_owner,
		modter_wedges = o.modter_wedges,
		modter_size = o.modter_size,
		modter_gran = o.modter_gran,
		modter_smooth = o.modter_smooth,
		print_name = o.print_name,
		flora = o.flora,
		flora_biome = o.theme,
		flora_seed = hm.FLORA_SEED_GEN,
		flora_density = clamp(f32(o.flora_density) / 100, 0.01, 1),
		water_level = hm.water_level_encode(o.water_auto, o.water_pct),
		perceptual_colour = o.perceptual_colour,
		colour_dither = o.colour_dither,
		colour_source = o.colour_source,
		colour_theme = o.theme,
		colour_seed = 0, // fixed Auto-biome seed (BIOME_PAINT_SEED)
		lod = o.lod,
		budget = o.budget,
		no_collide_flora = o.no_collide_flora,
		signs = o.signs,
		sign_print = o.sign_print,
		sign_count = o.sign_count,
		sign_at_set = o.sign_at_set,
		sign_at_x = o.sign_at_x,
		sign_at_y = o.sign_at_y,
		report_json = o.report_json,
		report_html = o.report_html,
		report_path = o.report_path,
		thumbnail = o.thumbnail,
		playable = o.playable,
		play_step = o.play_step,
		cave_ops = o.cave_ops[:],
		cave_auto = hm.Cave_Auto{
			enabled = o.cave_auto,
			count = o.cave_auto_count,
			depth = o.cave_auto_depth,
			seed = u64(o.cave_auto_seed),
		},
		rivers = o.rivers,
		river_strength = o.river_strength,
		river_width = o.river_width,
		lakes = o.lakes,
		lake_level = o.lake_level,
		lake_level_pct = o.lake_level_pct,
	}
}

run_gen :: proc(o: Gen_Opts) -> int {
	// A colormap input is only needed for the File colour source; --colour-source
	// biome|material paints the colours from the height grid instead.
	if o.hm_path == "" || o.cs_path == "" || o.out_path == "" ||
		(o.colour_source == .File && o.cm_path == "") {
		if o.colour_source == .File {
			fmt.println("error: gen needs --hm, --cm, --cs and --out (or --colour-source biome|material to skip --cm)")
		} else {
			fmt.println("error: gen needs --hm, --cs and --out")
		}
		return 2
	}
	t: hm.Gen_Times
	p := gen_params_from_opts(o)
	if o.times {
		p.times = &t
	}
	wall := time.now()
	status, ok := hm.generate(p)
	el := time.since(wall)
	fmt.println(status)
	if o.times {
		report_times(&t, el)
	}
	return 0 if ok else 1
}

run_crop :: proc(o: Gen_Opts) -> int {
	if o.hm_path == "" || o.cs_path == "" || o.out_path == "" ||
		(o.colour_source == .File && o.cm_path == "") {
		if o.colour_source == .File {
			fmt.println("error: crop needs --hm, --cm, --cs and --out (or --colour-source biome|material to skip --cm)")
		} else {
			fmt.println("error: crop needs --hm, --cs and --out")
		}
		return 2
	}
	if !o.has_crop {
		fmt.println("error: crop needs --crop X Y W H (generation cells, game orientation)")
		return 2
	}
	t: hm.Gen_Times
	p := gen_params_from_opts(o)
	if o.times {
		p.times = &t
	}
	wall := time.now()
	res := hm.crop_compute(p, o.crop_x, o.crop_y, o.crop_w, o.crop_h)
	defer hm.crop_result_destroy(&res)
	el := time.since(wall)
	if !res.ok {
		fmt.printf("error: %s\n", res.err if len(res.err) > 0 else "cancelled")
		return 1
	}
	cs, cs_ok := hm.load_colorset(o.cs_path)
	if !cs_ok {
		fmt.printf("error: cannot load colorset: %s\n", o.cs_path)
		return 1
	}
	defer hm.colorset_destroy(&cs)
	if !hm.write_bls_file(o.out_path, cs, hm.BLS_DESCRIPTION, res.bricks, res.brick_count) {
		fmt.printf("error: cannot write output: %s\n", o.out_path)
		return 1
	}
	fmt.printf(
		"%d bricks (crop %d,%d %dx%d -> snapped %d,%d %dx%d of %dx%d) -> %s\n",
		res.brick_count,
		o.crop_x,
		o.crop_y,
		o.crop_w,
		o.crop_h,
		res.x,
		res.y,
		res.w,
		res.h,
		res.grid_w,
		res.grid_h,
		o.out_path,
	)
	if o.times {
		report_times(&t, el)
	}
	return 0
}

// run_make mirrors gui procgen_apply + Generate with the override seam:
// recipe heights -> continental mask -> hydraulic erosion + talus -> normalize-on-clip ->
// greyscale grid -> synchronous biome paint -> generate. Same inputs give
// byte-identical grids and saves (no worker, fixed seeds).
run_make :: proc(o: Gen_Opts) -> int {
	if o.cs_path == "" || o.out_path == "" {
		fmt.println("error: make needs --cs and --out")
		return 2
	}
	size := clamp(o.proc_size, 16, 1024)
	recipe := hm.PROC_RECIPES[clamp(o.theme, 0, hm.BIOME_COUNT - 1)]
	sea_user := (50 - f32(clamp(o.proc_sea, 0, 100))) / 50 * 0.2
	t_proc := time.now()
	hs := hm.procgen_heights2(
		size,
		o.proc_seed,
		recipe,
		clamp(o.proc_octaves, 1, 8),
		f32(clamp(o.proc_scale, 1, 8)) / 3,
		sea_user,
	)
	defer delete(hs)
	hm.proc_apply_continental_mask(hs, size, size, o.proc_mask, o.proc_seed, recipe.amp)
	hm.proc_erode_hydraulic(
		hs,
		size,
		size,
		clamp(o.proc_erosion, 0, 60),
		clamp(o.proc_age, 0, hm.PROC_FLOW_AGE_MAX),
		u64(o.proc_seed + 1) * 0x9E3779B97F4A7C15 + 0x12345,
	)
	hm.proc_erode(hs, size, size, 5)
	height_ref := hm.procgen_stretch_peak(hs)
	// Make's Sea slider shaped the height field; derive the explicit water
	// level from the generated sea line (unless --water overrides it).
	make_water_pct := hm.water_auto_pct_f32(hs)
	water_pct := o.water_pct if !o.water_auto else make_water_pct
	water_level := hm.water_level_encode(false, water_pct)
	// --save-settings ran before generation; rewrite it with the derived
	// water level so the saved preset matches the map Make actually built.
	if o.save_settings != "" {
		saved := opts_to_settings(o)
		saved.water_level = water_level
		_ = save_settings_ref(o.save_settings, saved)
	}
	hm_img := hm.ImageRGBA{
		width = size,
		height = size,
		pixel_bytes = 4,
		rgba = make([]u8, size * size * 4),
		h16 = make([]u16, size * size),
	}
	defer delete(hm_img.rgba)
	defer delete(hm_img.h16)
	for i in 0 ..< size * size {
		v := u8(clamp(int(hs[i] * 255 + 0.5), 0, 255))
		off := i * 4
		hm_img.rgba[off] = v
		hm_img.rgba[off+1] = v
		hm_img.rgba[off+2] = v
		hm_img.rgba[off+3] = 255
		hm_img.h16[i] = u16(clamp(hs[i] * 65535.0 + 0.5, 0, 65535))
	}
	if o.hm_out != "" {
		if !hm.save_image_png(o.hm_out, hm_img) {
			fmt.printf("error: cannot write %s\n", o.hm_out)
			return 1
		}
	}
	// Biome paint over the stretched field (full-precision 0..1 read via
	// the h16 truth filled above), seeded from the proc seed like the
	// Make tab.
	hs2, hs2_ok := hm.heights_f32_from_image(hm_img)
	if !hs2_ok {
		fmt.println("error: height conversion failed")
		return 1
	}
	defer delete(hs2)
	cm_img := hm.ImageRGBA{
		width = size,
		height = size,
		pixel_bytes = 4,
		rgba = make([]u8, size * size * 4),
	}
	defer delete(cm_img.rgba)
	pt: hm.Paint_Times
	hm.biome_paint(hs2, size, size, o.theme, o.proc_seed, cm_img.rgba, nil, &pt, height_ref,
		hm.Biome_Blend{secondary = o.theme2, width = o.blend_width})
	el_paint := time.since(t_proc)
	if o.cm_out != "" {
		if !hm.save_image_png(o.cm_out, cm_img) {
			fmt.printf("error: cannot write %s\n", o.cm_out)
			return 1
		}
	}
	t: hm.Gen_Times
	p := hm.Generate_Params{
		cs_path = o.cs_path,
		out_path = o.out_path,
		target_w = o.target_w,
		target_l = o.target_l,
		max_z = o.max_z,
		step = o.step,
		bl_id = o.bl_id,
		do_ground = o.ground,
		do_gapfill = o.gapfill,
		do_optimize = o.optimize,
		preset = o.preset,
		write_owner = o.write_owner,
		modter_wedges = o.modter_wedges,
		modter_size = o.modter_size,
		modter_gran = o.modter_gran,
		modter_smooth = o.modter_smooth,
		print_name = o.print_name,
		hm_override = hm_img,
		use_hm_override = true,
		cm_override = cm_img,
		use_cm_override = true,
		flora = o.flora,
		flora_biome = o.theme,
		flora_seed = hm.flora_seed(o.proc_seed),
		flora_density = clamp(f32(o.flora_density) / 100, 0.01, 1),
		water_level = water_level,
		perceptual_colour = o.perceptual_colour,
		colour_dither = o.colour_dither,
		lod = o.lod,
		budget = o.budget,
		no_collide_flora = o.no_collide_flora,
		signs = o.signs,
		sign_print = o.sign_print,
		sign_count = o.sign_count,
		sign_at_set = o.sign_at_set,
		sign_at_x = o.sign_at_x,
		sign_at_y = o.sign_at_y,
		report_json = o.report_json,
		report_html = o.report_html,
		report_path = o.report_path,
		thumbnail = o.thumbnail,
		playable = o.playable,
		play_step = o.play_step,
		cave_ops = o.cave_ops[:],
		cave_auto = hm.Cave_Auto{
			enabled = o.cave_auto,
			count = o.cave_auto_count,
			depth = o.cave_auto_depth,
			seed = u64(o.cave_auto_seed),
		},
		rivers = o.rivers,
		river_strength = o.river_strength,
		river_width = o.river_width,
		lakes = o.lakes,
		lake_level = o.lake_level,
		lake_level_pct = o.lake_level_pct,
	}
	if o.times {
		p.times = &t
	}
	wall := time.now()
	status, ok := hm.generate(p)
	el := time.since(wall)
	fmt.println(status)
	if o.times {
		fmt.printf(
			"times: procgen+paint %.2fs (paint norms %.2fs moisture %.2fs main %.2fs) load %.2fs mapping %.2fs emit %.2fs write %.2fs wall %.2fs\n",
			time.duration_seconds(el_paint),
			pt.norms,
			pt.moisture,
			pt.main,
			t.load,
			t.mapping,
			t.emit,
			t.write,
			time.duration_seconds(el),
		)
	}
	return 0 if ok else 1
}

// run_paint auto-biomes a heightmap file straight to a colormap PNG
// (perf-tuning + inspection without the GUI).
run_paint :: proc(o: Gen_Opts) -> int {
	if o.hm_path == "" || o.out_path == "" {
		fmt.println("error: paint needs --hm and --out")
		return 2
	}
	img, ok := hm.load_image_rgba(o.hm_path, 0, 0)
	if !ok {
		fmt.printf("error: cannot load heightmap: %s\n", o.hm_path)
		return 1
	}
	defer delete(img.rgba)
	defer delete(img.h16)
	hs, hs_ok := hm.heights_f32_from_image(img)
	if !hs_ok {
		fmt.printf("error: height conversion failed: %s\n", o.hm_path)
		return 1
	}
	defer delete(hs)
	out := hm.ImageRGBA{
		width = img.width,
		height = img.height,
		pixel_bytes = 4,
		rgba = make([]u8, len(hs) * 4),
	}
	defer delete(out.rgba)
	wall := time.now()
	pt: hm.Paint_Times
	hm.biome_paint(hs, img.width, img.height, o.theme, o.paint_seed, out.rgba, nil, &pt, 1,
		hm.Biome_Blend{secondary = o.theme2, width = o.blend_width})
	el_paint := time.since(wall)
	t_png := time.now()
	if !hm.save_image_png(o.out_path, out) {
		fmt.printf("error: cannot write %s\n", o.out_path)
		return 1
	}
	el_png := time.since(t_png)
	theme_cap := hm.BIOME_TABLE[o.theme].name
	if o.blend_width > 0 {
		theme_cap = fmt.tprintf(
			"%s + %s, %d%% band",
			theme_cap,
			hm.BIOME_TABLE[clamp(o.theme2, 0, hm.BIOME_COUNT - 1)].name,
			o.blend_width,
		)
	}
	fmt.printf(
		"painted %dx%d (%s) -> %s in %.2fs\n",
		img.width,
		img.height,
		theme_cap,
		o.out_path,
		time.duration_seconds(el_paint) + time.duration_seconds(el_png),
	)
	if o.times {
		fmt.printf(
			"times: norms %.2fs moisture %.2fs main %.2fs png %.2fs wall %.2fs\n",
			pt.norms,
			pt.moisture,
			pt.main,
			time.duration_seconds(el_png),
			time.duration_seconds(time.since(wall)),
		)
	}
	return 0
}

// synth_colour_grid builds a colour grid without any input image: the same
// recipe path the Make tab / `make` uses (recipe fBm -> mask -> hydraulic erosion ->
// talus -> peak stretch -> biome paint), returning only what a colourset
// needs. Deterministic for the same opts.
synth_colour_grid :: proc(o: Gen_Opts) -> (img: hm.ImageRGBA, ok: bool) {
	size := clamp(o.proc_size, 16, 1024)
	recipe := hm.PROC_RECIPES[clamp(o.theme, 0, hm.BIOME_COUNT - 1)]
	sea_user := (50 - f32(clamp(o.proc_sea, 0, 100))) / 50 * 0.2
	hs := hm.procgen_heights2(
		size,
		o.proc_seed,
		recipe,
		clamp(o.proc_octaves, 1, 8),
		f32(clamp(o.proc_scale, 1, 8)) / 3,
		sea_user,
	)
	defer delete(hs)
	hm.proc_apply_continental_mask(hs, size, size, o.proc_mask, o.proc_seed, recipe.amp)
	hm.proc_erode_hydraulic(
		hs,
		size,
		size,
		clamp(o.proc_erosion, 0, 60),
		clamp(o.proc_age, 0, hm.PROC_FLOW_AGE_MAX),
		u64(o.proc_seed + 1) * 0x9E3779B97F4A7C15 + 0x12345,
	)
	hm.proc_erode(hs, size, size, 5)
	height_ref := hm.procgen_stretch_peak(hs)

	img = hm.ImageRGBA{
		width = size,
		height = size,
		pixel_bytes = 4,
		rgba = make([]u8, size * size * 4),
	}
	hm.biome_paint(hs, size, size, o.theme, o.proc_seed, img.rgba, nil, nil, height_ref,
		hm.Biome_Blend{secondary = o.theme2, width = o.blend_width})
	return img, true
}

// run_colorset writes a generated 64-colour colourset: the 55 curated base
// colours plus 9 slots sampled from a colour grid (utils/colorset_gen.odin,
// spec heightmap2bls/COLORSET_GEN.md). The grid is --cm when given, else a
// synthesised biome-painted one (--theme/--size/--seed/make opts), so the
// feature is scriptable and headless-testable with no GUI and no art.
run_colorset :: proc(o: Gen_Opts) -> int {
	if o.out_path == "" {
		fmt.println("error: colorset needs --out")
		return 2
	}
	if o.from_save != "" {
		cs, err := hm.bls_extract_palette(o.from_save)
		if len(err) > 0 {
			fmt.printf("error: %s: %s\n", o.from_save, err)
			return 1
		}
		defer hm.colorset_destroy(&cs)
		if !hm.colorset_write(o.out_path, cs.colors[:]) {
			fmt.printf("error: cannot write %s\n", o.out_path)
			return 1
		}
		fmt.printf("wrote %d colours -> %s (from save %s)\n", cs.count, o.out_path, o.from_save)
		return 0
	}
	grid: hm.ImageRGBA
	defer {
		if grid.rgba != nil {
			delete(grid.rgba)
		}
		if grid.h16 != nil {
			delete(grid.h16)
		}
	}
	if o.cm_path != "" {
		img, load_ok := hm.load_image_rgba(o.cm_path, 0, 0)
		if !load_ok {
			fmt.printf("error: cannot load colour map: %s\n", o.cm_path)
			return 1
		}
		grid = img
	} else {
		img, synth_ok := synth_colour_grid(o)
		if !synth_ok {
			fmt.println("error: cannot synthesise a colour grid")
			return 1
		}
		grid = img
	}
	if o.solve {
		colours, solved_ok := hm.colorset_solve(grid)
		if !solved_ok {
			fmt.println("error: colourset solve needs a grid with opaque pixels")
			return 1
		}
		if !hm.colorset_write(o.out_path, colours[:]) {
			fmt.printf("error: cannot write %s\n", o.out_path)
			return 1
		}
		fmt.printf("solved %d colours -> %s\n", hm.COLORSET_SLOTS, o.out_path)
		serr, spx := hm.colorset_total_error(grid, colours[:])
		fmt.printf("  mapping error: %.0f over %d px (squared RGB(A) 0..255 units)\n", serr, spx)
		gen_colours, _ := hm.colorset_generate(grid, o.theme)
		gerr, _ := hm.colorset_total_error(grid, gen_colours[:])
		fmt.printf("  generated 55+9 palette error: %.0f (%.1f%% of solved)\n", gerr, gerr * 100 / serr if serr > 0 else 0)
		base := cli_base_dir(context.temp_allocator)
		jp, _ := filepath.join({base, "hm2bls", "resources", "colorset_default.txt"}, context.temp_allocator)
		dp := jp
		if !os.exists(dp) {
			dp = "hm2bls/resources/colorset_default.txt"
		}
		if dcs, dok := hm.load_colorset(dp, context.temp_allocator); dok {
			derr, _ := hm.colorset_total_error(grid, dcs.colors)
			fmt.printf("  shipped default colourset error: %.0f (%.1f%% of solved)\n", derr, derr * 100 / serr if serr > 0 else 0)
		}
		return 0
	}
	colours, info := hm.colorset_generate(grid, o.theme)
	if !hm.colorset_write(o.out_path, colours[:]) {
		fmt.printf("error: cannot write %s\n", o.out_path)
		return 1
	}
	fmt.printf("wrote %d colours -> %s\n", hm.COLORSET_SLOTS, o.out_path)
	src := "theme palette"
	if info.source == .Grid {
		src = fmt.tprintf(
			"%dx%d grid (%d px, stride %d)",
			info.width,
			info.height,
			info.pixels,
			info.stride,
		)
	}
	fmt.printf(
		"  %d fixed + %d sampled (%s) + %d from theme; theme %s\n",
		hm.COLORSET_FIXED,
		info.sampled,
		src,
		info.from_theme,
		hm.BIOME_TABLE[info.theme].name,
	)
	return 0
}

run_biomes :: proc() -> int {
	for i in 0 ..< hm.BIOME_COUNT {
		fmt.printf("%2d  %s\n", i, hm.BIOME_TABLE[i].name)
	}
	return 0
}

// setup_opts runs the two-pass option load for gen/make: pass 1 strips
// --settings/--save-settings and lays the preset file under the defaults,
// pass 2 parses the remaining flags over it (explicit flags win). A
// requested --save-settings writes the final opts before returning.
setup_opts :: proc(rest: []string) -> (Gen_Opts, bool) {
	o := default_opts()
	load, save := "", ""
	filt := strip_settings_args(rest, &load, &save, context.temp_allocator)
	// NOTE: no delete(filt) — temp-allocated backing plus borrowed arg
	// slices; deleting it segfaults (same class as the literal-delete
	// crash). The temp allocator reclaims it.
	if load != "" {
		s, ok := load_settings_ref(load)
		if !ok {
			fmt.printf("error: cannot load settings '%s'\n", load)
			return o, false
		}
		apply_settings_to_opts(&o, s)
	}
	if !parse_gen_flags(filt, &o) {
		return o, false
	}
	o.load_settings = load
	o.save_settings = save
	if save != "" {
		if !save_settings_ref(save, opts_to_settings(o)) {
			fmt.printf("error: cannot save settings '%s'\n", save)
			return o, false
		}
		fmt.printf("saved settings -> %s\n", save)
	}
	return o, true
}

main :: proc() {
	args := os.args[1:]
	if len(args) == 0 {
		usage()
		os.exit(2)
	}
	cmd := args[0]
	rest := args[1:]
	// One-time import of presets saved next to the binary by older builds.
	_ = hm.presets_migrate_legacy(cli_base_dir(context.temp_allocator))
	switch cmd {
	case "--help", "-h", "help":
		usage()
		os.exit(0)
	case "--version", "-V", "version":
		fmt.println(hm.app_version())
		os.exit(0)
	case "biomes":
		os.exit(run_biomes())
	case "floracheck":
		// Own defaults (small sweep map); the shared flag parser covers
		// --size/--seed/--z/--cs and rejects typos like everywhere else.
		o := default_opts()
		o.proc_size = FLORA_SWEEP_SIZE
		o.proc_seed = FLORA_SWEEP_SEED
		o.max_z = 300
		if !parse_gen_flags(rest, &o) {
			os.exit(2)
		}
		os.exit(run_floracheck(o))
	case "modtercheck":
		// Piece census + coverage proof for ModTer Full (see
		// modtercheck.odin). No options: synthetic fields only.
		os.exit(run_modtercheck())
	case "cavecheck":
		// Cave/tunnel/arch proofs (see cavecheck.odin). No options.
		os.exit(run_cavecheck())
	case "makecheck":
		o := default_opts()
		o.proc_size = MAKECHECK_SIZE
		o.proc_seed = MAKECHECK_SEED
		if !parse_gen_flags(rest, &o) {
			os.exit(2)
		}
		os.exit(run_makecheck(o))
	case "playcheck":
		o := default_opts()
		if !parse_gen_flags(rest, &o) {
			os.exit(2)
		}
		os.exit(run_playcheck(o))
	case "curvecheck":
		// Height curve proofs (see curvecheck.odin). No options.
		os.exit(run_curvecheck())
	case "watercheck":
		// Water level proofs (see watercheck.odin). Optional --cs colorset.
		o := default_opts()
		i := 0
		for i < len(rest) {
			a := rest[i]
			switch a {
			case "--cs":
				if i + 1 >= len(rest) {
					fmt.println("error: --cs needs a value")
					os.exit(2)
				}
				o.cs_path = rest[i+1]
				i += 2
			case:
				fmt.printf("error: unknown flag '%s'\n", a)
				os.exit(2)
			}
		}
		os.exit(run_watercheck(o))
	case "editorcheck":
		// P3 editor tool proofs: mirror math, image stamp, terrain stamps.
		os.exit(run_editorcheck())
	case "addoncheck":
		// P3 add-on dependency check + fake-root selftest (see addoncheck.odin).
		os.exit(run_addoncheck(rest))
	case "stampcheck":
		// P3 stamp library proofs: persistence round-trip, paste bounds,
		// determinism, cross-map reuse.
		os.exit(run_stampcheck())
	case "hydrocheck":
		o := default_opts()
		o.proc_size = 128
		o.proc_seed = 1234
		if !parse_gen_flags(rest, &o) {
			os.exit(2)
		}
		os.exit(run_hydrocheck(o))
	case "materialcheck":
		// Auto-material rule table + synthetic-field proofs (see
		// materialcheck.odin). Optional --cs colorset, --out showcase PNG.
		o := default_opts()
		out_png := ""
		i := 0
		for i < len(rest) {
			a := rest[i]
			switch a {
			case "--cs":
				if i + 1 >= len(rest) {
					fmt.println("error: --cs needs a value")
					os.exit(2)
				}
				o.cs_path = rest[i+1]
				i += 2
			case "--out":
				if i + 1 >= len(rest) {
					fmt.println("error: --out needs a value")
					os.exit(2)
				}
				out_png = rest[i+1]
				i += 2
			case:
				fmt.printf("error: unknown flag '%s'\n", a)
				os.exit(2)
			}
		}
		cs_path := o.cs_path
		if cs_path == "" {
			base := cli_base_dir(context.temp_allocator)
			cs_path, _ = filepath.join({base, "hm2bls", "resources", "colorset_default.txt"}, context.temp_allocator)
		}
		os.exit(run_materialcheck(cs_path, out_png))
	case "fuzz":
		cfg, fok := parse_fuzz_flags(rest)
		if !fok {
			os.exit(2)
		}
		os.exit(run_fuzz(cfg))
	case "gen":
		o, ok := setup_opts(rest)
		if !ok {
			os.exit(2)
		}
		os.exit(run_gen(o))
	case "crop":
		o, ok := setup_opts(rest)
		if !ok {
			os.exit(2)
		}
		os.exit(run_crop(o))
	case "make":
		o, ok := setup_opts(rest)
		if !ok {
			os.exit(2)
		}
		os.exit(run_make(o))
	case "colorset":
		o, ok := setup_opts(rest)
		if !ok {
			os.exit(2)
		}
		os.exit(run_colorset(o))
	case "paint":
		o := default_opts()
		i := 0
		for i < len(rest) {
			a := rest[i]
			switch a {
			case "--hm":
				if i + 1 >= len(rest) {
					fmt.println("error: --hm needs a value")
					os.exit(2)
				}
				o.hm_path = rest[i+1]
				i += 2
			case "--out":
				if i + 1 >= len(rest) {
					fmt.println("error: --out needs a value")
					os.exit(2)
				}
				o.out_path = rest[i+1]
				i += 2
			case "--theme":
				if i + 1 >= len(rest) {
					fmt.println("error: --theme needs a value")
					os.exit(2)
				}
				t, ok := parse_theme(rest[i+1])
				if !ok {
					fmt.printf("error: unknown theme '%s'\n", rest[i+1])
					os.exit(2)
				}
				o.theme = t
				i += 2
			case "--theme2":
				if i + 1 >= len(rest) {
					fmt.println("error: --theme2 needs a value")
					os.exit(2)
				}
				t, ok := parse_theme(rest[i+1])
				if !ok {
					fmt.printf("error: unknown secondary theme '%s'\n", rest[i+1])
					os.exit(2)
				}
				o.theme2 = t
				i += 2
			case "--blend":
				if i + 1 >= len(rest) {
					fmt.println("error: --blend needs a value")
					os.exit(2)
				}
				n, ok := strconv.parse_int(rest[i+1])
				if !ok {
					fmt.println("error: --blend needs an integer")
					os.exit(2)
				}
				if n < 0 || n > hm.BIOME_BLEND_MAX {
					fmt.printf("error: --blend needs 0..%d\n", hm.BIOME_BLEND_MAX)
					os.exit(2)
				}
				o.blend_width = n
				i += 2
			case "--seed":
				if i + 1 >= len(rest) {
					fmt.println("error: --seed needs a value")
					os.exit(2)
				}
				n, ok := strconv.parse_int(rest[i+1])
				if !ok {
					fmt.println("error: --seed needs an integer")
					os.exit(2)
				}
				o.paint_seed = n
				i += 2
			case "--times":
				o.times = true
				i += 1
			case:
				fmt.printf("error: unknown flag '%s'\n", a)
				os.exit(2)
			}
		}
		os.exit(run_paint(o))
	case:
		fmt.printf("error: unknown command '%s'\n", cmd)
		usage()
		os.exit(2)
	}
}
