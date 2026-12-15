# Headless CLI reference (`hm2bls/cli`)

Moved out of AGENTS.md §13 on 2026-12-07. No raylib: this is the route for
non-visual tests and scripted sweeps. Exit codes: 0 ok, 1 run failure
(message on stdout), 2 usage error.

- Build: `odin build hm2bls/cli -out:hm2bls/hm2bls-cli` (binary gitignored).
  `odin check hm2bls` / GUI build are unaffected by the `cli/` subpackage.
- `gen --hm H --cs S --out O [opts]` — file-to-`.bls`. Flags mirror every
  Generate setting with GUI factory defaults:
  - Size/height: `--w/--l` (250, 0=native), `--z` (300, 0=no rescale),
    `--step` (1), `--blid` (999999), `--print` (Letters/-space).
  - Presets/tiler: `--preset default|mini|minitall|layered|full`, `--ground`
    (off), `--gapfill` (on), `--optimize` (off), `--owner` (off),
    `--wedges` (on), `--cell 4|8|16|32|64` (8; Layered cell size, also
    accepted as the Full granularity alias), `--gran 4|8|16|32|64` (4; Full
    base cell + minimum brick footprint), `--smooth 0..20` (0; Full surface
    box-smoothing passes).
  - Colour: `--colour-source file|biome|material` (file; biome/material need
    no `--cm`; `--theme NAME` picks the Auto-biome theme), `--perceptual`
    and `--dither` (both off = byte-identical; CIELAB nearest and 64×64
    blue-noise threshold dither). Baked hillshade and slope tint were removed
    in Wave 3 after in-game feedback; old settings keys are ignored.
  - LOD/budget: `--lod/--no-lod` (off; adaptive multi-size bricks on classic
    presets) and `--budget N` (0 = off; lowers effective resolution to fit N
    bricks).
  - Water: `--water PCT|auto` (default auto = legacy 5% percentile). Trees are
    denied at/below the level and underwater-only coral above it; the same
    level drives lake auto-flood and the GUI 3D Water plane. Make preserves the
    Water level setting (Auto stays Auto; explicit PCT persists; `--sea` shapes
    the terrain itself).
  - Playability/stair-route flags were removed in the feedback round.
  - Rivers/lakes (off = byte-identical): `--rivers` (flow-accumulation
    channels carved as inset water-only channels, reeds), `--river-strength N` (12, 1..60
    plates at channel centre), `--river-width N` (2, 1..9 cells), `--lakes`
    (flatten basins below the water plane), `--lake-level N` (-1 = auto
    plates), `--lake-pct N` (15; auto percentile when `--water` is Auto).
  - Flora: `--flora/--no-flora` (off; trees & rocks, theme as biome),
    `--flora-density PCT` (1..100, default 100), `--no-collide-flora` (off;
    flora/decor bricks emit collision 0), `--flora` honours habitat rules and
    the water level.
  - Output extras (off = no extra files, save bytes unchanged): `--report` /
    `--report-html` (write `<save>.report.json` / `.report.html`; GUI exposes
    these only under Help -> Debug), `--report-path PATH` (report base path),
    `--thumbnail` (write `<save>.png` next to the save). `--no-collide-flora`
    applies to flora and reeds. Print-text sign flags were removed.
  - `--times` prints stage breakdowns.
- `make --cs S --out O [make opts] [gen opts]` — Make-tab mirror: procgen +
  synchronous biome paint + generate via the override seam (no worker, fixed
  seeds → byte-identical reruns). Adds `--theme NAME|N` (Grasslands),
  `--theme2 NAME|N` + `--blend N` (0..100 band width % of height range;
  0 = off; two-theme altitude-band blend), `--size` (512), `--seed` (1234),
  `--scale` (1), `--octaves` (4), `--erosion` (12), `--sea` (50),
  `--age` (0..60, flow/river erosion age; 0 = classic droplets), and the
  15-mask menu `--mask none|island|archipelago|coastline|continent|atoll|twins|
  fjords|rift|inlandsea|isles|mountainrange|volcano|canyon|mesas` (default
  none; aliases accepted: `mountain`/`mountains`/`mountain-range`, `gorge`,
  `mesa`/`badlands`, `peninsula`/`penin`, `twin-continents`, `inland-sea`,
  `scattered-isles`; numeric values keep old presets valid). Archipelago and
  Scattered Isles are seeded organic/clustered layouts; Mountain Range,
  Volcano, Canyon and Mesas force distinct terrain features on any theme.
  Also `--hm-out/--cm-out PNG` grid exports. `--save-settings REF` records the
  actual options used including the preserved Water level setting.
- `crop --hm H ... --crop X Y W H --out O` — precise crop pipeline: runs the
  real generation stages for the capped region (snapped to preset alignment,
  max 128² cells) and writes a valid `.bls` of exactly the bricks whose world
  centres fall inside the region. Accepts the gen flags above (colour source,
  FX, LOD/budget, auto-colour, water, rivers/lakes, terrain presets); flora
  is not part of the crop. See
  `heightmap2bls/CROP_PREVIEW.md`.
