package gui

import "core:c"
import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import rl "vendor:raylib"
import hm "../utils"

// ---------------------------------------------------------------------------
// App state
// ---------------------------------------------------------------------------

// Main window size (the paint editor docks EDITOR_W to its right;
// height fits the full modTer panel incl. the status line).
WIN_W    :: 1200
WIN_H    :: 936
EDITOR_W :: 480

// widget focus ids
ID_HM_PATH  :: 1
ID_CM_PATH  :: 2
ID_CS_PATH  :: 3
ID_OUT_PATH :: 4
ID_W        :: 10
ID_L        :: 11
ID_Z        :: 12
ID_STEP     :: 13
ID_BLID     :: 14
ID_PRINT    :: 15
ID_FLORA_DENSITY :: 16
ID_CS_GEN_PATH :: 17
ID_SMOOTH   :: 18
ID_BUDGET   :: 20
ID_PLAY_STEP :: 53
ID_CS_EDIT_PATH :: 19 // colourset editor: Save-As path (shares cs_gen_path)
ID_CS_EDIT_R :: 40 // colourset editor channel boxes (slider + int_box pair;
ID_CS_EDIT_G :: 41 //  40+ keeps clear of the panel ids and the paint pane's)
ID_CS_EDIT_B :: 42
ID_RAMP_R   :: 50 // colour-ramp editor channel boxes
ID_RAMP_G   :: 51
ID_RAMP_B   :: 52
ID_PRESET   :: 22
ID_SIGN_PRINT :: 23
ID_SIGN_COUNT :: 24
ID_REPORT_PATH :: 25
ID_WATER_MAIN :: 60 // water level slider/number on the main panel
ID_WATER_MAKE :: 61 // ... and on the Make tab (same App state)
// Precise-crop region fields in the 3D pane header (x/y/w/h, game cells).
ID_CROP_X   :: 62
ID_CROP_Y   :: 63
ID_CROP_W   :: 64
ID_CROP_H   :: 65
ID_RIVER_STRENGTH :: 70
ID_RIVER_WIDTH    :: 71
ID_LAKE_PCT       :: 72
ID_LAKE_LEVEL     :: 73

// Two-press arm ids for destructive buttons (Arm_State, widgets.odin).
ID_ARM_PRESET_DEL :: 30
ID_ARM_RESET      :: 31
ID_ARM_SLOT_HM    :: 32
ID_ARM_SLOT_CM    :: 33
ID_ARM_BIOME_CLEAR :: 34

// Layout rhythm: labels occupy 18px above their box.
ROW_LABEL_BOX   :: 48 // label (18) + box (24) + gap (6)
ROW_CHECK       :: 26 // checkbox (20) + gap (6)
ROW_INFO        :: 20 // info text (16) + gap (4)
ROW_INFO_LABEL  :: 38 // info text (16) + gap (4) + label (18)
ROW_RADIO       :: 30 // 24px button row + gap (6)
ROW_TO_LABEL    :: 44 // previous box (24) + label (18) + gap (2)
ROW_BOX_NEXT    :: 32 // previous box (24) + gap (8), no label between
ROW_BUTTON_INFO :: 36 // button (28) + gap (8)

// Slider ranges for the map size/scaling rows. The int_box stays
// authoritative: typed values (even out of range) are kept, the thumb just
// clamps for display. Auto (value == 0) restores the last manual value,
// defaulting to the *_DEFAULT below when there is none yet.
SLIDER_W_MIN :: 16
SLIDER_W_MAX :: 1000
SLIDER_L_MIN :: 16
SLIDER_L_MAX :: 1000
SLIDER_Z_MIN :: 10
SLIDER_Z_MAX :: 1000
SLIDER_STEP_MIN :: 1
SLIDER_STEP_MAX :: 30
SLIDER_FLORA_DENSITY_MIN :: 1
SLIDER_FLORA_DENSITY_MAX :: 100

DEFAULT_W :: 250
DEFAULT_L :: 250
DEFAULT_Z :: 300

// Remembered manual values for the Auto toggle (auto = value == 0).
last_manual_w := DEFAULT_W
last_manual_l := DEFAULT_L
last_manual_z := DEFAULT_Z

App :: struct {
	// file paths (and their caret positions)
	hm_path:    string,
	cm_path:    string,
	cs_path:    string,
	out_path:   string,
	hm_cursor:  int,
	cm_cursor:  int,
	cs_cursor:  int,
	out_cursor: int,
	// colorset generation target (session state, see gui/colorset_gen.odin)
	cs_gen_path:   string,
	cs_gen_cursor: int,
	// generated-colourset preview + editor (session state, no heap; see
	// gui/colorset_edit.odin): the 64-colour buffer, its generator baseline,
	// the modal flag and the selected slot's live channels.
	cs_edit:      hm.Colorset_Edit,
	cs_edit_open: bool,
	cs_edit_sel:  int,
	cs_edit_rgb:  [3]int,
	// colour-ramp editor (session override per theme; gui/ramp_edit.odin)
	ramp_open:  bool,
	ramp_theme: int,
	ramp_sel:   int,
	ramp_n:     int,
	ramp_buf:   [hm.RAMP_SLOTS][3]u8,
	ramp_rgb:   [3]int,

	// parameters
	target_w:    int, // 0 = keep native size
	target_l:    int, // 0 = keep native size
	max_z:       int, // 0 = do not rescale height range
	step:        int, // vertical quantisation in plates (1 = plate, 3 = brick)
	bl_id:       int,
	ground:      bool,
	gapfill:     bool,
	optimize:    bool,
	lod:         bool, // adaptive multi-size LOD (classic presets)
	budget:      int, // brick-budget autopilot target (0 = off)
	no_collide_flora: bool, // flora/decor bricks emit collision 0
	signs:      bool, // print-text signposts
	sign_print: string, // sign print texture token
	sign_cursor: int,
	sign_count: int, // landmark sign count
	report_json: bool, // report card JSON next to save
	report_html: bool, // report card HTML next to save
	report_path: string, // report base path ("" = next to save)
	report_cursor: int,
	thumbnail: bool, // auto thumbnail PNG next to save
	write_owner: bool, // emit +-OWNER lines (off = public bricks, like real saves)
	flora:       bool, // flora post-process (trees & rocks, asset2bls)
	flora_density: int, // flora thinning percent 1..100
	// Water level map setting (persisted via Settings.water_level encoding,
	// see utils/water.odin): Auto = legacy 5% percentile sea; an explicit
	// percent of the height range feeds the flora habitat gates, the live
	// flora estimate and the 3D preview water plane.
	water_auto: bool,
	water_pct:  int,
	perceptual_colour: bool, // CIELAB nearest colour mapping
	colour_dither:     bool, // blue-noise threshold dither
	playable:          bool, // playability pass (carved stair route + cliff report)
	play_step:         int, // climb limit, plates per stud
	// River networks + lake flooding (P3, append-only Settings fields;
	// both toggles default off = byte-identical output).
	rivers:         bool,
	river_strength: int, // plates carved at channel centre 1..60
	river_width:    int, // channel width in cells 1..9
	lakes:          bool,
	lake_level:     int, // water plane in plates; -1 = auto (Water level or lake_level_pct)
	lake_level_pct: int, // auto water plane percentile 0..100
	preset:      hm.Brick_Preset, // Default / Mini / Mini_Tall / ModTerLayered / ModTerFull
	modter_wedges: bool, // ModTer mode: wedge caps on convex layer corners
	modter_size: int, // ModTer Layered cell size in studs: 4/8/16/32/64
	modter_gran: int, // ModTer Full granularity: base cell studs 4/8/16/32/64
	modter_smooth: int, // ModTer Full smoothing passes 0..20 (0 = off)
	print_name:  string, // ModTer bricks print (default Letters/-space = blank)
	print_cursor: int,
	gen_secs: f64, // last generation wall time, -1 = never ran
	gen_ok:   bool, // last generation succeeded (gates the stage breakdown)
	gen_times: hm.Gen_Times, // load/map/emit/write seconds of the last run

	status: string,
	status_ok: bool, // green success vs orange error for the status line
	base_dir:  string, // binary's own folder (AGENTS.md dir); resources hang under it

	// immediate-mode UI state that must survive across frames
	ui_focus: int,
	panel_scroll:   f32, // left-panel scroll offset (px)
	panel_content_h: f32, // last frame's scroll content height (clamp basis)
	panel_drag:     bool, // scrollbar thumb drag in progress
	panel_grab:     f32, // mouse offset into the thumb when the drag started

	// previews
	hm_loaded: string,
	cm_loaded: string,
	hm_img:    hm.ImageRGBA,
	cm_img:    hm.ImageRGBA,
	hm_tex:    rl.Texture2D,
	cm_tex:    rl.Texture2D,

	// live voxel preview (capped grid) + save-size readout
	pv:           hm.Preview,
	pv_key:       string, // params key awaiting build
	pv_built_key: string, // params key the model was built from
	pv_cooldown:  f32, // throttle between key change and rebuild
	pv_thread:    ^thread.Thread, // live voxel worker (nil when idle)
	pv_job:       ^Voxel_Job, // worker input/output (owned until finish)
	pv_busy:      bool, // worker running; GUI stays interactive
	pv_model:     rl.Model,
	pv_has_model: bool,
	pv_model_raw: rl.Model, // raw-colour twin (no worker relaunch on toggle)
	pv_has_raw:   bool,
	pv_show_raw:  bool, // Raw toggle: pre-mapping colours in the 3D view
	pv_show_pal:  bool, // palette overlay in the 3D viewport corner
	pv_show_water: bool, // Water toggle: translucent water plane at the water level (view-only)
	cs_pal:       hm.Colorset_Grouped, // DIV columns for the overlay
	cs_pal_key:   string, // cs_path the overlay was built from
	pal_used:     int, // distinct slots hit by the live mapping
	pal_dom:      [3]int, // top-3 slot indices (-1 empty)
	pv_target:    rl.Vector3,
	pv_yaw:       f32,
	pv_pitch:     f32,
	pv_dist:      f32,
	pv_span:      f32, // max horizontal world extent (drives custom far plane)
	pv_cam_set:   bool,
	pv_shade:     bool, // face shading in the 3D pane (depth cue on white maps)
	// Precise crop preview (session-local view mode; see utils/crop.odin):
	// region coords are generation-grid cells (game orientation).
	pv_crop:      bool,
	pv_crop_x:    int,
	pv_crop_y:    int,
	pv_crop_w:    int,
	pv_crop_h:    int,
	pv_hint:      string, // shown in the 3D pane when no model is up
	font:         rl.Font, // system monospace (see font.odin; ok=false = default)
	font_ok:      bool,
	est_text:     string, // live "~N bricks · ~X MiB" estimate
	est_break:    string, // live "top T · fill F · back B" split (sums to ~N; + "· flora L" when flora on)
	stat_text:    string, // live "h min-max · mean · steep %" terrain stats
	size_text:    string, // actual "name · X MiB" after Generate

	// labelled undo timeline (see undo_timeline.odin)
	history:        History,
	// paint editor (heightmap strokes; see paint.odin)
	paint_open:     bool, // editor column docked (window widened to fit it)
	paint_mode:     Paint_Mode, // Raise / Lower / Smudge / Noise / Flat
	paint_size:     int, // brush radius in px
	paint_strength: int, // plates per dab at the centre (Flat ignores it)
	paint_flat:     int, // Flat-tool target brightness 0..255 (Z/255 plateau)
	brush_shape:    Brush_Shape, // dab footprint (Disc default; Height Raise/Lower/Noise)
	paint_stroke_seed: int, // per-stroke RNG seed (Cluster hash + lobe layout)
	paint_ridge_ang:   f32, // per-stroke ridge direction (radians)
	paint_blob_fx:     [4]f32, // per-stroke lobe offsets (fraction of radius)
	paint_blob_fy:     [4]f32,
	painting:       bool, // stroke in progress
	paint_last_x:   int,
	paint_last_y:   int,
	paint_last_ok:  bool,
	paint_seq:      int, // stroke+undo count; >0 = edited grid feeds Generate/preview
	edited:         bool,
	paint_undo:     [dynamic]^History_Snap, // refcounted height snapshots (rgba + paired h16)
	paint_redo:     [dynamic]^History_Snap,
	// P3 editor tools (mirror / image brush / terrain stamps; primitives
	// live in utils/mirror.odin, utils/image_brush.odin,
	// utils/stamp_shapes.odin; see gui/paint_mirror.odin + paint_tools.odin)
	mirror_on:        bool, // symmetry painting (default off = old path)
	mirror_axis:      hm.Mirror_Axis,
	stamp_on:         bool, // height stamp mode active (Height tab)
	stamp_shape:      hm.Stamp_Shape,
	img_brush_path:   string, // typed/browsed image path (heap when edited)
	img_brush_cursor: int,
	img_brush_img:    hm.ImageRGBA, // loaded stamp source (h16 kept if present)
	img_brush_loaded: bool,
	img_brush_on:     bool, // use image as the active brush/stamp

	// biome brush (colormap strokes; see paint.odin + utils/biome.odin)
	paint_target:   Paint_Target, // Height / Colour / Make / Flora tab in the editor
	colour_source: Colour_Source, // Editor colour tab: File grid vs Biome layer
	// Generate colour input (main panel "Colour source" control; persisted
	// as Settings.colour_source): File = the colour grid the editor has
	// selected (colormap or Biome layer), Auto_Biome / Auto_Material =
	// synthesised from the loaded heights at Generate time (no colormap
	// needed). Separate from colour_source, which only picks the editor canvas.
	gen_colour:     hm.Colour_Source,
	biome_mode:     Biome_Mode, // Scatter (patchy) or Solid (base coat)
	biome_idx:      int, // selected biome table index
	biome_sec:      int, // secondary theme index for transition blending
	biome_blend:    int, // blend band width percent (0 = off)
	cm_painting:    bool, // colour stroke in progress
	cm_last_x:      int,
	cm_last_y:      int,
	cm_last_ok:     bool,
	cm_seq:         int, // colour strokes; >0 = edited colours feed Generate/preview
	cm_edited:      bool,
	cm_undo:        [dynamic]^History_Snap, // refcounted colour-grid snapshots
	cm_redo:        [dynamic]^History_Snap,
	// generated biome layer (auto-biome / Make tab): single-level undo
	// (regenerations, not strokes), feeds Generate/preview when selected.
	bm_img:         hm.ImageRGBA,
	bm_tex:         rl.Texture2D,
	bm_loaded:      string, // provenance caption ("auto-biome (...)", "make (seed N)")
	bm_backup:      ^History_Snap, // previous generation (refcounted snapshot, nil when none)
	bm_seq:         int,
	bm_edited:      bool,
	bm_busy:        bool, // paint worker running; GUI stays interactive
	bm_job:         ^Biome_Job, // worker input/output (owned until finish)
	bm_thread:      ^thread.Thread, // live paint worker (nil when idle)

	// ModTer Full cave layer (see gui/caves.odin + utils/caves.odin):
	// one regular tube brush (3D control points), auto caves, 3D editor.
	cave_on:          bool,
	cave_auto:        bool,
	cave_auto_count:  int,
	cave_auto_depth:  int,
	cave_auto_seed:   int,
	cave_pts:         [dynamic]hm.Cave_Point,
	cave_undo:        [dynamic][]hm.Cave_Point,
	cave_redo:        [dynamic][]hm.Cave_Point,
	cave_sel:         int,
	cave_radius:      int, // studs
	cave_clear:       int, // plates
	cave_seq:         int,
	cave_drag_active: bool,
	cave_drag_idx:    int,
	cave_drag_mode:   Cave_Drag_Mode,
	cave_drag_base:   []hm.Cave_Point,
	cave_cam_target:  rl.Vector3,
	cave_cam_yaw:     f32,
	cave_cam_pitch:   f32,
	cave_cam_dist:    f32,
	cave_cam_set:     bool,

	// selection tools (image editing; see select.odin for the contract)
	sel_h:          Selection, // Height-tab selection + float state
	sel_c:          Selection, // Colour-tab selection (active source grid)

	// stamp library (utils/stamp_library.odin; gui/stamp_library.odin)
	stamp_open:        bool, // library modal visible
	stamp_names:       [dynamic]string, // cached stamp stems (owned)
	stamp_sel:         int, // selected list row
	stamp_list_scroll: f32, // list scroll offset (px)
	stamp_sel_stamp:   hm.Stamp, // loaded selected stamp (preview/details)
	stamp_has_sel:     bool,
	stamp_name_buf:    string, // shared name box (save + rename, owned)
	stamp_name_cursor: int,
	stamp_preview_tex: rl.Texture2D,
	stamp_preview_key: string, // stamp name the preview texture belongs to (owned)
	stamp_place_on:    bool, // anchor-placement mode active
	stamp_place:       hm.Stamp, // loaded stamp armed for placement (owned)
	stamp_place_name:  string, // name of the armed stamp (owned)

	// canvas view state (session-local zoom/pan + height overlay; see
	// canvas.odin). Deliberately never persisted: zoom is a per-session
	// inspection aid, not a generation setting.
	cv_hm:      hm.Canvas_View, // Height tab canvas
	cv_cm:      hm.Canvas_View, // Colour tab File grid canvas
	cv_bm:      hm.Canvas_View, // Colour tab Biome layer canvas
	hm_overlay: int, // heightmap overlay opacity on the colour canvases, 0..100

	// procedural map generator (Make tab; see utils/procgen.odin).
	// Session-local like brush settings (never persisted to presets).
	proc_seed:    int, // noise + colour seed (Dice randomizes)
	hm_height_ref:  f32, // painter height scale of the Make-tab heightmap (0 = file map, reads 1)
	proc_size:    int, // map edge in px (256 / 512 / 1024 buttons)
	proc_scale:   int, // feature scale 1..8 (3 = recipe neutral; default 1)
	proc_octaves: int, // fBm octaves 1..8
	proc_erosion: int, // hydraulic erosion strength 0..60 (legacy droplets or flow)
	proc_age:     int, // flow/river erosion age 0..60 (0 = classic droplets)
	proc_sea:     int, // water table 0..100 (50 neutral, 100 flooded)
	proc_mask:    hm.Proc_Mask, // continental mask preset (default None/off)
	biome_menu_open: bool, // Make-tab theme dropdown expanded (drawn last)
	biome_menu_sec:  bool, // theme menu targets the secondary (blend) theme
	biome_btn_rect:  Rect, // dropdown button rect (anchors the menu)
	folio_open:      [3]bool, // Colour-tab biome folders expanded (Natural/Exotic/Worlds)
	folio_scroll:    f32, // Colour-tab folder list scroll offset (px)

	// named JSON presets + last-session autosave (see utils/presets.odin)
	preset_name:   string, // name box text (heap clone, text_box mutates)
	preset_cursor: int,
	preset_names:  [dynamic]string, // cached stems (heap clones, no last.json)
	preset_idx:    int, // position of the active preset in preset_names
	preset_current: string, // last loaded/saved preset (heap clone, "" = none)
	preset_menu_open: bool, // dropdown list expanded (drawn last = on top)
	preset_btn_rect:  Rect, // dropdown button rect (anchors the menu)
	preset_sel:       int, // keyboard-highlighted menu row (arrows + Enter)

	// Add-on dependency check cache (see gui/addons.odin + utils/addons.odin)
	addon:     hm.Addon_Report, // Blockland root/Add-Ons scan for the current preset
	addon_key: string, // preset|cs_path|out_path the report was built for (owned)

	// QOL bundle (see help.odin + generate.odin)
	help_open:   bool, // Help panel visible (F1 / footer button)
	help_sel:    int, // Help panel section
	help_scroll: f32, // Help body scroll offset (px)
	// Opt-in update check (gui/update.odin): persisted mode + first-boot
	// consent modal + at most one background request per launch.
	update_mode:    hm.Update_Mode, // Unasked / Enabled / Disabled (persisted)
	update_open:    bool, // first-boot consent modal visible
	upd_started:    bool, // a check was launched this session (once)
	upd_busy:       bool, // worker running
	upd_thread:     ^thread.Thread,
	upd_job:        ^Update_Job,
	upd_out:        hm.Update_Outcome, // latest result (owned strings)
	upd_dismissed:  bool, // banner closed for this session
	status_hist: [5]string, // newest-first status log for the Help panel
	status_hist_n: int,
	arm:         Arm_State, // two-press confirm shared by destructive buttons
	gen_busy:    bool, // generation worker running; GUI stays interactive
	gen_job:     ^Gen_Job, // worker input/output (owned until finish)
	gen_thread:  ^thread.Thread, // live generation worker (nil when idle)
	gen_started: time.Time, // launch time (elapsed readout while busy)
	gen_wrote_ns: i64, // mtime of the last successful write (overwrite guard)
	gen_wrote_path: string, // output that mtime belongs to (owned)
	ow_armed:    bool, // overwrite guard armed for a second press
	ow_path:     string, // output the arm applies to (heap clone)
	ow_until:    f64, // rl.GetTime() deadline for the arm
	biome_sel:   int, // keyboard-highlighted theme menu cell

	// height curve remap (see gui/height_curve.odin + utils/height_curve.odin)
	height_curve:       hm.Height_Curve, // persisted setting (identity = off)
	curve_open:         bool, // modal editor visible
	curve_edit:         hm.Height_Curve, // working copy inside the modal
	curve_sel:          int, // selected control point index
	curve_drag:         bool, // dragging a control point
	curve_drag_idx:     int, // point being dragged
	curve_last_click_t: f64, // double-click detection on the graph
	curve_last_click_x: f32,
	curve_last_click_y: f32,
	curve_base_rgba:    []u8, // pre-modal grid snapshot for preview/cancel/undo
	curve_base_h16:     []u16,
	curve_base_has_h16: bool,
	curve_base_seq:     int,
	curve_base_edited:  bool,
	curve_hist:         [64]f32, // normalized input-height histogram (graph backdrop)
}

