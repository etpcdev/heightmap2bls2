# Caves, tubes and auto-caves (ModTer Full only)

Implementation:
`hm2bls/utils/caves.odin` (ops/points/auto -> volume -> thin shell bricks),
`hm2bls/utils/cave_check.odin` (structural proof),
`hm2bls/cli/cavecheck.odin` (headless proofs incl. preview == save),
`hm2bls/gui/caves.odin` (Caves tab: one tube brush + Auto caves + 3D editor),
`hm2bls/utils/caves_test.odin` (elastic drag smoothing unit tests).
Pipeline hooks: `hm2bls/utils/pipeline.odin`, `hm2bls/utils/crop.odin`,
`hm2bls/utils/preview.odin`, `hm2bls/gui/generate.odin`,
`hm2bls/gui/preview3d.odin`.

## Scope

* **ModTer Full only, default off.** Nothing changes when no cave ops/auto
  config are supplied; `--preset full` without cave flags is byte-identical
  to the base commit, and every non-Full preset ignores cave flags/config
  entirely (byte-identical with/without them).
* The Caves tab has **one brush only**: the regular tube/carve brush. There
  is no Portal/Ring/Arch brush picker in the GUI. Legacy CLI flags
  `--cave-portal` / `--cave-ring` remain hidden compatibility inputs with
  bounded, non-pit semantics (see below).
* Deterministic 3D void/volume model used identically by Generate, live
  preview and precise crop (`preview == save` brick counts), plus headless
  structural proofs at granularities 4/8/16/32/64 and synthetic heightmaps.

## Data model (`utils/caves.odin`)

### Authored primitives

`Cave_Op` records live in **normalised source-image coordinates** (0..1) so
they survive target resizing / granularity changes:

* `Tunnel`: capsule path `(x0,y0)-(x1,y1)`, `radius` in studs, void plate
  interval `[floor, ceil)`. Optional `sloped` + `floor1`/`ceil1` interpolate
  the floor/ceiling along a 3D tube segment (used by the 3D editor). `arch`
  is legacy CLI-only stepped-ceiling compatibility.
* `Portal` (legacy CLI only): bounded entrance/mouth surface cut, never a
  full-depth shaft.
* `Arch_Ring` (legacy CLI only): bounded portal cut + one thin shell cube
  per ring cell on the cleared ground.

`Cave_Point` is one editable 3D control point: normalised source-image x/y
and `z` = tunnel floor in plates. `cave_ops_from_points` converts a point
path into deterministic sloped `Tunnel` segments (single point -> one-cell
chamber; clear height clamped to >= 10 plates and quantised to the 10-plate
layer grid).

`Cave_Auto` is the heightmap-aware auto-cave configuration:
`enabled`, `count` (default 3, max 16), `depth` (default 100 plates extra
below the minimum-cover floor), `seed` (default 1234). It is appended to
`Generate_Params`, `preview_compute`, crop `Generate_Params` and CLI
(`--cave-auto`, `--cave-auto-count`, `--cave-auto-depth`, `--cave-auto-seed`).

### Volume (`Cave_Volume`)

Per Full base cell: a bitset of void layers (`CAVE_QUANT = 10` plates,
matching `MODTER_QUANTUM`), a portal target height, and legacy ring bounds.
The volume is rasterised in source orientation, clamped to the local terrain
envelope, portals cautiously cut the terrain grid, then volume/grids are
mirrored left-right together so caves land in game orientation exactly like
the surface.

### Height / headroom clamp (`cave_clamp_volume`)

Runs in source orientation after portal cuts and before the mirror:

* void floor >= Full lift (`modter_gran_lift = modter_step(gran)`),
* void ceiling top <= `surf - cover`, with
  `cover = cave_cover_plates(gran) = max_piece_rise + shell` (the tallest
  terrain piece at that granularity plus one shell thickness; `max_piece_rise`
  is `2*step` only at gran 8/16/32 where steep pieces ship, otherwise `step`),
* at least `CAVE_MIN_CLEAR = 10` plates clear; otherwise the cell is dropped
  cleanly. `cave_build_plan` repeats the check against the actual tiled
  terrain piece bottom and mutates the volume if a steep/open-bottom terrain
  piece forces a top-layer clip (never emitting invalid bricks).

