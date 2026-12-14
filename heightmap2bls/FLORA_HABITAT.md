# Flora habitat rules — per-biome placement tuning

Status: implemented on `scratch/flora-habitat` (2026-12-13). Code:
`hm2bls/utils/habitat.odin` (rules) + `hm2bls/utils/flora.odin` (the gated
scatter); proof: `hm2bls-cli floracheck`.

## Problem

`asset2bls` scatters a biome's layer lists without knowing where it stands:
the list says WHAT grows in a biome, never WHERE a sample may land. So a
biome whose terrain has a lake (or a flooded flat painted as shore sand)
scattered trees straight into it — the clearest reported case being trees
anchored on the waterbed / shore sand ring. The biome lists also have no
defence against a class that makes no sense in that climate (a cactus in a
snowfield, a living snow pine in a desert), because they only list what the
author put there.

## Model

Three data tables, all in `utils/habitat.odin`:

1. `FLORA_CLASS` — every `a2b.Asset_Kind` (48 of them) mapped to one habitat
   class. The table is exhaustive: adding a kind to `asset2bls` fails the
   build here rather than silently escaping the rules.

   `Tree_Conifer`, `Tree_Broadleaf`, `Tree_Wet`, `Tree_Dry`, `Tree_Palm`,
   `Tree_Alien`, `Cactus`, `Shrub`, `Ground_Cover`, `Fungus`, `Rock`, `Ice`,
   `Crystal`, `Deadwood`, `Landmark`.

2. `FLORA_CONTEXT` — per class, a density scale for each local terrain
   context (`waterbed`, `shore`, `land`; 0 = denied).

   | class | waterbed | shore | land |
   |---|---|---|---|
   | all six `Tree_*` | deny | deny | 1 |
   | `Cactus` | deny | 0.4 | 1 |
   | `Shrub` | deny | 0.6 | 1 |
   | `Ground_Cover` | deny | 0.8 | 1 |
   | `Fungus` | deny | 0.5 | 1 |
   | `Rock` | 0.5 | 0.8 | 1 |
   | `Ice` | deny | 0.8 | 1 |
   | `Crystal` | 0.5 | 0.8 | 1 |
   | `Deadwood` | 0.6 | 1 | 1 |
   | `Landmark` | deny | 0.5 | 1 |

3. `FLORA_BIOME` — per biome id (same 0..37 ids as `a2b.Biome`):
   - `deny`: classes the biome never grows (frost biomes refuse `Cactus`,
     wet biomes too);
   - `deny_alive`: classes refused only while the rolled attributes read
     alive (`vigor >= DEAD_VIGOR && burn < 0.6`) — hot/dry biomes refuse a
     *living* conifer, so `Lava_Field`/`Ember_Wastes`/`Burned` keep their
     charred spruce snags;
   - `allow_water`: marsh/reef classes allowed on the waterbed at full
     density (Swamp/Blood marsh/Toxic/Riverbank: ground cover, fungus,
     shrub, logs; Coral atoll: ground cover + shells). Never a tree class
     (`flora_class_is_tree` guards the lift).
   - `underwater_only`: asset kinds that are underwater-only in that biome
     (Coral_Atoll: `.Tentacle_Plant` coral and `.Jungle_Plant` fan coral):
     denied above the water level (shore and land), full density on the
     waterbed. Kind-based because the same generators are ordinary land
     plants in other biomes.

### Local terrain context

The flora path has no colour grid, so the context comes from the height grid
alone, aligned with what the biome painter does:

- water table = the map's **Water level** setting (`utils/water.odin`,
  encoded in `Settings.water_level`): Auto (0, the default for old files and
  loaded maps) is the legacy 5% height percentile (`BIOME_SEA_PCTL`) with
  one split: if the percentile lands on the map's own minimum (a flat
  lake/ocean floor), the table sits on that value and the whole floor is
  waterbed; if it lands on a plateau above the minimum (a plain with pits),
  the table sits just under the plateau so the plain stays land and only its
  pits are water. An explicit setting (1..101 => pct 0..100) is a percent of
  the grid's height range: `sea = min + floor((max-min) * pct / 100)`. Make's
  Sea slider derives the explicit value from the generated map;