// exe_base_dir returns the project root (the dir AGENTS.md lives in) no
// matter where the app is launched from: the binary may sit beside
// AGENTS.md or one level down in hm2bls/, so the exe folder and its parent
// are both probed for hm2bls/resources. Falls back to the exe folder
// (paths resolve next to the binary; factory defaults fail to load there
// instead of crashing) when neither hits.
exe_base_dir :: proc(allocator := context.allocator) -> string {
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

// res_path joins a shipped path under the binary's folder. Falls back to
// the bare relative form when the base is unknown (odd launchers).
res_path :: proc(base: string, parts: ..string, allocator := context.allocator) -> string {
	if base == "" {
		p, _ := filepath.join(parts, allocator)
		return p
	}
	elems := make([dynamic]string, context.temp_allocator)
	append(&elems, base)
	for part in parts {
		append(&elems, part)
	}
	p, _ := filepath.join(elems[:], allocator)
	return p
}

new_app :: proc() -> App {
	app := App{
		base_dir = exe_base_dir(),
		gen_secs = -1,
		paint_mode = .Raise,
		paint_size = 12,
		paint_strength = 10,
		paint_flat = 128,
		brush_shape = .Disc,
		mirror_on = false,
		mirror_axis = .Vertical,
		stamp_on = false,
		stamp_shape = .Crater,
		proc_seed = 1234,
		proc_size = 512,
		proc_scale = 1,
		proc_octaves = 4,
		proc_erosion = 12,
		proc_age = 0,
		proc_sea = 50,
		proc_mask = .None,
		folio_open = {true, true, true},
		pv_shade = true,
		pv_crop_w = 64,
		pv_crop_h = 64,
		pv_show_pal = true,
		pv_show_water = false,
		water_auto = true,
		water_pct = hm.WATER_AUTO_DISPLAY_PCT,
		pal_dom = {-1, -1, -1},
		pv_yaw = -0.8,
		pv_pitch = 0.65,
		pv_dist = 200,
		cv_hm = hm.canvas_view_reset(),
		cv_cm = hm.canvas_view_reset(),
		cv_bm = hm.canvas_view_reset(),
		hm_overlay = 35,
		height_curve = hm.height_curve_default(),
		curve_edit = hm.height_curve_default(),
		curve_sel = 2,
		cave_sel = -1,
		cave_radius = 8,
		cave_clear = 30,
		cave_auto_count = hm.CAVE_AUTO_COUNT_DEF,
		cave_auto_depth = hm.CAVE_AUTO_DEPTH_DEF,
		cave_auto_seed = hm.CAVE_AUTO_SEED_DEF,
		cave_cam_yaw = -0.8,
		cave_cam_pitch = 0.62,
		cave_cam_dist = 200,
		history = new_history(),
	}
	apply_factory_defaults(&app)
	// One-time import of presets saved next to the binary by older builds.
	if n := hm.presets_migrate_legacy(app.base_dir); n > 0 {
		app.status = strings.clone(strings.concatenate({"imported ", fmt.tprintf("%d", n), " preset(s)"}, context.temp_allocator))
		app.status_ok = true
	}
	// Last-session autosave: silent when absent, status note when applied.
	if s, ok := hm.settings_load(hm.PRESET_LAST, context.temp_allocator); ok {
		apply_settings(&app, s)
		app.status = "restored last session"
		app.status_ok = true
	}
	// First boot / upgrade / factory Reset: ask once for update-check
	// consent. The answer is persisted; this never appears again unless
	// Reset returns the field to Unasked.
	if app.update_mode == .Unasked {
		app.update_open = true
	}
	preset_refresh_list(&app)
	app.stamp_name_buf = strings.clone("stamp")
	app.stamp_name_cursor = len(app.stamp_name_buf)
	return app
}

// apply_factory_defaults (re)sets every persisted setting to the shipped
// values. Used by new_app and the Reset button; old heap strings are freed
// first (all four paths + print are always heap clones after this proc).
apply_factory_defaults :: proc(app: ^App) {
	settings_free_strings(app)
	app.target_w = DEFAULT_W
	app.target_l = DEFAULT_L
	app.max_z = DEFAULT_Z
	app.step = 1
	app.bl_id = 999999
	app.ground = false
	app.gapfill = true
	app.optimize = false
	app.lod = false
	app.budget = 0
	app.no_collide_flora = false
	app.signs = false
	app.sign_count = hm.SIGN_COUNT_DEF
	app.report_json = false
	app.report_html = false
	app.thumbnail = false
	app.write_owner = false
	app.flora = false
	app.flora_density = 100
	app.water_auto = true
	app.water_pct = hm.WATER_AUTO_DISPLAY_PCT
	app.perceptual_colour = false
	app.colour_dither = false
	app.playable = false
	app.play_step = hm.PLAY_STEP_DEFAULT
	app.rivers = false
	app.river_strength = hm.HYDRO_RIVER_STRENGTH_DEFAULT
	app.river_width = hm.HYDRO_RIVER_WIDTH_DEFAULT
	app.lakes = false
	app.lake_level = hm.HYDRO_LAKE_LEVEL_AUTO
	app.lake_level_pct = hm.HYDRO_LAKE_PCT_DEFAULT
	app.preset = .Default
	app.modter_wedges = true
	app.modter_size = 8
	app.modter_gran = 4
	app.modter_smooth = 0
	app.cave_on = false
	app.cave_auto = false
	app.cave_auto_count = hm.CAVE_AUTO_COUNT_DEF
	app.cave_auto_depth = hm.CAVE_AUTO_DEPTH_DEF
	app.cave_auto_seed = hm.CAVE_AUTO_SEED_DEF
	app.cave_radius = 8
	app.cave_clear = 30
	app.cave_sel = -1
	app.cave_cam_set = false
	app.height_curve = hm.height_curve_default()
	app.biome_sec = 0
	app.biome_blend = 0
	app.pv_shade = true
	app.proc_mask = .None
	app.proc_age = 0
	app.gen_colour = .File
	app.update_mode = .Unasked // factory Reset returns to the consent prompt
	// Heap-cloned: refresh_voxel/generate delete + re-clone these, and
	// deleting a string literal would free static memory (crashed once).
	app.print_name = strings.clone("Letters/-space")
	app.print_cursor = len(app.print_name)
	app.sign_print = strings.clone(hm.SIGN_PRINT_DEF)
	app.sign_cursor = len(app.sign_print)
	app.report_path = "" // blank = derive next to the save
	app.hm_path = res_path(app.base_dir, "hm2bls", "resources", "canvas_1024.png")
	app.cm_path = res_path(app.base_dir, "hm2bls", "resources", "white1024.png")
	app.cs_path = res_path(app.base_dir, "hm2bls", "resources", "colorset_default.txt")
	app.out_path = hm.default_out_path()
}

// settings_free_strings frees the heap-cloned setting strings (paths +
// print) before they are replaced. Guards empty (never delete a literal).
settings_free_strings :: proc(app: ^App) {
	if len(app.hm_path) > 0 {
		delete(app.hm_path)
	}
	if len(app.cm_path) > 0 {
		delete(app.cm_path)
	}
	if len(app.cs_path) > 0 {
		delete(app.cs_path)
	}
	if len(app.out_path) > 0 {
		delete(app.out_path)
	}
	if len(app.print_name) > 0 {
		delete(app.print_name)
	}
	if len(app.sign_print) > 0 {
		delete(app.sign_print)
	}
	if len(app.report_path) > 0 {
		delete(app.report_path)
	}
	app.hm_path = ""
	app.cm_path = ""
	app.cs_path = ""
	app.out_path = ""
	app.print_name = ""
	app.sign_print = ""
	app.report_path = ""
}

// app_to_settings snapshots the persisted settings (no clones: marshal
// copies everything to bytes immediately).
app_to_settings :: proc(app: ^App) -> hm.Settings {
	return hm.Settings{
		version = hm.SETTINGS_VERSION,
		hm_path = app.hm_path,
		cm_path = app.cm_path,
		cs_path = app.cs_path,
		out_path = app.out_path,
		target_w = app.target_w,
		target_l = app.target_l,
		max_z = app.max_z,
		step = app.step,
		bl_id = app.bl_id,
		ground = app.ground,
		gapfill = app.gapfill,
		optimize = app.optimize,
		lod = app.lod,
		budget = app.budget,
		no_collide_flora = app.no_collide_flora,
		signs = app.signs,
		sign_print = app.sign_print,
		sign_count = app.sign_count,
		report_json = app.report_json,
		report_html = app.report_html,
		report_path = app.report_path,
		thumbnail = app.thumbnail,
		write_owner = app.write_owner,
		preset = int(app.preset),
		modter_wedges = app.modter_wedges,
		modter_size = app.modter_size,
		modter_gran = app.modter_gran,
		modter_smooth = app.modter_smooth,
		print_name = app.print_name,
		pv_shade = app.pv_shade,
		flora = app.flora,
		flora_density = app.flora_density,
		water_level = hm.water_level_encode(app.water_auto, app.water_pct),
		proc_mask = int(app.proc_mask),
		proc_age = clamp(app.proc_age, 0, hm.PROC_FLOW_AGE_MAX),
		perceptual_colour = app.perceptual_colour,
		colour_dither = app.colour_dither,
		playable = app.playable,
		play_step = app.play_step,
		last_out_ns = app.gen_wrote_ns,
		height_curve = app.height_curve,
		colour_source = int(app.gen_colour),
		update_check = int(app.update_mode),
		biome_sec = app.biome_sec,
		biome_blend = app.biome_blend,
		rivers = app.rivers,
		river_strength = app.river_strength,
		river_width = app.river_width,
		lakes = app.lakes,
		lake_level = app.lake_level,
		lake_level_pct = app.lake_level_pct,
	}
}

// apply_settings installs a loaded preset (range-checked; strings cloned).
// Paint strokes, undo stacks and camera are session state — untouched.
// The loaded images are also untouched: presets carry hm/cm paths from
// wherever they were saved, but switching presets must never yank the
// current heightmap/colormap (per-slot Reset buttons restore defaults).
apply_settings :: proc(app: ^App, s: hm.Settings) {
	// Stash the image paths first: settings_free_strings clears them,
	// and presets must never touch the loaded images (see above).
	keep_hm := app.hm_path
	keep_cm := app.cm_path
	keep_hm_cur := app.hm_cursor
	keep_cm_cur := app.cm_cursor
	app.hm_path = ""
	app.cm_path = ""
	settings_free_strings(app)
	app.hm_path = keep_hm
	app.cm_path = keep_cm
	app.hm_cursor = keep_hm_cur
	app.cm_cursor = keep_cm_cur
	app.cs_path = strings.clone(s.cs_path)
	app.out_path = strings.clone(s.out_path)
	app.cs_cursor = len(app.cs_path)
	app.out_cursor = len(app.out_path)
	// Restored own-output mtime: the guard must not nag on the file this
	// app wrote before the last restart (path checked at press time).
	delete(app.gen_wrote_path)
	app.gen_wrote_path = ""
	if s.last_out_ns > 0 {
		app.gen_wrote_ns = s.last_out_ns
		app.gen_wrote_path = strings.clone(s.out_path)
	} else {
		app.gen_wrote_ns = 0
	}
	app.target_w = s.target_w
	app.target_l = s.target_l
	app.max_z = s.max_z
	app.step = s.step
	app.bl_id = s.bl_id
	app.ground = s.ground
	app.gapfill = s.gapfill
	app.optimize = s.optimize
	app.lod = s.lod
	app.budget = max(s.budget, 0)
	app.no_collide_flora = s.no_collide_flora
	app.signs = s.signs
	if len(s.sign_print) > 0 {
		app.sign_print = strings.clone(s.sign_print)
	} else {
		app.sign_print = strings.clone(hm.SIGN_PRINT_DEF)
	}
	app.sign_cursor = len(app.sign_print)
	if s.sign_count > 0 {
		app.sign_count = clamp(s.sign_count, 1, hm.SIGN_COUNT_MAX)
	} else {
		app.sign_count = hm.SIGN_COUNT_DEF
	}
	app.report_json = s.report_json
	app.report_html = s.report_html
	app.report_path = strings.clone(s.report_path)
	app.report_cursor = len(app.report_path)
	app.thumbnail = s.thumbnail
	app.write_owner = s.write_owner
	app.flora = s.flora
	app.perceptual_colour = s.perceptual_colour
	app.colour_dither = s.colour_dither
	app.playable = s.playable
	app.play_step = hm.play_step_valid(s.play_step)
	app.rivers = s.rivers
	app.river_strength = hm.HYDRO_RIVER_STRENGTH_DEFAULT if s.river_strength <= 0 else clamp(s.river_strength, hm.HYDRO_RIVER_STRENGTH_MIN, hm.HYDRO_RIVER_STRENGTH_MAX)
	app.river_width = hm.HYDRO_RIVER_WIDTH_DEFAULT if s.river_width <= 0 else clamp(s.river_width, hm.HYDRO_RIVER_WIDTH_MIN, hm.HYDRO_RIVER_WIDTH_MAX)
	app.lakes = s.lakes
	app.lake_level = s.lake_level if (s.lakes && s.lake_level >= 0) else hm.HYDRO_LAKE_LEVEL_AUTO
	app.lake_level_pct = s.lake_level_pct if (s.lake_level_pct >= 0 && s.lake_level_pct <= 100) else hm.HYDRO_LAKE_PCT_DEFAULT
	if s.flora_density >= 1 && s.flora_density <= 100 {
		app.flora_density = s.flora_density
	} else {
		app.flora_density = 100
	}
	wl := hm.water_level_decode(s.water_level)
	app.water_auto = wl.auto
	app.water_pct = wl.pct
	if s.preset >= 0 && s.preset <= 4 {
		app.preset = hm.Brick_Preset(s.preset)
	}
	app.modter_wedges = s.modter_wedges
	app.modter_size = hm.modter_valid_size(s.modter_size)
	app.modter_gran = hm.modter_gran_valid(s.modter_gran)
	app.modter_smooth = hm.modter_smooth_valid(s.modter_smooth)
	app.height_curve = hm.height_curve_normalized(s.height_curve)
	if s.biome_sec >= 0 && s.biome_sec < hm.BIOME_COUNT {
		app.biome_sec = s.biome_sec
	} else {
		app.biome_sec = 0
	}
	app.biome_blend = clamp(s.biome_blend, 0, hm.BIOME_BLEND_MAX)
	app.print_name = strings.clone(s.print_name)
	app.print_cursor = len(app.print_name)
	app.pv_shade = s.pv_shade
	if s.proc_mask >= 0 && s.proc_mask < hm.PROC_MASK_COUNT {
		app.proc_mask = hm.Proc_Mask(s.proc_mask)
	} else {
		app.proc_mask = .None
	}
	if s.proc_age >= 0 && s.proc_age <= hm.PROC_FLOW_AGE_MAX {
		app.proc_age = s.proc_age
	} else {
		app.proc_age = 0
	}
	app.gen_colour = hm.colour_source_from_int(s.colour_source)
	// Missing/unknown values (old files, old presets) become Unasked —
	// the opt-in prompt is intentionally shown again on upgrade.
	app.update_mode = hm.update_mode_valid(s.update_check)
}

// reset_settings_keep_images restores factory defaults for everything
// EXCEPT the loaded heightmap/colormap (same rule as preset switches:
// images only change via the file rows, preview clicks, paint editor,
// or the per-slot Reset buttons).
reset_settings_keep_images :: proc(app: ^App) {
	keep_hm := app.hm_path
	keep_cm := app.cm_path
	keep_hm_cur := app.hm_cursor
	keep_cm_cur := app.cm_cursor
	app.hm_path = ""
	app.cm_path = ""
	apply_factory_defaults(app)
	delete(app.hm_path)
	delete(app.cm_path)
	app.hm_path = keep_hm
	app.cm_path = keep_cm
	app.hm_cursor = keep_hm_cur
	app.cm_cursor = keep_cm_cur
}

// preset_refresh_list rebuilds the cached preset stems (sorted, no last).
preset_refresh_list :: proc(app: ^App) {
	for n in app.preset_names {
		delete(n)
	}
	delete(app.preset_names)
	app.preset_names = hm.settings_list()
	app.preset_idx = 0
}

// preset_save_last snapshots the session to the reserved autosave.
// Best-effort (false only matters for status text at manual points).
preset_save_last :: proc(app: ^App) -> bool {
	return hm.settings_save(hm.PRESET_LAST, app_to_settings(app))
}

// preset_use names the box entry and loads it (menu path).
preset_use :: proc(app: ^App, name: string) {
	if s, ok := hm.settings_load(name, context.temp_allocator); ok {
		apply_settings(app, s)
		delete(app.preset_name)
		app.preset_name = strings.clone(name)
		app.preset_cursor = len(app.preset_name)
		preset_set_current(app, name)
		app.status = strings.clone(strings.concatenate({"preset loaded: ", name}, context.temp_allocator))
		app.status_ok = true
	} else {
		app.status = strings.clone(strings.concatenate({"cannot load preset: ", name}, context.temp_allocator))
		app.status_ok = false
	}
}

// preset_set_current records the active preset label (dropdown display).
preset_set_current :: proc(app: ^App, name: string) {
	delete(app.preset_current)
	app.preset_current = strings.clone(name)
	for n, i in app.preset_names {
		if n == name {
			app.preset_idx = i
		}
	}
}

// preset_menu_rect computes the dropdown list rect from the stored button
// rect and the current entry count (Default + saved presets).
preset_menu_rect :: proc(app: ^App) -> Rect {
	b := app.preset_btn_rect
	return Rect{x = b.x, y = b.y + b.h, w = b.w, h = (len(app.preset_names) + 1) * 26}
}

// preset_menu_choose activates menu entry i (0 = Default, else preset
// i-1). Shared by the mouse and the keyboard paths.
preset_menu_choose :: proc(app: ^App, i: int) {
	entries := len(app.preset_names) + 1
	if i < 0 || i >= entries {
		return
	}
	if i == 0 {
		reset_settings_keep_images(app)
		preset_save_last(app)
		preset_set_current(app, "Default")
		app.status = "settings reset to defaults (images kept)"
		app.status_ok = true
	} else {
		preset_use(app, app.preset_names[i - 1])
	}
	app.preset_menu_open = false
}

// preset_menu_open_focus arms the keyboard highlight on the active preset
// (or Default) whenever the list opens.
preset_menu_open_focus :: proc(app: ^App) {
	app.preset_sel = 0
	if len(app.preset_current) > 0 {
		for n, i in app.preset_names {
			if n == app.preset_current {
				app.preset_sel = i + 1
			}
		}
	}
}

// preset_menu_draw renders the dropdown list last (on top of previews).
// Default restores factory settings; any other entry loads that preset.
// Arrows move the highlight, Enter picks it, Esc closes (handled in frame).
preset_menu_draw :: proc(ui: ^UI, app: ^App) {
	r := preset_menu_rect(app)
	draw_rect(r, col_panel)
	draw_rect_outline(r, col_border)
	entries := len(app.preset_names) + 1
	if rl.IsKeyPressed(rl.KeyboardKey.DOWN) {
		app.preset_sel = menu_step(app.preset_sel, 1, entries)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.UP) {
		app.preset_sel = menu_step(app.preset_sel, -1, entries)
	}
	if rl.IsKeyPressed(rl.KeyboardKey.ENTER) || rl.IsKeyPressed(rl.KeyboardKey.KP_ENTER) {
		preset_menu_choose(app, app.preset_sel)
		return
	}
	for i in 0 ..< entries {
		name := "Default" if i == 0 else app.preset_names[i-1]
		b := Rect{x = r.x, y = r.y + i * 26, w = r.w, h = 26}
		if point_in(ui.mouse_pos, b) {
			app.preset_sel = i
		}
		bg := col_field_bg
		fg := col_text_dim
		if app.preset_current == name {
			bg = col_accent
			fg = col_white
		}
		if button(ui, b, name, bg, fg) {
			preset_menu_choose(app, i)
			return
		}
		if i == app.preset_sel {
			// keyboard highlight: same amber ring as the focused fields
			draw_focus_ring(b)
		}
	}
}

// ---------------------------------------------------------------------------
// Window
// ---------------------------------------------------------------------------

run :: proc() {
	app := new_app()

	// Resizable: small screens (VM consoles, laptops) must be able to
	// shrink the window — the frame layout already adapts to the live
	// window size (panel scrolls, footer/previews anchor to the edges).
	rl.SetConfigFlags({.WINDOW_RESIZABLE})
	title := strings.clone_to_cstring(fmt.tprintf("heightmap2bls %s", hm.app_version()), context.temp_allocator)
	rl.InitWindow(WIN_W, WIN_H, title)
	// Headless/VM/CI without GL drivers: exit cleanly instead of
	// segfaulting on the dead window (smoke.sh relies on the exit code).
	if !rl.IsWindowReady() {
		return
	}
	// Open fitting the monitor: a fixed 1200x936 window overflows small
	// VM consoles and can't be reached. Margin leaves room for taskbars
	// and the title bar; the window is then centred so its decorations
	// start onscreen. Skipped entirely on big monitors (1080p+).
	mon := rl.GetCurrentMonitor()
	clamped := false
	if mw := int(rl.GetMonitorWidth(mon)) - 80; mw >= 640 && WIN_W > mw {
		rl.SetWindowSize(c.int(mw), rl.GetScreenHeight())
		clamped = true
	}
	if mh := int(rl.GetMonitorHeight(mon)) - 120; mh >= 480 && WIN_H > mh {
		rl.SetWindowSize(rl.GetScreenWidth(), c.int(mh))
		clamped = true
	}
	if clamped {
		mp := rl.GetMonitorPosition(mon)
		wx := int(mp.x) + max((int(rl.GetMonitorWidth(mon)) - int(rl.GetScreenWidth())) / 2, 0)
		wy := int(mp.y) + max((int(rl.GetMonitorHeight(mon)) - int(rl.GetScreenHeight())) / 2, 0)
		rl.SetWindowPosition(c.int(wx), c.int(wy))
	}
	// Esc is the editor's undock key (see frame): never let it kill the app.
	rl.SetExitKey(rl.KeyboardKey.KEY_NULL)
	rl.SetWindowMinSize(640, 480)
	rl.SetTargetFPS(60)
	// Opt-in update check: exactly one background request per launch, and
	// only after a real window exists (a failed headless start sends none).
	if app.update_mode == .Enabled {
		update_launch(&app)
	}
	// System monospace for all UI text (fc-match / Fonts lookup with
	// bundled-path fallbacks; helpers degrade to the default font).
	app.font, app.font_ok = load_mono_font()
	// Software icon (user-supplied resources/icon.png). The pixel buffer
	// must outlive SetWindowIcon, so it is freed after CloseWindow.
	icon_p := res_path(app.base_dir, "hm2bls", "resources", "icon.png", allocator = context.temp_allocator)
	icon_img, icon_ok := hm.load_image_rgba(icon_p, 0, 0)
	if icon_ok {
		rl.SetWindowIcon(rl.Image{
			data = raw_data(icon_img.rgba),
			width = c.int(icon_img.width),
			height = c.int(icon_img.height),
			mipmaps = 1,
			format = rl.PixelFormat.UNCOMPRESSED_R8G8B8A8,
		})
	}

	for !rl.WindowShouldClose() {
		free_all(context.temp_allocator)
		rl.BeginDrawing()
		rl.ClearBackground(col_bg)
		frame(&app)
		rl.EndDrawing()
	}

	// unload GPU resources BEFORE destroying the GL context
	// (and snapshot the session first so next launch restores it)
	preset_save_last(&app)
	app_free(&app)
	rl.CloseWindow()
	if icon_ok {
		delete(icon_img.rgba)
	}
}

app_free :: proc(app: ^App) {
	if app.font_ok {
		rl.UnloadFont(app.font)
		app.font_ok = false
	}
	if app.gen_busy {
		// Same contract as the preview/paint workers: abort, join, collect
		// (the run has no GL resources, so the order is flexible).
		if app.gen_job != nil {
			sync.atomic_store(&app.gen_job.cancel, true)
		}
		for !thread.is_done(app.gen_thread) {}
		gen_finish(app)
	}
	if app.pv_busy {
		// Join + commit while the GL context is alive; the unload below
		// then frees everything through the normal path (leak-free exit).
		// Request abort first so a heavy rebuild doesn't delay the exit.
		if app.pv_job != nil {
			sync.atomic_store(&app.pv_job.cancel, true)
		}
		for !thread.is_done(app.pv_thread) {}
		voxel_finish(app)
	}
	if app.bm_busy {
		// Same for a live paint: abort, join, then collect (commit or
		// discard) while GL is alive for the texture upload path.
		if app.bm_job != nil {
			sync.atomic_store(&app.bm_job.cancel, true)
		}
		for !thread.is_done(app.bm_thread) {}
		biome_finish(app)
	}
	update_free(app)
	if app.hm_tex.id != 0 {
		rl.UnloadTexture(app.hm_tex)
	}
	if app.cm_tex.id != 0 {
		rl.UnloadTexture(app.cm_tex)
	}
	if app.pv_has_model {
		rl.UnloadModel(app.pv_model)
		app.pv_has_model = false
	}
	if app.pv_has_raw {
		rl.UnloadModel(app.pv_model_raw)
		app.pv_has_raw = false
	}
	hm.colorset_grouped_destroy(&app.cs_pal)
	delete(app.cs_pal_key)
	hm.preview_free(&app.pv)
	curve_modal_abort(app)
	paint_clear(app)
	cave_free(app)
	history_destroy(app)
	delete(app.paint_undo)
	delete(app.paint_redo)
	delete(app.cm_undo)
	delete(app.cm_redo)
	delete(app.preset_name)
	delete(app.preset_current)
	for n in app.preset_names {
		delete(n)
	}
	delete(app.preset_names)
	for s in app.status_hist {
		if len(s) > 0 {
			delete(s)
		}
	}
	delete(app.ow_path)
	delete(app.gen_wrote_path)
	hm.addon_report_destroy(&app.addon)
	if len(app.addon_key) > 0 {
		delete(app.addon_key)
	}
	// P3 editor tool state: brush image + typed path.
	if app.img_brush_img.rgba != nil {
		delete(app.img_brush_img.rgba)
	}
	if app.img_brush_img.h16 != nil {
		delete(app.img_brush_img.h16)
	}
	app.img_brush_img = {}
	if len(app.img_brush_path) > 0 {
		delete(app.img_brush_path)
		app.img_brush_path = ""
	}
	// stamp library state + texture (gui/stamp_library.odin).
	stamp_app_free(app)
	// textures own their pixel data via LoadTextureFromImage, && the stb
	// image buffers are no longer needed once the textures are gone
}

// ---------------------------------------------------------------------------
// Image loading / previews
// ---------------------------------------------------------------------------

// load_texture loads path into a GPU texture, replacing any previous one.
// NOTE: the RGBA pixels are owned by the stb allocator (see utils), not by
// raylib — never pass that buffer to rl.UnloadImage; only the texture itself
// is raylib's to manage.
load_texture :: proc(app: ^App, slot: int, path: string) -> bool {
	// slot: 0 = heightmap, 1 = colormap
	img, ok := hm.load_image_rgba(path, 0, 0)
	if !ok {
		app.status = strings.concatenate({"cannot load: ", path}, context.allocator)
		app.status_ok = false
		return false
	}

	old_tex := rl.Texture2D{}
	if slot == 0 {
		old_tex = app.hm_tex
	} else {
		old_tex = app.cm_tex
	}
	if old_tex.id != 0 {
		rl.UnloadTexture(old_tex)
	}

	tex := rl.LoadTextureFromImage(
		rl.Image{
			data = raw_data(img.rgba),
			width = c.int(img.width),
			height = c.int(img.height),
			mipmaps = 1,
			format = rl.PixelFormat.UNCOMPRESSED_R8G8B8A8,
		},
	)

	if slot == 0 {
		app.hm_height_ref = 0
		app.hm_img = img
		app.hm_tex = tex
		app.hm_loaded = path
		app.cv_hm = hm.canvas_view_reset() // new grid: fit the view again
	} else {
		app.cm_img = img
		app.cm_tex = tex
		app.cm_loaded = path
		app.cv_cm = hm.canvas_view_reset()
	}
	return true
}

// A failed load still stamps loaded=path (draw_preview then shows
// "not loaded" instead of retrying + spamming stb errors every frame;
// changing the path retries naturally via the mismatch above).
refresh_previews :: proc(app: ^App) {
	if app.hm_path != app.hm_loaded {
		if app.curve_open {
			curve_modal_abort(app)
		}
		if app.hm_path == "" {
			// Image gone: drop edits too (undo of a stale grid must
			// never resurrect under a future load).
			paint_clear(app)
			app.hm_height_ref = 0
			if app.hm_img.rgba != nil || app.hm_img.h16 != nil {
				if app.hm_img.rgba != nil {
					delete(app.hm_img.rgba)
				}
				if app.hm_img.h16 != nil {
					delete(app.hm_img.h16)
				}
				app.hm_img = {}
			}
			if app.hm_tex.id != 0 {
				rl.UnloadTexture(app.hm_tex)
				app.hm_tex = {}
			}
			app.hm_loaded = ""
		} else {
			// New heightmap: edits belong to the old grid.
			paint_clear(app)
			if app.hm_img.rgba != nil || app.hm_img.h16 != nil {
				if app.hm_img.rgba != nil {
					delete(app.hm_img.rgba)
				}
				if app.hm_img.h16 != nil {
					delete(app.hm_img.h16)
				}
				app.hm_img = {}
			}
			if load_texture(app, 0, app.hm_path) {
				app.hm_loaded = app.hm_path
				history_seed_initial(app, fmt.tprintf("Load heightmap %s", filepath.base(app.hm_path)))
			} else {
				app.hm_loaded = app.hm_path
			}
		}
	}
	if app.cm_path != app.cm_loaded {
		if app.cm_path == "" {
			// Colormap gone: drop colour edits too (same rule as heights).
			biome_clear(app)
			if app.cm_img.rgba != nil {
				delete(app.cm_img.rgba)
				app.cm_img = {}
			}
			if app.cm_tex.id != 0 {
				rl.UnloadTexture(app.cm_tex)
				app.cm_tex = {}
			}
			app.cm_loaded = ""
		} else {
			// New colormap: colour edits belong to the old grid.
			biome_clear(app)
			if app.cm_img.rgba != nil {
				delete(app.cm_img.rgba)
				app.cm_img = {}
			}
			if load_texture(app, 1, app.cm_path) {
				app.cm_loaded = app.cm_path
				history_seed_initial(app, fmt.tprintf("Load colormap %s", filepath.base(app.cm_path)))
			} else {
				app.cm_loaded = app.cm_path
			}
		}
	}
	// Palette overlay follows the colorset (stamped even on failure so a
	// bad path doesn't re-parse + spam every frame; a new path retries).
	if app.cs_path != app.cs_pal_key {
		hm.colorset_grouped_destroy(&app.cs_pal)
		delete(app.cs_pal_key)
		if g, ok := hm.load_colorset_groups(app.cs_path); ok {
			app.cs_pal = g
		}
		app.cs_pal_key = strings.clone(app.cs_path)
		app.pal_used = 0
		app.pal_dom = {-1, -1, -1}
	}
}

// ---------------------------------------------------------------------------
// Frame
// ---------------------------------------------------------------------------

frame :: proc(app: ^App) {
	ui := new_ui()
	// focus lives in App: a fresh UI each frame would otherwise drop it
	ui.focus = app.ui_focus
	// publish the frame font for every draw/measure helper below
	ui_use_font(app.font, app.font_ok)
	steal_focus(&ui)
	tip_begin()

	screen_w := int(rl.GetScreenWidth())
	screen_h := int(rl.GetScreenHeight())

	refresh_previews(app)
	addon_refresh(app)
	gen_poll(app)
	update_poll(app)
	// Destructive buttons: a click anywhere else disarms the pending press.
	arm_update(&ui, &app.arm)

	// Generated-colourset preview/editor (gui/colorset_edit.odin): same modal
	// contract as Help below — this frame's mouse edges are captured for the
	// modal and swallowed for everything behind it; the modal's own widget
	// pass runs at the END of the frame (drawn on top) with those edges.
	// cs_edit_pass is "the modal was already up at the top of this frame":
	// the pass is skipped on the frame that opens the modal, so the click
	// that opened it can never read as an outside click and close it again.
	cs_edit_pass := app.cs_edit_open
	if cs_edit_pass {
		colorset_edit_capture(&ui)
	}
	ramp_pass := app.ramp_open
	if ramp_pass {
		ramp_edit_capture(&ui)
	}
	// Height curve editor modal (gui/height_curve.odin): same capture
	// contract, passed at the end of the frame on top of everything.
	curve_pass := app.curve_open
	if curve_pass {
		curve_modal_capture(&ui)
	}
	// Stamp library modal (gui/stamp_library.odin): same capture contract.
	stamp_pass := app.stamp_open
	if stamp_pass {
		stamp_modal_capture(&ui)
	}

	// First-boot update consent modal: same two-pass contract as Help and
	// the highest priority input owner (it only exists before any answer).
	if app.update_open {
		update_prompt_panel(&ui, app, true)
		ui.mouse_clicked = false
		ui.mouse_released = false
		ui.mouse_down = false
	}

	// Help panel (F1 or the footer button): its input pass runs before any
	// panel widget so the modal swallows this frame's mouse edges; the
	// visuals draw last, on top of everything (see the end of frame).
	if rl.IsKeyPressed(rl.KeyboardKey.F1) && !app.cs_edit_open && !app.ramp_open && !app.curve_open && !app.stamp_open && !app.update_open {
		app.help_open = !app.help_open
	}
	if app.help_open {
		help_panel(&ui, app, true)
		ui.mouse_clicked = false
		ui.mouse_released = false
		ui.mouse_down = false
	}
	// The modal owns the keyboard too: widgets keep drawing, keys don't land.
	modal_now := app.help_open || app.cs_edit_open || app.ramp_open || app.curve_open || app.stamp_open || app.update_open
	ui.modal = modal_now

	// Popup menus (preset dropdown, Make theme grid) own the mouse while
	// open: capture the frame's edges, swallow them for every panel behind,
	// and hand inside presses to the menu's draw pass at the end. An outside
	// press closes the menu and latches so its release is swallowed too
	// (widgets activate on release — without the latch a click outside
	// activated the control behind the menu).
	preset_was_open := app.preset_menu_open
	biome_was_open := app.biome_menu_open
	menu_was_open := preset_was_open || biome_was_open
	_popup_capture = {}
	if !modal_now && menu_was_open {
		mr := preset_menu_rect(app) if preset_was_open else biome_menu_rect(app)
		decision := popup_capture_frame(&ui, true, mr)
		if decision == .Close_Outside {
			app.preset_menu_open = false
			app.biome_menu_open = false
		}
	} else if !modal_now && _popup_eat_release {
		// Menu already closed on the press frame: eat the matching release.
		_ = popup_capture_frame(&ui, false, Rect{})
	}
	// Background tooltips are suppressed while a modal or menu owns input.
	ui.tip_blocked = modal_now || menu_was_open ||
		app.preset_menu_open || app.biome_menu_open

	// Esc closes the topmost thing: update consent, Help, the colourset /
	// ramp / curve editors, a focused text/number box, dropdown, else editor.
	// defocuses), a dropdown, else the paint editor.
	if rl.IsKeyPressed(rl.KeyboardKey.ESCAPE) {
		if app.update_open {
			// The modal's input pass already turned this into "No thanks";
			// never fall through to closing the paint editor as well.
		} else if app.help_open {
			app.help_open = false
		} else if app.cs_edit_open {
			// A focused box eats the first Esc (restores its value);
			// with nothing focused the modal closes.
			if app.ui_focus == 0 {
				cs_edit_close(app, &ui)
			}
		} else if app.ramp_open {
			if app.ui_focus == 0 {
				ramp_edit_close(app, &ui)
			}
		} else if app.curve_open {
			if app.ui_focus == 0 {
				curve_modal_cancel(app)
				ui.focus = 0
				app.ui_focus = 0
				num_cancel_session()
			}
		} else if app.stamp_open {
			if app.ui_focus == 0 {
				stamp_modal_close(app, &ui)
			}
		} else if app.ui_focus != 0 {
			// consumed by the focused box
		} else if app.preset_menu_open {
			app.preset_menu_open = false
		} else if app.biome_menu_open {
			app.biome_menu_open = false
		} else if app.paint_open {
			paint_set_open(app, false)
		}
	}
	// Global shortcuts (listed on the Generate button + Heightmap row):
	// Ctrl+G generates, Ctrl+O picks the heightmap. Control combos never
	// reach text boxes (GetCharPressed yields nothing for them). The Help
	// modal owns the keyboard while it is up.
	ctrl_key := rl.IsKeyDown(rl.KeyboardKey.LEFT_CONTROL) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_CONTROL)
	if ctrl_key && !app.help_open && !app.cs_edit_open && !app.ramp_open && !app.curve_open && !app.stamp_open && !app.update_open {
		if rl.IsKeyPressed(rl.KeyboardKey.G) {
			generate_bls(app)
		} else if rl.IsKeyPressed(rl.KeyboardKey.O) {
			if sel, ok := browse_file("Select heightmap", app.hm_path, false); ok {
				delete(app.hm_path)
				app.hm_path = sel
				app.hm_cursor = len(sel)
			}
		}
	}
	// Ctrl+Z / Ctrl+Y (and Ctrl+Shift+Z) undo/redo paint strokes while
	// the editor is open. Text boxes never see these (GetCharPressed
	// yields nothing for control combos).
	if app.paint_open && !app.help_open && !app.cs_edit_open && !app.ramp_open && !app.curve_open && !app.stamp_open && !app.update_open && (rl.IsKeyDown(rl.KeyboardKey.LEFT_CONTROL) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_CONTROL)) {
		// Undo targets the active tab's layer (Height/Make/Flora/History =
		// heights; Colour = file stack or biome backup by source; Caves =
		// cave ops), except that an immediate jump undo/redo owns the first
		// press on any tab.
		undo_op := cave_undo_op if app.paint_target == .Caves else paint_undo_op if app.paint_target != .Colour else bm_undo_op if app.colour_source == .Biome else biome_undo_op
		redo_op := cave_redo_op if app.paint_target == .Caves else paint_redo_op if app.paint_target != .Colour else biome_redo_op
		if rl.IsKeyPressed(rl.KeyboardKey.Z) {
			shift := rl.IsKeyDown(rl.KeyboardKey.LEFT_SHIFT) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_SHIFT)
			if app.bm_busy && app.paint_target == .Colour && app.colour_source == .Biome && !shift && len(app.history.jump_undo) == 0 {
				app.status = "biome paint running (Cancel first)"
				app.status_ok = false
			} else if shift {
				if len(app.history.jump_redo) > 0 {
					if !history_jump_redo(app) {
						app.status = "nothing to redo"
						app.status_ok = false
					}
				} else if !redo_op(app) {
					app.status = "nothing to redo"
					app.status_ok = false
				}
			} else {
				if len(app.history.jump_undo) > 0 {
					history_jump_undo(app)
				} else if !undo_op(app) {
					app.status = "nothing to undo"
					app.status_ok = false
				}
			}
		} else if rl.IsKeyPressed(rl.KeyboardKey.Y) {
			if len(app.history.jump_redo) > 0 {
				if !history_jump_redo(app) {
					app.status = "nothing to redo"
					app.status_ok = false
				}
			} else if !redo_op(app) {
				app.status = "nothing to redo"
				app.status_ok = false
			}
		}
	}

	panel_w := 380
	panel := Rect{x = 0, y = 0, w = panel_w, h = screen_h}
	draw_rect(panel, col_panel)
	rl.DrawRectangle(c.int(panel_w), 0, 1, c.int(screen_h), col_border)

	// title (fixed; everything below scrolls)
	draw_label("heightmap2bls", panel.x + 16, 16, col_white)
	draw_label("heightmap + colour map -> blockland .bls", panel.x + 16, 34, col_text_dim)

	// --- scrollable settings ---------------------------------------------
	// Static footer (Generate + timer + status) owns the bottom 100px;
	// the settings above scroll under a scissor clip. Widgets outside
	// the clip still draw (clipped) but ignore the mouse (ui_live).
	static_h := 100
	fy := screen_h - static_h
	view := Rect{x = 0, y = 56, w = panel_w, h = fy - 56}
	max_scroll := max(f32(0), app.panel_content_h - f32(view.h))
	if w := rl.GetMouseWheelMove(); w != 0 && point_in(ui.mouse_pos, view) {
		app.panel_scroll = clamp(app.panel_scroll - w * 36, 0, max_scroll)
	}
	app.panel_scroll = clamp(app.panel_scroll, 0, max_scroll)
	rl.BeginScissorMode(c.int(view.x), c.int(view.y), c.int(view.w), c.int(view.h))
	ui.clip_on = true
	ui.clip = view

	// --- file rows (pitch 46: 24px box + 18px label + breathing room) ------
	row := Rect{x = panel.x + 16, w = panel.w - 32, h = 24}
	row.y = 72 - int(app.panel_scroll)
	file_row(&ui, app, "Heightmap (Ctrl+O)", &app.hm_path, &app.hm_cursor, ID_HM_PATH, row, false, "Select heightmap", false, .Colorset,
		box_tip = "Heightmap image (greyscale); R channel = height. Type a path or browse (Ctrl+O).",
		browse_tip = "Browse for a heightmap image (Ctrl+O).")
	row.y += ROW_LABEL_BOX
	file_row(&ui, app, "Colormap", &app.cm_path, &app.cm_cursor, ID_CM_PATH, row, false, "Select colourmap", false, .Colorset,
		box_tip = "Terrain colour image (RGB). Used when Colour source (Generate) is File.",
		browse_tip = "Browse for a colourmap image.")
	row.y += ROW_LABEL_BOX
	// Generate colour source: File keeps using the colour grid above (or the
	// editor's Biome layer when that canvas is selected); the two auto modes
	// paint the colours from the heightmap inside Generate, so no colormap
	// file is needed. Persisted as Settings.colour_source.
	draw_label("Colour source (Generate)", row.x, row.y - 18, col_text_dim)
	cs_names := [3]string{"File", "Auto-biome", "Auto-material"}
	cs_tips := [3]string{
		"Use the loaded/painted colour grid (colormap, or the editor's Biome layer when selected).",
		"Synthesise colours from heights using the selected theme palette; no colormap file needed.",
		"Synthesise colours from heights using theme-free material rules; no colormap file needed.",
	}
	cs_btn_w := (row.w - 8) / 3
	for i in 0 ..< 3 {
		b := Rect{x = row.x + i * (cs_btn_w + 4), y = row.y, w = cs_btn_w, h = 24}
		bg := col_field_bg
		fg := col_text_dim
		if int(app.gen_colour) == i {
			bg = col_accent
			fg = col_white
		}
		if button(&ui, b, cs_names[i], bg, fg, tip = cs_tips[i]) {
			app.gen_colour = hm.Colour_Source(i)
		}
	}
	if app.gen_colour == .File {
		row.y += ROW_LABEL_BOX
	} else {
		// Caption: which theme the auto-biome painter reads (the editor's
		// Colour tab selects it), or that material mode is theme-free.
		row.y += 30
		caption := "from heights - material rules"
		if app.gen_colour == .Auto_Biome {
			caption = fmt.tprintf(
				"from heights - theme %s",
				hm.BIOME_TABLE[clamp(app.biome_idx, 0, hm.BIOME_COUNT - 1)].name,
			)
		}
		draw_label_fit(caption, row.x, row.y, row.w, col_text_dim)
		row.y += 16 + 6 + 18
	}
	file_row(&ui, app, "Colorset", &app.cs_path, &app.cs_cursor, ID_CS_PATH, row, false, "Select colourset or save (.bls)", true, .Colorset,
		box_tip = "Blockland colourset palette (up to 64 colours), or a .bls to read its embedded palette.",
		browse_tip = "Browse for a colourset .txt or .bls file.",
		root_tip = "Pick the Blockland folder to fill config/server/colorSet.txt.")
	row.y += ROW_LABEL_BOX
	file_row(&ui, app, "Output", &app.out_path, &app.out_cursor, ID_OUT_PATH, row, true, "Select output .bls", true, .Saves,
		box_tip = "Output .bls save path written by Generate (Ctrl+G).",
		browse_tip = "Browse for the output .bls save path.",
		root_tip = "Pick the Blockland folder to fill saves/map.bls.")
	// First-run / recovery hint: a fresh install with a moved binary or a
	// relocated Blockland folder gets a "where to point" line instead of
	// only red status text after a failed Generate.
	if hint := first_run_hint(app, context.temp_allocator); len(hint) > 0 {
		row.y += ROW_INFO
		draw_label_fit(hint, row.x, row.y - 4, row.w, col_warn)
	}
	// --- parameters ----------------------------------------------------------
	// Width/Length = brick counts on the horizontal plane (0 = native image
	// size). Applies uniformly: 250x250 at 64x cubes is 250x250 huge bricks.
	row.y += ROW_TO_LABEL
	is_modter := hm.preset_is_modter(app.preset)
	is_full := app.preset == hm.Brick_Preset.ModTerFull
	// Width/Length/Max height take ANY typed value (0 = Auto): the slider
	// track is only a display range, and the pipeline guards (MAX_PIXELS,
	// MAX_BRICKS) name the fix when a value is genuinely too big. Step below
	// stays clamped to its track.
	slider_num_row(&ui, "Width (blocks, Auto = native)", &app.target_w, &last_manual_w, ID_W, row, SLIDER_W_MIN, SLIDER_W_MAX, true, false,
		tip = "Bricks across the ground plane (width). 0/Auto keeps the heightmap's native width.",
		auto_tip = "Auto: keep the heightmap's native width.")
	row.y += ROW_LABEL_BOX
	slider_num_row(&ui, "Length (blocks, Auto = native)", &app.target_l, &last_manual_l, ID_L, row, SLIDER_L_MIN, SLIDER_L_MAX, true, false,
		tip = "Bricks across the ground plane (length). 0/Auto keeps the heightmap's native height.",
		auto_tip = "Auto: keep the heightmap's native length.")
	row.y += ROW_LABEL_BOX
	slider_num_row(&ui, "Max height (plates, Auto = no rescale)", &app.max_z, &last_manual_z, ID_Z, row, SLIDER_Z_MIN, SLIDER_Z_MAX, true, false,
		tip = "Rescale heights to span this many plates. 0/Auto = no rescale.",
		auto_tip = "Auto: keep the original height range (no rescale).")
	row.y += ROW_LABEL_BOX
	water_level_row(&ui, app, ID_WATER_MAIN, row)
	row.y += ROW_LABEL_BOX
	if is_modter {
		if is_full {
			g := hm.modter_gran_valid(app.modter_gran)
			draw_label(
				fmt.tprintf(
					"Step %d plates | gran %dx = %d px/cell",
					hm.MODTER_QUANTUM,
					g,
					hm.modter_gran_scale(g),
				),
				row.x,
				row.y,
				col_text_dim,
			)
		} else {
			sz0 := hm.modter_valid_size(app.modter_size)
			draw_label(fmt.tprintf("Step fixed: %d plates (%dx cube)", hm.modter_step(sz0), sz0), row.x, row.y, col_text_dim)
		}
		row.y += ROW_INFO_LABEL
	} else {
		step_manual := 0 // Step has no Auto state; slider min is 1
		slider_num_row(&ui, "Step (plates)", &app.step, &step_manual, ID_STEP, row, SLIDER_STEP_MIN, SLIDER_STEP_MAX, false,
			tip = "Round heights to multiples of N plates (1 = plate precision, 3 = brick-aligned).")
		row.y += ROW_LABEL_BOX
	}
	row.y += ROW_LABEL_BOX
	num_row(&ui, "Owner BL_ID", &app.bl_id, ID_BLID, row,
		tip = "Blockland BL_ID stamped into +-OWNER lines when Ownership is on.")

	// --- toggles -------------------------------------------------------------
	row.y += ROW_BOX_NEXT
	if is_modter {
		// Full shows Granularity (the base cell = minimum brick footprint);
		// Layered keeps its cube size. Both are 4/8/16/32/64 studs.
		draw_label("Granularity (base cell)" if is_full else "Cell size", row.x, row.y, col_text_dim)
		row.y += 16
		size_row := Rect{x = row.x, y = row.y, w = row.w, h = 24}
		size_btn_w := (size_row.w - 16) / 5
		sizes := hm.ModTer_Sizes
		size_tips := [5]string{
			"4 studs: finest ModTer cell (4x4 cube / Full base cell).",
			"8 studs: ModTer cell size.",
			"16 studs: ModTer cell size.",
			"32 studs: ModTer cell size.",
			"64 studs: coarsest ModTer cell size.",
		}
		for i in 0 ..< 5 {
			v := sizes[i]
			b := Rect{x = size_row.x + i * (size_btn_w + 4), y = size_row.y, w = size_btn_w, h = size_row.h}
			bg := col_field_bg
			fg := col_text_dim
			selected := (app.modter_gran == v) if is_full else (app.modter_size == v)
			if selected {
				bg = col_accent
				fg = col_white
			}
			if button(&ui, b, fmt.tprintf("%dx", v), bg, fg, tip = size_tips[i]) {
				if is_full {
					app.modter_gran = v
				} else {
					app.modter_size = v
				}
			}
		}
		row.y += ROW_RADIO
		// Full's smoothing: 3x3 box-average passes over the cell surface
		// before quantization (0 = off). Only Full has a cell surface grid to
		// smooth, so Layered keeps its wedge toggle instead.
		if is_full {
			// slider_num_row draws its label 18px above the row, so clear
			// the granularity buttons first (they end at row.y - 6).
			row.y += 18
			smooth_manual := 0 // no Auto state: 0 means "no smoothing"
			slider_num_row(
				&ui,
				"Smooth (passes)",
				&app.modter_smooth,
				&smooth_manual,
				ID_SMOOTH,
				row,
				0,
				hm.MODTER_SMOOTH_MAX,
				false,
				tip = "Box-average passes over the ModTer Full cell surface before quantisation (0 = off).",
			)
			row.y += 24 + 6
		} else {
			checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Wedges (smooth layer corners)", &app.modter_wedges,
				tip = "Add wedge caps on convex ModTer Layered layer corners.")
			row.y += ROW_CHECK
		}
		checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Gap fill (fill steep vertical gaps)", &app.gapfill,
			tip = "Stack extra towers under steep drops so cliff walls stay solid.")
		row.y += ROW_CHECK
		// Print texture on every ModTer brick (default blank). Free text
		// so future per-biome prints need no new plumbing.
		draw_label("Print (blank = Letters/-space)", row.x, row.y, col_text_dim)
		row.y += 18
		print_box := Rect{x = row.x, y = row.y, w = row.w, h = 24}
		_ = text_box(&ui, ID_PRINT, print_box, &app.print_name, &app.print_cursor,
			tip = "Print texture name on every ModTer brick; blank/Letters/-space = no print.")
		tip_rect(&ui, Rect{x = row.x, y = row.y - 18, w = row.w, h = 18}, "Print texture name on every ModTer brick; blank/Letters/-space = no print.")
		row.y += ROW_BOX_NEXT
	} else {
		checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Ground (min height on the floor)", &app.ground,
			tip = "Subtract the minimum height so the lowest column sits at plate 0.")
		row.y += ROW_CHECK
		checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Gap fill (fill steep vertical gaps)", &app.gapfill,
			tip = "Stack extra towers under steep drops so cliff walls stay solid.")
		row.y += ROW_CHECK
		checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Optimise (merge uniform areas)", &app.optimize,
			tip = "Merge uniform areas into the larger brick (matches the brick footprint).")
		row.y += ROW_CHECK
		checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "LOD (adaptive large bricks)", &app.lod,
			tip = "Adaptive multi-size bricks: large bricks on uniform ground, small ones on detail.")
	}
	row.y += ROW_CHECK
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Ownership (+-OWNER per brick)", &app.write_owner,
		tip = "Write a +-OWNER <BL_ID> extra line after each brick (off = public bricks).")
	row.y += ROW_CHECK
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Perceptual colour (CIELAB nearest)", &app.perceptual_colour,
		tip = "Match pixel colours to the colourset in CIELAB instead of plain RGBA distance.")
	row.y += ROW_CHECK
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Dither (blue-noise threshold)", &app.colour_dither,
		tip = "Blue-noise threshold dither between the two nearest palette slots to soften colour banding.")
	row.y += ROW_CHECK
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Signs (print signposts at peaks)", &app.signs,
		tip = "Place brick-built print-text signposts on terrain peaks/landmarks.")
	row.y += ROW_CHECK
	if app.signs {
		draw_label("Sign print (e.g. Letters/A)", row.x, row.y, col_text_dim)
		tip_rect(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 16},
			"Print texture used for generated signposts (e.g. Letters/A).")
		row.y += 18
		sign_box := Rect{x = row.x, y = row.y, w = row.w, h = 24}
		_ = text_box(&ui, ID_SIGN_PRINT, sign_box, &app.sign_print, &app.sign_cursor,
			tip = "Print texture used for generated signposts (e.g. Letters/A).")
		row.y += ROW_BOX_NEXT
		row.y += 18
		num_row(&ui, "Sign count (landmarks)", &app.sign_count, ID_SIGN_COUNT, row,
			tip = "Maximum number of signpost landmarks to place at peaks.")
		if app.sign_count < 1 {
			app.sign_count = 1
		}
		if app.sign_count > hm.SIGN_COUNT_MAX {
			app.sign_count = hm.SIGN_COUNT_MAX
		}
		row.y += ROW_BOX_NEXT
	}
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Report card (JSON next to save)", &app.report_json,
		tip = "Write a JSON generation report card next to the save (settings, stats, timings).")
	row.y += ROW_CHECK
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Report card (HTML)", &app.report_html,
		tip = "Write a viewable HTML generation report card next to the save.")
	row.y += ROW_CHECK
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Auto thumbnail (.png next to save)", &app.thumbnail,
		tip = "Write a deterministic PNG thumbnail of the generated map next to the save.")
	row.y += ROW_CHECK
	if app.report_json || app.report_html {
		draw_label("Report path (blank = next to save)", row.x, row.y, col_text_dim)
		tip_rect(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 16},
			"Base path for report card files; blank derives it next to the save.")
		row.y += 18
		rep_box := Rect{x = row.x, y = row.y, w = row.w, h = 24}
		_ = text_box(&ui, ID_REPORT_PATH, rep_box, &app.report_path, &app.report_cursor,
			tip = "Base path for report card files; blank derives it next to the save.")
		row.y += ROW_BOX_NEXT
	}
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Playability (carve stair route + cliff report)", &app.playable,
		tip = "Playability pass: carve a walkable stair/ramp route to peaks and report cliffs.")
	row.y += ROW_CHECK
	if app.playable {
		row.y += 18
		num_row(&ui, "Player step limit (plates/stud, 3 = brick)", &app.play_step, ID_PLAY_STEP, row,
			tip = "Maximum climb per stud the player can walk (plates/stud; 3 = one standard brick).")
		app.play_step = clamp(app.play_step, hm.PLAY_STEP_MIN, hm.PLAY_STEP_MAX)
		row.y += ROW_BOX_NEXT
	}
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Rivers (channels + bank reeds)", &app.rivers,
		tip = "Flow-accumulation river networks: carve downhill channels, colour beds/banks and seed reeds.")
	row.y += ROW_LABEL_BOX
	river_strength_manual := 0
	slider_num_row(&ui, "River strength (plates)", &app.river_strength, &river_strength_manual, ID_RIVER_STRENGTH, row, hm.HYDRO_RIVER_STRENGTH_MIN, hm.HYDRO_RIVER_STRENGTH_MAX, false,
		tip = "Plates carved at the river channel centre (1..60).")
	row.y += ROW_LABEL_BOX
	river_width_manual := 0
	slider_num_row(&ui, "River width (cells)", &app.river_width, &river_width_manual, ID_RIVER_WIDTH, row, hm.HYDRO_RIVER_WIDTH_MIN, hm.HYDRO_RIVER_WIDTH_MAX, false,
		tip = "Nominal river channel width in grid cells (1..9).")
	row.y += ROW_CHECK
	checkbox(&ui, Rect{x = row.x, y = row.y, w = row.w, h = 20}, "Lakes (flood basins to water level)", &app.lakes,
		tip = "Flatten basins below the water plane to water-coloured bricks (dry land unchanged).")
	row.y += ROW_LABEL_BOX
	lake_pct_manual := 0
	slider_num_row(&ui, "Lake level percentile (auto)", &app.lake_level_pct, &lake_pct_manual, ID_LAKE_PCT, row, 0, 100, false,
		tip = "Auto lake plane percentile when Water level is Auto and Lake level is -1.")
	row.y += ROW_LABEL_BOX
	num_row(&ui, "Lake level plates (-1 = auto)", &app.lake_level, ID_LAKE_LEVEL, row,
		tip = "Explicit lake water plane in plates; -1 = auto (shared Water level, else percentile).")
	if app.lake_level < -1 {
		app.lake_level = -1
	}
	row.y += ROW_BOX_NEXT

	// --- brick preset: labelled rows get real bands (16px labels need
	// 4px clear each side; the old in-gap labels overlapped the buttons) ---
	row.y += 24 // clear the owner checkbox above by 4
	if !is_full {
		// Brick-budget autopilot target (0 = off): lowers the effective
		// resolution (and reports it) so the save lands at or under N bricks.
		row.y += 18
		num_row(&ui, "Brick budget (0 = off)", &app.budget, ID_BUDGET, row,
			tip = "Target brick count for the budget autopilot. 0 = off; lowers effective resolution to fit.")
		if app.budget < 0 {
			app.budget = 0
		}
		row.y += ROW_BOX_NEXT
	}
	draw_label("Default", row.x, row.y, col_text_dim)
	preset_btn_w := (row.w - 8) / 3
	draw_label("4n8", row.x + preset_btn_w + 4 + preset_btn_w - 15, row.y, col_text_dim)
	row.y += 20 // 4px under the labels
	preset_row := Rect{x = row.x, y = row.y, w = row.w, h = 24}
	preset_names := [3]string{"Default", "Mini", "MiniTall"}
	preset_tips := [3]string{
		"Default preset: 1x1x5 terrain bricks merged with 2x2x5 bricks (no add-on needed).",
		"Mini preset: 4x4 / 8x8 5-brick terrain (needs the Brick_4n8brickH add-on).",
		"MiniTall preset: 4x4 / 8x8 30-brick terrain (needs the Brick_4n8brickT add-on).",
	}
	for i in 0 ..< 3 {
		b := Rect{x = preset_row.x + i * (preset_btn_w + 4), y = preset_row.y, w = preset_btn_w, h = preset_row.h}
		bg := col_field_bg
		fg := col_text_dim
		if app.preset == hm.Brick_Preset(i) {
			bg = col_accent
			fg = col_white
		}
		if button(&ui, b, preset_names[i], bg, fg, tip = preset_tips[i]) {
			app.preset = hm.Brick_Preset(i)
		}
	}
	row.y += 24 + 4 // preset boxes, then 4px clear
	draw_label("ModTer (Layered: stepped, Full: smooth)", row.x, row.y, col_text_dim)
	row.y += 20 // 4px under the label
	modter_row := Rect{x = row.x, y = row.y, w = row.w, h = 24}
	modter_btn_w := (modter_row.w - 4) / 2
	modter_names := [2]string{"Layered", "Full"}
	modter_tips := [2]string{
		"ModTer Layered: stepped per-cell cubes at a fixed plate step (needs the ModTer add-on).",
		"ModTer Full: smooth 10-plate tiled surface with auto-merged bricks and pieces (needs the ModTer add-on).",
	}
	for i in 0 ..< 2 {
		b := Rect{x = modter_row.x + i * (modter_btn_w + 4), y = modter_row.y, w = modter_btn_w, h = modter_row.h}
		bg := col_field_bg
		fg := col_text_dim
		if app.preset == hm.Brick_Preset(i + 3) {
			bg = col_accent
			fg = col_white
		}
		if button(&ui, b, modter_names[i], bg, fg, tip = modter_tips[i]) {
			app.preset = hm.Brick_Preset(i + 3)
		}
	}
	row.y += ROW_RADIO
	// Add-on dependency warning sits right under the preset buttons, where
	// the pack is chosen; pressing Generate still proceeds (warning only).
	if w := hm.addon_warning(&app.addon, context.temp_allocator); len(w) > 0 {
		row.y += 6
		draw_label_fit(w, row.x, row.y, row.w, col_warn)
		row.y += 16 + 6
	}
	// Scroll content ends here (modTer radios): record the unscrolled
	// height for next frame's clamp, end the clip, draw the scrollbar.
	app.panel_content_h = f32(row.y + int(app.panel_scroll) - 72)
	ui.clip_on = false
	rl.EndScissorMode()
	if app.panel_content_h > f32(view.h) {
		track := Rect{x = panel_w - 10, y = view.y + 4, w = 6, h = view.h - 8}
		draw_rect(track, col_field_bg)
		max_s := max(f32(1), app.panel_content_h - f32(view.h))
		thumb_h := max(24, track.h * view.h / int(app.panel_content_h))
		thumb_y := track.y + int(app.panel_scroll / max_s * f32(track.h - thumb_h))
		thumb := Rect{x = track.x, y = thumb_y, w = track.w, h = thumb_h}
		if ui.mouse_clicked && point_in(ui.mouse_pos, thumb) {
			app.panel_drag = true
			app.panel_grab = ui.mouse_pos.y - f32(thumb_y)
		}
		if !ui.mouse_down {
			app.panel_drag = false
		}
		if app.panel_drag {
			app.panel_scroll = clamp((ui.mouse_pos.y - app.panel_grab - f32(track.y)) / f32(max(1, track.h - thumb_h)) * max_s, 0, max_s)
		}
		draw_rect(thumb, col_accent if app.panel_drag else col_border)
		tip_rect(&ui, track, "Scroll the settings panel (drag the thumb or use the mouse wheel).")
	} else {
		app.panel_drag = false
	}

	// --- static footer: Generate + timer + status (never scrolls) --------
	rl.DrawRectangle(c.int(panel.x), c.int(fy), c.int(panel_w), 1, col_border)
	frow := Rect{x = panel.x + 16, w = panel.w - 32, h = 28}
	frow.y = fy + 8
	// Contextual colour: green while preflight passes, inert grey while it
	// fails (the state reads at a glance), red Cancel while a run is live.
	help_btn := Rect{x = frow.x + frow.w - 62, y = frow.y, w = 62, h = 28}
	gen_btn := Rect{x = frow.x, y = frow.y, w = frow.w - 68, h = 28}
	if app.gen_busy {
		if button(&ui, gen_btn, "Cancel generation", col_danger, col_white, col_danger_hover,
			tip = "Cancel the running generation at the next checkpoint; the previous .bls stays intact.") {
			gen_cancel(app)
		}
	} else {
		ready := can_generate(app)
		gen_bg := col_go if ready else col_disabled
		gen_hover := col_go_hover if ready else col_disabled
		gen_fg := col_white if ready else col_text_dim
		if button(&ui, gen_btn, "Generate .bls (Ctrl+G)", gen_bg, gen_fg, gen_hover,
			tip = "Generate the .bls save from the current inputs (Ctrl+G). Green = ready; grey = press to see the preflight reason.") {
			generate_bls(app)
		}
	}
	if button(&ui, help_btn, "Help", col_accent if app.help_open else col_field_bg,
		col_white if app.help_open else col_text,
		tip = "Open the in-app Help panel with shortcuts and troubleshooting (F1).") {
		app.help_open = !app.help_open
	}

	// timer (own field) + stage split, measured to fit the panel: verbose
	// when it fits, compact L/M/E/W milliseconds otherwise. Breakdown only
	// shows for successful runs (a failed run's partial timings mislead).
	frow.y += 28 + 8
	frow.h = 20
	if app.gen_secs >= 0 {
		if app.gen_ok {
			ms := [4]int{
				int(app.gen_times.load * 1000),
				int(app.gen_times.mapping * 1000),
				int(app.gen_times.emit * 1000),
				int(app.gen_times.write * 1000),
			}
			full := fmt.tprintf("Generate time: %.2f s (load %d · map %d · emit %d · write %d ms)",
				app.gen_secs, ms[0], ms[1], ms[2], ms[3])
			c_full := strings.clone_to_cstring(full, context.temp_allocator)
			if fmeasure(c_full) <= frow.w {
				draw_label(full, frow.x, frow.y, col_text_dim)
			} else {
				draw_label(fmt.tprintf("Gen %.2fs L%d M%d E%d W%dms",
					app.gen_secs, ms[0], ms[1], ms[2], ms[3]), frow.x, frow.y, col_text_dim)
			}
		} else {
			draw_label(fmt.tprintf("Generate time: %.2f s (failed)", app.gen_secs), frow.x, frow.y, col_text_dim)
		}
	} else {
		draw_label("Generate time: --", frow.x, frow.y, col_text_dim)
	}
	frow.y += ROW_INFO
	// Status is the attention line: orange, and truncated to the panel
	// (long paths would otherwise overrun into the preview area). While a
	// generation runs the line shows live elapsed time; Cancel is on the
	// Generate button above.
	st := app.status
	if app.gen_busy {
		st = fmt.tprintf("generating... %.1f s (Cancel to abort)", time.duration_seconds(time.since(app.gen_started)))
	}
	if len(st) > 52 {
		st = strings.concatenate({st[:49], "..."}, context.temp_allocator)
	}
	draw_label_fit(st, frow.x, frow.y, frow.w, col_ok if app.status_ok else col_warn)

	// --- preview area: slim paint bar, 2D pair, live 3D voxel pane below --
	// (the paint editor itself docks to the window's right when open) ----
	pad := 12
	ed_w := 0
	if app.paint_open {
		ed_w = EDITOR_W
	}
	preview := Rect{x = panel_w + pad, y = pad, w = screen_w - panel_w - 2 * pad - ed_w, h = screen_h - 2 * pad}
	if preview.w < 200 {
		preview.w = 0
	}
	if preview.w > 0 {
		// slim entry bar for the editor (full tools live in the dock) +
		// preset strip (wraps to a second row when the editor is docked)
		paint_bar_h := 30
		hdr_h := paint_bar_h
		plabel := "Editor" if !app.paint_open else "Editor: ON"
		pbg := col_field_bg if !app.paint_open else col_accent
		pfg := col_text_dim if !app.paint_open else col_white
		if button(&ui, Rect{x = preview.x, y = preview.y, w = 120, h = paint_bar_h}, plabel, pbg, pfg,
			tip = "Open or close the paint editor column (Esc also undocks the editor when nothing else is open).") {
			paint_set_open(app, !app.paint_open)
		}
		if app.edited || app.cm_edited {
			draw_label("*edited", preview.x + 128, preview.y + 7, col_warn)
		}
		bx := preview.x + 210
		by := preview.y
		if preview.w < 680 {
			hdr_h = paint_bar_h + 30
			by = preview.y + 30
			bx = preview.x
		}
		draw_label("Preset", bx, by + 7, col_text_dim)
		bx += 52
		cur := app.preset_current if len(app.preset_current) > 0 else "Presets..."
		if len(cur) > 20 {
			cur = strings.concatenate({cur[:17], "..."}, context.temp_allocator)
		}
		app.preset_btn_rect = Rect{x = bx, y = by + 3, w = 140, h = 24}
		if button(&ui, app.preset_btn_rect, cur,
			col_accent if app.preset_menu_open else col_field_bg,
			col_white if app.preset_menu_open else col_text) {
			app.preset_menu_open = !app.preset_menu_open
			if app.preset_menu_open {
				app.biome_menu_open = false
				preset_menu_open_focus(app)
			}
		}
		tip_rect(&ui, app.preset_btn_rect, "Open the saved-presets list (Default restores factory settings). Arrow keys navigate, Enter picks, Esc closes.")
		bx += 144
		_ = text_box(&ui, ID_PRESET, Rect{x = bx, y = by + 3, w = 110, h = 24}, &app.preset_name, &app.preset_cursor,
			tip = "Name for saving a preset (letters, digits, spaces, - and _).")
		bx += 114
		if button(&ui, Rect{x = bx, y = by + 3, w = 56, h = 24}, "Save", col_field_bg, col_text,
			tip = "Save the current settings as a named preset.") {
			name := strings.trim_space(app.preset_name)
			if !hm.preset_name_ok(name) {
				app.status = "bad preset name (a-z 0-9 - _ space)"
				app.status_ok = false
			} else if hm.settings_save(name, app_to_settings(app)) {
				preset_refresh_list(app)
				preset_set_current(app, name)
				app.status = strings.clone(strings.concatenate({"preset saved: ", name}, context.temp_allocator))
				app.status_ok = true
			} else {
				app.status = "preset save failed"
				app.status_ok = false
			}
		}
		bx += 60
		if arm_button(&ui, &app.arm, ID_ARM_PRESET_DEL, Rect{x = bx, y = by + 3, w = 44, h = 24}, "Del", "Del?",
			tip = "Delete the named preset from disk (press twice to confirm).") {
			name := strings.trim_space(app.preset_name)
			if hm.settings_delete(name) {
				preset_refresh_list(app)
				app.status = strings.clone(strings.concatenate({"preset deleted: ", name}, context.temp_allocator))
				app.status_ok = true
			} else {
				app.status = "cannot delete preset"
				app.status_ok = false
			}
		}
		bx += 48
		if arm_button(&ui, &app.arm, ID_ARM_RESET, Rect{x = bx, y = by + 3, w = 58, h = 24}, "Reset", "Reset?",
			tip = "Reset settings to factory defaults, keeping the loaded images (press twice to confirm).") {
			reset_settings_keep_images(app)
			preset_save_last(app)
			preset_set_current(app, "Default")
			app.status = "settings reset to defaults (images kept)"
			app.status_ok = true
		}
		top_h := preview.h * 36 / 100
		if preview.h < 420 {
			top_h = 150
		}
		two_d := Rect{x = preview.x, y = preview.y + hdr_h + pad, w = preview.w, h = top_h}
		half := two_d.w / 2
		left := Rect{x = two_d.x, y = two_d.y, w = half - pad, h = two_d.h}
		right := Rect{x = left.x + left.w + 2 * pad, y = two_d.y, w = half - pad, h = two_d.h}
		draw_preview(&ui, app, left, "Heightmap (terrain heights)", "heightmap",
			res_path(app.base_dir, "hm2bls", "resources", "canvas_1024.png", allocator = context.temp_allocator),
			&app.hm_loaded, &app.hm_img, &app.hm_tex, &app.hm_path, &app.hm_cursor, "Select heightmap",
			arm_id = ID_ARM_SLOT_HM,
			slot_tip = "Heightmap preview. Click the slot to pick a heightmap image (same as ... on the Heightmap row).",
			reset_tip = "Restore the shipped default heightmap for this slot (press twice).")
		if app.colour_source == .Biome {
			draw_preview(&ui, app, right, "Colourmap (biome layer)", "colormap",
				"", &app.bm_loaded, &app.bm_img, &app.bm_tex, &app.cm_path, &app.cm_cursor, "", false, .Biome,
				"no biome layer - Auto-biome creates one", ID_ARM_SLOT_CM,
				slot_tip = "Generated biome layer preview (view only; Auto-biome/Make and the Colour tab fill it).",
				reset_tip = "Clear the biome layer and return Colour source to File (press twice).")
		} else {
			draw_preview(&ui, app, right, "Colourmap (terrain colours)", "colormap",
				res_path(app.base_dir, "hm2bls", "resources", "white1024.png", allocator = context.temp_allocator),
				&app.cm_loaded, &app.cm_img, &app.cm_tex, &app.cm_path, &app.cm_cursor, "Select colourmap",
				arm_id = ID_ARM_SLOT_CM,
				slot_tip = "Colourmap preview. Click the slot to pick a colourmap image (same as ... on the Colormap row).",
				reset_tip = "Restore the shipped default colourmap for this slot (press twice).")
		}
		three_d := Rect{x = preview.x, y = two_d.y + two_d.h + pad, w = preview.w, h = preview.h - top_h - pad - hdr_h - pad}
		refresh_voxel(app)
		biome_poll(app)
		voxel_draw(&ui, app, three_d)
		update_banner(&ui, app, preview)
	}
	if app.paint_open {
		ed := Rect{x = screen_w - ed_w, y = pad, w = ed_w - pad, h = screen_h - 2 * pad}
		paint_editor_pane(&ui, app, ed)
	}
	// Dropdown lists render after everything clickable (always on top) with
	// the mouse edges captured for the popup at the top of the frame.
	if app.preset_menu_open {
		pui := popup_draw_ui(&ui, preset_was_open)
		preset_menu_draw(&pui, app)
	}
	if app.biome_menu_open {
		pui := popup_draw_ui(&ui, biome_was_open)
		biome_menu_draw(&pui, app)
	}
	// Help modal draws on top of everything, non-interactively: its input
	// pass already ran at the top of the frame (see help_panel).
	if app.help_open {
		hui := ui
		hui.mouse_pos = rl.Vector2{-1, -1}
		hui.mouse_clicked = false
		hui.mouse_released = false
		hui.mouse_down = false
		help_panel(&hui, app, false)
	}
	// Generated-colourset preview/editor: its single widget pass, deferred
	// from the top of the frame (colorset_edit_capture). Mouse edges come
	// back for this pass only; modal = false so the panel's own boxes and
	// sliders take input and the sliders' drag state survives the panels'
	// reset above (widgets.odin: no drag reset while ui.modal is set).
	if app.cs_edit_open && cs_edit_pass {
		eui := ui
		eui.mouse_pos = _cs_edit_mouse
		eui.mouse_clicked = _cs_edit_clicked
		eui.mouse_released = _cs_edit_released
		eui.mouse_down = _cs_edit_down
		eui.modal = false
		eui.clip_on = false
		eui.tip_blocked = false // modal controls own the tooltips
		colorset_edit_panel(&eui, app)
		ui.focus = eui.focus // the modal's boxes own the focus id
	}
	// Colour-ramp editor: same deferred single widget pass as the colourset
	// modal (mouse edges captured at the top of the frame).
	if app.ramp_open && ramp_pass {
		eui := ui
		eui.mouse_pos = _ramp_edit_mouse
		eui.mouse_clicked = _ramp_edit_clicked
		eui.mouse_released = _ramp_edit_released
		eui.mouse_down = _ramp_edit_down
		eui.modal = false
		eui.clip_on = false
		eui.tip_blocked = false // modal controls own the tooltips
		ramp_edit_panel(&eui, app)
		ui.focus = eui.focus
	}
	// Height curve editor modal: deferred widget/draw pass with the frame's
	// captured mouse edges restored.
	if app.curve_open && curve_pass {
		eui := ui
		eui.mouse_pos = _curve_mouse
		eui.mouse_clicked = _curve_clicked
		eui.mouse_released = _curve_released
		eui.mouse_down = _curve_down
		eui.modal = false
		eui.clip_on = false
		eui.tip_blocked = false // modal controls own the tooltips
		curve_modal_panel(&eui, app)
		ui.focus = eui.focus
	}
	// Stamp library modal: deferred pass with captured mouse edges.
	if app.stamp_open && stamp_pass {
		eui := ui
		eui.mouse_pos = _stamp_mouse
		eui.mouse_clicked = _stamp_clicked
		eui.mouse_released = _stamp_released
		eui.mouse_down = _stamp_down
		eui.modal = false
		eui.clip_on = false
		eui.tip_blocked = false // modal controls own the tooltips
		stamp_modal_panel(&eui, app)
		ui.focus = eui.focus
	}
	// Consent modal draws above everything (it only exists until answered).
	if app.update_open {
		hui := ui
		hui.mouse_pos = _update_mouse
		hui.mouse_clicked = false
		hui.mouse_released = false
		hui.mouse_down = false
		update_prompt_panel(&hui, app, false)
	}
	// Tab / Shift+Tab walk the numeric fields in panel order (they register
	// in draw order, so the cycle always matches what is on screen).
	tab_nav(&ui, app)
	status_history_poll(app)
	// Tooltips draw last, above every panel, popup and modal; hidden while a
	// popup menu is open (and background hints are blocked during modals).
	tip_end(menu_was_open || app.preset_menu_open || app.biome_menu_open)

	app.ui_focus = ui.focus
}

