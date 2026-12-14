# River networks + lake flooding (P3)

Design note for the two opt-in terrain hydrology features in
`utils/hydro.odin` (plus `utils/riparian.odin` for river-bank reeds).
Both toggles default **off**: with `rivers = false` and `lakes = false`
the pipeline, preview and Settings path are byte-identical to the previous
build (verified against the base tree's CLI across gen/make/presets/flora/
LOD/ModTer).

## Public interface (append-only)

`Generate_Params` (appended after `budget`):

| field | meaning | default |
|---|---|---|
| `rivers: bool` | carve flow-accumulation channels, paint bed/banks, seed reeds | false |
| `river_strength: int` | plates carved at the channel centre (`1..60`) | 12 |
| `river_width: int` | nominal channel width in cells (`1..9`; radius = width/2) | 2 |
| `lakes: bool` | flatten basins below the water plane and paint them water | false |
| `lake_level: int` | explicit water plane in **plates**; `-1` = auto from percentile | -1 |
| `lake_level_pct: int` | auto water-plane percentile (`0..100`) | 15 |

`Settings` appends the same six fields (no `SETTINGS_VERSION` bump). Old
preset files load `rivers = false, lakes = false` and stay on the legacy
path; the GUI/CLI apply step maps `lake_level` to `-1` when `lakes` is off,
so a missing field and the explicit auto sentinel are distinguished by the
toggle.

**Integrator note (water-level branch):** keep this interface narrow and
additive. A future water-level setting can feed `Generate_Params.lake_level`
(explicit plate plane; quantised/snapped as below) and set `lakes = true`;
`lake_level_pct` remains the auto fallback when `lake_level == -1`. New
Settings fields should be appended after these, keeping old files loading
zero/false.

CLI (`gen` and `make`):

```
--rivers / --no-rivers      --river-strength N (1..60)   --river-width N (1..9)
--lakes / --no-lakes        --lake-level N (-1 = auto)   --lake-pct N (0..100)
```

GUI panel: `Rivers (channels + bank reeds)` checkbox + strength/width
sliders; `Lakes (flood basins to water level)` checkbox + auto percentile
slider + explicit `Lake level plates (-1 = auto)` field. All are in the
preview key, `Generate_Params`, Saved Settings and the live preview job.

`hydro_apply(heights, indices, w, h, p, roles, floor, quantum, cancel,
allocator) -> (Hydro_Result, ok)` is the single pure entry point used by
classic/Layered (`classic_prepare`), ModTer Full (pipeline and preview
exact rebuild), the budget exact-count path and `preview_compute`, so the
live preview consumes the same height/colour math as the save.

## Order and semantics

Hydro runs on the final plate grid + mapped colour grid **before** colour
post-processing (hillshade/slope tint) and the game X mirror, so preview
and save agree per source cell and all masks mirror with the terrain.

### 1. Lakes (`lakes == true`)

1. **Plane:** explicit `lake_level >= 0` is clamped to `floor` and snapped
   **down** onto the preset height lattice (`floor + k*quantum`); auto
   (`-1`) takes the `lake_level_pct` quantile of current heights. If the auto
   percentile lands on a flat map floor while the map has relief, the plane
   is bumped one lattice step above that floor so the basin actually floods
   (a perfectly flat map stays dry). Example: explicit 117 at quantum 10
   -> plane 110.
2. **Flood:** every cell with `height < plane` is set to `plane` and its
   colour slot becomes the colourset slot nearest the canonical **water**
   colour. Cells at or above the plane are untouched (**dry land
   unchanged**). Cells equal to the plane are dry (strictly-below rule).
3. **Lattice safety:** the plane is on the same lattice as the terrain, so
   classic/Layered tilers and ModTer Full's 10-plate surface model stay
   valid (Full: `floor = modter_gran_lift(gran)`, `quantum =
   MODTER_QUANTUM = 10`; Layered: cube step; classic: `max(step,1)`).

### 2. Rivers (`rivers == true`)

1. **Routing:** deterministic priority flood over the land grid (seeds =
   map boundary cells + lake cells when lakes are on), 8-neighbour, binary
   min-heap keyed `(filled height, cell index)`. Every non-seed cell gets a
   parent one step toward a sink on the filled routing surface; the pop
   rank is a ready-made topological order (parent rank < child rank).
2. **Accumulation:** reverse pop order sums upstream area into each parent
   (water/boundary sinks do not accumulate). Stream threshold =
   `max(12, w*h / 128)` cells.
3. **Network mask:** land cells with accumulation >= threshold are river
   centre cells. Accumulation is non-decreasing downstream, so every centre
   cell's land parents are centre cells or a water/boundary sink; any
   orphaned centre cell is dropped defensively.
4. **Carving (no uphill):** centre cells are processed source-to-sink
   (descending pop rank). Each cell's desired height is
   `snap_down(max(river_floor, height - strength))`, then clamped by the
   lowest height permitted by every upstream river child
   (`max_allowed[parent] = min(child final)`). This guarantees for every
   flow edge `parent -> child`: `final[parent] <= final[child]` — no uphill
   segment — and every river chain ends at a map-edge cell or a lake cell
   (which is never carved below the lake plane; `river_floor` is the lake
   plane when lakes are on, else the preset floor).