### Bounded mouths (no top-to-bottom pits)

`cave_mouth_max_drop(gran) = CAVE_AUTO_CLEAR + cave_cover_plates(gran)`
(40 plates = 16 studs at gran 4; scales with the base cell/shell height at
coarser LODs). `cave_apply_portals` clamps every portal cut to at least
`surf - cave_mouth_max_drop(gran)` and never below the Full lift. A legacy
`--cave-portal`/`--cave-ring` or a shallow manual tube endpoint therefore
forms at most a bounded mouth cut, never a pit from the surface to the cave
floor. `cave_apply_tunnel_mouths` turns a manual tube endpoint that is
already within one mouth depth of the surface into such a bounded portal
cell (clearing its void so the neighbouring tunnel cell opens horizontally
into the mouth).

## Thin closed shell (`cave_build_plan`)

The shell is deliberately THIN and never fills from the cave up to the
terrain bottom (the old solid-mass defect):

1. **Floor slab**: one base-size class cube directly under the void
   `[lo - shell, lo)`.
2. **Ceiling slab**: one base-size class cube directly above the void
   `[hi, hi + shell)`.
3. **Walls**: every non-void cell 4-adjacent to accepted void gets a
   one-base-cell-thick wall spanning only the void's vertical envelope
   `[lo - shell, hi + shell)` (one cell thick in X/Y, holes never filled to
   terrain). Its top is clamped to that cell's terrain piece bottom
   (`min(wall_hi, terrain_bottom)`); if terrain already occupies the whole
   wall envelope the wall is skipped. The interval is rounded to a multiple
   of `modter_unit(gran)` by extending its bottom by less than one unit
   (`cave_fit_interval`, bottom >= 0, top <= terrain_bottom). Portal mouths
   and legacy ring cells are left open/owned by their own semantics.
4. **Legacy ring**: one thin shell cube per ring cell sitting on
   portal-cleared ground (bottom = terrain top after the cut).

`cave_shell_rise(gran)` is the smallest shipped cube class with rise >= 10
plates: 10 plates at gran 4/8/16, 20 at gran 32, 40 at gran 64.
All cave bricks are base-size closed ModTer cubes (`MT_CUBE`; class cubes
from the shipped `Server.cs` tables), so every uiName/shape_z is valid and
the emitted centre z matches the geometry.

### Avoiding terrain overlap: `no_fill_mask`

`modter_tile` keeps the optional trailing `no_fill_mask: []u8 = nil`
parameter (nil = unchanged). With caves active the pipeline builds
`cave_shell_mask(vol)`: all void, portal, ring and 4-neighbour wall cells.
At masked cells the tiler keeps the top terrain piece (and any open-bottom
backing) but suppresses the filler ladder, and block/slope merges reject
masked cells. This keeps the terrain shell above the cave shell with no
overlapping bricks while the thin cave shell floats/connects at entrances
rather than filling under the map.

## Auto caves (`cave_auto_build`)

Heightmap-aware, deterministic from the final source-orientation terrain
cell grid `surf` (after hydro/playability) + `Cave_Auto`:

1. Constants: `clear = CAVE_AUTO_CLEAR = 20` plates (8 studs; hard proof
   minimum stays 10 plates), `shell = cave_shell_rise`, `cover =
   cave_cover_plates`, `min_depth = clear + cover`, `mouth =
   cave_mouth_max_drop = clear + cover`. `depth = min_depth + max(cfg.depth,
   20)` is the drop from a hill peak to the tunnel floor.
2. For up to `count` systems (attempts bounded): pick a deterministic
   pseudo-random cell, climb to a local terrain maximum (8-neighbour), set
   `floor = quantise_down(peak - depth)`, clamp to >= lift, and require
   `peak >= floor + clear + cover` (enough rock).
3. Cells with `surf >= floor + clear + cover` can host a void. From the
   peak, walk a deterministic winding 4-neighbour path (biased straight /
   random turn; length ~ (w+h)/3) through covered cells, plus one branch
   from a mid path cell. Every path cell is one base cell wide (>= 4x4
   studs at gran 4; larger base cell at coarser gran) and 20 plates tall;
   the footprint/height minimums are enforced by construction.