// tab_nav cycles keyboard focus through the registered numeric fields:
// Tab forward, Shift+Tab back, first field when nothing numeric is focused.
// The box it lands on starts its edit session next frame, so typing goes
// straight in — no second click (see int_box). The colourset editor modal
// cycles its own three channel boxes instead (cs_edit_tab_next).
tab_nav :: proc(ui: ^UI, app: ^App) {
	if ui.nav_len == 0 {
		return
	}
	if !rl.IsKeyPressed(rl.KeyboardKey.TAB) || app.help_open || app.cs_edit_open || app.ramp_open || app.curve_open || app.stamp_open || app.update_open {
		return
	}
	back := rl.IsKeyDown(rl.KeyboardKey.LEFT_SHIFT) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_SHIFT)
	ui.focus = tab_next(ui.nav_ids[:ui.nav_len], ui.focus, back)
}

// tab_next is the pure index step behind Tab navigation: forward/backward
// through the registered ids, wrapping, and entering at the first (or last,
// for Shift+Tab) field when the current focus is not a registered one.
tab_next :: proc(ids: []int, cur: int, back: bool) -> int {
	if len(ids) == 0 {
		return 0
	}
	idx := -1
	for id, i in ids {
		if id == cur {
			idx = i
			break
		}
	}
	if idx < 0 {
		return ids[len(ids) - 1] if back else ids[0]
	}
	if back {
		return ids[(idx - 1 + len(ids)) % len(ids)]
	}
	return ids[(idx + 1) % len(ids)]
}

