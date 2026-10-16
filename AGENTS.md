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
- **Killing the test binary**: always `pkill -x eye_bin` — `pkill -f
  eye_bin` matches the caller's own shell command line and kills it too.

## 16. Progress log

Lives in `progress/` (same directory): one file per entry, named
`YYYY-MM-DD-NN-slug.md` (NN = sequence that day, slug = first words),
plus `progress/index.md` carrying exactly one summary line per file
(newest at the bottom). To log: write the file, append its index line.
The old `PROGRESS.md` was split into this system byte-identical on
2026-10-16 and deleted; history survives in git.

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
- Handoff note per task branch (gitignored `handoff/<branch>.md`):
  goal, done, next move, eye-test status, open questions (pointing at
  `DECISIONS.md` entries, never copied). Update it when stopping
  mid-task so any fresh session resumes instantly; delete it when the
  branch merges. Format: `## Goal`, `## Done`, `## Next`, `## Eye-test`,
  `## Open questions` — five headings, no more.
- Preferred workflow for multi-part features is plan-then-orchestrate:
  the main agent plans the work in detail first (scope, file ownership,
  contracts between pieces, verification per slice), then parallelizes
  via subagents — one git worktree + local scratch branch per agent,
  each with a bounded spec-scoped task. Same-file conflicts are avoided
  by construction: new logic in new files where possible, a single
  writer for any shared file, narrow interfaces fixed before parallel
  implementation, and serial integration by the main agent (review each
  diff, merge in dependency order, `odin check` after every promotion).
  Contracts state timing as well as shape: for parallel slices, write
  down WHEN derived state refreshes (e.g. "moving Feather re-bakes the
  pending float"), not just proc signatures — a control that only baked
  at capture shipped dead because its timing was unspecified.
- Dev binaries are untracked build artifacts: build with
  `odin build hm2bls -out:<name>` beside AGENTS.md or into `hm2bls/`
  (both ignored); the app locates `hm2bls/resources/` from its own path,
  never from the working directory. Never commit a binary.
- A branch merges to `main` only after it is tested and working,
  via a GitHub PR (`gh pr create`; `.github/pull_request_template.md`
  auto-fills the body: proofs + eye-test verdict + a regressions
  section stating what was re-verified, what changed on purpose, and
  what was NOT re-checked). No regressions slip through silently:
  anything red or unverified is flagged in the PR body and needs
  explicit user approval before merge. PRs are accepted only by a
  human (never
  self-merged by the author, human or agent): the agent opens the PR
  and stops; a human reviews and presses merge. Setup: `sudo pacman
  -S github-cli`, then `gh auth login` (`gh` sits beside git and never
  touches your git config):
  1. `odin check hm2bls` clean + full `odin build hm2bls` succeeds;
  2. headless generation succeeds for every affected preset and the output
      passes the structural checks (header, 64 colours, `Linecount`,
      field counts, CRLF, zero brick-volume overlaps);
  3. GUI smoke: window runs and exits with no segfault;
  4. eye-test verdict recorded in a progress/ file (+ index line) and
      the PR body,
      including negative verdicts verbatim.
  Delete the branch (local + remote) after merge.
- Commit after each completed piece of work with a descriptive message;
  never commit a red tree. Pre-commit gate (every commit, no exceptions):
  capture proof output to a file and check `$?` (pipes through `tail`
  mask failures — use `set -o pipefail` or log-then-tail), and
  `git status --porcelain` must show no `eye_bin`, `smoke_*`, or
  `.tmp_*` artifacts (ignored build/scratch files, never committed).
  Commit the progress-log update (new file + index line)
  together with the change it describes.

## 18. Product roadmap

The prioritized feature checklist lives in `ROADMAP.md` (project root,
next to this file): paintable heightmap/biome editor (P0), settings
persistence, brick-limit indicator, estimate breakdown, auto-biome (P1),
and the P2 batch. Check items off there as they land; dropped ideas are
recorded at the bottom so they aren't re-proposed. Open choices awaiting
a call live in `heightmap2bls/DECISIONS.md`, not the roadmap — the
roadmap tracks features, DECISIONS tracks decisions.

## 14. Out of scope / non-goals

- No terrain mesh output, no Brickadia `.brs`, no parsing of arbitrary existing saves
  (except optionally reading a colourset out of a save later — not required).
- No add-on downloading; `Brick_4n8brick*.zip` already exists under `example/.../res/`.
- Do not modify anything under `example/` (reference material).