5. **Shape + colour:** multi-source BFS gives each cell the nearest centre
   and Chebyshev distance. `d <= radius` (`radius = clamp(width/2,0,4)`) is
   the channel footprint: the centre is carved full strength, shoulders
   blend down toward the bed while staying >= nearest bed + distance, and
   all channel cells get the **water** role colour. Ring `d == radius+1` is
   **sand**, ring `d == radius+2` is **soil**; both rings are the bank mask
   for reeds. Colour writes only touch land cells (lake cells keep water).
6. **Role colour mapping:** canonical sRGB targets mapped to the loaded
   colourset by nearest RGBA Euclidean distance (ties to lowest slot), same
   metric as classic mapping: water `(27,117,196)`, soil `(100,50,0)`,
   sand `(255,224,156)`. On the shipped default colourset these resolve to
   slots **14 / 8 / 20** (verified by `hydrocheck`).

### 3. Riparian reeds (`rivers == true`)

`river_reeds_emit` (`utils/riparian.odin`) walks the bank mask (in final
post-mirror grid orientation), picks 10% of bank cells deterministically by
hash(seed, col,row), picks an in-cell stud anchor + 4-variant Reeds asset +
quarter-turn from the same hash, and places it through asset2bls'
`fit_asset` / `conform_asset` / `occupancy_fits_asset` using the finished
terrain heights (classic shape_z or Full surface). Bricks are written as
normal host brick lines (Latin-1, walk-through collision from asset2bls),
colours snapped to the host colourset. The reed occupancy is shared with
the biome `flora_emit` pass so the two never overlap; surface violations are
counted with the same test as flora and stay 0.

Reed placement follows asset2bls terrain-fit rules: Reeds tolerance is
1 plate, so very steep river banks may seed no reeds (e.g. a raw linear
gradient heightmap); flatter Make-tab maps seed them throughout. This is
the existing flora fit contract, not a bypass.

## Preset limits / known behavior

* **ModTer Full**: writes stay on `{lift + k*10}`; snapped-down carving and
  lake plane keep the tiler's 10-plate quantum valid. Full's vertical
  resolution is therefore 10 plates (a strength below 10 may carve one
  step; bank snapping can round a shoulder down to the bed lattice).
* **ModTer Layered**: lattice = cube step (e.g. 20 plates at 8x); river
  strength below the cube step likewise snaps.
* **Classic**: lattice = `max(step, 1)`; with Step > 1 channels quantise
  to the step.
* **Priority-flood routing** routes closed depressions over their spill
  saddle; carving can cut a spill channel when a closed basin has no lake
  to terminate in. With lakes on, basins below the plane terminate rivers
  at the flat water plane instead.
* **ModTer Full preview parity**: the exact rebuild matches the saved brick
  count when the input heights lie on the 10-plate lattice (as generated
  from 16-bit or quantised sources); a pre-existing 8-bit half-step rounding
  difference in the Full preview's cap-grid path is unchanged by hydro.
* **Reeds** are plain 1x1-scale asset2bls bricks even on Mini/ModTer
  presets (same as the existing flora post-process).

## Proofs

`hm2bls-cli hydrocheck --cs hm2bls/resources/colorset_default.txt`
runs synthetic fields + a 7-theme x 2-seed Make sweep and the preview/save
parity checks (last run at `--size 128 --seed 1234`, all pass):

* off identity (`Hydro_Params{}` leaves heights/indices untouched);
* determinism (two runs byte-identical grids + masks);
* synthetic + swept lakes: flooded cells flat at the plane with the water
  slot; dry cells unchanged in lakes-only runs; combined runs keep lake
  cells flat; explicit level 117 @ quantum 10 -> plane 110;
* synthetic + swept rivers: parent ranks acyclic, every centre cell
  reaches a sink (water or map edge), every downstream height
  non-increasing, sink paths split water/edge (size 128 run: sweep totals
  9030 river cells; with lakes 3549 water sinks / 1370 edge);
* ModTer Full: hydro writes stay on `floor + 10k`;
* preview == save: 48x48 Default map reconstructed column-by-column from the
  emitted `.bls` matches preview heights and colours, reeds present,
  surface violations 0, duplicate brick positions 0; 32x32 Full exact
  rebuild matches saved `Linecount`;
* generated saves pass the structural validator (savecheck 7/7), and the
  structural `validate_bls` check inside the preview test.

Additional verification run in the scratch branch:
`scripts/check.sh --build`, off byte-identity comparison against
`origin/feat/wave2` across 8 gen/make combinations (incl. flora/LOD/ModTer/
auto colour), `scripts/savecheck.sh` 7/7 on all five presets with
rivers+lakes, `scripts/smoke.sh` clean GUI smoke under a private Xvfb (defaults off and
with rivers+lakes+flora enabled via loaded `last.json`), and `modtercheck`
passed.
