# heightmap2bls

Turn a **heightmap image** into a **Blockland save file**. Every terrain
column becomes a stack of bricks, coloured from a matching colour image and
snapped to the closest entries of a Blockland colourset — the result loads in
game as ordinary bricks you can walk on, paint and build on.

It is also a terrain editor: height and biome brushes, a procedural map
generator, a live 3D preview, named presets, and a headless CLI for
scripting.

![heightmap2bls: heightmap and colourmap loaded, with the live 3D preview](docs/screenshot.png)

*Heightmap + colourmap loaded, live brick preview, preset strip and Generate controls.*

**License:** GPLv3 (see [`LICENSE`](LICENSE)).

---

## Download

Grab the latest release: <https://github.com/etpcdev/heightmap2bls2/releases>

| platform | asset | contents |
|---|---|---|
| Windows x64 | `hm2bls-windows-x64-vX.Y.Z.zip` | `bin/hm2bls.exe`, `bin/hm2bls-cli.exe`, `hm2bls/resources/`, `addons/` |
| Linux x64 | `hm2bls-linux-x64-vX.Y.Z.tar.gz` | `bin/hm2bls`, `bin/hm2bls-cli`, `hm2bls/resources/`, `addons/` |

Unpack anywhere and **keep the layout** — the GUI looks for
`hm2bls/resources/` relative to `bin/`. Nothing is written into that folder;
settings and saved maps go to your user folders (see [Files & settings](#files--settings)).

The Windows GUI is a single self-contained `.exe` (no VC++ redistributable,
no extra DLLs). On Linux you need the usual desktop runtime libraries
(`libX11`, `libGL`).

---

## Quick start

1. **Run** `bin\hm2bls.exe` (Windows) or `./bin/hm2bls` (Linux). A console
   window opens behind the GUI on Windows — that's where the log goes.
2. **Pick a heightmap** — a greyscale image. White = tall, black = ground.
   8-bit and 16-bit PNGs both work.
3. **Pick a colourmap** — an RGB image of the same size. Its pixel colours
   decide brick colours. (It is resized to the heightmap if the sizes differ;
   matching images give the best result.)
4. **Pick a colourset** — Blockland's `config/server/colorSet.txt` (or any
   file in that format, up to 64 colours). The **BL Root** button can fill the
   colourset and output paths in from your Blockland install.
5. **Choose a brick preset** (see the table below), adjust **Width / Length /
   Max height** if needed, then press **Generate .bls** (or `Ctrl+G`).
6. Copy the generated file into `Blockland/saves/` and load it from
   **Start Game → Load**. Saving into the folder while the game is running and
   reloading the save hot-swaps it without restarting.

The default output is `Documents/heightmap2bls2/map.bls`; type or browse to
any other path in the **Output** row.

### Brick presets and add-ons

| preset | bricks | add-on needed |
|---|---|---|
| **Default** | `1x1x5` / `2x2x5` | none — works with the base game |
| **Mini** | `4x4 5brick` / `8x8 5brick` | `Brick_4n8brickH.zip` |
| **MiniTall** | `4x4 30brick` / `8x8 30brick` | `Brick_4n8brickT.zip` |
| **ModTer Layered / Full** | modular terrain pieces | ModTer packs (built into current Blockland; included in the release `addons/` folder anyway) |

Put the add-on zips from the `addons/` folder into
`Blockland/Add-Ons/` and enable them in game **before** loading a save that
uses them, or the bricks will be missing.

**ModTer Full** uses the whole ModTer family at once: the step is fixed at 10
plates, the base cell is 4 studs, and larger bricks (up to 64x) are picked
automatically wherever the terrain is uniform. The **Granularity** buttons
(4/8/16/32/64) raise the base cell size, trading detail for a much lower brick
count (16 or 32 is the usual sweet spot on big maps). The map's world size
stays the same at every granularity. **Smooth (passes)** on the Full section
runs 0-20 box-smoothing passes over the surface before tiling, for softer
terrain at the cost of detail. **ModTer Layered** keeps its per-cell stepped
look.

---

## First steps / basic operation

- **Size**: *Width* and *Length* are the number of bricks in each direction
  (`Auto` uses the heightmap's own size); *Max height* is the vertical range
  in plates (`Auto` keeps the heightmap's range). A 400×400 map is 160 000
  bricks — downscale large images unless you want a very heavy save.
- **Step** rounds heights to brick-aligned increments (1 = plate precision).
- **Ground** drops the lowest column to the floor. **Gap fill** adds hidden
  towers under cliffs so they aren't hollow. **Optimise** merges flat areas
  into the larger preset brick in blocks. **Ownership** writes an `+-OWNER`
  line per brick with your BL_ID (off = public bricks, like real saves).
- **Update check** (Help → Update): opt-in on first boot; when enabled it
  asks GitHub once per launch whether a newer release exists, silently doing
  nothing when offline. Off makes no request.
- **Colour source** (left panel): `File` uses your colourmap or painted
  colours; `Auto-biome` paints colours from the heightmap with the active
  theme; `Auto-material` paints theme-free rock/scree/sand/snow/grass rules.
  Neither auto mode needs a colourmap file.
- **LOD** merges the larger preset brick wherever the surface fits within
  Step tolerance; **Budget** picks the resolution that lands at or under a
  target brick count.
- **Colour FX** (off by default): perceptual CIELAB matching and a 64×64
  blue-noise threshold dither. Off keeps the exact old output.
- **Water level** (left panel and Make): Auto keeps the legacy 5% sea; an
  explicit percent of the height range drives the 3D **Water** plane, keeps
  trees out of the water, keeps coral under it, and sets the auto lake plane.
  Make generation preserves your Water level setting (Sea shapes the terrain
  itself; Auto stays Auto, explicit percentages persist).
- **Rivers / Lakes** (off by default): flow-accumulation channels carve
  downhill networks inset into the terrain, with water-coloured channels and
  bank reeds; Lakes flattens basins below the water level into water bricks.
  Dry land and bank colours stay unchanged.
- **Output extras** (off by default): non-collidable decor (`collision 0` on
  flora/reeds) and an automatic PNG thumbnail next to the save. The add-on
  check warns before generating when a preset's brick pack is missing from
  your Blockland folder. The optional JSON/HTML generation report card lives
  under **Help -> Debug**, not on the main panel.
- **Make** also has a 15-mask menu (None, Island, Archipelago, Coastline,
  Continent, Atoll, Twin Continents, Fjords, Rift, Inland Sea, Scattered
  Isles, Mountain Range, Volcano, Canyon, Mesas) with smooth coastal dropoffs,
  organic/clustered island layouts, forced-feature masks, a second blend
  theme + band width, and a flow/river erosion Age slider beside the classic
  Erosion.
- The status line and the **~** estimate update live; the numbers after
  generating are exact.

### Editor (right side)

The **Editor** button docks the paint column with six tabs:

- **Height** — sculpt with Raise, Lower, Smudge, Noise and Flat brushes,
  adjustable size, strength and edge softness, plus Mirror symmetry,
  image brushes, crater/ridge/cliff/plateau/archipelago stamps and a
  monotone **Curve...** height remap (one undo step), with stroke undo and PNG
  export.
- **Colour** — paint terrain colours from 28 biome palettes, Scatter or Solid,
  or let auto-biome assign a whole palette. The same tab can generate a fresh
  64-colour colourset (55 curated base colours + 9 sampled from the current
  map), **Solve from map** for a minimised-error palette, edit any slot's
  RGB, and edit a theme's colour ramp with live preview, then save for use in
  game. A `.bls` save can be loaded directly as a colourset.
- **Make** — generate a complete map procedurally: theme (plus optional
  secondary blend theme and band width), seed, scale, roughness, erosion age
  and sea level, plus the 15-mask menu with smooth coasts and forced-feature masks, then tweak it by
  hand.
- **Flora** — scatter trees and rocks on the finished terrain, with a density
  slider; per-biome habitat rules keep trees above water, coral below it and
  trees off shore sand.
- **Caves** — ModTer Full only: heightmap-aware **Auto caves** plus a 3D
  cave editor with one regular tube brush, orbit/pan/zoom, X/Y/Z axis handles
  and elastic smooth-follow dragging (drag one point and neighbours lerp to
  keep the cave curve smooth).
- **History** — a labelled undo timeline: click any entry to jump back to
  that exact state (the jump itself can be undone/redone).

Every control has a hover tooltip, and open menus/dropdowns capture clicks so
nothing activates behind them. Selections can be saved as named **stamps**
(heights + colour + h16) and pasted into any map via the stamp library.
A `.bls` save can be loaded directly as a colourset.

On the Height and Colour tabs, the selection tools (Rect, Ellipse, Lasso)
select regions with copy/cut/paste, floating move and feather, plus
Replace/Add/Sub/Intersect modes.

Both canvases zoom (shift+wheel at the cursor, or the `-` / `+` / Fit row)
and pan with the middle mouse button. The Colour canvases also have a Hmap
slider that overlays the heightmap as a translucent guide (0% pure colours,
100% the heightmap); it is view only and never changes either grid.

Shortcuts: `Ctrl+G` generate, `Ctrl+O` heightmap picker, `Ctrl+Z` / `Ctrl+Y`
paint undo/redo, `F1` opens Help, `Esc` closes the topmost thing (Help,
focused box, dropdown, else the editor). `Tab` / `Shift+Tab` walk the numeric
fields and typing goes straight in; inside a number box use arrows, Home/End,
Delete and Enter/Esc. Selection keys: `Ctrl+X/C/V/D/A`, `Enter` stamps.

Generate runs in the background with a live timer and a **Cancel** button; it
writes nothing if cancelled. A two-press arm protects Clear/Reset/Delete and a
save that is newer than your inputs asks for a second Generate press before it
is overwritten.

The 3D pane below the previews orbits with drag, zooms with the wheel, and has
**Shade / Raw / Pal / Water** toggles. Previews are composition previews on a
capped 128×128 grid (the generated map is always full resolution; slopes show
as steps because the preview skips gap-fill towers). **Precise Crop** mode
runs the real pipeline on a capped region (X/Y/W/H) so the shown crop matches
the save brick-for-brick.

### Named presets

The strip above the previews saves the whole setup (paths, size, options) as a
JSON preset: type a name and press **Save**, pick from the dropdown to reload,
**Del** to remove. **Reset** restores factory defaults but keeps the loaded
images. The last session is restored on next launch.

---

## Features

- Heightmap + colourmap + colourset → valid `.bls` of real bricks, or a
  heightmap alone with Auto-biome / Auto-material colours
- Five brick presets, including ModTer with wedge/ramp autotiling
- Nearest-colour mapping against your Blockland colourset (with cache)
- Height brushes, biome painting, procedural maps, flora
- Caret-editing number boxes, Tab navigation and a full keyboard workflow
- Rect/Ellipse/Lasso selections with lossless float move and cut/copy/paste
- Canvas zoom/pan and a heightmap overlay for painting against landforms
- Colorset generation, per-map 64-colour solver, palette-from-save and ramp editor
- Adaptive multi-size LOD, brick-budget autopilot, perceptual/blue-noise colour
- Smooth-coast and forced-feature masks, two-theme biome blending and flow/river erosion in Make
- Rivers/lakes (inset water channels, reeds, lake flooding) and explicit water level with 3D plane
- ModTer Full thin-shell caves, heightmap-aware Auto caves and 3D cave editor; undo timeline, stamp library, precise crop preview
- Add-on dependency check, non-collidable decor, thumbnail, debug report card
- Mirror painting, image brush, terrain stamps and height curve editor
- Tooltips on every control and click-safe popup menus
- Opt-in once-per-launch update check; CLI fuzz/property harness
- In-app Help, status history, overwrite guard and cancellable generation
- Live voxel preview with brick-count / file-size estimate and palette overlay
- Named presets, last-session restore
- Headless CLI (`hm2bls-cli`) with the same pipeline, byte-identical output
- Windows and Linux builds; cross-compiled Windows binaries

**CLI:** `hm2bls-cli gen --hm H.png --cm C.png --cs colorset.txt --out map.bls`
— see [`docs/cli.md`](docs/cli.md) for every subcommand and flag.

---

## Files & settings

| what | where |
|---|---|
| programs + shipped resources | the unpacked release folder (`bin/`, `hm2bls/resources/`) |
| named presets + last session | Windows `%LOCALAPPDATA%\hm2bls2\presets\`, Linux `~/.config/hm2bls2/presets/` |
| default generated save | `Documents/heightmap2bls2/map.bls` |
| override preset folder | `HM2BLS_PRESETS_DIR=/some/dir` |

Older builds kept presets next to the program in `hm2bls/presets/`; the first
launch imports them automatically.

---

## Troubleshooting

- **Bricks missing in game** — enable the required add-ons first (see the
  preset table).
- **Map looks mirrored** — fixed after v0.1.0-rc1; use a current release.
- **"Too many bricks"** — lower Width/Length; the estimate shows the cost
  before you generate.
- **No file dialog on Linux** — install `zenity`, `qarma` or `kdialog`; if
  none exist the app still accepts typed/pasted paths.

---

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md). If you drive an AI/LLM agent on this
repo, point it at [`AGENTS.md`](AGENTS.md) first — that is the full rulebook.

Brick add-ons bundled in releases are by *Goldtits* / *El Gringo*
(`Brick_4n8brick*`) and *[GSF]Ghost* (`Brick_ModTer_*`), shipped as published.
The original Python implementation of this idea lives at
<https://github.com/etpcdev/heightmap2bls>.