4. Find a bounded entrance mouth: an unvisited 4-neighbour of any path cell
   whose natural terrain lies in `[floor, floor + mouth]` (shallowest cut
   wins, deterministic tie-break). If none exists the system is skipped
   (never a vertical shaft). An existing void/portal column conflict also
   skips the system cleanly (no disjoint stacked voids in one column).
5. Commit void layers `[floor, floor + clear)` on the path cells and set
   `vol.portal[mouth] = floor`. `cave_apply_portals` cuts the terrain surface
   at the mouth to exactly `floor` because its natural drop is <= mouth.

No caves are generated on non-Full presets; on a flat/low map with no
sufficient hills the result is simply empty.

## 3D cave editor (GUI Caves tab)

The Caves tab (not persisted in Settings / presets; session-local like the
painted grids, cleared on a new heightmap) contains:

* **Enable caves (ModTer Full only)** master switch.
* **Auto caves** checkbox + **Count**, **Depth**, **Seed** controls (same
  `Cave_Auto` passed to Generate and preview; toggling auto enables caves).
* **one tube brush**: **Radius** (studs, 2..64) and **Height** (plates,
  10..200, quantised to 10). There is no Portal/Ring/Arch tool picker or
  arch-profile control.
* **Undo / Redo / Del pt / Clear** over point snapshots (also Ctrl+Z/Y and
  Delete/Backspace on the selected point).
* **3D viewport** similar to the live 3D preview, rendered with the live
  capped terrain preview mesh (`app.pv_model`), so it stays cheap on large
  maps (no per-frame terrain mesh creation):
  * right-drag orbit, middle-drag pan, mouse wheel zoom;
  * left-click on terrain adds a control point (ray-march against the preview
    heightfield; point floor is clamped below terrain with full shell cover,
    which makes shallow endpoints eligible for automatic bounded mouths);
  * left-click a point selects it (nearest projected within 12 px);
  * drag a point to move it in the view ground plane (X/Z); hold **Shift**
    to drag vertically (Y -> floor plates);
  * the selected point shows **X (red) / Y (green) / Z (blue) axis handles**:
    dragging a handle constrains motion to that single axis;
  * every point is heightmap-aware clamped: x/y in [0,1], floor >= Full
    lift and floor <= `terrain_plate - clear - cover` (quantised), so points
    stay below terrain and cannot define invalid/above-terrain caves.
  * authored points convert through `cave_ops_from_points` to the exact same
    sloped `Tunnel` ops the pipeline/preview consume; the 3D viewport draws
    tubes (cylinders) and spheres for points/handles.

### Elastic drag smoothing (formula)

When point `i` (the dragged one) moves from old to `target`, delta =
`target - old` (in x, y, z simultaneously). Every neighbour `j` at index
distance `d = |j - i|` moves by `delta * w(d)`:

```
w(d) = CAVE_SMOOTH_STRENGTH * ((CAVE_SMOOTH_RADIUS + 1 - d) / (CAVE_SMOOTH_RADIUS + 1))^2
       0 < d <= CAVE_SMOOTH_RADIUS (else 0)
CAVE_SMOOTH_RADIUS   = 3
CAVE_SMOOTH_STRENGTH = 0.55
```

Then `CAVE_SMOOTH_PASSES = 2` Laplacian relaxation passes run on points
within the radius (dragged point pinned to `target`, endpoints use their own
neighbour):

```
p_j <- (1 - lambda) * p_j + lambda * (p_{j-1} + p_{j+1}) / 2
lambda = CAVE_SMOOTH_LAMBDA = 0.25
```

The drag starts from a pre-drag snapshot each frame, so the smoothing is
deterministic relative to the original curve (no cumulative smearing); on
release all points are height-clamped. Dragging any single point therefore
lerps the rest of the cave into a smooth curve, not a rigid segment.
`cave_smooth_weight` / `cave_apply_point_drag` are pure and unit-tested in
`hm2bls/utils/caves_test.odin`.

`Generate` snapshots authored points into ops (owned `Gen_Job.cave_ops`) and
auto config into `Generate_Params`; preview snapshots both into `Voxel_Job`;
`preview_key` includes cave enable/seq + auto/brush fields. Exact Full
preview estimate includes cave bricks (`est_cave`, shown as `· cave N`) and
`Preview.cave_boxes` feeds extra box quads to the 3D preview when the preview
grid matches the full cave grid.

