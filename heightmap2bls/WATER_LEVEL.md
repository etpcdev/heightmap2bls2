# Water level, flora gates and 3D water plane

Status: implemented on `scratch/water-level` (2026-12-14). Code:
`hm2bls/utils/water.odin`, `hm2bls/utils/habitat.odin`,
`hm2bls/utils/flora.odin`, `hm2bls/utils/preview.odin`,
`hm2bls/utils/pipeline.odin`, GUI (`gui.odin`, `preview3d.odin`,
`generate.odin`, `paint.odin`), CLI (`cli/main.odin`,
`cli/floracheck.odin`, `cli/watercheck.odin`).

## Setting and encoding

One persisted map setting, `Settings.water_level` (appended last, no
`SETTINGS_VERSION` bump):

| stored value | meaning |
|---|---|
| `0` | **Auto** — legacy 5% height-percentile water table (including the flat-floor/plateau split in `flora_water`). Old files with no field load as `0` and keep the old behaviour. |
| `1..101` | **Explicit** height-range percent: `pct = value - 1` in `0..100`, `sea = min + floor((max-min) * pct / 100)` in the grid's plate units. |

Out-of-range values fall back to Auto. The explicit level scales with Max
height and is independent of map resolution. A flat/empty grid has no water
concept (same rule as the old water table).

GUI (`App.water_auto` + `App.water_pct`, persisted through the one encoded
setting):
- **Water level (%, Auto = legacy sea)** row on the left main panel and in the
  Make tab (under Sea): Auto checkbox + 0..100 slider + number box. Editing
  either widget switches to an explicit level.
- Factory/Reset default: Auto (legacy behaviour).

CLI:
- `--water PCT` (0..100) sets an explicit level; `--water auto` (or
  `--water-auto`) selects Auto. Flag wins over `--settings`.
- `gen`: default Auto (legacy).
- `make`: preserves the Water level option untouched — default `--water auto`
  keeps `water_level = 0` (Auto legacy), explicit `--water PCT` is encoded as
  `PCT + 1` and honoured; `--save-settings` saves the actual options used
  (no post-make rewrite or Sea-derived override).
- `floracheck --water PCT` sweeps the gates at an explicit level.
- `watercheck` runs the dedicated proofs.

## Make Sea coherence

Make's Sea slider shifts the raw height field before `procgen_stretch_peak`;
sub-sea raw values clamp to 0 in the stored heightmap, so higher Sea still
floods more of the generated map floor (deterministic for the same inputs).
Sea shapes the **terrain only**: both `procgen_apply` (GUI) and `run_make`
(CLI) leave the Water level setting alone, so Auto stays Auto (displaying the
5% legacy sea) and an explicit percent stays explicit. The old Sea-derived
water-level overwrite has been removed (no `water_auto_pct_f32` helper).

## Flora gates

`Flora_Ctx.water_level` (encoded) feeds `flora_habitat_init` ->
`flora_water_for`; pipeline `Generate_Params.water_level`, the preview's
`preview_compute(..., water_level)` and `flora_estimate(..., water_level)` all
carry the same value so preview estimate and save agree.

- All six `Tree_*` classes stay `NO_WATER`: trees denied at/below the water
  level (and on the shore band). `allow_water` can never lift a tree class.
- `Biome_Habitat.underwater_only` lists asset kinds that are underwater-only
  in a biome. `Coral_Atoll` marks `.Tentacle_Plant` (coral) and
  `.Jungle_Plant` (fan coral): they are denied above the water level (shore
  and land) and placed at full density on the waterbed. Kind-based because
  the same generators are ordinary land plants in other biomes. No kelp /
  seaweed asset kind exists in `asset2bls`; the amphibious marsh plants
  (`Reeds`, etc.) keep their existing shore/land/allowed-water rules.
- Shore/land context rules and all other biome refusals are unchanged.

## 3D preview water plane

A **Water** checkbox in the 3D pane header (default off, session-only view
state) draws a translucent blue `DrawPlane` at the resolved water level over
the map footprint. The plane uses the same `voxel_y` height exaggeration as
the terrain mesh and a quarter-plate visual lift so a level lying on flat
seafloor cells stays visible instead of z-fighting. `Preview.water_plate`,
`water_valid` and `pitch` are computed from the preview grid; the toggle is
never persisted and never enters `Generate_Params` or the save writer, so it
cannot change save bytes.

## Merge interface (for the later rivers/lakes water-plane branch)

Deliberately narrow and appended after all wave3 fields:
- `Settings.water_level: int` / `Generate_Params.water_level: int` /
  `Flora_Ctx.water_level: int` / `preview_compute(..., water_level := 0)`:
  one encoded int (0 = Auto; `pct + 1` = explicit percent) — use the
  `water_level_encode` / `water_level_decode` helpers, never the raw value.
- Resolver seam: `flora_water_for(heights, w, h, encoded)` and
  `water_pct_plate(heights, pct)` in `utils/water.odin` /
  `utils/habitat.odin`; a rivers/lakes branch can compute its surface there
  or add a `Water_Source` variant without touching the scatter, GUI save
  path or CLI options.
- Preview output: `Preview.water_plate`, `Preview.water_valid`,
  `Preview.pitch` (view-only; the 3D `Water` checkbox reads only these).
- Habitat seam: `Biome_Habitat.underwater_only` (asset-kind bit set).

## Proofs

- `hm2bls-cli watercheck` — encoding/legacy default, explicit plate
  resolution, synthetic below/above-water tree + coral gates, land forests
  unchanged vs ungated scatter, deterministic reruns, preview flora estimate
  == save flora count with explicit water level, byte-identical save rerun,
  Make preserves Auto and explicit water percent (regression: default make
  with `--save-settings` stays Auto/0, `--water 25` stays 25%/encoded 26),
  higher Sea still floods more floor, Settings JSON round-trip and old-preset
  Auto default.
- `odin test hm2bls/gui` `test_make_preserves_water_level`: headless GUI
  `procgen_apply` regression proof that Auto stays Auto and explicit 33%
  stays explicit 33% after Make generation.
- `hm2bls-cli floracheck`: every biome sweep now also asserts zero coral
  above water (Coral_Atoll) and reports coral below/above totals; existing
  zero waterbed/shore trees, land tree equality, estimate == save and
  surface_violations 0 checks remain green.
- Preview estimate fix: the classic full-res estimate now applies the same
  8-bit plate conversion, finalize and X mirror as `classic_prepare`, so the
  estimate and save scatter the same oriented grid (previously unmirrored).
- `scripts/savecheck.sh` on generated `gen --flora --water ...` and
  `make --flora` saves; GUI smoke under private Xvfb; screenshots of the
  Water toggle off/on (`/tmp/opencode/shot_water_off.png`,
  `/tmp/opencode/shot_water_on.png`).