- shore = within 2% of the height range above the table (`BIOME_SHORE_EPS`)
  *and* within `clamp(min(w,h)/256, 4, 16)` cells of a waterbed cell (the
  painter's shore ring radius);
- everything else is land. A flat grid has no water concept (all land).

The height-only approximation: a theme whose shore companion is not sand
(Swamp, Blood marsh, Toxic, Coral atoll) still gets the same shore band —
that is what `allow_water` compensates for, so the flooded flat keeps its
reeds/corals instead of turning into an empty basin.

## Determinism contract

`flora_scatter` is `a2b.spec_scatter` step for step with the gate inserted
after a sample's last RNG draw. Three independent streams:

- `seed,99` — sample placement and asset choice (untouched by gating);
- `seed,100` — the user's density thinning, drawn exactly where the vendored
  scatter draws it;
- `seed,101` — the habitat's per-context density scale, drawn only for
  allowed samples.

So the same seed keeps every allowed placement exactly where it was; the
gate only removes samples, and a lower `density` still keeps the same subset
as before. With all-allow rules the output is byte-identical to the vendored
scatter (asserted by the proof harness), so the copy cannot drift silently.

## Proof

`hm2bls-cli floracheck [--size N] [--seed N] [--z N] [--cs S]` builds the
Make-tab terrain for every biome, runs the real emit twice plus one rule-free
run, and checks:

1. zero tree-class anchors on the waterbed and on shore sand (all biomes);
2. land tree counts exactly equal the rule-free run (the gate never shifts
   the stream and never eats a land tree);
3. no cactus in frost biomes, no living conifer in hot/dry biomes (biome
   sets written out in the CLI, independent of the rules table);
4. Coral_Atoll coral (Tentacle_Plant/Jungle_Plant) never anchors above the
   water level;
5. same seed → identical brick lines; the live-preview estimate equals the
   save's flora brick count while the map fits the whole-map scatter
   (≤ 512 studs, where the estimate is exact by construction — and the
   classic estimate now mirrors/quantises heights exactly like the pipeline);
6. `surface_violations == 0` (no flora brick dips below the terrain).

`hm2bls-cli watercheck` additionally proves explicit below/above-water
synthetic cases, preview == save with an explicit level, Make Sea
coherence, Settings round-trips and old-preset Auto defaults.

Also proven separately (temporary harness, not shipped):

- all-allow gated scatter == `a2b.biome_scatter` brick for brick, on the
  default (1-stud cells) and mini (4-stud cells) presets, all 38 biomes;
- flora-off saves stay byte-identical to the pre-change build for every
  preset (default/mini/layered/full) — and with flora on, the terrain body
  is unchanged too (only the flora lines differ).

## Gaps / risks

- The notion of "waterbed" is a height percentile, not a water plane. A
  heightmap with a large flat lowland (Make's `Basin` recipes: swamp, toxic,
  blood marsh, coral atoll — 74..89% of the map at the minimum) is treated as
  a flooded flat: marsh plants stay, trees only grow on its rim. That is the
  intended reading for those themes but it does mean a swamp map has almost
  no trees.
- Themes whose shore companion is not sand still get the shore deny; if a
  future theme wants trees on its (dry) shore band, add a class/context or
  biome override rather than special-casing code.
- (`flora_estimate` whole-map path is exact when handed the same oriented
  terrain grid. The live preview's classic full-res rebuild now matches
  generate's plate rounding, finalize and X mirror, closing the old
  unmirrored-estimate drift.)
- Found while proving this: the *sampled* estimate path (maps over 256
  studs) repeats its 3x3 core windows with overlap when the map is narrower
  than `3 * 128 = 384` studs, so `core_area` exceeds the map area and the
  extrapolation scales the count down. Measured at 257x257: 869 predicted vs
  1550 in the save (-44%). Pre-existing window math in `flora_estimate`
  (`utils/flora.odin`); left untouched here to keep this slice to the
  habitat rules, and because `preview.odin` is being rewritten elsewhere.
  `floracheck` only asserts estimate == save while the whole-map path is in
  effect (<= 256 studs), where the match is exact.
