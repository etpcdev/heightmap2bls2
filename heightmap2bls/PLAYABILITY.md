# Playability pass — climb limit, stair/ramp route carving, cliff flags

Roadmap P3 **Playability pass** (`utils/playability.odin`). Optional
generation feature, **default off**: with `playable = false` the pipeline
never calls the pass and output is byte-identical to the pre-feature tree.

## Climb model (documented default)

- **Knob**: `play_step` in **plates per stud**, valid range 1..120, default
  **`PLAY_STEP_DEFAULT = 3`** — one standard Blockland brick (3 plates) of
  rise per stud of horizontal travel.
- **Per-grid-cell allowance**: one heightmap grid cell covers `pitch_studs`
  studs horizontally — classic presets use the small brick's stud footprint
  (`1x1x5` = 1, `4x4 5brick` / `4x4 30brick` = 4), ModTer Layered uses the
  chosen cell size (4..64), ModTer Full uses the granularity base cell
  (4..64). The allowed rise between 4-neighbour cells is
  `climb_limit = play_step * pitch_studs` plates.
  On ModTer's fixed 10-plate quantum this makes the default 3 pl/stud allow a
  10-plate ramp/step at gran-4 cells (10 <= 12) and the coarser cells scale
  naturally (gran 8: 20 <= 24, etc.).
- **Shore start**: the lowest cell on the outer border ring (ties resolved
  row-major). On island/coastal maps the border is the water rim; on
  landlocked maps it is the lowest entry point at the map edge.
- **Peak target**: the highest cell (first in row-major order on ties).
- **Climbability**: `abs(h_a - h_b) <= climb_limit` on 4-neighbour cells.
  **Cliffs / steep faces** are counted as cells touching at least one face
  above the limit (`cliff_cells`, percent) and as undirected 4-neighbour
  steep faces (`cliff_edges`), before and after the pass.

## Algorithm

1. Analyse the final height grid (after `resize_z`/Step/ground, before colour
   post-processing, the X mirror and gapfill/optimize/tiler). Record the
   pre-pass cliff cells/faces/percent.
2. BFS from shore to peak under the climb limit. If a route already exists,
   **no heights are changed** (the route is reported with `carved = 0`).
3. Otherwise find a gentle natural corridor with deterministic Dijkstra
   (edge cost `1 + abs(delta_height)` plates, heap tie-break by cell index,
   fixed neighbour order), preferring terrain contours over cliffs.
4. The monotone stair/ramp from shore height to peak height needs at least
   `ceil(delta_q / max_q)` edges (`max_q = climb_limit / quantum`,
   `delta_q = delta / quantum`). If the corridor is shorter, deterministic
   detours lengthen it: free-cell chevrons (`a->c->b`), square detours, then a
   BFS alternate detour around one path edge.
5. Assign heights along the path as
   `start_h + quantum * floor(i * delta_q / edges)` (`i = 0..edges`), so every
   adjacent step is `floor/ceil(delta_q / edges) * quantum <= climb_limit`.
   Start and peak heights are preserved; every carved height lies between
   them (never below the original ground/shore, never a new negative-z
   column).
6. Re-run BFS from shore to confirm the route (`route_ok`), recompute cliffs
   after the carve (`cliff_after_*`) and count reachable coverage
   (`reachable_cells/pct`).
7. Return a `Play_Report`; the pipeline appends a compact status note with
   route verdict, steps, carved cells, cliff percent/cells/faces and climb
   limit.

### Bricks / height lattice / geometry safety

- Heights stay on the preset's own lattice (`quantum`): classic presets use
  `max(Step, 1)`; ModTer Layered uses its cube/step height (10/20/40/80/160
  plates); ModTer Full uses `MODTER_QUANTUM = 10` plates. Full keeps the
  tiler's surface/lift invariant because all modified heights remain
  multiples of 10.
- **Classic presets**: the carved route is emitted as stepped columns of the
  existing preset bricks (classic presets have no ramp brick; the stair is
  literal stepped columns — e.g. `1x1x5`/`2x2x5`, or the 4x4/8x8 preset
  pair). ModTer Layered uses its existing cubes/wedges; ModTer Full uses its
  existing ramps/corners/steps through the tiler where the 10-plate quantum
  allows and cube steps otherwise. No new brick names or add-on packs.
