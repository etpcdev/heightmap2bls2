# Headless CLI reference (`hm2bls/cli`)

Moved out of AGENTS.md §13 on 2026-12-07. No raylib: this is the route for
non-visual tests and scripted sweeps. Exit codes: 0 ok, 1 run failure
(message on stdout), 2 usage error.

- Build: `odin build hm2bls/cli -out:hm2bls/hm2bls-cli` (binary gitignored).
  `odin check hm2bls` / GUI build are unaffected by the `cli/` subpackage.
- `gen --hm H --cm C --cs S --out O [opts]` — file-to-`.bls`. Flags mirror
  every Generate setting with GUI factory defaults: `--w/--l` (250, 0=native),
  `--z` (300, 0=no rescale), `--step` (1), `--blid` (999999),
  `--print` (Letters/-space), `--preset default|mini|minitall|layered|full`,
  `--ground/--no-ground` (off), `--gapfill/--no-gapfill` (on),
  `--optimize/--no-optimize` (off), `--owner/--no-owner` (off),
  `--wedges/--no-wedges` (on), `--cell 4|8|16|32|64` (8; Layered cell size,
  also accepted as the Full granularity alias), `--gran 4|8|16|32|64` (4;
  Full base cell + minimum brick footprint), `--smooth 0..20` (0;
  Full surface box-smoothing passes),
  `--flora/--no-flora` (off; trees & rocks, theme as biome),
  `--flora-density PCT` (1..100, default 100), `--times`.
  Colour source: `--colour-source file|biome|material` (file; biome/material
  need no `--cm`; `--theme NAME` picks the Auto-biome theme), colour FX
  `--perceptual`, `--dither`, `--hillshade`, `--slope-tint` (all off; off =
  byte-identical), LOD/budget `--lod/--no-lod` (off) and `--budget N`
  (0 = off; lowers effective resolution to fit N bricks).
- `make --cs S --out O [make opts] [gen opts]` — Make-tab mirror: procgen +
  synchronous biome paint + generate via the override seam (no worker, fixed
  seeds → byte-identical reruns). Adds `--theme NAME|N` (Grasslands),
  `--size` (512), `--seed` (1234), `--scale` (1), `--octaves` (4),
  `--erosion` (12), `--sea` (50), `--age` (0..60, flow/river erosion age;
  0 = classic droplets), `--mask none|island|archipelago|peninsula|continent`
  (none), `--hm-out/--cm-out PNG` grid exports.
- `colorset --out TXT [--cm C | --from-save FILE.bls] [--solve] [--theme NAME] [make opts]` —
  write a 64-colour Blockland colourset: 55 curated base colours + 9 sampled
  from `--cm` (or a synthesised biome-painted grid when `--cm` is omitted;
  same make knobs). `--from-save FILE.bls` extracts the embedded palette from
  a save (header only, never the brick body); `--solve` runs a deterministic
  64-colour k-means solver minimising mapping error on the grid. Deterministic;
  exit 0 ok, 1 write/load failure, 2 usage.
- Proof/diagnostic commands: `makecheck` (masks/erosion determinism, land
  ratios, incision), `materialcheck` (Auto-material rule table on synthetic
  fields), `curvecheck` (height curve 848 checks), `editorcheck` (mirror/
  image-brush/stamp 38 checks), `fuzz [--iters N --seed S --size N --skip K
  --flags N]` (random inputs must produce a valid save or clean error, never
  a crash). All exit 0 on pass, 1 on failure; `floracheck`/`modtercheck` as
  above.
- `modtercheck` — ModTer Full piece census + geometry proof: 25 synthetic
  fields x 5 granularities x 2 colour modes x gapfill on/off; asserts
  shipped uiNames, footprint/rise geometry, no overlapping positions, exact
  coverage, plan == emitted count, determinism, plus the decoded-solid
  seam/hole and too-steep checks over every cell boundary and all eight
  slope orientations, plus the filler-ladder overlap check; exits 1.
  Cube-pattern and angle censuses are printed for diagnosis.
- `floracheck [--size N] [--seed N] [--cs S] [--z N]` — flora habitat
  acceptance sweep over all 38 biome ids on generated Make-tab terrain:
  no tree-class asset on waterbed/shore sand, gated land counts equal the
  ungated same-seed run, biome denies hold (no cactus in frost, no living
  conifer in dry), reruns identical, preview estimate == save on the
  whole-map path, zero surface violations. Default 160x160, seed 1234;
  exits 1 if any biome fails.
- `paint --hm H --out PNG [--theme NAME] [--seed N] [--times]` — heightmap
  straight to colormap PNG (biome-paint benchmark/inspection; default seed
  = fixed Auto-biome seed). `biomes` lists the 28 theme names + indices.
  `--version` prints the release version (repo `VERSION` file, baked in at
  compile time; the GUI shows it in the window title).
- `--times` prints stage breakdowns (`gen`: load/map/emit/write + wall;
  `make` adds procgen + paint norms/moisture/main; `paint` prints paint
  norms/moisture/main + png + wall).
- `--settings REF` loads a GUI Settings JSON as the base (preset NAME from
  the shared per-user presets folder — `<config>/hm2bls2/presets/`
  (Linux `~/.config/hm2bls2/presets/`, Windows `%LOCALAPPDATA%\hm2bls2\presets\`,
  override `HM2BLS_PRESETS_DIR`) — or a direct `.json`/path); explicit
  flags win. `--save-settings REF` writes the final opts the same way
  (round-trip is byte-identical). Headless runs take everything in the
  file including hm/cm paths (the GUI's keep-images rule is GUI-only).
- Parity: CLI output is byte-identical to GUI Generate given the same inputs
  (both call `hm.generate`; proven via harness `cmp`). Reference: 4033²
  Jungle `paint` = ~14.5s paint / ~18.5s wall (2026-10-13).
