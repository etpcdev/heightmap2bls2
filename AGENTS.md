# AGENTS.md — heightmap2bls (Odin)

## 1. Goal

A fast, lightweight **terrain-authoring GUI program written in Odin** that converts:

1. a **2D heightmap** (greyscale image, R channel = height),
2. a corresponding **terrain colour image** (RGB(A)),
3. a **Blockland colourset file** (palette text file),

into a **valid Blockland `.bls` save file**, where the terrain is represented **as bricks in
game** (Blockland saves can only store bricks, not terrain meshes).

**License: GPLv3**, inherited from the original Python project
(https://github.com/etpcdev/heightmap2bls). Full text in `LICENSE`.

Beyond converting, it is a paintable editor: height/biome brushes sculpt
both images in-app with a live 3D voxel preview, named JSON presets
persist setups, and Generate consumes the edited grids directly.

The colour of every terrain pixel is mapped to the **closest colour in the colourset**
(nearest-neighbour), and the save file's embedded 64-colour palette is written from the
colourset so brick `color_index` values are valid.

## 2. Constraints

- **Odin only**, default/bundled dependencies (vendor libs from the Odin SDK are OK).
  Toolchain version on every dev box: `odin version` →
  **`dev-2026-12-nightly:709b1cf`**. Install paths differ per machine, so never
  hardcode them: Linux `/usr/local/bin/odin` (SDK root `/opt/odin/`), Windows
  `C:\odin\odin.exe` (on `PATH`; Git Bash sees it as `/c/odin`).
  If the vendor STB libs are missing, build them once per install:
  Linux `sudo /opt/odin/vendor/stb/src/build_stb.sh`.
- **Windows binaries are cross-compiled from Linux** with the same one toolchain:
  `scripts/cross-windows.sh` → `hm2bls/hm2bls.exe` + `hm2bls/hm2bls-cli.exe`
  (gitignored). One-time host setup, none of it in the repo:
  1. `lld-link` — Debian: `apt install lld`.
  2. SDK+CRT sysroot via [xwin](https://github.com/Jake-Shadle/xwin) 0.10:
     `xwin --accept-license --cache-dir ~/.cache/xwin splat --output ~/winsysroot
     --use-winsysroot-style --preserve-ms-arch-notation` (≈630 MB; the cache dir
     must be on the same filesystem as the output or xwin fails on cross-device
     rename).
  3. Windows vendor libs in the Odin install: extract `vendor/raylib/windows/*`,
     `vendor/zlib/libz.lib` and `vendor/stb/lib/*.lib` from the **matching**
     `odin-windows-amd64-…` release zip, then run `scripts/build-raylib-win.sh`
     to replace raylib with a static-CRT (`/MT`) build — the shipped
     `raylib.lib` is `/MD` and would make the GUI import `VCRUNTIME140.dll`.
  Odin needs `-target:windows_amd64 -linker:lld -windows-sdk-root:<sysroot>`;
  the script wraps it. The GUI additionally links `libcmt.lib` explicitly
  (Odin passes `/NODEFAULTLIB:libcmt`, but the `/MT` raylib objects need those
  CRT objects; statically they resolve in `libucrt`, which Odin's `core:c/libc`
  already uses). Result: **both exes are single self-contained files** — the GUI
  imports only OS DLLs (kernel32, user32, gdi32, shell32, comdlg32, ole32,
  winmm, bcrypt, ntdll), the CLI only kernel32/bcrypt/ntdll. No raylib DLL, no
  VC++ redistributable. Verify without Windows: `wine64` runs the CLI and
  `scripts/parity.sh` hash-matches the Linux build; GUI smoke under wine +
  Xvfb is clean.
- Vendored and available (verified): `vendor:stb/image`, `vendor:raylib`,
  `vendor:microui`, `vendor:nanovg`, `vendor:glfw`, `vendor:sdl2/sdl3`, `vendor:zlib`, …
- System X11/GL **dev** headers/libs exist on Linux (`/usr/include/X11/Xlib.h`,
  `/usr/include/GL/gl.h` + the `libX11.so` symlink). A bare runtime install lacks
  them and the link fails with `cannot find -lX11` → `apt install libx11-dev
  libgl-dev libxrandr-dev libxi-dev libxcursor-dev libxinerama-dev` (Debian).
  Windows needs nothing beyond the MSVC/MinGW toolchain the Odin install ships with.
- **GUI: raylib, hand-rolled immediate-mode widgets** (label, button,
  textbox, checkbox, number field, slider, dropdown, checkbox rows).
- File picking uses **NATIVE system dialogs, auto-detected per session**
  (Linux: `zenity` / `qarma` for GTK, `kdialog` for KDE chosen via
  `XDG_CURRENT_DESKTOP` with graceful fallback; Windows: Win32
  `GetOpenFileNameW` / `GetSaveFileNameW` / `SHBrowseForFolderW` via
  `core:sys/windows`, no new dependencies; NOT an in-app browser).
  If no picker exists the GUI must degrade to manual path entry —
  never tell the user to install anything.
- UI text uses the **system monospace font** (`fc-match monospace` on
  Linux, `%WINDIR%\Fonts` candidates on Windows, hardcoded fallbacks;
  raylib default font as last resort), loaded once at startup.
- **No network access**, with exactly one opt-in exception: the update check
  (Help → Update, off unless the user enables it) may GET
  `https://api.github.com/repos/etpcdev/heightmap2bls2/releases/latest` once
  per launch with `User-Agent: hm2bls2/<version>`. No telemetry, no token, no
  request while unasked/disabled, silent on failure. Everything else stays
  offline. No non-vendor packages, no Python runtime dependencies.

## 3. Project layout

```
slopdev/heightmap2bls/            ← project root
├── hm2bls/                       ← Odin package (working dir for builds)
│   ├── main.odin                 ← GUI entry point (run())
│   ├── gui/
│   │   ├── gui.odin              ← App state, panel/header layout, presets UI, Generate
│   │   ├── widgets.odin          ← immediate-mode widgets + theme + font helpers
│   │   ├── paint.odin            ← height/biome brush engine, editor pane, undo
│   │   ├── canvas.odin           ← canvas zoom/pan glue + heightmap overlay
│   │   ├── numbox.odin           ← caret-editing numeric state (pure)
│   │   ├── generate.odin         ← async Generate worker, overwrite guard, hints
│   │   ├── help.odin             ← Help modal + status history
│   │   ├── colorset_gen.odin     ← Colour-tab Gen colorset row
│   │   ├── colorset_edit.odin    ← 64-slot colorset preview/editor modal
│   │   ├── ramp_edit.odin        ← theme colour-ramp editor modal
│   │   ├── height_curve.odin     ← monotone height curve editor modal
│   │   ├── paint_mirror.odin     ← mirror/symmetry stroke helpers
│   │   ├── paint_tools.odin      ← image brush + terrain stamps UI
│   │   ├── popup.odin            ← popup-menu click capture/swallow
│   │   ├── tooltip.odin          ← hover tooltip system (all controls)
│   │   ├── undo_timeline.odin    ← History tab: labelled jumps + jump undo
│   │   ├── stamp_library.odin    ← named selection stamps modal
│   │   ├── addons.odin           ← add-on dependency warning UI
│   │   ├── caves.odin            ← ModTer Full caves/arches tab
│   │   ├── update.odin           ← first-boot consent + release notice UI
│   │   ├── select.odin           ← selection + float engine (Rect/Ellipse/Lasso)
│   │   ├── sel_height.odin       ← selection ops on the height grid
│   │   ├── sel_colour.odin       ← selection ops on the colour grids
│   │   ├── preview3d.odin        ← voxel worker, twin meshes, stats/overlay header
│   │   ├── dialog.odin           ← native file/folder dialogs (auto-detected: zenity/qarma/kdialog on Linux, Win32 on Windows)
│   │   ├── dialog_windows.odin   ← Win32 GetOpenFileName/GetSaveFileName/SHBrowseForFolder
│   │   └── font.odin             ← system monospace lookup + load
│   ├── cli/main.odin             ← headless driver: gen / make / crop / paint / biomes / colorset
│   ├── cli/floracheck.odin       ← flora habitat acceptance sweep
│   ├── cli/modtercheck.odin      ← ModTer Full piece census + coverage proof
│   ├── cli/cavecheck.odin        ← cave/tunnel/arch walkability + shell proofs
│   ├── cli/makecheck.odin        ← masks/erosion determinism + ratios proof
│   ├── cli/materialcheck.odin    ← Auto-material rule-table proofs
│   ├── cli/curvecheck.odin       ← height curve proofs
│   ├── cli/editorcheck.odin      ← mirror/image-brush/stamp proofs
│   ├── cli/watercheck.odin       ← water level + flora gates + preview==save
│   ├── cli/hydrocheck.odin       ← rivers/lakes channel + lake + occupancy proofs
│   ├── cli/playcheck.odin        ← playability route/cliff sweep
│   ├── cli/addoncheck.odin       ← add-on dependency/detection proofs
│   ├── cli/stampcheck.odin       ← named stamp library proofs
│   ├── cli/fuzz.odin             ← fuzz/property harness (valid save or clean error)
│   ├── asset2bls/                ← procedural props & flora built from bricks
│   ├── utils/
│   │   ├── pipeline.odin         ← generate (load/map/emit/write + Gen_Times)
│   │   ├── preview.odin          ← capped grid, estimates, stats, coverage, raw
│   │   ├── canvas_view.odin      ← pure canvas screen<->image mapping
│   │   ├── colorset.odin         ← flat + grouped (DIV columns) parsing
│   │   ├── colorset_gen.odin     ← generate 55 curated + 9 sampled colours
│   │   ├── colorset_edit.odin    ← colorset slot edit state + 69-line writer
│   │   ├── modter_tile.odin      ← ModTer Full multi-size tiler
│   │   ├── modter_geom.odin      ← decoded piece solids, seam/hole + too-steep proof
│   │   ├── material.odin         ← theme-free Auto-material colour rules
│   │   ├── color_fx.odin         ← CIELAB mapping + blue-noise dither
│   │   ├── water.odin            ← explicit water level encode/decode + percent plate
│   │   ├── playability.odin      ← climb limit, stair route carve, cliff report
│   │   ├── hydro.odin            ← river flow-accumulation channels + lake flooding
│   │   ├── riparian.odin         ← reeds along banks/shore, shared occupancy
│   │   ├── caves.odin            ← ModTer Full cave model + shell builder
│   │   ├── cave_check.odin       ← cave walkability/solid-shell proofs
│   │   ├── addons.odin           ← preset pack mapping + Blockland root detection
│   │   ├── signs.odin            ← print-text signposts at peaks/pixel
│   │   ├── report.odin           ← JSON/HTML generation report card
│   │   ├── thumbnail.odin        ← deterministic save thumbnail PNG
│   │   ├── stamp_library.odin    ← named selection stamp store/paste
│   │   ├── crop.odin             ← precise crop preview pipeline (if present)
│   │   └── (see list for the rest: biome_ramp, bls_palette, colorset_solve, ...)
│   │   ├── lod.odin              ← adaptive multi-size LOD for classic presets
│   │   ├── budget.odin           ← brick-budget resolution autopilot
│   │   ├── height_curve.odin     ← monotone curve remap (h16 LUT)
│   │   ├── bls_palette.odin      ← bounded palette extraction from a .bls
│   │   ├── colorset_solve.odin   ← deterministic 64-colour k-means solver
│   │   ├── biome_ramp.odin       ← session theme ramp overrides
│   │   ├── image_brush.odin      ← PNG stamp sampling for the editor
│   │   ├── mirror.odin           ← mirror/symmetry stroke math
│   │   ├── stamp_shapes.odin     ← crater/ridge/cliff/plateau/arch stamps
│   │   ├── semver.odin           ← release version comparison
│   │   ├── http.odin             ← core:net/TLS HTTPS GET (update check only)
│   │   ├── update.odin           ← update gating, GitHub JSON, outcome
│   │   ├── update_test.odin      ← update/semver/HTTP unit tests
│   │   ├── colormap.odin         ← cached nearest-RGBA mapping
│   │   ├── heights.odin          ← resize_z / clamp_step / ground
│   │   ├── heightmap.odin        ← heightmap_from_image_rgba (R/255)
│   │   ├── png16.odin            ← 16-bit PNG read/write
│   │   ├── image_utils.odin      ← load_image_rgba via vendor:stb/image
│   │   ├── flat_idx.odin         ← flat_idx(y, x, width)
│   │   ├── bricks.odin           ← presets + shared wedge census
│   │   ├── bls_writer.odin       ← CRLF writer, 64-line palette, positions
│   │   ├── biome.odin            ← 28 palettes + companions + classify + RNG
│   │   ├── procgen.odin          ← procedural height/biome generation (Make tab)
│   │   ├── flora.odin            ← flora scatter params/placement
│   │   ├── habitat.odin          ← per-biome/asset habitat rules
│   │   ├── paths.odin            ← per-user presets/output paths + env override
│   │   ├── version.odin          ← VERSION file -> app_version()
│   │   └── presets.odin          ← JSON Settings save/load/list/delete
│   └── resources/                ← shipped defaults (canvas/colormap/colorset/icon)
├── heightmap2bls/                ← design notes (DECISIONS + ADDON_CHECK,
│                                    BIOME_BLEND, BIOME_LOGIC, CANVAS_VIEW,
│                                    CAVES, COLOR_FX, COLORSET_GEN, CROP_PREVIEW,
│                                    EDITOR_TOOLS, EROSION_MASKS, FLORA_HABITAT,
│                                    FUZZ_HARNESS, HEIGHT_CURVE,
│                                    HEIGHTMAP_ONLY_COLOURS, LOD_BUDGET,
│                                    MODTER_TILING, OUTPUT_EXTRAS, PLAYABILITY,
│                                    RAMP_EDITOR, RIVERS_LAKES, STAMP_LIBRARY,
│                                    UPDATE_CHECK, WATER_LEVEL)
├── brickpacks/                   ← Blockland add-ons the non-default presets need
│   ├── Brick_4n8brickH.zip       ← Mini preset (4x4/8x8 5brick)
│   ├── Brick_4n8brickT.zip       ← MiniTall preset (4x4/8x8 30brick)
│   └── Brick_ModTer_*.zip        ← ModTerLayered/ModTerFull (Basic, Ramps, 4x)
├── testdata/                     ← format ground truth (§13)
│   ├── brickparams.bls           ← 2.6 KB, tiny hand-made parameter test save
│   └── Blockland Sign.bls        ← 5.4 KB, real save, empty description
├── docs/                         ← cli.md, gui-layout.md, screenshot.png
├── scripts/                      ← repeatable commands (index: scripts/README.md)
├── README.md                     ← user-facing quickstart + first steps
├── CONTRIBUTING.md               ← human workflow/conventions (defers here)
├── slopdev/res/                  ← large test maps (4033² etc., outside the repo)
└── AGENTS.md                     ← this file (agent rulebook)
```

**User state lives outside the tree** (see §2): presets and the last-session
autosave in `<config>/hm2bls2/presets/`, the GUI's default output in
`<Documents>/hm2bls2/map.bls`. `hm2bls/presets/` and `hm2bls/out/` remain
gitignored as legacy locations older builds wrote to.

**Context-safety rule: NEVER `cat`/read a whole `.bls` file.** They are up to 12 MB
(hundreds of thousands of lines) and will wipe the context window. Use
`head`/`sed -n 'A,Bp'`/`tail`/`grep -m1`/`wc -l` only.

## 4. The .bls file format (VERIFIED against real saves + `brickadia/bl_save` parser)

Plain text, **CP1252/ISO-8859-1** encoding, **CRLF (`\r\n`) line endings** (the Python
reference only produced CRLF because Python on Windows translates `\n` → `\r\n` in text
mode; our writer must emit `\r\n` explicitly, always, in binary mode).

Structure, exactly:

```
Line 1:  This is a Blockland save file.  You probably shouldn't modify it cause you'll screw it up.
Line 2:  <N>                                  ← description line count (integer)
Lines:   <N description lines>                ← e.g. "Author: Anybody", or one empty line
64 lines: <r> <g> <b> <a>                     ← the colourset, %.6f each, values 0.0–1.0,
                                                ALWAYS exactly 64 lines; pad unused slots
                                                with: 1.000000 0.000000 1.000000 0.000000
Next:    Linecount <B>                        ← brick count B (exactly once, first brick-section line)
Then:    <B brick lines, each optionally followed by "+-" extra lines>
```

Header line 1 (two spaces after the first period):

```
This is a Blockland save file.  You probably shouldn't modify it cause you'll screw it up.
```

Description escaping (only relevant if user text may contain special chars):
`\` → `\\`, `"` → `\"` (verified: `Made by Alexander \"ACM\" Cowie.`), `\n` escape
sequences for multi-line. Simplest safe output: one single-line description with `\` and
`"` escaped, count = 1.

### Brick line

```
<uiName><space>" <x> <y> <z> <angle> <isBaseplate> <colorIndex> <print> <colorFx> <shapeFx> <raycast> <collision> <render>
```

- Everything **before the first `"`** is the uiName (may contain spaces, even non-ASCII
  like `-45° Ramp 2x`; the parser splits on the first quote character).
- Exactly one space after the `"` (the print field's leading space), then 12 fields.
- `print` is a bare word (texture/print name) or **empty** — an empty print produces a
  visible **double space** between `colorIndex` and `colorFx` (normal, real saves do this).
- Verified real examples (`\r` stripped):

  ```
  16x32 Base" 28 26.5 0.1 3 1 51  0 0 1 1 1
  2x2x5" 72.5 90 1.5 0 1 0  0 0 1 1 1
  -45° Ramp 2x" 72.5 64 0.3 2 1 8  0 0 1 1 1
  ```

- Extra-data lines start with `+-` and belong to the brick directly above, e.g.
  `+-OWNER 999999` (optional; the reference tool always writes it: owner = BL_ID).
  Verified against real saves (`Blockland Sign.bls`, `Apartment.bls`, `Cottage.bls`):
  they ship ZERO `+-` lines and load fine, so ownerless (public) bricks are valid.
  Our writer omits OWNER lines by default (GUI checkbox opts back in).
- Field semantics: `angle` 0–3 (90° steps); `isBaseplate` 0/1; `colorIndex` 0–63;
  `colorFx`/`shapeFx` 0 (0 = none; 1/2 metallic, 3 glow for colorFx); last three are
  raycast/collision/render flags, normally `1 1 1`.

For our tool each brick line looks like:

```
1x1x5" 12.50 8.00 28.3 0 0 19  0 0 1 1 1
+-OWNER 999999
```

## 5. Coordinate system (VERIFIED against real saves)

- Position `<x> <y> <z>` is the **centre** of the brick in all three axes.
  - Verified: `2x2" 72.5 65 0.3` adjacent to `2x2" 72.5 66 0.3` → a 2x2 brick occupies
    1.0 world unit → **1 stud = 0.5 world units** → an `N×M` brick = `N/2 × M/2` units.
- **1 plate = 0.2 units**, **1 standard brick = 3 plates = 0.6 units**.
  - Verified: `2x2` (3 plates) resting on ground → `z = 0.3`; `2x2x3` (9 plates) → `z = 0.9`;
    `2x2x5` (15 plates) → `z = 1.5`; baseplate (1 plate) → `z = 0.1`.
- General z formula (matches the reference tool):
  **`z = 0.2 × h_bottom_plates + 0.1 × shape_z_plates`**
  (for a 15-plate tower: `z = 0.2·h + 1.5`).
- Terrain grid convention: **1 heightmap pixel = 1 stud = 0.5 world units** (a 1×1 brick
  column per pixel). For a brick covering pixel columns `[c, c+W)`, rows `[r, r+H)`:
  - `x = 0.5·c + 0.25·W` (centre of the covered span),
  - `y = 0.5·r + 0.25·H`,
  - uniform offsets are harmless (whole-map shift); what matters is the 0.5-unit pitch so
    columns tile exactly.
- ⚠ **Image columns run opposite to world +X.** With the map upright in game
  (camera looking along `-Y`), screen-right is `-X`, so emitting straight from image
  columns mirrors every map horizontally — observed in game with a 4033² photo map on
  2026-12-08. `generate()` therefore mirrors the height and colour grids once, right
  after they are built (`mirror_columns` in `pipeline.odin`); gapfill, the wedge/ramp
  census, optimize, flora and emit all run in game orientation afterwards. The paint
  editor and the 3D preview keep the unmirrored grid — both read like the source image
  on screen, which is why the flip was invisible in the app.
- ⚠ The original Python tool's hand-tuned position formulas (`set_pos` / `set_pos_large`)
  are internally inconsistent by ±0.25 units between brick sizes — do not copy them
  verbatim; implement the clean rules above. Its demo maps tile correctly (8x8 centres
  spaced 4 units, 4x4 spaced 2 units) — that is the behaviour to reproduce. The old
  project lives at https://github.com/etpcdev/heightmap2bls, not in this repo.

## 6. Colourset file format (input)

Text file, one colour per line: `r g b a` (4 whitespace-separated numbers).

- Values either **0–1 floats** or **0–255 integers** (if any component of a line > 1,
  divide all four by 255 — per-line decision in the reference; simplest: per-line).
- Group headers like `DIV:Standard`, `DIV: Bold`, `DIV: Sepia` — **must be skipped**.
  (Reference bug: it checks `"DIV" in line.split()` which does NOT match `"DIV:Standard"`
  and crashes. Fix: skip any line whose first whitespace token starts with `DIV`.)
- Blank lines separate groups (cosmetic; skip).
- Colours are flattened in file order → this flat index (0…63) is the `colorIndex` used in
  brick lines and the palette order in the save.
- Must yield **≤ 64 colours**; the save always writes exactly 64 (pad the rest with
  `1.000000 0.000000 1.000000 0.000000`).
- Bundled default: `hm2bls/resources/colorset_default.txt` (Blockland default, mixes
  float and 0–255 lines). Grooved coloursets parse the same way.

## 7. Colour mapping (pixel colour → colourset index)

- Normalise pixel RGBA to 0–1, find colourset entry minimising **Euclidean distance in
  RGBA** (the reference includes alpha; keep parity — colourmap alpha is usually 1.0,
  colourset alpha sometimes 0.7/0.69).
- Performance: hash-map cache keyed by the quantised/packed pixel colour → index
  (colormaps have few unique colours vs millions of pixels). Do NOT rescan 64 entries
  per pixel without a cache.
- The mapped index is what goes into each brick's `colorIndex` field.

## 8. Pipeline (feature set inherited from the original Python tool; all are GUI controls)

Order (the old tool's script is at https://github.com/etpcdev/heightmap2bls):

1. **Load heightmap** (greyscale; R channel → height 0–255; force RGBA via stb).
2. **Resize both images** to target W×H if requested (bicubic in reference;
   `stbi.resize_uint8` in existing `load_image_rgba` is fine).
   - ⚠ Reference axis quirk: its `-x` = image *height/rows*, `-y` = image *width/cols*.
     Do NOT copy this; GUI fields are plain Width/Height.
3. **Load colourmap** (same target size as heightmap).
4. **Load colourset** (§6) and **map colours** (§7) → per-pixel `colorIndex`.
5. **resize_z (-z)**: stretch heights so the range spans Z plates above minimum:
   `h = min + (h−min)/(max−min) × Z`, then round to integer plates.
6. **clamp_step**: round heights to nearest multiple of `step` (1 = plate precision,
   3 = brick-aligned terrain).
7. **ground**: subtract global min so the lowest column sits at plate 0.
8. **gapfill**: for each column, compare with its 4 neighbours; if a drop to a lower
   neighbour exceeds the tower brick height (15 plates for shape [1,1,15]), the column
   gets `ceil(gap / 15)` stacked towers so cliff walls are solid.
   (Reference writes full extra towers even for 1-plate gaps → inefficient; acceptable
   parity, but a `ceil`-based floor of extra plates is a possible improvement.)
9. **optimize**: merge uniform blocks of identical height+colour into the *large* brick
   from the brick file. Block size **must equal the large brick's pixel footprint**
   (studs = pixels: 2x2 brick → 2×2 pixels, 8x8 → 8×8).
   (Reference bug: it always merges 2×2 regardless of brick size — mismatched with the
   terrain brick files. Do not copy.)
10. **Emit bricks**: per column, stack of towers (count from step 8), top tower's bottom
    at `h` plates, centre per §5 z-formula; `angle 0`, `is_baseplate 0`, print empty,
    fx 0, `1 1 1`, `+-OWNER <blid>`.
11. **Write file** (§4): header, description, 64 colours, `Linecount`, bricks.
    Brick count must equal the number of brick lines exactly.

Brick files (JSON) — keep the reference schema (or hardcode both presets):

```json
{"bricks":[
  {"ui_name":"1x1x5", "shape":[1,1,15], "offset":[0,0],  "is_baseplate":0, "print_id":"",
   "color_fx_id":0, "shape_fx_id":0, "raycasting":1, "colliding":1, "rendering":1},
  {"ui_name":"2x2x5", "shape":[2,2,15], "offset":[0.5,0.5], ...}
]}
```

- First entry = small brick (per-pixel), second = large brick (merged blocks).
- Presets: **default** `1x1x5`/`2x2x5` (no add-on needed — reference calls these the
  "default bricks"); **miniterrain add-on** `4x4 5brick`/`8x8 5brick`
  (`Brick_4n8brickH.zip` in `brickpacks/`); **miniterrain tall** `4x4 30brick`/
  `8x8 30brick` (`Brick_4n8brickT.zip`). ModTer presets need `Brick_ModTer_*.zip`.
  `shape` = [studsX, studsY, platesZ]; studs = pixel footprint.
- **ModTer Full is a tiler, not a per-size cube preset** (`utils/modter_tile.odin`):
  1 px = 4 studs at every granularity, the vertical quantum is fixed at 10 plates,
  and Granularity 4..64 is the base cell / minimum footprint; larger bricks are
  auto-merged wherever the surface is uniform. Smoothing (0..20 passes,
  `modter_smooth`) averages the surface before tiling. `--cell` is the Layered cell size
  and the Full granularity alias. Layered keeps its per-cell step. Corners are
  base-size only (no corner merging): CornerA on exact diagonal/convex geometry,
  CornerB on pits/notches, skewed pairs stay cubes. The coverage invariants and
  piece decode live in `heightmap2bls/MODTER_TILING.md`.

## 9. Code map (current state — the §3 tree is authoritative)

- Conversion logic is GUI-independent pure `utils` procs (pipeline,
  preview, colorset, colorset_gen, colormap, canvas_view, heights,
  heightmap, bricks, bls_writer, modter_tile, modter_geom, material,
  color_fx, lod, budget, height_curve, biome, procgen, flora, habitat,
  paths, png16, presets), so it is smoke-tested
  headlessly through the CLI. `asset2bls/` is the brick-built prop/flora
  library used by the Flora post-process; it has no GUI or pipeline deps.
- GUI state lives in `gui.App`; settings round-trip through
  `hm.Settings` JSON (`presets.odin`, version-tagged, v1 files still load).
- Text: every draw/measure goes through `ftext`/`fmeasure`
  (`widgets.odin`), which use the frame font from `font.odin`.
- Build: `odin build hm2bls -out:<path>` from the project root;
  `odin check hm2bls` for fast type-checking. No `odin.mod` required
  (package directory is enough).

## 10. Original Python reference (history — NOT vendored in this repo)

The predecessor lives at **https://github.com/etpcdev/heightmap2bls** and is kept
for provenance only: every behaviour we need is ported and specified in this file
(§4–§8), so do not add it back or port from it. Its structure was:
`blsutils.py` (colourset parse + nearest match + 64-line writer, brick line
assembly), `maps.py` (load/resize/resize_z/clamp_step/ground),
`__init__.py` (gapfill/optimize/create_save). All of it is now `utils/` here.

Bugs that existed there and are fixed here (kept as provenance):

1. colourset `DIV` line check crashes on `DIV:Standard` (§6);
2. optimize merges 2×2 regardless of the large brick's footprint (§8.9);
3. position formulas inconsistent between brick sizes by ±0.25 (§5);
4. `-x`/`-y` axis naming inverted (§8.2);
5. writes `\n` only on Linux (§4 — must be `\r\n`);
6. `set_pos`/`set_pos_large` offsets hand-tuned per brick file.

Historical usage docs are in that project's README; nothing here depends on it.

## 11. Performance / practical limits

- Brick line ≈ **64 bytes** incl. OWNER line (measured: 8.7 MB / 137 443 bricks).
- Reference demo maps ≈ 137 k bricks (OK). A full-res 4033×4033 heightmap would be
  **16 M bricks ≈ 1 GB — insane**; the GUI must warn and suggest downscaling
  (typical good maps: 128×128 … 512×512 → 16 k … 262 k bricks).
- Generation: stream brick lines into an in-memory buffer (`bytes.Buffer`), then write
  header + `Linecount` + buffer in one pass (count is known after the buffer is built).
- Colour mapping with a cache (§7) makes even 16 M-pixel maps fast.

## 12. GUI layout (raylib, as built)

Reference moved to `docs/gui-layout.md` (panels, previews, paint column,
shortcuts). Read it when changing layout.

## 13. Testing / validation (glass-box pattern)

1. `odin check hm2bls` fast; `odin build hm2bls` for full build.
2. Headless `odin run .tmp_*` harnesses (removed after): determinism,
   override seams, byte/parity proofs, guard boundaries, preset round-trips.
   Prefer the CLI (`odin build hm2bls/cli -out:hm2bls/hm2bls-cli`, then
   `gen`/`make`/`paint`) for non-visual tests: same coverage with no
   temp code, plus `--times` stage breakdowns and scriptable sweeps.
3. Structural checks on generated saves (shell): line 1 exact header; line 2 =
   desc count; 64 colour lines; `Linecount N`; every brick line has 12 fields
   after `"`; file reports CRLF (`file` → "with CRLF line terminators").
4. Compare structure against `testdata/brickparams.bls` (tiny) and
   `testdata/Blockland Sign.bls` (both real saves).
5. In-game smoke test: write the output directly into the game's
   `saves/` folder (e.g. `.../Blockland/saves/map.bls`) while the game is running, then
   reload the save to hot-swap without restarting.
6. GUI smoke: window runs and exits clean (scan the raylib log for errors),
   then user verifies in-app before merge.
7. Determinism: same inputs → byte-identical output (helps regression testing).
8. Repro before fix: when a bug is suspected in one layer, write the
   failing headless repro FIRST and confirm it points at the right
   layer before changing code. Fixing the wrong layer cost a full
   dead-end branch once (the "lasso" breakage was hole-fill + float flow).
9. Proof asserts over hand-computed pixels: prefer invariants
   (determinism, byte-identical reruns, sum-preservation, reference
   diffs) over hand-placed expected pixel values — hand-computed
   expectations were wrong three times in a single session.
10. No full-coverage suite gate (deliberate): visual features are judged
    by eye-test, so the mandatory bar is the fixed pre-PR gate (§17) +
    headless proofs for every touched area, not a green-everything run.
    Deliberate output changes are noted as such in the PR body; nothing
    red or unverified merges without explicit user approval.
11. Repeat commands live in `scripts/` (boring bash, stock tools only):
    the third time a command is typed, it earns a script. The set is
    catalogued in `scripts/README.md` (one line each, with paths for
    stragglers living outside `scripts/`) — read the index before
    retyping any multi-step command, and update it on add/remove.
    One-off greps/reads stay inline — scripts are for repeats, and
    every script is proven (pass + fail directions) before it lands.


### Headless CLI (`hm2bls/cli`, no raylib — the route for non-visual tests)

Full reference (every subcommand, flag, exit code, parity proof) lives in
`docs/cli.md`. Build: `odin build hm2bls/cli -out:hm2bls/hm2bls-cli`.

### Windows cross-build workflow (Linux host, no VM)

Run this whenever a change ships to Windows (full recipe in §2):

```
scripts/build-raylib-win.sh    # once per Odin install: static-CRT raylib 6.2
scripts/cross-windows.sh       # -> hm2bls/hm2bls.exe, hm2bls/hm2bls-cli.exe
scripts/check-win-wine.sh      # the gate: without it the exes are unproven
```

`check-win-wine.sh` runs under wine + Xvfb and must print all `ok:`:

- CLI `--version` answers (`0.1.0` at time of writing);
- the fixed 128×128 `gen` from shipped resources hashes exactly
  `1cb4e87b455eb70a1fab8085db9f77718981ed22913078caf897a5d3f990d298`
  (the Linux build's hash — a mismatch is a real bug, not noise);
- `savecheck.sh` passes 7/7 on that output;
- the GUI runs a 30 s headless smoke with no error signatures.

`cross-windows.sh` additionally proves self-containment: `objdump -p` must show
only OS DLLs for the GUI (no `VCRUNTIME*`/ucrt/raylib/MSVCP) and it refuses a
`/MD` raylib.lib. The GUI intentionally links `libcmt` (Odin passes
`/NODEFAULTLIB:libcmt`; see §2) — treat a GUI-only failure as CRT suspicion.

Still not covered here (Windows agent's job): real mouse/keyboard interaction
(Xvfb + wine has no window-manager focus, synthetic input is dropped), a native
Windows rebuild, and in-game save load. The `.bls` bytes themselves are proven
platform-independent by the hash above.

## 15. Local toolchain notes (Odin `dev-2026-12-nightly:709b1cf` — syntax differs from older Odin!)

Verified against the bundled stdlib/vendor code. Do NOT write old-style Odin:

- **Boolean operators are C-style**: `!`, `&&`, `||`. The words `not`, `and`, `or`
  are **not** keywords anymore.
- **Constants**: `NAME :: literal` (no type, no `=`), e.g. `VERSION_MAJOR :: 6`;
  typed via literal conversion: `X :: int(5)`, `col :: rl.Color{24, 25, 29, 255}`.
  There is no `NAME :: type = value` form.
- **`const` keyword is gone** — use `:=` for local variables (constness is implicit;
  the compiler enforces it where the value is constant).
- **Global/struct declarations: one declarator per line, trailing commas**:
  `a: string,` `b: int,` — never `a, b: T`.
- **No struct field default values** (`step: int = 1` is illegal) — set defaults in
  the constructor proc.
- Composite literals use no space: `rl.Image{...}`, positional for C structs:
  `rl.Vector2{ox, oy}`.
- Multi-declarator proc parameter lists are fine: `proc(x, y: int)`.
- `odin check hm2bls` = fast parse/type check; `odin build hm2bls -out:<path>` full build.
- **Killing the test binary**: always `pkill -x eye_bin` — `pkill -f
  eye_bin` matches the caller's own shell command line and kills it too.

## 16. Progress log

Retired 2026-12-07. No per-entry log is kept: the record is `git log`,
the PR bodies, and the one-line shipped entries in `ROADMAP.md`. Old
entries: `git show 8011532:progress/` (the last commit that had them).

## 17. Git workflow (local repo at the project root, branch `main`)

- The repo tracks everything (code, `brickpacks/`, `testdata/`).
  Ignored (see `.gitignore`): regenerable outputs (legacy `hm2bls/out/`),
  `__pycache__`, locally built binaries, editor junk.
- `main` must always build (`odin check hm2bls` clean) and generate valid saves.
- New features and fixes are developed on short-lived branches
  (`feat/<name>`, `fix/<name>`) cut from `main`.
- Push every feature/fix branch to origin (`git push -u origin
  <branch>`) so work is visible to collaborators and backed up — this
  applies whether the branch is driven by a human or by the main
  agent. One branch per person per task, never commit on someone
  else's branch without asking. Sync before branching (`checkout main
  && pull`); rebase a drifting branch onto `main` rather than merging
  `main` into it. Never force-push `main` (or anyone else's branch).
- Subagent scratch (`scratch/<task>`, `agent/<task>`) is disposable
  and local-only: never pushed, deleted when done. Subagents never
  touch `main`, never push, never merge — the main agent reviews the
  diff and carries anything worth keeping into the real (pushed) branch.
- **Default working mode: pre-plan, then delegate.** Any task larger
  than a single-file change is planned before code is touched: scope,
  file ownership, contracts between pieces, verification per slice.
  Independent slices go to subagents, each in its own git worktree with
  a local scratch branch and a bounded, spec-scoped task. The main agent
  integrates serially: review each diff, merge in dependency order,
  `odin check` after every promotion. Use a worktree whenever two agents
  would otherwise share a working tree. Working alone is the exception:
  one file, or steps that cannot run in parallel.
  - Same-file conflicts are avoided by construction: new logic in new
    files where possible, a single writer for any shared file, narrow
    interfaces fixed before parallel implementation.
  - Contracts state timing as well as shape: write down WHEN derived
    state refreshes (e.g. "moving Feather re-bakes the pending float"),
    not just proc signatures — a control that only baked at capture
    shipped dead because its timing was unspecified.
- Dev binaries are untracked build artifacts: build with
  `odin build hm2bls -out:<name>` beside AGENTS.md or into `hm2bls/`
  (both ignored); the app locates `hm2bls/resources/` from its own path,
  never from the working directory. Never commit a binary.
- User-facing docs: `README.md` (download → run → first steps) and
  `CONTRIBUTING.md` (human workflow). Keep them in sync when install paths,
  presets, controls or gates change; they defer to this file for agent rules.
- A branch merges to `main` only after it is tested and working, via a
  GitHub PR (`gh pr create`). Pre-PR gate: `scripts/check.sh --build`,
  `scripts/savecheck.sh` on every affected save (headless generation
  for each affected preset), and `scripts/smoke.sh` for GUI changes.
  Then fill `.github/pull_request_template.md`: proofs, eye-test verdict
  verbatim (negative verdicts included), and the regressions section.
  Anything red or unverified needs explicit user approval before merge.
  PRs are accepted only by a human: never self-merged by the author,
  human or agent. The agent opens the PR and stops. `gh` setup: `sudo
  pacman -S github-cli`, then `gh auth login` (`gh` never touches your
  git config). Delete the branch (local + remote) after merge.
- Commit after each completed piece of work with a descriptive message;
  never commit a red tree. Pre-commit gate (every commit): capture proof
  output to a file and check `$?` (pipes through `tail` mask failures;
  use `set -o pipefail` or log-then-tail), and `git status --porcelain`
  must show no `eye_bin`, `smoke_*`, or `.tmp_*` artifacts (ignored
  build/scratch files, never committed). Update the ROADMAP.md done line
  in the same commit as the change it describes.

### Releases (`scripts/release.sh`)

- `scripts/release.sh` — the release pipeline, in order: refuse a dirty tree
  (unless `--allow-dirty`), pick the tag, run the pre-PR gates
  (`check.sh --build`, `cross-windows.sh`, `check-win-wine.sh`), build Linux
  GUI+CLI natively, package both platforms as
  `hm2bls-<os>-x64-<tag>.{tar.gz,zip}` (layout: `bin/` + `hm2bls/resources/`,
  so resource lookup works unmodified), and write `RELEASE_NOTES.md`
  (artifacts + sha256, verification summary, changes since the previous tag,
  run instructions). Both archives also carry `addons/` with the five
  `brickpacks/*.zip` (plus a README mapping pack → preset), and the same
  packs are uploaded as standalone release assets.
- Two kinds, same pipeline:
  - **RC (default):** tag `v<X.Y.Z>-rc<N>` from `VERSION`, N bumped past every
    local/remote tag, published as a GitHub **prerelease**. The notes say it is
    not final.
  - **Final (`--final`):** tag `v<X.Y.Z>`, published as a normal (latest)
    release. Refused unless on `main` (override `--allow-branch` for a test
    run) and refused if the tag already exists — bump `VERSION` in its own
    commit first, so the final tag always matches a versioned tree.
- Default is a dry run into `/tmp/opencode/hm2bls-release/<tag>/`. Only
  `--publish` creates the GitHub release (`gh release create`, pinned to the
  current commit) with both assets. Tags are never reused.
- Verify the staged archives before publishing when the layout changed:
  unpack the tar/zip somewhere outside the repo and run `bin/hm2bls-cli
  --version` plus a GUI smoke — resources are found relative to `bin/`.
- Promoting an RC to final is a human call: the final release is cut from the
  merged `main`, with the same gates re-run.

## 18. Product roadmap

`ROADMAP.md` (project root) is the feature checklist: open items carry
full acceptance, done items are one line. Dropped ideas stay at its
bottom. Open choices awaiting a user call live in
`heightmap2bls/DECISIONS.md`, not the roadmap.

## 14. Out of scope / non-goals

- No terrain mesh output, no Brickadia `.brs`, no parsing of arbitrary existing saves
  (except optionally reading a colourset out of a save later — not required).
- No add-on downloading; the required packs ship in `brickpacks/` and in every
  release artifact's `addons/` folder.

