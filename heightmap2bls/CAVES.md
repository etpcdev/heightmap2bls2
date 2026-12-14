# Caves, tunnels, arch rings (ModTer Full only)

Status: design note for the `scratch/caves` slice. Implementation:
`hm2bls/utils/caves.odin` (ops -> volume -> shell bricks),
`hm2bls/utils/cave_check.odin` (structural proof), `hm2bls/cli/cavecheck.odin`
(headless proofs), `hm2bls/gui/caves.odin` (minimal Caves editor tab).
Pipeline hooks: `hm2bls/utils/pipeline.odin`, `hm2bls/gui/generate.odin`,
`hm2bls/utils/preview.odin`, `hm2bls/gui/preview3d.odin`.

## Scope

* **ModTer Full only, default off.** Nothing changes when no cave ops are
  supplied; `--preset full` without cave flags is byte-identical to the base
  commit, and the four non-Full presets ignore cave flags entirely
  (byte-identical with/without them).
* Other presets never read the cave layer.
* Core deliverable: a deterministic 3D void/shell model with tunnels (flat
  and stepped-arch ceilings), surface portals, arch-ring columns, a paint
  editor tab, exact preview estimate + cave boxes in the 3D preview when the
  preview grid matches the full cell grid, and headless structural proofs at
  every granularity 4/8/16/32/64.

## Data model (`utils/caves.odin`)

Authored primitives are `Cave_Op` records in **normalised map coordinates**
(0..1) so they survive target resizing and granularity changes:

* `Tunnel`: capsule path `(x0,y0)-(x1,y1)`, `radius` in studs, void plate
  interval `[floor, ceil)`, optional `arch` (stepped half-ellipse ceiling).
* `Portal`: circular footprint; lowers the terrain surface grid to `floor`
  before tiling, making an open mouth / clearing.
* `Arch_Ring`: annulus `inner radius .. inner+1 cell`; clears the whole
  footprint to `floor` via the portal pass and emits solid ModTer columns
  in the annulus, anchored on the cleared terrain surface.

`cave_rasterize` turns ops into a `Cave_Volume` on the Full base-cell grid:
per cell a bitset of void layers (`CAVE_QUANT = 10` plates, matching
`MODTER_QUANTUM`), a portal target height, and ring floor/top bounds. The
volume is rasterised in source orientation, portals cut the terrain grid,
then both are mirrored left-right with the heights/colours so they land in
game orientation exactly like the surface.

## Shell construction (`cave_build_plan`)

For every carved void column (non-portal) with desired interval `[lo, hi)`:

1. **Floor slab**: one ModTer class cube of the same base-cell footprint
   whose top is exactly `lo` (`modter_fill_pick` chooses the tallest class
   fitting `lo`, capped at one base step). No piece bottom goes below 0.
2. **Ceiling + roof**: pick the lowest `ceil_bottom >= hi` for which
   `[ceil_bottom, terrain_bottom)` is exactly representable by base-size
   classes (full steps plus one remainder class). `terrain_bottom` is the
   existing Full terrain column's own bottom (`modter_cell_bot`, including
   fillers/backing, read from `plan.pieces`). The roof is filled solid from
   the ceiling up to the terrain piece bottom, so it seals against the
   existing terrain shell and can never overlap it.
3. **Walls**: every non-void cell 4-adjacent to a void cell gets a solid
   column from the lowest adjacent floor bottom up to that cell's
   `terrain_bottom`. Portal mouths and ring cells are left open/owned by
   their own ops.
4. **Ring columns**: `Arch_Ring` annulus cells emit solid columns from their
   portal-cleared terrain top up to `ceil` (rounded down to a representable
   height).

Cave shell bricks are all base-size (`gran` studs) **closed ModTer cubes**
(`MT_CUBE` / `MT_HFULL` or a class cube for a partial band). They resolve
through the existing `modter_plan_def` tables, so every uiName is one of the
shipped `Server.cs` names and every `shape_x/shape_z` matches the emitted
centre z.

### Avoiding terrain overlap: `no_fill_mask`

`modter_tile` gained an optional trailing `no_fill_mask: []u8 = nil`
parameter (nil = unchanged). When caves are active the pipeline builds
`cave_shell_mask(vol)`: all void, portal, ring and 4-neighbour wall cells.
At masked cells the tiler keeps the top terrain piece (and any open-bottom
backing) but suppresses the filler ladder, and flat/slope block merges are
rejected if any covered cell is masked. This keeps the terrain shell above
the cave roof/walls with no overlapping bricks while the cave builder fills
the space below it. Unmasked cells keep the normal Full filler/seal rules.

### Why cubes and not the inverse family

