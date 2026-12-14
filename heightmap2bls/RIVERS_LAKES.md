# River networks + lake flooding (P3)

Design note for the two opt-in terrain hydrology features in
`utils/hydro.odin` (plus `utils/riparian.odin` for river-bank reeds).
Both toggles default **off**: with `rivers = false` and `lakes = false`
the pipeline, preview and Settings path are byte-identical to the previous
build (verified against the base tree's CLI across gen/make/presets/flora/
LOD/ModTer, and against `origin/feat/wave3` with playability/signs/report/
thumbnail/biome-blend/dither/auto-colour enabled).

## Public interface (append-only)

`Generate_Params` (appended at the very end, after wave3's output-extra /
playability fields):

| field | meaning | default |
|---|---|---|
| `rivers: bool` | carve flow-accumulation water channels inset in terrain, seed bank reeds | false |
| `river_strength: int` | plates carved at the channel centre (`1..60`) | 12 |
| `river_width: int` | nominal channel width in cells (`1..9`; Euclidean radius = max(width/2, 0.5)) | 2 |
| `lakes: bool` | flatten basins below the water plane and paint them water | false |
| `lake_level: int` | explicit water plane in **plates**; `-1` = auto from percentile | -1 |
| `lake_level_pct: int` | auto water-plane percentile (`0..100`) | 15 |

`Settings` appends the same six fields after wave3's `water_level` field
(no `SETTINGS_VERSION` bump). Old preset files load `rivers = false,
lakes = false` and stay on the legacy path; the GUI/CLI apply step maps
`lake_level` to `-1` when `lakes` is off, so a missing field and the
explicit auto sentinel are distinguished by the toggle.

**Wave3 water-level integration:** `lake_level == -1` (auto) prefers the
shared wave3 `water_level` setting when it is explicit (encoded 1..101):
the plane is resolved with `water_pct_plate` from the same height-range
percent the flora gates and 3D water plane use (`hydro_resolve_plane`).
When `water_level` is Auto (0, the legacy 5% sea), it falls back to
`lake_level_pct` (default 15). An explicit `lake_level >= 0` (plates)
wins over both. Make preserves the user's Water level setting untouched
(Auto stays Auto, explicit stays explicit); the Sea slider shapes the
terrain only, so `--lakes` follows the preserved level (explicit Water
level if set, else `lake_level_pct`). The explicit `--water PCT` / GUI
Water level row therefore drives lake flooding and the 3D water plane
together. The preview's `water_plate` uses the resolved hydro plane when
lakes are on.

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
sliders (the carved channel is water-coloured; no sand/soil bank colouring);
`Lakes (flood basins to water level)` checkbox + auto percentile
slider + explicit `Lake level plates (-1 = auto)` field. All are in the
preview key, `Generate_Params`, Saved Settings and the live preview job.

`hydro_apply(heights, indices, w, h, p, roles, floor, quantum, cancel,
allocator) -> (Hydro_Result, ok)` is the single pure entry point used by
classic/Layered (`classic_prepare`), ModTer Full (pipeline and preview
exact rebuild), the budget exact-count path and `preview_compute`, so the
live preview consumes the same height/colour math as the save.

## Order and semantics

Hydro runs on the final plate grid + mapped colour grid **before**
playability, caves (ModTer Full cave portals) and the game X mirror, so
preview and save agree per source cell and all masks mirror with the
terrain. Integration order is **hydro -> playability -> caves**: the playability pass receives a protected mask
(lake water cells + river centre cells, `hydro_protected_mask`) and leaves
those heights untouched; with a protected mask it starts from the lowest
dry border cell in the peak's connected component (or a dry shore cell
adjacent to protected water on island maps), so the carved route exists
without raising/flattening a lake or breaking a river's downhill path.
Playability also skips protected cells in its path/detour searches and
falls back to its legacy single-entry behaviour when no mask is supplied
(wave3 off path byte-identical).

### 1. Lakes (`lakes == true`)

1. **Plane:** explicit `lake_level >= 0` is clamped to `floor` and snapped
   **down** onto the preset height lattice (`floor + k*quantum`); auto
   (`-1`) takes the `lake_level_pct` quantile of current heights. If the auto
   percentile lands on a flat map floor while the map has relief and the
   minimum plateau covers **less than half** the map, the plane is bumped
   one lattice step above that floor so the basin actually floods. A
   perfectly flat map, or a broad sea floor covering half the map or more
   (e.g. a coastal map clipped at zero), stays dry under auto; use an
   explicit `lake_level` to flood a sea/coast deliberately. Example:
   explicit 117 at quantum 10 -> plane 110.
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
5. **Shape + colour (channel-only water):** each cell gets the exact
   nearest-centre **Euclidean** distance (`d`, squared distance stamped over
   the bounded centre neighbourhood, ties to the lower centre index).
   Channel radius `radius = max(width/2, 0.5)`: width 2 -> radius 1.0 gives a
   clean ~3-cell channel (centres carry full carve, orthogonal shoulders at
   `d = 1`), width 1 -> radius 0.5 keeps only centre cells (minimum 1-cell
   wide channel; centres are always channel and water-coloured). Channel
   cells (`d <= radius`) are carved — centre full strength, shoulders blend
   down toward the bed while staying >= nearest bed + `ceil(d)` — and those
   cells alone get the **water** role colour, so the river reads as water
   inset into the terrain. Two 8-neighbour rings around the carved channel
   (Chebyshev distance 1..2, stopping at water) are the **bank mask** for
   reeds, left completely uncoloured: no sand/soil role slots are painted,
   and every bank/land cell outside the channel keeps its original terrain
   colour.
   Colour writes only touch channel/lake cells; lake cells keep water.