// menu_step is the pure arrow-key step shared by the dropdowns: it moves a
// highlight by delta inside [0, count) and wraps at both ends.
menu_step :: proc(cur: int, delta: int, count: int) -> int {
	if count <= 0 {
		return 0
	}
	n := (cur + delta) % count
	if n < 0 {
		n += count
	}
	return n
}

// status_history_poll keeps the last few status lines for the Help panel, so
// an error survives the next action that overwrites the footer line. Only a
// changed message is recorded (a repeated identical line is not doubled).
status_history_poll :: proc(app: ^App) {
	if len(app.status) == 0 {
		return
	}
	if app.status_hist_n > 0 && app.status_hist[0] == app.status {
		return
	}
	last := len(app.status_hist) - 1
	if app.status_hist[last] != "" {
		delete(app.status_hist[last])
		app.status_hist[last] = ""
	}
	for i := last; i > 0; i -= 1 {
		app.status_hist[i] = app.status_hist[i - 1]
	}
	app.status_hist[0] = strings.clone(app.status)
	if app.status_hist_n < len(app.status_hist) {
		app.status_hist_n += 1
	}
}

// water_level_row draws the shared Water level control: Auto checkbox (legacy
// 5% percentile sea) + percent-of-height slider + number box. Editing either
// widget switches to an explicit level. Used on the main panel and Make tab
// (distinct focus ids, same App state).
water_level_row :: proc(ui: ^UI, app: ^App, id: int, row: Rect) {
	draw_label("Water level (%, Auto = legacy sea)", row.x, row.y - 18, col_text_dim)
	x := row.x
	auto := app.water_auto
	checkbox(ui, Rect{x = x, y = row.y + 4, w = 64, h = 16}, "Auto", &auto)
	if auto != app.water_auto {
		app.water_auto = auto
		if app.water_pct < 0 || app.water_pct > hm.WATER_LEVEL_PCT_MAX {
			app.water_pct = hm.WATER_AUTO_DISPLAY_PCT
		}
	}
	x += 64 + 8
	box_w := 56
	track := Rect{x = x, y = row.y, w = row.x + row.w - 8 - box_w - x, h = row.h}
	box := Rect{x = track.x + track.w + 8, y = row.y, w = box_w, h = row.h}
	pct := clamp(app.water_pct, 0, hm.WATER_LEVEL_PCT_MAX)
	moved := slider_int(ui, id, track, &pct, 0, hm.WATER_LEVEL_PCT_MAX, app.water_auto)
	typed := int_box(ui, id, box, &pct, 0, hm.WATER_LEVEL_PCT_MAX, true, true)
	if moved || typed {
		app.water_auto = false
		app.water_pct = clamp(pct, 0, hm.WATER_LEVEL_PCT_MAX)
	} else if !app.water_auto {
		app.water_pct = pct
	}
}