The packs ship inverse ramps/corners (`Ramp Inv.`, `CornerA/B Inv.`, etc.)
only for 4x full and 1/2h at 8/16/32 (no inverse pieces in the BasicPack);
their solids are flat-topped with a hollow underside, which is only useful
for overhang *undersides*. This slice deliberately emits only closed cubes
(the universal sealing piece, shipped at every size/class), which makes the
no-overlap/no-floating proof exact and keeps every granularity valid. The
inverse family remains a documented future extension for curved arch
undersides; no unverified orientation is emitted.

## Editor (GUI, minimal)

The paint editor gained a fifth tab **Caves** (`gui/caves.odin`):

* `Enable caves (Full only)` checkbox (default off; turning it off leaves
  ops in place but they are not passed to Generate/preview).
* Tools: **Carve** (drag paints tunnel segments using the current Size in
  pixels, Floor/Ceil plates and Arch profile toggle), **Portal** (clears
  surface to Floor at the cursor), **Ring** (places an `Arch_Ring`).
* Undo / Redo / Clear over `Cave_Op` snapshots.
* The heightmap canvas draws a 2D overlay of tunnel paths, portal circles
  and ring outlines; painting auto-enables the layer. Ops are session state
  like the painted height/colour grids (not persisted in Settings JSON).

Generate snapshots the ops into `Gen_Job` on the worker; preview snapshots
them into `Voxel_Job`; `preview_key` includes `cave_on` and `cave_seq`.
Exact Full preview estimate includes the cave bricks (`est_cave`, shown as
`· cave N` in the breakdown) and `Preview.cave_boxes` feeds extra box quads
to the 3D mesh when the preview cell grid matches the full cave grid.

## Headless CLI

`hm2bls-cli gen/make` accept repeated cave flags:

```
--cave-tunnel X0,Y0,X1,Y1,RADIUS,FLOOR,CEIL[,ARCH]   (normalised x/y, radius studs, plates)
--cave-portal X,Y,RADIUS,FLOOR
--cave-ring   X,Y,RADIUS,FLOOR,CEIL
```

`hm2bls-cli cavecheck` (no files needed) runs synthetic flat plateaus at
every granularity 4/8/16/32/64:

* **flat tunnel** with two surface portals: asserts walkable end-to-end
  (single walk component, single portal component, every walkable void
  cell reachable), solid floor, solid ceiling reaching terrain bottom, no
  void intrusion, `CAVE_HEADROOM` (20 plates), no duplicate/overlapping
  brick positions (terrain + cave together), all cave bricks face-connected
  to terrain (no floating components/unreachable cave bricks), and
  determinism by rebuilding and comparing cave brick lists;
* **arch-profile tunnel** with the same checks plus a lowered edge ceiling;
* **arch ring** on portal-cleared ground: walkable opening, connected ring
  bricks anchored to the terrain top, determinism.

## Verification commands (this slice)

```
odin check hm2bls
odin build hm2bls/cli -out:hm2bls/hm2bls-cli
hm2bls/hm2bls-cli cavecheck      # PASSED
hm2bls/hm2bls-cli modtercheck    # PASSED (no regression)
scripts/savecheck.sh <cave-save> # 7/7 ok
```

Generated a 20x14 flat-plateau save at gran 4 with a spanning tunnel and
two portals: `savecheck.sh` 7/7, rerun byte-identical (`cmp`). Full with no
cave ops `cmp`-identical to a CLI built from `origin/feat/wave2`; default/
mini/minitall/layered with cave flags `cmp`-identical to the same runs
without flags. GUI built and ran a private-Xvfb smoke with a clean log.

## Known limits / follow-ups

1. Cave ops are session state (not in Settings JSON), and a new heightmap
   load clears the cave layer like other edited grids.
2. Floors are flat per tunnel interval (no sloped/stepped ramps or multiple
   disconnected tunnel levels per column; overlapping ops in a column merge
   into one interval).
3. Carved cells without enough clearance below the terrain piece lower
   ceiling/clip (reported as `clipped` internally; `cavecheck` requires 0
   on its synthetic fields). A GUI user sees only the valid carved part.
4. The wall/roof fill uses base-size columns (no multi-size merging yet),
   so a very long/deep tunnel costs more bricks than it could.
5. The 3D preview cave boxes only draw when the preview cell grid equals the
   full cave grid (capped previews on very large maps show the exact
   estimate but not the cave boxes).
6. Arch rings are annular portal structures on cleared ground, not a true
   curved 3D arch geometry; arched ceilings are stepped at cell resolution.
7. Inverse (`* Inv.`) pieces are not emitted (see above).
