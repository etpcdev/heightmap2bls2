# AGENTS.md — heightmap2bls (Odin)

## 1. Goal

A fast, lightweight **terrain-authoring GUI program written in Odin** that converts:

1. a **2D heightmap** (greyscale image, R channel = height),
2. a corresponding **terrain colour image** (RGB(A)),
3. a **Blockland colourset file** (palette text file),

into a **valid Blockland `.bls` save file**, where the terrain is represented **as bricks in
game** (Blockland saves can only store bricks, not terrain meshes).

Beyond converting, it is a paintable editor: height/biome brushes sculpt
both images in-app with a live 3D voxel preview, named JSON presets
persist setups, and Generate consumes the edited grids directly.

The colour of every terrain pixel is mapped to the **closest colour in the colourset**
(nearest-neighbour), and the save file's embedded 64-colour palette is written from the
colourset so brick `color_index` values are valid.

## 2. Constraints

- **Odin only**, default/bundled dependencies (vendor libs from the Odin SDK are OK).
  Local toolchain: `odin` at `/usr/bin/odin`, SDK root `/usr/lib/odin/`.
- Vendored and available (verified): `vendor:stb/image`, `vendor:raylib`,
  `vendor:microui`, `vendor:nanovg`, `vendor:glfw`, `vendor:sdl2/sdl3`, `vendor:zlib`, …
- System X11/GL headers exist (`/usr/include/X11/Xlib.h`, `/usr/include/GL/gl.h`).
- **GUI: raylib, hand-rolled immediate-mode widgets** (label, button,
  textbox, checkbox, number field, slider, dropdown, checkbox rows).
- File picking uses **NATIVE system dialogs** (zenity, kdialog fallback,
  via `os.process_exec`; NOT an in-app browser).
- UI text uses the **system monospace font** (`fc-match monospace` on
  Linux, `%WINDIR%\Fonts` candidates on Windows, hardcoded fallbacks;
  raylib default font as last resort), loaded once at startup.
- No network access, no non-vendor packages, no Python runtime dependencies.

## 3. Project layout

```
slopdev/heightmap2bls/            ← project root
├── hm2bls/                       ← Odin package (working dir for builds)
│   ├── main.odin                 ← GUI entry point (run())
│   ├── gui/
│   │   ├── gui.odin              ← App state, panel/header layout, presets UI, Generate
│   │   ├── widgets.odin          ← immediate-mode widgets + theme + font helpers
│   │   ├── paint.odin            ← height/biome brush engine, editor pane, undo
│   │   ├── preview3d.odin        ← voxel worker, twin meshes, stats/overlay header
│   │   ├── dialog.odin           ← native file/folder dialogs (zenity/kdialog)
│   │   └── font.odin             ← system monospace lookup + load
│   ├── utils/
│   │   ├── pipeline.odin         ← generate (load/map/emit/write + Gen_Times)
│   │   ├── preview.odin          ← capped grid, estimates, stats, coverage, raw
│   │   ├── colorset.odin         ← flat + grouped (DIV columns) parsing
│   │   ├── colormap.odin         ← cached nearest-RGBA mapping
│   │   ├── heights.odin          ← resize_z / clamp_step / ground
│   │   ├── heightmap.odin        ← heightmap_from_image_rgba (R/255)
│   │   ├── image_utils.odin      ← load_image_rgba via vendor:stb/image
│   │   ├── flat_idx.odin         ← flat_idx(y, x, width)
│   │   ├── bricks.odin           ← presets + shared wedge census
│   │   ├── bls_writer.odin       ← CRLF writer, 64-line palette, positions
│   │   ├── biome.odin            ← 28 palettes + companions + classify + RNG
│   │   └── presets.odin          ← JSON Settings save/load/list/delete
│   ├── resources/                ← shipped defaults (canvas/colormap/colorset/icon)
│   ├── presets/                  ← gitignored user-local state (last.json + named)
│   └── out/                      ← gitignored default output dir (map.bls)
├── example/                      ← reference material (read-only reference!)
│   ├── heightmap2bls/            ← the author's 2-years-old Python reference implementation
│   │   ├── hm2bls.py             ← CLI (argparse) — feature list & flags
│   │   ├── hm2bls/{__init__,blsutils,maps}.py ← pipeline + BLS writer + colourset (see §10)
│   │   ├── res/default/{colorSet.txt,defaultBricks.json,colorMap.png}
│   │   ├── res/{terrainBricks.json,terrainTall.json,Brick_4n8brick*.zip,brickTemplate.json}
│   │   ├── demomaps/*.bls        ← outputs of the old tool (8–12 MB each)
│   │   └── README.md             ← usage docs of the reference tool
│   └── default_saves/*.bls       ← REAL game saves (ground truth for format verification)
│       ├── brickparams.bls       ← 2.6 KB, tiny hand-made parameter test save
│       ├── Blockland Sign.bls    ← 5.4 KB, real save, empty description
│       └── Apartment/Cottage/…   ← real saves, non-empty descriptions
├── slopdev/res/                  ← large test maps (4033² etc., outside the repo)
└── AGENTS.md                     ← this file
```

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
- ⚠ The example's hand-tuned position formulas (`x = shape.x·i/2` etc. in `set_pos` /
  `set_pos_large`) are internally inconsistent by ±0.25 units between brick sizes — do
  **not** copy them verbatim; implement the clean rules above. The example's *demo map
  outputs* do tile correctly (8x8 centres spaced 4 units, 4x4 spaced 2 units) — that is
  the behaviour to reproduce.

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
- Bundled defaults: `example/heightmap2bls/res/default/colorSet.txt` (Blockland default,
  mixes float and 0–255 lines) and `example/heightmap2bls/demomaps/colorSet.txt`.

## 7. Colour mapping (pixel colour → colourset index)

- Normalise pixel RGBA to 0–1, find colourset entry minimising **Euclidean distance in
  RGBA** (the reference includes alpha; keep parity — colourmap alpha is usually 1.0,
  colourset alpha sometimes 0.7/0.69).
- Performance: hash-map cache keyed by the quantised/packed pixel colour → index
  (colormaps have few unique colours vs millions of pixels). Do NOT rescan 64 entries
  per pixel without a cache.
- The mapped index is what goes into each brick's `colorIndex` field.

## 8. Pipeline (feature set — from the reference CLI, all become GUI controls)

Order (matches `example/heightmap2bls/hm2bls.py`):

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
  (Goldtits `Brick_4n8brickH.zip`, in `example/.../res/`). `shape` = [studsX, studsY,
  platesZ]; studs = pixel footprint.

## 9. Code map (current state — the §3 tree is authoritative)

- Conversion logic is GUI-independent pure `utils` procs (pipeline,
  preview, colorset, colormap, heights, bricks, bls_writer, biome,
  presets), so it is smoke-tested headlessly via temp harnesses.
- GUI state lives in `gui.App`; settings round-trip through
  `hm.Settings` JSON (`presets.odin`, version-tagged, v1 files still load).
- Text: every draw/measure goes through `ftext`/`fmeasure`
  (`widgets.odin`), which use the frame font from `font.odin`.
- Build: `odin build hm2bls -out:<path>` from the project root;
  `odin check hm2bls` for fast type-checking. No `odin.mod` required
  (package directory is enough).

## 10. Reference implementation notes (and its known bugs)

