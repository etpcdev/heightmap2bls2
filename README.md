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
- **Colour FX** (all off by default): perceptual CIELAB matching, ordered
  dither, baked hillshade, and an altitude/slope tint. Off keeps the exact
  old output.
- **Make** also has continental masks (island, archipelago, peninsula,
  continent) and a flow/river erosion Age slider beside the classic Erosion.
- The status line and the **~** estimate update live; the numbers after
  generating are exact.

### Editor (right side)

The **Editor** button docks the paint column with four tabs:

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
- **Make** — generate a complete map procedurally: theme, seed, scale,
  roughness, erosion age and sea level, plus continental masks, then tweak it
  by hand.
- **Flora** — scatter trees and rocks on the finished terrain, with a density
  slider; per-biome habitat rules keep trees off the waterbed and shore sand.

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
**Shade / Raw / Pal** toggles. It is a composition preview on a capped
128×128 grid — the generated map is always full resolution, and slopes show
as steps because the preview skips gap-fill towers.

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
- Adaptive multi-size LOD, brick-budget autopilot, dither/perceptual colour,
  baked hillshade and slope tint
- Continental masks and flow/river hydraulic erosion in Make
- Mirror painting, image brush, terrain stamps and height curve editor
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