- `colorset --out TXT [--cm C | --from-save FILE.bls] [--solve] [--theme NAME] [make opts]` —
  write a 64-colour Blockland colourset: 55 curated base colours + 9 sampled
  from `--cm` (or a synthesised biome-painted grid when `--cm` is omitted;
  same make knobs). `--from-save FILE.bls` extracts the embedded palette from
  a save (header only, never the brick body); `--solve` runs a deterministic
  64-colour k-means solver minimising mapping error on the grid. Deterministic;
  exit 0 ok, 1 write/load failure, 2 usage.
- `paint --hm H --out PNG [--theme NAME] [--theme2 NAME] [--blend N] [--seed N] [--times]` —
  heightmap straight to colormap PNG (biome-paint benchmark/inspection;
  default seed = fixed Auto-biome seed); `biomes` lists the 28 theme names +
  indices.
- Proof/diagnostic commands (all exit 0 on pass, 1 on failure):
  - `makecheck [--size N --seed N --theme NAME --make opts]` — 15-mask
    determinism, ratios, smooth-coast gradient/width, organic island-layout
    proofs, forced-feature proofs (mountain relief, volcano crater, canyon
    notch, mesas flat plateaus), Sea composition, erosion age, alias parsing;
    default 256² (128/512 also pass).
  - `materialcheck` — Auto-material rule table on synthetic fields.
  - `curvecheck` — height curve 848 checks.
  - `editorcheck` — mirror/image-brush/stamp 38 checks.
  - `floracheck [--size N --seed N --cs S --z N]` — 38-biome habitat sweep:
    zero waterbed/shore trees, zero coral above water, biome denies,
    determinism, preview estimate == save, no surface violations.
  - `modtercheck` — ModTer Full piece census + geometry proof: 25 synthetic
    fields × 5 granularities × 2 colour modes × gapfill on/off; shipped
    uiNames, footprint/rise geometry, no overlapping positions, exact
    coverage, determinism, decoded-solid seam/hole and too-steep checks.
  - `cavecheck` — ModTer Full cave/tunnel/arch walkability + solid-ceiling
    thin-shell proofs on synthetic fields at gran 4/8/16/32/64, heightmap-aware
    auto-cave placement, determinism, and preview == save counts.
  - Cave flags (ModTer Full only): `--cave-auto` (+ `--cave-auto-count N`
    default 3, `--cave-auto-depth N` default 100 plates, `--cave-auto-seed N`
    default 1234) runs the heightmap-aware auto cave generator; manual tube
    flags `--cave-tunnel X0,Y0,X1,Y1,RADIUS,FLOOR,CEIL[,ARCH]` exist for
    headless use. Legacy `--cave-portal`/`--cave-ring` are hidden compat flags
    with bounded mouths (never pits). GUI exposes only one tube brush + Auto
    caves + the 3D editor.
  - `hydrocheck [--size N --seed N --cs S]` — rivers/lakes proofs: every
    channel reaches a sink downhill, only water channel cells are recoloured
    (uncoloured banks), lake planes flat, dry land unchanged, reeds/flora
    occupancy, preview == save including LOD/budget/auto-biome/ModTer Full.
  - `watercheck` — water level 40 checks: encoding/legacy default, explicit
    plate, tree/coral gates, determinism, preview == save, Make preserves
    Water level + Sea coherence, settings round-trip.
  - `addoncheck [--root DIR --cs FILE --out FILE --preset NAME --selftest]` —
    add-on dependency check: preset pack mapping, Blockland root/Add-Ons
    detection; `--selftest` runs 36 checks.
  - `stampcheck` — named stamp library round-trip/paste proofs (59 checks).
  - `fuzz [--iters N --seed S --size N --skip K --flags N --keep --verbose]` —
    random inputs must produce a valid save or clean error, never a crash or
    malformed line. Default 3000 iters; reproduce a failure with
    `--seed <base> --skip <iter> --iters 1`.
- `--version` prints the release version (repo `VERSION` file, baked in at
  compile time; the GUI shows it in the window title).
- `--settings REF` loads a GUI Settings JSON as the base (preset NAME from
  the shared per-user presets folder — `<config>/hm2bls2/presets/`
  (Linux `~/.config/hm2bls2/presets/`, Windows `%LOCALAPPDATA%\hm2bls2\presets\`,
  override `HM2BLS_PRESETS_DIR`) — or a direct `.json`/path); explicit
  flags win. `--save-settings REF` writes the final opts the same way
  (round-trip is byte-identical). Headless runs take everything in the
  file including hm/cm paths (the GUI's keep-images rule is GUI-only).
- `--times` prints stage breakdowns (`gen`: load/map/emit/write + wall;
  `make` adds procgen + paint norms/moisture/main; `paint` prints paint
  norms/moisture/main + png + wall).
- Parity: CLI output is byte-identical to GUI Generate given the same inputs
  (both call `hm.generate`; proven via harness `cmp`). Fixed reference hash:
  `1cb4e87b455eb70a1fab8085db9f77718981ed22913078caf897a5d3f990d298`
  for `gen` 128² with shipped resources (all optional features off).
  Reference timing: 4033² Jungle `paint` = ~14.5s paint / ~18.5s wall
  (2026-10-13).