// preview_key snapshots every setting that affects the voxel preview or the
// size estimate, so any slider/setting change schedules a rebuild.
preview_key :: proc(app: ^App) -> string {
	base := fmt.tprintf("%s|%s|%s|%d|%d|%d|%d|%d|%d|%d|%d|%d|%t|%t|%t|%t|%t|%s|%d|%d|%d|%t|%d|%t|%d|%d|%d|%t|%t|%d|%t|%d|%t|%d|%t|%d|%d|%t|%d|%d|%t|%d|%d|%t|%d|%d|%d|%d|%d",
		app.hm_path, app.cm_path, app.cs_path,
		app.target_w, app.target_l, app.max_z, app.step,
		app.bl_id, int(app.preset), app.modter_size, app.modter_gran, app.modter_smooth,
		app.ground, app.gapfill, app.optimize, app.modter_wedges, app.write_owner,
		app.print_name, app.paint_seq, app.cm_seq, app.bm_seq, app.pv_shade, int(app.colour_source),
		app.flora, app.flora_density, app.biome_idx, app.proc_seed,
		app.perceptual_colour, app.colour_dither,
		int(app.gen_colour), app.lod, app.budget, app.playable, app.play_step,
		app.cave_on, app.cave_seq,
		hm.water_level_encode(app.water_auto, app.water_pct),
		app.rivers, app.river_strength, app.river_width, app.lakes, app.lake_level, app.lake_level_pct,
		app.cave_auto, app.cave_auto_count, app.cave_auto_depth, app.cave_auto_seed, app.cave_radius, app.cave_clear)
	if app.pv_crop {
		return fmt.tprintf("%s|crop:%d|%d,%d,%d,%d",
			base, int(app.preset), app.pv_crop_x, app.pv_crop_y, app.pv_crop_w, app.pv_crop_h)
	}
	return base
}

