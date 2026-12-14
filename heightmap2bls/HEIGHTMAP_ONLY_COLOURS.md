# Heightmap-only Generate: Auto-biome and Auto-material colour sources

Design note for `Colour_Source` (utils/pipeline.odin) and the material painter
(utils/material.odin).

## Why

Generate used to require a colour input: a colourmap image (File) or a
pre-painted Editor → Colour → Biome layer (Auto-biome button). Both auto
sources now paint the colour grid **inside Generate** from the loaded heights,
so one heightmap + a colourset is enough:

```
hm2bls-cli gen --hm H --cs S --out O --colour-source biome   --theme Grasslands
hm2bls-cli gen --hm H --cs S --out O --colour-source material
```

`--cm` is optional for both; with `--cm` (or `--colour-source file`, the
default) the output bytes are identical to the pre-feature build.

## API / settings

- `Generate_Params` (appended after `cancel`): `colour_source: Colour_Source`,
  `colour_theme: int`, `colour_seed: int`.
- `Colour_Source :: enum { File, Auto_Biome, Auto_Material }`.
- `Settings` (appended at the very end, no version bump): `colour_source: int`
  (0 File, 1 Auto-biome, 2 Auto-material; unknown/absent = 0 = File).
  Old presets load unchanged as File.
- `synth_colours(heights, w, h, src, theme, seed, cancel)` is the one synthesis
  entry point: `biome_paint` for Auto_Biome, `material_paint` for
  Auto_Material. Generate, the live preview and the `make`-style flows all go
  through it.

## Auto-biome

- Same zoned painter as the Auto-biome button / `paint` (utils/biome.odin),
  given the **same normalised heights** (0..1 image truth) the editor paints,
  the selected theme (`biome_idx` in the GUI, `--theme` in the CLI) and the
  fixed seed `BIOME_PAINT_SEED` (`colour_seed == 0` reads as it). Deterministic:
  no RNG state is carried between runs.
- Parity: when the generation target size equals the image size
  (`--w 0 --l 0`), `paint` → PNG → `gen --cm` and `gen --colour-source biome`
  produce byte-identical `.bls` files (same height grid, theme and seed).
  When Width/Length rescale the map, Generate paints on the **resized** grid,
  while the editor's Auto-biome paints at the native size and the pipeline
  then resizes that PNG; the two therefore differ in fine detail at
  non-native targets. Auto-biome at Generate time is the sharper option
  (colours are computed at output resolution).
- No `height_ref` is applied: the painter sees the file's stored 0..1 range
  (h16/65535 when 16-bit, else R/255). Make-tab maps that were peak-stretched
  before painting (`procgen_stretch_peak`) are the one case where the two
  paths' inputs differ; `make` itself still uses its own override grid.

## Auto-material (utils/material.odin)

Theme-independent: colours come from physical rules on the heights, with a
canonical RGB per material role. The canonical grid is then mapped onto the
loaded colourset by nearest colour (`map_colors`, cached), so it works with
any colourset and no theme palette. **No RNG, no seed** — fixed row-major
order, pure arithmetic, byte-identical reruns.

Inputs per cell (all derived from the map itself):

- `h01`: height normalised over the map's own min..max → 0..1 (a flat map is
  0 everywhere). Rules read relief, not absolute altitude.
- `slope`: Horn gradient magnitude on that grid (shared with the biome
  painter; MOD = 0.12, STEEP = 0.22).
- `sea`: 5th height percentile (same percentile prepass as the biome painter).
- `character`: biome painter's normalised curvature/TPI blend
  (`biome_character`), positive = valley/concave, negative = ridge/convex.
- `near_water`: shore-ring test (same `biome_shore` ring, radius
  `biome_shore_radius`).

Rule table, first match wins:

| # | condition | material | canonical RGB |
|---|-----------|----------|---------------|
| 1 | `slope >= 0.22` (steep, any altitude) | rock | 112, 109, 104 |
| 2 | `h01 >= 0.80` and `slope < 0.12` (high flats) | snow | 240, 243, 247 |
| 3 | `h01 <= sea + 0.04` (water table) | sand | 219, 202, 155 |
| 4 | water in the shore ring, `h01 < 0.50`, `slope < 0.12` | sand | 219, 202, 155 |
| 5 | `slope >= 0.12` (moderate slopes) | scree | 150, 145, 137 |
| 6 | `h01 < 0.45` and `character > +0.10` (valley) | moss | 74, 110, 62 |
| 6 | `h01 < 0.45` and `character < -0.10` (ridge) | soil | 124, 96, 67 |
| 6 | `h01 < 0.45` otherwise | grass | 99, 138, 74 |
| 7 | otherwise (gentle highland below snowline) | soil | 124, 96, 67 |

Proven headlessly by `hm2bls-cli materialcheck` (rule unit checks, synthetic
terraced / ramp / island / valley / hill fields probed at known cells,
determinism, in-memory custom colourset mapping to planted slots, default
colourset mapping to >= 4 distinct slots). `--out PNG` writes a showcase
painted with the canonical colours.

## Preview / estimate

`preview_compute` takes the same `colour_source` + `colour_theme` and runs the
same `synth_colours` path, so the voxel preview colours and the brick/size
estimate never need a colormap file when an auto source is armed.
Differences from the save are the pre-existing preview ones: capped preview
resolution (colours painted on the capped grid), and for ModTer Full the
capped preview paints its reduced cell grid (plates/255) rather than the
full-res pixels; the Full exact full-res rebuild in the preview does paint the
full-res source grid exactly like generate.

Proof harness (temporary, removed after the run): on a 64x64 map the preview
grid is not capped, so `preview_compute` must match the save exactly:
`est_bricks == Linecount` and every column's `colorIndex` equals the preview
cell colour (screen-mirrored) for Auto-material, Auto-biome and File (classic
default preset). ModTer Full's exact rebuild also matches the save brick count
for both auto sources. ModTer Layered's brick estimate stays approximate by
design (pre-existing, unchanged by this feature: the base build reports 5467
estimated vs 4333 saved on the same File input); its preview colour path is
still the synthesised grid.