6. **Role colour mapping:** the water role's canonical sRGB target
   `(27,117,196)` maps to the loaded colourset by nearest RGBA Euclidean
   distance (ties to lowest slot), the same metric as classic mapping; on
   the shipped default colourset it resolves to slot **14** (verified by
   `hydrocheck`). Soil/sand role constants remain defined for API/proof
   compatibility but are no longer painted by rivers.

### 3. Riparian reeds (`rivers == true`)

`river_reeds_emit` (`utils/riparian.odin`) walks the bank mask (in final
post-mirror grid orientation), picks 10% of bank cells deterministically by
hash(seed, col,row), picks an in-cell stud anchor + 4-variant Reeds asset +
quarter-turn from the same hash, and places it through asset2bls'
`fit_asset` / `conform_asset` / `occupancy_fits_asset` using the finished
terrain heights (classic shape_z or Full surface). Bricks are written as
normal host brick lines (Latin-1, walk-through collision from asset2bls),
colours snapped to the host colourset. Reeds, signs and the biome
`flora_emit` pass share one occupancy in `generate`: signpost footprints are
seeded first (signs block both reeds and flora), reeds fill their bank
clusters next, then flora scatters around both (the `Flora_Ctx.occupied`
borrow hook; standalone flora still owns its own occupancy). `no_collide_flora`
(wave3) is passed through to reeds as well as flora/signs. Surface
violations are counted with the same test as flora and stay 0.

Reed placement follows asset2bls terrain-fit rules: Reeds tolerance is
1 plate, so very steep river banks may seed no reeds (e.g. a raw linear
gradient heightmap); flatter Make-tab maps seed them throughout. This is
the existing flora fit contract, not a bypass.

### 4. Output extras integration (wave3)

* Status note appends `(rivers N cells, lakes M cells, reeds K, surface
  violations V)` after the wave3 flora/sign/report/thumbnail/playable notes.
* Report card (JSON/HTML): reeds are counted in the `flora` bucket so the
  existing `terrain + flora + signs == bricks_total` split still holds; an
  additive `bricks_hydro` block (`reeds`, `river_cells`, `flooded_cells`)
  appears only when hydro is active, leaving wave3 reports byte-shaped
  unchanged when off.
* Preview signature appends `rivers, river_strength, river_width, lakes,
  lake_level, lake_level_pct` after wave3's `playable, play_step`; the GUI
  preview key/job carry all of them. Hydro triggers the exact classic
  rebuild like playability/LOD/budget, and the exact Full rebuild applies
  hydro then playability before the X mirror, so preview == save with
  combos.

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
  non-increasing, sink paths split water/edge; only lake and carved
  channel cells are recoloured (water slot) while bank/land colours stay
  unchanged (no sand/soil role painting), and width 1 still yields a
  >=1-cell water channel;
* ModTer Full: hydro writes stay on `floor + 10k`;
* combined hydro -> playability sweep (7 themes x 2 seeds): playable route
  exists on every map while lake water stays flat at the plane and river
  paths stay downhill to sinks;
* preview == save:
  - 48x48 Default map reconstructed column-by-column from the emitted `.bls`
    matches preview heights and colours with rivers+lakes+playable+flora+
    signs+no-collide, reeds present, surface violations 0, duplicate brick
    positions 0;
  - 32x32 Full exact rebuild matches saved `Linecount` with rivers+lakes+
    playable;
  - 64x64 combos with auto-biome colour source + explicit water_level 18% +
    playable: LOD (est == Linecount 4696, route len 55) and budget 1500
    (est == Linecount 1444, route len 31);
* generated saves pass the structural validator (savecheck 7/7), and the
  structural `validate_bls` check inside the preview test.

Water-level integration proof: `hydrocheck` synthetic test encodes an
explicit 30% `water_level` and asserts the lake plane equals
`water_pct_plate` (same percent as wave3's flora/preview water level);
`watercheck` and `cavecheck` stay green with the merged
fields/preview signature.

Additional verification run on the integrated branch:
`scripts/check.sh --build`; off byte-identity against `origin/feat/wave3`
across gen/make combos incl. playability/flora/signs/LOD/biome-blend/
auto-colour/ModTer; `scripts/savecheck.sh` 7/7 + determinism + duplicate-
position 0 on all five presets with rivers+lakes+playable+flora+signs+
report+thumbnail; `playcheck` 25/25; parity hash `1cb4e87b…`;
`modtercheck`/`makecheck`/`floracheck`/`addoncheck`/`stampcheck`/
`curvecheck`/`editorcheck`/`materialcheck`; settings round-trip including
all new fields and an old wave3 Settings JSON loading off byte-identical;
clean GUI smoke under a private Xvfb (defaults off and combined settings
loaded via `last.json`).