// refresh_voxel schedules capped preview rebuilds on a worker thread at
// most ~4x/s: param edits set a new key + short cooldown, a worker does the
// stb loads + colour mapping + mesh build off-thread, and the main thread
// only collects (GPU upload + swap). The GUI never blocks; voxel_draw shows
// a "rebuilding" tag while a worker is live.
refresh_voxel :: proc(app: ^App) {
	key := preview_key(app)
	if key != app.pv_key {
		delete(app.pv_key)
		app.pv_key = strings.clone(key)
		app.pv_cooldown = 0.25
		// A live worker is now stale: ask it to abort at its next phase
		// boundary instead of running to completion. The existing 0.25 s
		// cooldown already debounces the relaunch, so a slider flurry
		// costs one aborted job + one fresh rebuild, never a chain.
		if app.pv_busy && app.pv_job != nil {
			sync.atomic_store(&app.pv_job.cancel, true)
		}
	}
	app.pv_cooldown -= rl.GetFrameTime()
	// Collect a finished worker first (commit stays on the main thread).
	if app.pv_busy {
		if !thread.is_done(app.pv_thread) {
			return
		}
		voxel_finish(app)
	}
	// One heavy job at a time: while a generation runs the preview keeps
	// its last model instead of competing for the same cores.
	if app.gen_busy {
		return
	}
	if app.pv_key == app.pv_built_key || app.pv_cooldown > 0 {
		return
	}
	if app.hm_path == "" {
		app.pv_hint = "no heightmap selected"
		return
	}
	full_w := app.target_w
	if full_w == 0 {
		full_w = app.hm_img.width
	}
	full_h := app.target_l
	if full_h == 0 {
		full_h = app.hm_img.height
	}
	if full_w <= 0 || full_h <= 0 {
		app.pv_hint = "loading images…"
		return
	}
	voxel_launch(app, app.pv_key, full_w, full_h)
}