- The pass only edits heights **before** gapfill, optimize/LOD, wedge census,
  mirror and the ModTer tiler, so all those passes recompute stacks/seals
  from the modified grid; no extra bricks are injected, so no overlaps,
  duplicate positions, invalid z or unsealed new faces are introduced.
- Remaining faces above the limit outside the carved route are **flagged**
  (count/percent/faces) rather than terraformed; unrelated cliffs are not
  silently flattened. This is the intended "where possible" scope.

### Scope / failure cases

- Route guarantee holds on the swept maps in `playcheck` (128..512, classic +
  ModTer Layered + ModTer Full, default climb limit).
- A positive climb is impossible on a preset's lattice when
  `climb_limit < quantum` (e.g. step 1 pl/stud on ModTer's 10-plate grid) or
  when the required monotone path length exceeds the grid cell count. The
  pass then leaves heights untouched and reports `NO route` with cliff counts
  still filled (never an invalid save). The default 3 pl/stud works on every
  preset.
- The pass runs on the unmirrored source grid (like colour post-processing),
  so the preview's displayed heights and report match the save per source
  cell. The render mirror only happens afterwards for game orientation.

## Wiring

- `utils/playability.odin`: `Play_Report`, `Play_Cliffs`,
  `play_cliffs`, `playability_apply`, `playability_status_note`,
  `PLAY_STEP_DEFAULT/MIN/MAX`, `play_step_valid`.
- `utils/pipeline.odin`: `Generate_Params` appends `playable`, `play_step`,
  `play_out` (optional report sink). Classic/Layered calls the pass in
  `classic_prepare` before colour FX/mirror/stacks; Full calls it on the
  reduced cell surface before colour FX/mirror/tiler. Status line includes
  `playable: ...`.
- `utils/preview.odin`: `Preview.play` carries the report. `preview_compute`
  appends `playable`/`play_step`, applies the same pass to its preview grid
  (and Full's full-resolution cell grid), and when on takes the **exact**
  classic rebuild path (`classic_exact_count`/`budget_count_at` now return the
  report too), so `est_bricks == Linecount` and the preview report equals the
  save report. Off leaves the old estimate path untouched.
- `utils/presets.odin`: `Settings` appends `playable` (bool) and `play_step`
  (int); old presets load off with step 0 mapped to the default 3.
- CLI (`hm2bls/cli/main.odin`): `--playable` / `--no-playable` (off) and
  `--play-step N` (3, 1..120); carried by `--settings`/`--save-settings` and
  both `gen` and `make`.
- GUI (`gui/gui.odin`, `gui/generate.odin`, `gui/preview3d.odin`): main-panel
  checkbox "Playability (carve stair route + cliff report)" and, when on,
  "Player step limit (plates/stud, 3 = brick)" numeric row; settings
  round-trip; preview key includes both; the 3D stats line appends
  `play route ok/NO route · cliffs X% (N cells, limit Lpl)` when active;
  Generate passes both into the worker and shows the status report.
- `hm2bls/cli/playcheck.odin` — headless acceptance sweep: off bytes valid,
  deterministic and independent of the knob; on bytes valid, deterministic,
  differ only when carved; shore-to-peak route exists; climb limit and cliff
  counts sane; preview estimate and report equal save.

## Verification summary

- `scripts/parity.sh` hash unchanged:
  `1cb4e87b455eb70a1fab8085db9f77718981ed22913078caf897a5d3f990d298`.
- Off output byte-identical to the `origin/feat/wave2` binary across 7
  classic/ModTer/LOD/FX/biome/full-smooth configurations (`cmp`).
- `hm2bls-cli playcheck --cs hm2bls/resources/colorset_default.txt`:
  25 maps (Grasslands/Canyon/Snowfield/Beach x default/mini/minitall/
  layered/full at 128; plus 256/512 classic/Layered/Full), **0 failures**,
  all show `route ok` (both existing and carved routes), deterministic
  reruns, preview `est_bricks == Linecount` and preview report == save report.
- `scripts/savecheck.sh` 7/7 on playable outputs across all five presets
  (Canyon/Beach 128) and a 512 default map; duplicate `(x,y,z)` and negative-z
  scans clean; tiny/odd sizes 1..33 and all 38 themes at 128 pass route ok.
- `scripts/check.sh --build` clean; GUI smoke under private Xvfb with a
  playable-true last-session preset loaded: no error signatures.