## Headless CLI

`hm2bls-cli gen/make/crop` accept:

```
--cave-tunnel X0,Y0,X1,Y1,RADIUS,FLOOR,CEIL[,ARCH]   (normalised x/y, studs, plates)
--cave-portal X,Y,RADIUS,FLOOR                       (hidden compat; bounded mouth)
--cave-ring   X,Y,RADIUS,FLOOR,CEIL                  (hidden compat; bounded mouth + thin ring)
--cave-auto [--cave-auto-count N] [--cave-auto-depth N] [--cave-auto-seed N]
```

`hm2bls-cli cavecheck` (run from project root; no files needed for the
synthetic proofs, uses shipped colourset for the preview/save check):

* flat plateau tunnel (`Tunnel` + bounded portals) at every gran 4/8/16/32/64:
  walkable end-to-end (single walk component + single portal component),
  solid floor/ceiling slabs, no void intrusion, min clear, no duplicates/
  overlaps, all shell bricks connected, determinism;
* stepped arch tunnel (CLI legacy) with lowered edge ceiling; thin walls;
* arch ring (CLI legacy) bounded mouth + thin ring bricks, anchored, no
  floating bricks;
* auto caves on 3 synthetic heightmaps (hill, twin ridge, hill+spur) at every
  gran 4/8/16/32/64: at least one cave placed, walkable from a bounded mouth,
  solid floor/ceiling, no void above terrain, floor >= lift, >= 10 plates
  clear, shell thin (no solid mass), determinism of bricks and portal cuts;
* preview == save brick counts for an auto-cave save and a manual tunnel save
  (exact Full estimate vs generated `Linecount`, cave bricks > 0).

## Verification commands

```
odin check hm2bls && odin check hm2bls/cli
odin build hm2bls/cli -out:hm2bls/hm2bls-cli
odin test hm2bls/utils && odin test hm2bls/gui
hm2bls/hm2bls-cli cavecheck         # PASSED
hm2bls/hm2bls-cli modtercheck       # PASSED
hm2bls/hm2bls-cli makecheck --size 128
hm2bls/hm2bls-cli hydrocheck --size 128 --seed 1234 --cs hm2bls/resources/colorset_default.txt
hm2bls/hm2bls-cli watercheck
scripts/parity.sh hm2bls/hm2bls-cli 128  # 1cb4e87b… unchanged
scripts/savecheck.sh <auto/manual cave save>  # 7/7 ok
```

Verified saves: Full gran 4 128x128 auto caves (`--cave-auto --cave-auto-count
3 --cave-auto-depth 100 --cave-auto-seed 1234`, 11931 bricks) and manual
tunnel (`--cave-tunnel 0.2,0.5,0.8,0.5,8,100,130`, 11390 bricks): savecheck
7/7, rerun byte-identical. Non-Full with cave flags `cmp`-identical to the
same run without flags. Private Xvfb GUI smoke with isolated HOME/presets
clean; Caves tab/3D editor interacted with via xdotool (tab switch, enable,
add points, drag with elastic smoothing, toggle auto caves) with screenshots
captured.

## Known limits / follow-ups

1. Cave points/ops are session state (not persisted in Settings JSON), and a
   new heightmap load clears the cave layer like other edited grids.
2. One regular GUI brush (tube); legacy Portal/Ring CLI ops remain only for
   compatibility and are bounded (no deep shaft/solid mass).
3. Auto caves pick one flat floor level per system and one-cell-wide tunnels
   (+ branch); no sloped auto tunnels or multi-level chambers yet. Systems
   that cannot find a shallow mouth or would overlap another system's column
   are skipped cleanly.
4. Wall/floor/ceiling shell bricks use base-size cubes (no multi-size
   merging), so long tunnels cost more bricks than a merged shell could.
5. The 3D preview cave boxes only draw when the preview cell grid equals the
   full cave grid (capped previews still show the exact estimate).
6. Coarser granularities (32/64) scale shell thickness (20/40 plates) and
   bounded mouth depth to the base cell/brick height so brick positions stay
   representable; minimum clear void height remains 10 plates (auto uses 20).
7. Inverse (`* Inv.`) ModTer pieces are not emitted (closed cubes only).