Root_Target :: enum {
	Colorset,
	Saves,
}

// apply_blockland_root asks for the Blockland install folder, then derives
// one path from it: config/server/colorSet.txt or saves/map.bls. Missing
// files are reported in the status line; nothing is changed on cancel.
apply_blockland_root :: proc(app: ^App, target: Root_Target) {
	root, ok := browse_dir("Select Blockland root folder", "")
	if !ok {
		if dialog_tool() == .None {
			app.status = "no system folder picker available — type or paste the path"
			app.status_ok = false
		} else {
			app.status = "Blockland root not selected"
			app.status_ok = false
		}
		return
	}
	cand := ""
	if target == .Colorset {
		c, _ := filepath.join({root, "config", "server", "colorSet.txt"}, context.temp_allocator)
		cand = c
	} else {
		c, _ := filepath.join({root, "saves", "map.bls"}, context.temp_allocator)
		cand = c
	}
	// Validate BEFORE accepting: a wrong folder must never poison the
	// paths (the preview worker would only fail later at Generate time).
	// Messages echo the picked folder name so a navigation slip
	// (e.g. picking saves/ or base/ instead of the root) is self-evident.
	picked := filepath.base(root)
	if target == .Colorset {
		if !os.exists(cand) {
			app.status = strings.clone(fmt.tprintf(
				"picked %s: no config/server/colorSet.txt - point at the Blockland folder itself (the one with config/ and saves/ inside)",
				picked), context.allocator)
			app.status_ok = false
			return
		}
		if cs, ok := hm.load_colorset(cand); ok {
			hm.colorset_destroy(&cs)
		} else {
			app.status = strings.clone(fmt.tprintf("picked %s: colorSet.txt did not parse", picked), context.allocator)
			app.status_ok = false
			return
		}
	} else {
		saves_dir := filepath.dir(cand)
		cfg_dir, _ := filepath.join({root, "config"}, context.temp_allocator)
		if !os.exists(saves_dir) || !os.exists(cfg_dir) {
			app.status = strings.clone(fmt.tprintf(
				"picked %s: need saves/ + config/ inside - point at the Blockland folder itself (usually .../Blockland, not saves/)",
				picked), context.allocator)
			app.status_ok = false
			return
		}
	}
	if target == .Colorset {
		app.cs_path = strings.clone(cand, context.allocator)
		app.cs_cursor = len(app.cs_path)
		app.status = strings.clone(fmt.tprintf("colorset: %s", filepath.base(cand)), context.allocator)
		app.status_ok = true
	} else {
		app.out_path = strings.clone(cand, context.allocator)
		app.out_cursor = len(app.out_path)
		app.status = strings.clone(fmt.tprintf("output: %s/%s", filepath.base(filepath.dir(cand)), filepath.base(cand)), context.allocator)
		app.status_ok = true
	}
}