Read `example/heightmap2bls/hm2bls/{blsutils,maps,__init__}.py` for logic to port:

- `BLS_ColorSet` — colorset parsing + `map_colors()` nearest-match + `get_colorset()`
  (64-line writer with magenta padding).
- `BLS_Brick.get_brick()` — exact line assembly incl. the empty-print double space.
- `MapGenerator` — setup/gapfill/optimize/create_save loops.
- `maps.py` — load/resize/resize_z/clamp_step/ground.

Known bugs **not** to replicate:

1. colourset `DIV` line check crashes on `DIV:Standard` (§6);
2. optimize merges 2×2 regardless of the large brick's footprint (§8.9);
3. position formulas inconsistent between brick sizes by ±0.25 (§5);
4. `-x`/`-y` axis naming inverted (§8.2);
5. writes `\n` only on Linux (§4 — must be `\r\n`);
6. `set_pos`/`set_pos_large` offsets hand-tuned per brick file.

Reference usage docs: `example/heightmap2bls/README.md`.

## 11. Performance / practical limits

- Brick line ≈ **64 bytes** incl. OWNER line (measured: 8.7 MB / 137 443 bricks).
- Reference demo maps ≈ 137 k bricks (OK). A full-res 4033×4033 heightmap would be
  **16 M bricks ≈ 1 GB — insane**; the GUI must warn and suggest downscaling
  (typical good maps: 128×128 … 512×512 → 16 k … 262 k bricks).
- Generation: stream brick lines into an in-memory buffer (`bytes.Buffer`), then write
  header + `Linecount` + buffer in one pass (count is known after the buffer is built).
- Colour mapping with a cache (§7) makes even 16 M-pixel maps fast.

## 12. GUI layout (raylib, as built)

Single window (1200×936, widened when the paint editor docks):

- **Left panel — inputs:** file rows for [heightmap, colourmap, colours, output] each =
  text field + `...` button (NATIVE dialog) + Root shortcut where applicable.
  Brick preset radios (Default / Mini / MiniTall / ModTer Layered / ModTer Full),
  modTer cell/wedge/print controls, BL_ID, Width/Length/Max-height sliders with
  Auto + int-box override, Step, checkboxes: ground / gapfill / optimize / owner.
  **Generate** button, brick-count estimate + size, stage timings, status line.
  Preset strip above the previews: dropdown (modal, Default + saved), name box,
  Save/Del/Reset (Reset keeps loaded images).
- **Right — previews:** heightmap + colourmap slots on top (click to change,
  per-slot Reset restores the shipped default), live 3D voxel pane below
  (orbit/wheel/pan, Shade/Raw/Pal toggles, estimate + breakdown + terrain-stats
  header lines, palette overlay, cancellable worker rebuilds).
- **Paint editor column (docks right):** Height/Colour tabs sharing Size/Str
  rows; Height tools Raise/Lower/Smudge/Noise (brushes to 3000px, wheel sizes,
  stroke undo, PNG export); Colour palettes (28) with Scatter/Solid + auto-biome.
- Shortcuts: Ctrl+G generate, Ctrl+O heightmap picker, Ctrl+Z/Y paint undo/redo,
  Esc closes dropdown, else undocks the editor (never quits).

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
4. Compare structure against `example/default_saves/brickparams.bls` (tiny) and
   `Blockland Sign.bls`.
5. In-game smoke test (from reference README): write the output directly into the game's
   `saves/` folder (e.g. `.../Blockland/saves/map.bls`) while the game is running, then
   reload the save to hot-swap without restarting.
6. GUI smoke: window runs and exits clean (scan the raylib log for errors),
   then user verifies in-app before merge.
7. Determinism: same inputs → byte-identical output (helps regression testing).

### Headless CLI (`hm2bls/cli`, no raylib — the route for non-visual tests)

- Build: `odin build hm2bls/cli -out:hm2bls/hm2bls-cli` (binary gitignored).
  `odin check hm2bls` / GUI build are unaffected by the `cli/` subpackage.
- `gen --hm H --cm C --cs S --out O [opts]` — file-to-`.bls`. Flags mirror
  every Generate setting with GUI factory defaults: `--w/--l` (250, 0=native),
  `--z` (300, 0=no rescale), `--step` (1), `--blid` (999999),
  `--print` (Letters/-space), `--preset default|mini|minitall|layered|full`,
  `--ground/--no-ground` (off), `--gapfill/--no-gapfill` (on),
  `--optimize/--no-optimize` (off), `--owner/--no-owner` (off),
  `--wedges/--no-wedges` (on), `--cell 4|8|16|32|64` (8), `--times`.
- `make --cs S --out O [make opts] [gen opts]` — Make-tab mirror: procgen +
  synchronous biome paint + generate via the override seam (no worker, fixed
  seeds → byte-identical reruns). Adds `--theme NAME|N` (Grasslands),
  `--size` (512), `--seed` (1234), `--scale` (3), `--octaves` (4),
  `--erosion` (12), `--sea` (50), `--hm-out/--cm-out PNG` grid exports.
- `paint --hm H --out PNG [--theme NAME] [--seed N] [--times]` — heightmap
  straight to colormap PNG (biome-paint benchmark/inspection; default seed
  = fixed Auto-biome seed). `biomes` lists the 28 theme names + indices.
- `--times` prints stage breakdowns (`gen`: load/map/emit/write + wall;
  `make` adds procgen + paint norms/moisture/main; `paint` prints paint
  norms/moisture/main + png + wall).