file_row :: proc(
	ui: ^UI,
	app: ^App,
	label: string,
	path: ^string,
	cursor: ^int,
	id: int,
	row: Rect,
	is_save: bool,
	title: string,
	has_root: bool,
	root: Root_Target,
	box_tip := "",
	browse_tip := "",
	root_tip := "",
) {
	draw_label(label, row.x, row.y - 18, col_text_dim)
	browse_w := 30
	extra := 68 if has_root else 0
	box := Rect{x = row.x, y = row.y, w = row.w - browse_w - 4 - extra, h = row.h}
	_ = text_box(ui, id, box, path, cursor, tip = box_tip)
	tip_rect(ui, Rect{x = row.x, y = row.y - 18, w = box.w, h = 18}, box_tip)
	bx := box.x + box.w + 4
	if has_root {
		rb := Rect{x = bx, y = row.y, w = 64, h = row.h}
		if button(ui, rb, "BL Root", col_field_bg, col_text, tip = root_tip) {
			apply_blockland_root(app, root)
		}
		bx += 64 + 4
	}
	btn := Rect{x = bx, y = row.y, w = browse_w, h = row.h}
	if button(ui, btn, "...", col_field_bg, col_text, tip = browse_tip if len(browse_tip) > 0 else title) {
		if sel, ok := browse_file(title, path^, is_save); ok {
			path^ = sel
			cursor^ = len(sel)
		} else if dialog_tool() == .None {
			app.status = "no system file picker available — type or paste the path"
			app.status_ok = false
		}
	}
}

num_row :: proc(ui: ^UI, label: string, value: ^int, id: int, row: Rect, tip := "") {
	draw_label(label, row.x, row.y - 18, col_text_dim)
	box := Rect{x = row.x, y = row.y, w = row.w, h = row.h}
	_ = int_box(ui, id, box, value, tip = tip)
	tip_rect(ui, Rect{x = row.x, y = row.y - 18, w = row.w, h = 18}, tip)
}

// draw_preview renders one preview slot (title + fitted image || placeholder).
// Clicking the slot opens the file dialog for that image (extra shortcut
// beside the manual path row + "..." button, which keep working as before).
// The Reset button sits bottom-right (clear of the top-left caption) and
// restores the shipped default for that slot only (presets/Reset never
// touch images otherwise); its press is swallowed so the slot dialog
// doesn't fire underneath it. It draws after the image so the fitted
// bitmap never covers it.
// Slot_Reset_Kind selects the per-slot Reset button behaviour.
Slot_Reset_Kind :: enum {
	Image, // restore the shipped default file (heightmap/colormap slots)
	Biome, // clear the generated layer + fall back to the File source
}

draw_preview :: proc(
	ui: ^UI,
	app: ^App,
	r: Rect,
	title: string,
	reset_name: string, // "heightmap"/"colormap" for the reset status line
	default_path: string, // shipped default (temp string; cloned on reset)
	loaded: ^string,
	img: ^hm.ImageRGBA,
	tex: ^rl.Texture2D,
	path: ^string,
	cursor: ^int,
	dlg_title: string,
	pickable := true, // false: slot is view-only (biome layer has no file)
	reset_kind := Slot_Reset_Kind.Image,
	empty_text := "no file",
	arm_id := ID_ARM_SLOT_HM, // distinct per slot: the Reset confirm is per-button
	slot_tip := "",
	reset_tip := "",
) {
	draw_rect_outline(r, col_border)

	reset_btn := Rect{x = r.x + r.w - 56, y = r.y + r.h - 21, w = 48, h = 18}
	if ui.mouse_clicked && point_in(ui.mouse_pos, reset_btn) {
		ui.mouse_clicked = false
	}

	// Clickable even when empty: a missing-resource launch still offers
	// the picker instead of a dead slot. Generated layers opt out.
	if pickable && ui.mouse_clicked && point_in(ui.mouse_pos, r) {
		if sel, ok := browse_file(dlg_title, path^, false); ok {
			path^ = sel
			cursor^ = len(sel)
		}
	}

	inner := Rect{x = r.x + 4, y = r.y + 24, w = r.w - 8, h = r.h - 28}
	if loaded^ == "" {
		draw_label(empty_text, inner.x + 8, inner.y + 8, col_text_dim)
	} else if img == nil || img.rgba == nil || tex == nil || tex.id == 0 {
		draw_label("not loaded", inner.x + 8, inner.y + 8, col_text_dim)
	} else {
		// fit image into the slot, preserving aspect ratio
		scale, ox, oy := preview_fit(img, inner)

		rl.DrawTextureEx(tex^, rl.Vector2{ox, oy}, 0, scale, col_white)
		// checkerboard-style base under the image is unnecessary: terrain images
		// are opaque; just draw a subtle border around the fitted area
		fw := int(math.floor(f32(img.width) * scale))
		fh := int(math.floor(f32(img.height) * scale))
		rl.DrawRectangleLines(c.int(ox), c.int(oy), c.int(fw), c.int(fh), col_border)
	}

	// Reset draws last: bottom-right, above the bitmap, clear of caption.
	// Two-press (Reset?): a slot reset drops the loaded image path, which
	// must never happen on a single stray press.
	if arm_button(ui, &app.arm, arm_id, reset_btn, "Reset", "Reset?", tip = reset_tip) {
		if reset_kind == .Biome {
			history_ensure_initial(app)
			app.colour_source = .File
			bm_clear_recorded(app)
			app.status = "biome layer cleared - File feeds Generate" if app.gen_colour == .File else "biome layer cleared"
			app.status_ok = true
		} else {
			delete(path^)
			path^ = strings.clone(default_path)
			cursor^ = len(path^)
			app.status = strings.clone(strings.concatenate({reset_name, " reset to default"}, context.temp_allocator))
			app.status_ok = true
		}
	}

	// caption
	draw_label(strings.concatenate({title, "  —  click to change"}, context.temp_allocator), r.x + 8, r.y + 4, col_text_dim)
	tip_rect(ui, Rect{x = r.x, y = r.y, w = r.w, h = r.h - 22}, slot_tip)

}

// ---------------------------------------------------------------------------
// Generation (placeholder until the pipeline lands)
// ---------------------------------------------------------------------------

// preflight fails fast on bad setups with one status reason — missing
// paths/files, unloaded or empty heightmap, pixel/brick guards — instead
// of dying mid-pipeline after seconds of work. Heap-cloned message (the
// caller assigns it straight to app.status). Messages name the recovery
// action, not just the fault: a fresh install has no idea where a
// Blockland folder is supposed to live.
//
// A missing non-default add-on pack is deliberately NOT a failure here: it
// is an advisory warning shown by first_run_hint / the panel / Help, and
// gen_launch snapshots it into the status line while Generate still runs.
preflight :: proc(app: ^App) -> (string, bool) {
	if app.gen_busy {
		return "generation already running (Cancel first)", false
	}
	if app.bm_busy {
		return "biome paint still running (Cancel in the editor)", false
	}
	if app.hm_path == "" {
		return "no heightmap selected - pick one with ... on the Heightmap row", false
	}
	if !os.exists(app.hm_path) {
		return "heightmap file missing - pick it again with ... on the Heightmap row", false
	}
	if app.gen_colour == .File {
		if app.colour_source == .Biome {
			if app.bm_img.rgba == nil {
				return "biome layer is empty (Auto-biome first, or switch to File)", false
			}
		} else {
			if app.cm_path == "" && app.cm_seq == 0 {
				return "no colormap selected - pick one with ... on the Colormap row (or pick an Auto colour source)", false
			}
			if app.cm_path != "" && !os.exists(app.cm_path) {
				return "colormap file missing - pick it again with ... on the Colormap row", false
			}
		}
	}
	if app.cs_path == "" {
		return "no colorset selected - BL Root picks it from your Blockland folder", false
	}
	if !os.exists(app.cs_path) {
		return "colorset file missing - BL Root picks it from your Blockland folder (it holds config/server/colorSet.txt)", false
	}
	if app.hm_img.rgba == nil {
		return "heightmap not loaded", false
	}
	w := app.target_w if app.target_w > 0 else app.hm_img.width
	h := app.target_l if app.target_l > 0 else app.hm_img.height
	if w <= 0 || h <= 0 {
		return "heightmap is empty", false
	}
	if w * h > hm.MAX_PIXELS {
		return strings.clone(fmt.tprintf("too big: %dx%d columns (limit %d), downscale first",
			w, h, hm.MAX_PIXELS)), false
	}
	// Fresh preview estimate only (stale/absent skips: the pipeline
	// guard still refuses mid-run, same as before).
	if !app.pv_busy && app.pv_built_key == app.pv_key && !app.pv.precise && app.pv.est_bricks > hm.MAX_BRICKS {
		return strings.clone(fmt.tprintf("too many bricks (est. %d, limit %d): shrink Width/Height",
			app.pv.est_bricks, hm.MAX_BRICKS)), false
	}
	return "", true
}

// generate_bls is the Generate press handler: preflight -> overwrite guard
// -> async launch. The pipeline itself runs on the worker thread (see
// generate.odin), so the window keeps repainting and Cancel stays live.
generate_bls :: proc(app: ^App) {
	if app.gen_busy {
		app.status = strings.clone("generation running (Cancel first)")
		app.status_ok = false
		return
	}
	// Preflight first: bad setups fail fast with one reason line instead
	// of dying mid-pipeline after seconds of work.
	if msg, ok := preflight(app); !ok {
		app.status = msg
		app.status_ok = false
		return
	}
	// Overwrite guard: an output that already exists, is newer than every
	// input and was not written by this session is someone else's file —
	// ask for a second press before clobbering it.
	out_exists := os.exists(app.out_path)
	out_ns := output_mtime_ns(app.out_path)
	in_ns := newest_input_ns(app, app.colour_source != .Biome && app.gen_colour == .File)
	own_ns := app.gen_wrote_ns if app.gen_wrote_path == app.out_path else 0
	if overwrite_needs_confirm(out_exists, out_ns, in_ns, own_ns) && !overwrite_armed(app) {
		overwrite_arm(app)
		app.status = strings.clone(fmt.tprintf(
			"%s is newer than the inputs - press Generate again to overwrite",
			filepath.base(app.out_path)))
		app.status_ok = false
		return
	}
	overwrite_disarm(app)
	// Whatever runs now becomes the restored session next launch.
	preset_save_last(app)
	gen_launch(app)
}