- `--settings REF` loads a GUI Settings JSON as the base (preset NAME from
  the shared `hm2bls/presets/` folder, or a direct `.json`/path); explicit
  flags win. `--save-settings REF` writes the final opts the same way
  (round-trip is byte-identical). Headless runs take everything in the
  file including hm/cm paths (the GUI's keep-images rule is GUI-only).
- Exit codes: 0 ok, 1 run failure (message on stdout), 2 usage error.
- Parity: CLI output is byte-identical to GUI Generate given the same inputs
  (both call `hm.generate`; proven via harness `cmp`). Reference: 4033²
  Jungle `paint` = ~14.5s paint / ~18.5s wall (2026-10-13).

## 15. Local toolchain notes (Odin dev-2026-09 — syntax differs from older Odin!)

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

## 16. Progress log

- 2026-10-03: Research complete (BLS format verified against `example/default_saves/`).
  Basic raylib GUI skeleton written: `hm2bls/gui/widgets.odin` (button/checkbox/
  text_box/int_box immediate-mode widgets), `hm2bls/gui/gui.odin` (App state, layout,
  image previews), `hm2bls/main.odin` (entry point). Status: mid-syntax-port to the
  local Odin dev-2026-09 grammar; next: get `odin check hm2bls` clean, then
  `odin build`, then wire the conversion pipeline (colourset parsing, colour mapping,
  brick emission, .bls writer).
- 2026-10-10: GUI skeleton ported to dev-2026-09 grammar (`odin check` clean, build
  589 KB). Full conversion pipeline implemented in `hm2bls/utils/`: `colorset.odin`
  (§6, DIV-skip + per-line /255), `colormap.odin` (§7, cached nearest-RGBA),
  `heights.odin` (§8.5-7), `bricks.odin` (hardcoded default/miniterrain presets),
  `bls_writer.odin` (§4-5, CRLF, 64-line palette, centre-formula positions),
  `pipeline.odin` (§8, gapfill + footprint-correct optimize + 1M-pixel guard).
  `Generate` button wired. Validated headlessly at 64×64: header/desc/64 colours/
  `Linecount`/field counts/CRLF all pass, merged 2×2 bricks tile-aligned,
  byte-identical re-runs. Remaining GUI nice-to-haves (§12): brick-count estimate,
  mapped-colour preview tab.
- 2026-10-10 (2): Miniterrain post-mortem + fixes. The old model (1 px = 1 stud for
  every preset) placed 4-stud bricks on a 0.5-unit pitch -> 11,904 overlapping
  volume pairs per 64x64 map, which is why Blockland only planted ~7% of mini
  bricks. Corrected model: 1 pixel = 1 CELL = 1 small brick; cell pitch = half
  the small brick's stud footprint (1x1 -> 0.5, 4x4 -> 2.0). Optimize now merges
  (large/small)^2 cells via `merge_ratio` (2x2 for all shipped presets; the
  reference's hardcoded 2x2 merge was accidentally correct for its own files).
  New `Brick_Preset` enum: Default / Mini / Mini_Tall (terrainTall.json, 90-plate
  bricks). `+-OWNER` now opt-in (checkbox, default off): real saves prove
  ownerless bricks load as public, and there is NO file-level BLID field in the
  format. GUI: preset radio row, owner checkbox, native dialog (zenity/kdialog),
  Ctrl+V paste, per-frame temp reset. Revalidated: 0 overlaps, pitches 0.5/2.0,
  Linecount exact on all presets.
- 2026-10-10 (3): modTer fixes from in-game testing. Solid columns to plate 0
  (ground forced, gapfill subsumed); ramp rule corrected to upper-cell-descends
  with clockwise angle table; corners deferred (open-shell geometry needs
  in-game iteration); 1M-brick estimate guard; modTer settings section in GUI;
  default out/colorset point at the Blockland install.
- 2026-10-10 (4): modTer brickcount + coherence pass. Surface-solid floating
  towers + gapfill replace full columns (250x250 -> ~70k not ~250k bricks).
  Selectable cell size 4/8/16/32/64 (cells resampled from pixels, world scale
  constant); Steep ramps for exact 2-step drops (8/16/32); ramp rules tightened
  to exact steps with flank backing. Corners SKIPPED with proof: open-shell
  pieces hole in every downward configuration. Gapfill defaults on. Validated:
  synthetic 2-step cliff gives exact steep bricks at the right cells/angles;
  default preset still byte-identical.
- 2026-10-10 (5): slope compatibility. Low edges only seal against flat tops
  or same-direction continuations; flanks need solid cubes or identical
  siblings. Two-pass decide/refine in pipeline; proven no-cascade. Corners
  formally skipped (open shells hole in every downward config). Validated with
  staircase / T-junction / steep-chain synthetics plus real-map recheck.
- 2026-10-10 (6): Width/Length = brick counts on the plane for every preset
  (1px = 1 brick; modTer resampling removed); GUI label renamed; generation
  timer in status line. Voxel hole-finder: zero uncovered face-bands.
- 2026-10-10 (7): diagonal gapfill for modTer (cardinal-only left 16976
  diagonally-exposed under-bands up to 60 plates deep in the user's 250x250
  map; point-contacts are not faces so nothing else sealed them). Timer is now
  its own panel field; panel spacing loosened, window 1200x840.
- 2026-10-10 (8): panel overlap fixes from screenshot: file-row pitch 46,
  scissor-clipped text rendering, filename-only success status.
- 2026-10-10 (9): systematic panel rhythm (named ROW_* pitches, every label
  gets 18px clearance); window 1200x900.
- 2026-10-10 (10): feat/modter merged to main (a83be17): modTer 4/8/16/32/64
  presets with Full/Steep slopes, landing/flank + diagonal gapfill, timer
  field, panel rhythm, native dialogs. Validated: full brick loads in game,
  gaps resolved, panel overlaps fixed. Branch deleted; main clean.
- 2026-10-11 (11): slider controls for Width/Length/Max height/Step
  (merged to main, 153aa2e): new `slider_int` / `slider_num_row` widgets
  (drag + int_box override, thumb clamps for display); Auto checkbox per
  W/L/Z row (auto = value 0, restores last manual, defaults 250/250/300,
  also the new startup values); ranges W/L 16-1000, Z 10-1000, Step 1-30;
  BL_ID stays a plain box. Validated: check clean, build ok, headless
  Default (2848 bricks) + ModTer-8x (4096) gens pass header/64-colours/
  Linecount/12-fields/CRLF/determinism/zero-overlap checks, GUI runs
  1200x900 with no errors, user tested sliders in-app. Branch deleted;
  main clean.
- 2026-10-11 (12): res folder moved out of the repo to
  `slopdev/res/`; default heightmap/colormap paths now absolute. Merged
  to main via fix/res-path; old `hm2bls/res/` binaries untracked.
- 2026-10-11 (13): modTer wedges replace ramps (merged to main, 6428f77):
  layered cubes everywhere, `Nx Wedge` caps on convex outer corners only
  (pure single-pass rule + real in-bounds drop required; map corners always
  cubes); ramp/steep/corner code deleted. Angle table verified in game:
  face looks down -x-y at angle 0, clockwise convention (first cut had
  angles 1/3 swapped, fixed per screenshot check). Drive-by fix:
  native-size loads no longer resampled (stbir blurred 1:1, corrupted
  heights/colours). Validated headless (L-plateau / notch / calib
  synthetics, real-map 72 wedges, 0 overlaps, deterministic, GUI smoke
  clean) + user confirmed wedges in game. Branch deleted; main clean.
- 2026-10-11 (14): wedge backing cubes (merged to main, 16d7bcd):
  in-game testing showed see-through under bottom-layer wedges (open
  half-bottom + hollow under the slope face). Every wedge without filler
  below (stack count 1) now gets one backing cube in the band directly
  under it (verified backing never goes under the ground). Estimate guard
  counts the extra cubes exactly. Validated headless + user confirmed
  sealed in game. Branch deleted; main clean.
- 2026-10-11 (15): modTerFull phase 1 (merged to main, 0bfbccb):
  new ModTerFull preset beside renamed ModTerLayered (frozen); quarter-step
  surfaces (halves at 4x) with pieces hanging below the surface + one-step
  grounding lift; full fractional/steep piece table (byte-exact uiNames,
  4x halves only, 64x no steep); autotile pass 1 (flat/ramp/steep/wedge
  candidates on exact unit drops, strict uniform wedge toes) + pass 2 ramp
  landing/flank refine (no-cascade); wedge backing carried over (never
  below ground by construction); unrepresentable drops (5-7 quarters, no
  steep piece, concave corners) fall back to cubes. Validated headless
  (fractional staircase incl. steep, sub-step wedge + backing, flat
  fractional cubes, 4x halves, real map: 1658 Q1 + 404 Q2 + 109 Q3 cubes,
  252 Q1 ramps, 237 Q1 wedges, 0 overlaps, deterministic) + layered
  regression bit-identical in behavior (4096 cubes + 72 wedges) + GUI
  smoke + user confirmed ramps in game. Branch deleted; main clean.
  Next: phase 2 (Corners A-D) spec.
- 2026-10-11 (16): modTerFull phase 2 corners (merged to main, 2a1d4f1): decoded all four solids from .blb quads+normals (CA tetra tip
  open-bottom; CB concave fill closed; CC full pyramid closed; CD bowl
  closed); CC owns convex-uniform-toe (wedge kept for 4x sub-step), CB owns
  diagonal pits, CD scoops via relief-scored drain (pre-refine, mates like
  cubes — proven no-cascade single pass), CA benched as dominated with
  proof logged; corners table [4]x[5] (4x full-only, 64x no steep), shared
  wedge-diagonal angle mapping (calibration decides per variant); steep
  corners for exact-8 drops. Validated headless (CC/CB/CD ×4 angles,
  steep CC, 4x, real map: 229 CB + 237 CC + 3 CD + 252 ramps all Q1,
  0 overlaps, deterministic) + GUI smoke.
- 2026-10-11 (17): corner test round 1 (merged to main, 2a1d4f1): CB/CC
  angle tables confirmed in game; CD was the wrong brick for pockets —
  user put CornerA there (open half-bottom, needs backing like wedges).
  CA takes the pocket trigger (same angles, backed); CD benched with the
  mirror proof (pockets=CA, pits=CB, convex=CC; no distinct safe trigger
  left). Validated headless (CA x4 angles + backing, real map: 3 CA
  backed, 0 overlaps, deterministic) + GUI smoke. Needs: user screenshots
  of hm2bls/out/ca_calib_8x.bls in game.
- 2026-10-11 (18): crash fix (merged to main, 2a1d4f1): 250x250 Full
  gens crashed (SIGILL bounds trap). ASan: heap-use-after-free — the
  conditional `defer delete(top_*)` lines sat inside if-blocks, and Odin
  defers run at enclosing-BLOCK end, freeing the arrays instantly. Small
  maps survived by luck (freed memory not yet recycled). Fix: single
  function-scope `defer {}` block with nil guards; audited all other
  defers (all function-scoped, clean). Revalidated everything post-fix:
  corner asserts, 250x250 (67737 bricks, all families incl. CA Steep,
  0 overlaps, deterministic), ASan build clean, GUI smoke clean.
- 2026-10-12 (19): vertical wall slits (merged to main, 2a1d4f1): user screenshot showed green slits between tall Full columns.
  Root cause: gapfill counted full-step bands from the surface, but
  fractional tops are shorter, so columns bottomed out above low neighbours
  whenever drop remainder exceeded top-piece height. Fix: Full gapfill moved
  after top selection, counts from each column's actual piece bottom
  (reduces to classic formula for full-height tops; layered/default paths
  untouched). Also fixed `modter_corner_avail` ignoring the variant: it
  allowed 4x CC/CD 1/2h, which ship nowhere (RampsPack 1/2h stops at
  CornerB) — unplantable bricks. Verified with new seal checker (wall seal
  over 8-neighbourhood, overlaps, backing, ramp toes, uiName-vs-Server.cs):
  S1 regression test fails pre-fix (4 slits) passes post-fix; 250x250 Full
  8x: 74614 bricks, 0 defects, deterministic; 4x/16x clean; GUI smoke clean.
- 2026-10-12 (20): live 3D voxel preview + save-size readout (branch
  feat/voxel-preview, merged to main, 7b76327): right side keeps the heightmap/colormap
  pair on top with a 3D pane below. New `utils/preview.odin` recomputes a
  capped (128x128) height/colour grid with the real pipeline math
  (resize_z/clamp/ground/Full lift/colours) but no gapfill/autotile, so
  slopes show as steps; param edits set a key + 0.25 s cooldown instead of
  rebuilding per frame. New `gui/preview3d.odin` builds one merged
  vertex-coloured mesh (tops + step sides + edge skirts, MemAlloc'd so
  UnloadModel frees it) with orbit/wheel/pan camera, scissored to the pane.
  Size readout: live "~N bricks / ~X MiB" (preview stacks scaled to full
  res x measured sample line + exact header math) in the pane header, exact
  "name / X MiB (N bricks)" via os.stat after Generate. Validated: preview
  proc headless (Full 250x250 est 71460 vs actual 74614, ~4%; Default
  native-grid capped, est sane), format_bytes/hdr/line spot checks, ASan
  GUI run silent incl. forced-rebuild loop (~40 UnloadModel cycles),
  normal GUI smoke clean. Fixed own crash first: delete() on string-literal
  defaults (free of static memory) — fields now start empty with "--"
  fallbacks.
- 2026-10-12 (21): empty 3D viewport (branch feat/voxel-preview, merged to main, 7b76327):
  user saw no voxels; screenshot probe showed the pane + labels but zero
  terrain pixels despite a 254k-vert model. Two bugs in `gui/preview3d`:
  (a) hand-filled Mesh was never UploadMesh'd (GenMesh* uploads
  internally, manual meshes do not; vaoId stayed 0 so DrawModel bound
  nothing) — now explicit `rl.UploadMesh` before LoadModelFromMesh;
  (b) both X side-wall quads were wound backwards (cross-product check),
  culled from outside — reordered. Verified via screenshot harness (temp,
  since removed): terrain pixels present, camera framing correct.
- 2026-10-12 (22): preview pan + vertical scale (branch feat/voxel-preview, merged to main, 7b76327): right-drag vertical panning was inverted vs grab-the-world —
  flipped the sign of the d.y terms (horizontal untouched, was fine).
  Vertical world scale is now height * step / 3 via `voxel_y` (mesh tops,
  sides and camera framing all use it) instead of the true 0.2 plate pitch,
  which rendered wide maps nearly flat. Validated: check clean, GUI smoke
  silent.
- 2026-10-12 (23): 3D far-plane clipping (branch feat/voxel-preview, merged to main, 7b76327): large-cell maps (64x preview spans ~4096 units) were cut off
  in the distance — stock perspective far is 1000 units with no setter.
  `voxel_draw` now installs a custom projection (`rl.MatrixPerspective`
  via rlgl Get/SetMatrixProjection, restored before EndScissorMode) with
  far = dist*4 + span*2 (span stored as `pv_span` at upload) and adaptive
  near. Verified via temp screenshot harness at 64x Full: span 4096, dist
  4505, terrain bbox fills the pane, no cutoff.
- 2026-10-12 (24): 3D framing follow-ups (branch feat/voxel-preview, merged to main, 7b76327): (a) auto-fit had no margin (span*1.1 bled edge to edge at
  64x) — now span*1.6 / maxh*2+span*0.6; (b) the map rendered shifted
  with dead space right: glViewport stays full-window under BeginMode3D,
  so the target landed at the window centre, not the pane — now
  `rlgl.Viewport` is set to the pane (GL bottom-up coords) around the 3D
  block and restored after; (c) that same change blanked ALL 2D drawing:
  the projection "restore" captured state AFTER BeginMode3D, reinstalling
  perspective into the 2D path — now captured before. Verified via
  screenshot: panel + 2D previews + centred 64x map with margin.
- 2026-10-12 (25): classic preview too tall (branch feat/voxel-preview, merged to main, 7b76327): at the shared height*step/3 scale the narrow classic cells
  profiled like a wall next to modTer's panorama. `voxel_y` takes the
  preset now: classic renders another third (height*step/9), modTer keeps
  height*step/3. Verified via screenshot at Default: bbox centred within
  2% of pane centre.
- 2026-10-12 (26): modTer preview ~30-50% too tall (branch
  feat/voxel-preview, merged to main, 7b76327): modTer divisor 3 -> 4 (0.75x, inside the
  estimated range), classic stays /9. Verified headless: voxel_y(300)
  gives 75 modTer / 33.3 classic-step-1 / 100 classic-step-3, zero-step
  guard holds.
- 2026-10-12 (28): corner-seam hunt (branch feat/corner-seams, merged
  to main, ac5b586): user screenshot shows white triangular slits at
  slope corners; user confirms print-unrelated (geometry holes). Ruled
  out: plantability (all uiNames ship), volumes (seal 0 defects, incl.
  user's 64x map), shape table (0 mismatches all packs), topology
  variants (decoder sweep: identical every size/class). Landed:
  open-face chain-breaking passes (Full CA/wedge + layered wedge,
  monotone single-pass) as insurance — census proves facing open pairs
  occur ZERO times at 4/8/16/32/64 Full and Layered, so dormant.
  RESOLVED (branch feat/corner-edge-gapfill, merged to main, eec13d1):
  user clarified: vertical slits beside HIGHER neighbours of corner
  pieces — tall neighbours must fill to the corner PIECE BOTTOM, not
  just its surface (corner tops are partial-footprint, so stopping at
  the surface leaves a slit alongside the corner body). Fix: Full
  shape-aware gapfill targets top_pbottom (piece bottom) instead of
  heights (surface) whenever the lower neighbour's top is any corner
  (CA/CB/CC/CD); cubes/ramps/wedges keep the surface target,
  Layered/Default untouched. Tops selected before gapfill, so only
  filler cubes added: 64x 62574->63206, 8x 74614->80085, Linecount
  exact, deterministic. User confirmed sealed in game.
- 2026-10-12 (29): async voxel preview worker (branch
  feat/async-voxel-worker, merged to main, 0a550ec): GUI hung on
  every setting change (preview rebuild did stb loads + colour mapping
  + mesh build synchronously). Split voxel_upload into worker-side
  voxel_build_buffers (pure CPU: preview_compute + MemAlloc-filled
  vertex arrays, no GL calls) and main-side voxel_commit (UploadMesh +
  model swap + camera framing). Voxel_Job carries cloned param
  snapshots one way, grid + buffers back; default init_context gives
  the worker the heap allocator + a fresh auto-cleaned temp allocator.
  Max one worker (pv_busy gate); finish commits whatever lands (even
  stale, so buffers never leak) and relaunches when the key moved on;
  app_free joins + commits while GL is alive; 3D pane shows
  "rebuilding preview…" while busy. Validated: headless worker test on
  a real thread (32x32, 15246 verts), full-app run clean, ASan run with
  zero errors in our code (only system dbus exit-leaks), user confirms
  the hang is gone.
- 2026-10-12 (30): default colormap findings (no code change) +
  hm2bls/resources/white1x1.png (committed to main, 9094501): the
  pipeline already force-fits any-size colormap to the heightmap
  (proven: 64x64 hm + 16x32 cm -> 64x64, and 32x16 target -> 32x16).
  2D preview panes still show native sizes (cosmetic only).
- 2026-10-12 (32): exe-relative resources + preset labels (branch
  feat/exe-relative-res, merged to main, 57ff3ae): launching from any
  CWD broke all defaults (paths were CWD-relative). new_app now resolves
  the project root from os.args[0] (exe dir, else its parent — binary may
  sit beside AGENTS.md or in hm2bls/) and builds absolute resource paths;
  proven from / and hm2bls/. Preview clicks moved above the empty-slot
  early return (dead slots still open the picker). Root buttons relabelled
  BL Root (wider). Preset rows got real label bands (Default + 4n8 over
  Mini/MiniTall, ModTer line; in-gap labels overlapped at 16px font —
  measured, then banded with 4px clear, funded by slimmer Generate/timer).
  Load failures stamp loaded=path (no more per-frame stb error spam).
  Validated: multi-CWD launches, GUI smoke, user confirmed in app.
- 2026-10-12 (31): QoL batch (branch feat/qol-finders, merged to main,
  f6028c4): shipped resources (1x250 black->white heightmap_gradient.png,
  white1x1.png, colorset_default.txt copied from the example set,
  user-supplied icon.png as the window icon via SetWindowIcon) with new
  defaults pointing at them (out hm2bls/out/map.bls, kept under gitignore).
  Clickable 2D previews (hit-test opens the file dialog; manual rows
  untouched) with purpose titles ("Heightmap (terrain heights)" etc.,
  paths dropped from captions as redundant). Inline Root buttons on the
  Colorset/Output rows: one folder dialog anchors
  config/server/colorSet.txt or saves/map.bls via filepath.join (native
  separators; graceful status on Windows with no zenity/kdialog).
  Hardened along the way: saves-root OOB crash fixed (2-elem rel indexed
  at 2), root picks validated before accept (colorset must parse,
  saves needs saves/ + config/; messages echo the picked folder after a
  navigation slip sent base/ through), status line orange/green +
  truncated to the panel. Colormap autofit needed no change (already
  force-fits). Validated: default-chain headless gen (4096 bricks),
  GUI smoke on every iteration, user tested in app.

- 2026-10-12 (27): blank print default (merged to main, 538c11e). User's 2-brick save
  (`slopdev/res/map1.bls`, kept as ground truth — do NOT delete)
  shows the syntax: ground brick `... 0 ModTer/ground 0 0 1 1 1`,
  blank brick `... 0 Letters/-space 0 0 1 1 1`. The `-space` print
  ships in `Print_Letters_Default.zip` (their Add-Ons); required
  enabled for blank, like their hand-made save. `brick_line` takes a
  print (empty = byte-identical double space, classic untouched);
  `Generate_Params.print_name` flows to all 7 ModTer emit sites;
  GUI textbox in the ModTer section defaults heap-cloned
  `Letters/-space` (free-text = future per-biome prints need no new
  plumbing); estimate line-bytes include the print. Panel height kept
  net-zero by dropping two duplicate info lines ("%dx brick…" =
  params step line, "Full autotile…" = preset label). Validated:
  32x32 Full/Layered every brick line carries the print, classic all
  blank, deterministic, seal checker passes (regex taught the print
  field), GUI smoke + panel screenshot (no overlaps, status fits).
  Needs: user in-game confirm, then merge.

- 2026-10-12 (33): paintable heightmap editor (branch feat/paint-editor,
  merged to main, 87a7e33): docked editor column right of the preview
  area (window widens to fit, X/Esc undocks); tools Raise/Lower/Smudge/
  Noise with ring cursor, Size/Str slider+int-box rows, wheel = size,
  ctrl+wheel = strength, movement-only stamping (no hold-still buildup),
  stroke-coalesced undo/redo (Ctrl+Z/Y, depth scaled by image size),
  Export PNG (Save-As, source untouched), dirty-rect texture uploads;
  edits feed Generate + voxel worker via the hm_override seam (status
  marks "(edited)"); defaults now black canvas_1024.png + white1024.png
  (exe-relative); 3D preview gains baked face shading + Shade toggle.
  Validated: check clean, build ok, headless gens (incl. override-seam
  differential 4254 vs 4096 bricks), GUI smokes clean, user tested
  in-app incl. smudge/noise feel. Branch deleted; main clean.
  Next: biome brush on a fresh branch.

- 2026-10-12 (34): biome brush + auto-biome (branch feat/biome-brush,
  merged to main, dedb07f): Height/Colour tabs in the docked editor;
  28 real-RGB palettes (16 natural + 12 exotic: Mars, Burned, Ash,
  Alien jungle/desert, Fungal, Crystal, Lava, Toxic, Ice planet, Blood
  marsh, Graveyard) in `utils/biome.odin`, 2-column grid with tone dots;
  Scatter (weighted picks, strength = density) / Solid (dominant-tone
  lerp, strength = opacity) sharing Size/Str + wheel bindings;
  movement-only stamping, per-layer undo (Ctrl+Z targets the active
  tab), colour Export PNG, cm_override seam through generate +
  preview_compute + voxel worker (snapshot/clone/free), preview key
  gains cm_seq, Generate marks "(edited)" for either layer; new-colormap
  loads drop colour undo + free the old grid (fixed a leak); auto-biome
  themed on the selection (base + per-biome hi/st/lo companions),
  fixed-seed deterministic, one-undo revert, creates the grid when
  missing, status echoes the theme. Validated: check clean, build ok,
  headless (28/28 palettes resolve, weights sum 100, themed classify,
  RNG determinism, override gen + preview), GUI smokes clean, user
  tested in-app incl. Mars/Lava themed auto. Branch deleted; main
  clean. Next: colorset preview (P2) per user request.

- 2026-10-12 (35): JSON presets + session restore (branch feat/presets,
  merged to main, dac405e): `utils/presets.odin` (Settings struct,
  pretty JSON via core:encoding/json, sanitize/no-traversal names,
  recursive mkdir, sorted list minus reserved last, version-checked
  load); GUI preset strip in the preview header (dropdown + name box +
  Save/Del/Reset, wraps to two rows when the editor is docked);
  dropdown lists Default + saved, auto-loads on select, modal to
  presses (fixed a click-through that opened file dialogs under menu
  entries), Esc closes first; Reset restores factory defaults
  (extracted to apply_factory_defaults, shared with new_app);
  last.json autosaved on Generate + exit, silently restored on launch;
  presets/ gitignored. Validated: check clean, build ok, headless
  round-trip (all fields, sanitize, corrupt/missing fail clean,
  sorted list, delete), GUI smokes clean, user tested Save + dropdown
  select in-app. Branch deleted; main clean.

- 2026-10-12 (36): brick-limit indicator (branch feat/brick-limit,
  merged to main, 225d346): estimate line orange past 350k (+ "may
  be unstable on non-dedicated servers"), red past 1M (+ "exceeds the
  game brick limit"), exclusive boundaries headless-proven (350001 /
  1000001 flip), exact save size stays normal text via two-label draw
  with MeasureText offset, new col_danger theme colour, generation
  never blocked. Validated: check clean, build ok, GUI smoke clean,
  user verified colours in-app at large sizes. Branch deleted; main
  clean.

- 2026-10-12 (37): estimate breakdown (branch feat/estimate-breakdown,
  merged to main, f0700c4): third 3D-header line "top T · fill F ·
  back B" (dimmer, viewport shifted 40→58), parts sum to ~N by
  construction; shared modter_layered_wedges census in bricks.odin
  (trigger is scale-free, transfers exactly to capped grids), pipeline
  refactored to call it (20-config A/B byte-identical on a wedge map);
  preview keeps per-column stacks, backing counts unstacked wedge
  columns on Layered, 0 on classic (exact), absorbed into fill on Full
  (documented); classic totals bit-identical to before. Validated:
  check clean, build ok, headless 20/20 sum + back==0 classic +
  fill==0 gapfill-off + census tracks gapfill (40→26), GUI smokes
  clean incl. 4033 map, user verified in-app. Branch deleted; main
  clean.

- 2026-10-12 (38): terrain stats batch (branch feat/terrain-stats,
  merged to main, 173e5a0): Preview gains hist[16]/hmin/hmax/hmean/
  steep_pct/steep_drop computed on the final preview-grid heights;
  steep census mirrors the gapfill trigger incl. modTer diagonals
  (column-level exactness proven: 92/92 on a single-step cliff);
  4th 3D-header line with 16-bar sparkline (flat = one bar) +
  "h min-max · mean · steep %>drop", viewport shifted 58→76.
  Validated: check clean, build ok, headless flat/cliff invariants +
  binsum + correspondence, GUI smokes clean, user verified both items
  in-app. Branch deleted; main clean.

- 2026-10-12 (40): generate UX batch (branch feat/generate-ux, merged
  to main, 6397948): Gen_Times stage sink (load/mapping/emit/write,
  nil-safe) with timer-line breakdown + measured compact fallback;
  Ctrl+G generate / Ctrl+O heightmap picker with button/row labels;
  preflight fail-fast (paths, existence, loaded, empty, pixel + fresh
  estimate brick guards, one reason line); large-brushes roadmap item
  added per user (cap 200 inadequate for 4033 maps). Validated: check
  clean, build ok, headless timing accuracy (parts sum to wall) +
  nil-sink safety, GUI smokes clean incl. long active session, user
  approved all three in-app. Branch deleted; main clean.

- 2026-10-12 (39): colour insight batch (branch feat/colour-insight,
  merged to main, 786d6d0): grouped colorset parser (DIV columns,
  mirrors flat loader, proven headlessly 5 groups/36 slots); palette
  overlay bottom-left of the 3D viewport (Pal toggle default on, empty
  groups skipped, too-small pane hides it); coverage + top-3 dominants
  from the worker mapping (2-colour map → 2 slots, correct borders);
  raw twin mesh prebuilt in the worker with own buffers (no double-free,
  instant Raw swap, mapped fallback); twin VAOs confirmed side by side
  in smoke logs. Validated: check clean, build ok, headless groups +
  coverage + raw + sum invariant, GUI smokes clean, user approved all
  three in-app. Branch deleted; main clean.

- 2026-10-12 (41): large brushes (branch feat/large-brushes, merged
  to main, c1bc01c): PAINT_SIZE_MAX 200→3000, paint_wheel_step
  scales size/5 clamped 2..400 (~26 notches 12→1000, strength wheel
  unchanged). Validated: check clean, build ok, headless wheel steps +
  1000px dab on 4033 grid (3.1M px, ~0.09s), GUI smoke clean, user
  approved in-app. Branch deleted; main clean.

- 2026-10-12 (42): preview cancel (branch feat/preview-cancel, merged
  to main, 809d72b): atomic cancel flag on Voxel_Job (sync.atomic
  store on key change while busy, poll at 3 preview_compute phases +
  pre-mesh/pre-twin, buffers + key freed on abort, silent discard in
  voxel_finish, abort-before-join in app_free). Validated: check clean,
  build ok, headless pre-cancelled/mid-flight aborts + nil control,
  GUI smoke clean, user approved in-app. Branch deleted; main clean.

- 2026-10-12 (43): smudge optimize (branch feat/smudge-opt, merged
  to main, cae8b14): separable two-pass box blur with analytic
  counts (identical box incl. image-edge shrink, heap buffers),
  byte-identical output proven headlessly (0 diff bytes incl. border
  dab), ~10x faster (r=200: 95→10ms, r=500: 587→64ms/dab). Dual-kawase
  prototyped on the branch (5-tap down / 8-tap up pyramid, toggle
  default-on, v2 presets with v1 compat) and fully reverted per user
  verdict (4x slower than the box, no feel win; one-time last.json
  fallback to defaults). Validated: check clean, build ok, GUI smoke
  clean, user approved the box in-app. Branch deleted; main clean.

- 2026-10-12 (45): flat layer brush (branch feat/flat-brush,
  merged to main, ce253a1): fifth Height tool stamping a constant
  Z/255 plateau (hard disc, strength ignored, clamped, shared undo +
  override seam); Altitude slider row with Alt+wheel adjust. Validated:
  check clean, build ok, headless edge/overlap/clamp/undo proofs, GUI
  smoke clean, user approved in-app. Branch deleted; main clean.

- 2026-10-12 (46): nature brushes (branch feat/nature-brushes,
  merged to main, c363893): Disc/Blob/Ridge/Clust footprints for
  Raise/Lower/Noise (Smudge/Flat stay round), per-stroke dice in
  paint_begin_stroke, shared brush_weight helper. Validated: check
  clean, build ok, headless bounded/distinct/deterministic proofs, GUI
  smoke clean, user approved in-app. Branch deleted; main clean.

- 2026-10-14 (61): exotic world-gen environments (branch
  feat/exotic-worlds, merged to main): 10 new worlds (28–37: gas
  giant, cratered moon, coral atoll, mushroom, shattered, glass
  desert, storm, ember, crevasse, pillar forest) each reading its
  own type. New engine: seeded crater field + flow-band triangle
  field in procgen. Fixes from eye-tests: gas bands horizontal via
  band field, moon bowls deep/wide, atoll reef ring on slopes (flat
  sub-sea reads sand by shore override), pillar vegetated cliffs +
  forest shores, ember bright reorder (roll bell-bias: keep mid-cum
  entries dark), crevasse shores iced. UI: 38-row theme dropdown,
  folder-grouped biome picker (blue open / grey closed, scrollable,
  canvas reserve), Paint button → Editor. Proven: check clean,
  make reruns byte-identical, GUI builds + smokes clean, user
  eye-tested all 10 in-app (LGTM). Branch deleted; main clean.

- 2026-10-14 (60): biome quality parity (branch feat/biome-parity,
  merged to main): all 28 to trio craft, identity kept, engine
  untouched. Slice 1 (11 naturals: shores to Beach sand, caps white,
  Dunes crests self-sand; Volcanic/Scree already standard). Slice 2
  (Mars mesas self-rust + Canyon bands, Ash drifts grey to top, Lava
  full rework: base crust calmed 23→6% lava, active lava downhill via
  Volcanic lowlands/valleys, summits + caps dark self so no snowline
  shows, then veins back to 6% on user ask). Slice 3 (pre-screened
  all 9 remaining exotics via 256 Makes: 6 pass as-is; Fungal off
  Toxic lime + red-forward, Blood off Swamp green, Graveyard off
  Moor green). Recipe review: no changes (already bespoke). Proven:
  check clean, paint + make reruns byte-identical each iteration,
  PIL altitude-correlation (yellow-high zero, caps 98% down), GUI
  builds + smokes clean, user eye-tested every touched biome in-app
  (LGTM incl. "that'll do" on lava, "all looks good" final sweep).
  Branch deleted; main clean.

- 2026-10-14 (59): paint I/O + moisture follow-ups (branch
  feat/png-fast, merged to main): PNG exports force filter None +
  level 1 via declared stb globals (no vendor change, same both
  platforms) — 4033 png 3.1 → 1.8s AND file 45 → 35MB; pixels proven
  identical (level-8 vs fast PNGs gen byte-identical saves, rerun
  deterministic). Moisture PMAX 24 → 12 (output-changing, kept on
  user eye-test: "looks fine, a lot faster") — moisture 2.1 → 1.2s.
  4033 wall now ~4.4s (~73% off the 16.3s baseline). Branch deleted;
  main clean.

- 2026-10-14 (58): biome perf Slices 1–3 (branch feat/biome-perf,
  merged to main): all byte-identical, no quality compromise. Slice 1:
  precomputed pick thresholds + snowline early-out below SNOW_MIN
  (0.76). Slice 2: fused Horn/Laplacian/TPI stencil (17 reads vs 23,
  same float-op order) + clamp-free interior path. Slice 3: row-chunk
  threading over `os.get_processor_core_count()` (runtime count, never
  fixed; inline fallback; moisture + norms stay single-threaded).
  4033² Jungle wall 16.3 → 6.6s (~60% off; main 10.9 → 1.2s, now
  PNG/moisture-bound). Validated: check + CLI + GUI builds clean,
  4033 ×3 / 1024 / white ×3 / gradient ×3 / make-128 `cmp` clean
  (incl. repeat-run race check), GUI smokes clean, user eye-tested
  the trio twice in-app (LGTM). Branch deleted; main clean.

- 2026-10-14 (57): biome perf Phase 0 (branch feat/biome-perf,
  unmerged): permanent `Paint_Times` sink on `biome_paint` (trailing
  `times` param, default nil — old call sites untouched) + `paint
  --times` breakdown (norms/moisture/main/png/wall; `make --times`
  gains the paint split). Measured: 1024² norms 0.01 / moisture 0.06
  / main 0.65 / png 0.08 (wall 0.80s); 4033² Jungle norms 0.11 /
  moisture 2.1 / main 10.9 / png 3.1 (wall 16.2s). Verdict: the main
  loop is ~67% — moisture is not the prime suspect after all; Phase 1
  (stencil fusion, interior fast path, pick thresholds, snow/shore
  early-outs) attacks the loop. Validated: check clean, CLI + GUI
  builds ok, 1024² + 4033² deterministic (`cmp` byte-identical),
  GUI smoke clean. No output change (timing-only).

- 2026-10-13 (56): biome perf planning (no code): costed the
  `biome_paint` loop from source for the next branch. Prime suspect is
  moisture (2017² grid × 24 passes ≈ 97M cell visits at 4033²);
  per-pixel load is Horn + Laplacian + ring-TPI + two 3-octave fbm
  streams + roll hash + atan2/cos + shore ring. Plan agreed: Phase 0
  profile (temp breakdown norms/moisture/main/PNG on 1024² + 4033²),
  Phase 1 byte-identical (interior fast path, stencil fusion,
  precomputed pick thresholds, snow/shore early-outs), Phase 2
  output-changing only with user sign-off (sun dot-product, half-res
  fields, fewer octaves/passes, wider stride), Phase 3 optional row
  threading (moisture stays single-threaded). Reference: 4033² Jungle
  `paint` ≈ 14.5s paint / 18.5s wall.

- 2026-10-13 (55): CLI preset flags (branch feat/cli-settings,
  merged to main): `--settings` loads a GUI Settings JSON (preset NAME
  via the shared presets dir, or direct path) as the flag base, explicit
  flags winning via two-pass parse; `--save-settings` writes final opts
  back (GUI-compatible JSON). Caught own segfault first: `delete` on a
  temp-allocator arg slice. Validated: save→load round-trip byte-identical,
  flag-over-preset precedence, named-preset resolution, bad-load exit 2,
  make parity, GUI check clean. Branch deleted; main clean.

- 2026-10-13 (54): headless CLI (branch feat/cli, merged to main):
  `hm2bls/cli` package (no raylib): gen/make/paint/biomes subcommands
  covering every Generate + Make-tab setting with GUI factory defaults.
  Non-visual tests now go through the CLI (`hm2bls-cli`, built via
  `odin build hm2bls/cli`) instead of temp harnesses; `--times` gives
  stage breakdowns for perf tuning. Validated: CLI gen byte-identical
  to direct hm.generate, make/paint deterministic, usage errors exit 2,
  structure/CRLF checks pass, GUI check/build unaffected. Branch
  deleted; main clean.

- 2026-10-13 (53): biome terrain logic (branch feat/biome-logic,
  merged to main, 7ff900f): painter v2 in 6 slices — Horn slope tiers +
  aspect warmth + scree blend; curvature character (Laplacian + ring
  TPI, map-relative norms via strided prepass after absolute scales
  went blind on the 4033 map); snowline with relative shed; shoreline
  ring (percentile sea, tier-gated, MAXH ceiling); role companions
  (ridge/valley/flat/shore/snow, trio hand-tuned) + flat treatment +
  highland dry-shift; moisture-lite (half-res downhill relaxation).
  Drive-bys: Cancel buttons go red while busy; roadmap gains "Biome
  paint performance" (4033 auto-biome ~10s+). Validated: check clean,
  build ok, headless proofs per slice (determinism, byte-exact paths,
  trio 59-75% distinct), GUI smokes clean, user eye-tested all three
  showcase biomes ("all looking great"). Branch deleted; main clean.

- 2026-10-13 (52): async biome painting (branch feat/async-biome,
  merged to main, e9e5aef): worker-thread paint + Cancel toggles +
  stale-discard + preflight guard. Validated: check clean, build ok,
  headless byte/cancel/stale/preflight proofs, GUI smoke clean, user
  eye-tested ("works exactly as intended"). Branch deleted; main clean.

- 2026-10-13 (51): zones branch closed: user verdict "100x better"
  in-app, but the zoned painter hangs the GUI on large maps —
  roadmap gains "Async biome painting" (worker-thread paint,
  voxel-worker pattern). BIOME_LOGIC.md factors (curvature, aspect,
  moisture, snowline, shorelines, companions) still spec-only,
  none implemented. Main clean + pushed.

- 2026-10-13 (50): biome zones + File/Biome split (branch
  feat/autobiome-zones, merged to main, 318904a): zoned painter
  (bands/wandering borders/clumps, 67% coherence), separate biome layer
  with File|Biome source switch (Generate/preview/slot/undo follow it).
  Next milestone specced in hm2bls/BIOME_LOGIC.md (curvature, aspect,
  flatness, moisture, snowline, shorelines, role companions). Validated:
  check clean, build ok, headless determinism/coherence/undo proofs,
  GUI smoke clean, user eye-tested ("major improvement"). Branch
  deleted; main clean.

- 2026-10-13 (49): scrollable panel + static footer (branch
  fix/panel-height, merged to main, 3b3148f): left-panel settings
  scroll (wheel + draggable thumb under a scissor clip, clipped-out
  widgets ignore the mouse); Generate + timer + status pinned to a
  static 100px footer; window 1200x900 -> 1200x936. Validated: check
  clean, build ok, GUI smoke clean, user eye-tested incl. a 12-row
  dummy overflow (removed after). Branch deleted; main clean.

- 2026-10-12 (47): procedural map menu (branch feat/proc-menu,
  merged to main, c953cab): Make tab with Theme dropdown (28,
  modal), Seed+Dice, Size, Scale/Octaves/Erosion(droplets)/Sea
  sliders, Generate + one-press Undo; PROC_RECIPES landforms for all
  28 biomes (fBm/ridged/warp/terrace/dunes/cone-crater/islands/
  channels); droplet hydraulic erosion + talus finish; seeded
  deterministic colours. Fixed own sampler bug (pixel-space freq on
  normalized coords gave near-flat fields). Validated: check clean,
  build ok, headless byte/range/sea/erosion/undo proofs, GUI smoke
  clean, user approved in-app. Branch deleted; main clean.
  Exotic-worlds + flora/rocks roadmap items added per user.

- 2026-10-13 (48): flora dropped (branch feat/flora DELETED unmerged):
  two attempts (v1 templates, v2 space-colonization trees with
  per-biome species, preview boxes, ground-seating) failed the user
  eye-test — spindly lollipops, burial on slopes, carpet density.
  Kept learnings: exact default uiNames from decompiled datablocks,
  0xB0 ramp-byte path proven, player=15-plates scale, min-top planting
  + relief gates, estimate/preview plumbing patterns. Roadmap item
  kept open with a revisit note; user prototypes flora separately
  first, then hands off design details. Tree is clean on main.

- 2026-10-12 (44): preset images + UI font (branch feat/preset-images,
  merged to main, 862363f): presets/Reset preserve hm/cm paths,
  grids and edits (proven headlessly); per-slot Reset buttons
  bottom-right through the reload path (press swallowed, modal-safe);
  system-monospace UI font via fc-match/Windows-Fonts lookup with
  fallbacks (all text sites, glyph check clean save soft-hyphen);
  flat-brush, nature-brush and procedural-menu roadmap items added per
  user. Validated: check clean, build ok, GUI smokes clean, user
  approved font + behavior in-app. Branch deleted; main clean.

## 17. Git workflow (local repo at the project root, branch `main`)

- The repo tracks everything (code, `res/` test maps, `example/` reference).
  Ignored (see `.gitignore`): regenerable outputs (`hm2bls/out/`,
  `example/.../out/`), `__pycache__`, locally built binaries, editor junk.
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
- Dev binaries are untracked build artifacts: build with
  `odin build hm2bls -out:<name>` beside AGENTS.md or into `hm2bls/`
  (both ignored); the app locates `hm2bls/resources/` from its own path,
  never from the working directory. Never commit a binary.
- A branch merges to `main` only after it is tested and working,
  via a GitHub PR (`gh pr create`, description carries the headless
  proofs + eye-test verdict). PRs are accepted only by a human (never
  self-merged by the author, human or agent): the agent opens the PR
  and stops; a human reviews and presses merge. Setup: `sudo pacman
  -S github-cli`, then `gh auth login` (`gh` sits beside git and never
  touches your git config):
  1. `odin check hm2bls` clean + full `odin build hm2bls` succeeds;
  2. headless generation succeeds for every affected preset and the output
      passes the structural checks (header, 64 colours, `Linecount`,
      field counts, CRLF, zero brick-volume overlaps);
  3. GUI smoke: window runs and exits with no segfault.
  Delete the branch (local + remote) after merge.
- Commit after each completed piece of work with a descriptive message;
  never commit a red tree. Commit the AGENTS.md progress-log update
  together with the change it describes.

## 18. Product roadmap

The prioritized feature checklist lives in `ROADMAP.md` (project root,
next to this file): paintable heightmap/biome editor (P0), settings
persistence, brick-limit indicator, estimate breakdown, auto-biome (P1),
and the P2 batch. Check items off there as they land; dropped ideas are
recorded at the bottom so they aren't re-proposed.

## 14. Out of scope / non-goals

- No terrain mesh output, no Brickadia `.brs`, no parsing of arbitrary existing saves
  (except optionally reading a colourset out of a save later — not required).
- No add-on downloading; `Brick_4n8brick*.zip` already exists under `example/.../res/`.
- Do not modify anything under `example/` (reference material).
