# Adaptive multi-size LOD + brick-budget autopilot

Two classic-preset features added together because they share one exact
brick-count query (`classic_count_grid` / `classic_exact_count` in
`utils/budget.odin`):

1. **Adaptive multi-size LOD** (`utils/lod.odin`) — the preset's large brick
   on uniform footprints, the small brick on detail, chosen per region.
2. **Brick-budget autopilot** (`utils/budget.odin`) — a target brick count
   met by lowering the effective resolution; reports what it chose.

Both are **off by default**: with `lod = false` and `budget = 0` the pipeline
takes the old code path and output is byte-identical (proved by hash sweep,
see Proofs).

## 1. LOD algorithm (`lod_plan_build`)

Scan the generation grid (heights in plates, mapped colour slots, gapfill
`stacks`) in row-major order. At each free cell that still has a full
`kx*ky` footprint inside the grid (kx,ky = `merge_ratio(small, large)` = 2x2
for Default/Mini/MiniTall):

* **height eligibility**: `hmax - hmin <= 2 * step` (the caller passes
  `tol = max(step, 1)`). The group surface `top` (the top brick's bottom)
  is chosen inside `[max(hmax-step, 0), hmin+step]`, so **every covered
  cell's height error is |top - h| <= step** — never more than the Step
  setting.
* **colour eligibility**: the block's palette slots differ by **at most one
  slot index** (the roadmap's `<=1 slot`), OR every covered cell's palette
  colour lies within `LOD_COLOUR_TOL = 0.35` RGBA Euclidean distance of the
  chosen slot. The perceptual bound is needed because Blockland colourset
  slot order is not perceptual: on the shipped colourset adjacent slots
  17/18 are white vs pink (distance ~0.9), while the Grasslands greens used
  on most maps sit 5 slots apart at distance 0.21. 0.35 merges within-theme
  shades (greens/greys/sands) and refuses cross-theme merges (dark teal vs
  light green = 0.49). Within the block the chosen colour is the dominant
  slot (ties to the lowest slot) for slot-adjacent blocks, else the slot
  with the smallest worst-case distance to the covered cells.
* **brick saving**: the group is emitted as a column of `large` bricks with
  the same z convention as the small towers (top brick's bottom sits at
  `top`, bands step down by `large.shape_z`; the preset's two bricks share
  `shape_z`). `bottom_min = min over covered cells of
  (height - (stacks-1)*shape_z)`. The planner picks the **minimal brick
  count** that seals down to `bottom_min` (lowest bottom
  `= top - (bricks-1)*shape_z <= bottom_min`, and no extra layer below the
  needed stride), subject to **lowest bottom >= 0** so no emitted brick
  starts underground. A no-gap block (`bottom_min == hmin`, spread <= step)
  picks `top = bottom_min` with `bricks = 1` — no hidden extra layer under
  the surface. Gapfill/cliff groups with `bottom_min < hmin` may stack large
  bricks down to seal, but only above plate 0; if the minimal seal cannot
  stay >= 0 within the height-error bound (or `bricks >= sum(stacks)`, i.e.
  no brick saving), the cells keep their small towers. This also prevents
  the old failure where a small spread with single-layer towers produced
  `bricks = 2` and a hidden brick at `bottom = top - shape_z < 0` (Blockland
  dropped those underground bricks on load).

Cells claimed by a group are skipped, so footprints tile the grid without
gaps or overlaps; the group anchor is the top-left claimed cell. This is a
per-region choice: a uniform region that starts at an odd offset still
merges (the old `optimize` pass only ever merged on the fixed kx*ky grid),
and Step-tolerant blocks merge where `optimize` refuses.

`optimize` is skipped when LOD is on (LOD already merges every uniform
footprint optimize would). ModTer presets ignore `lod` (no large brick pair;
`merge_ratio` is 1x1). Full ignores `lod`/`budget` (its granularity is the
knob).

### Geometry invariants (verified by the checker, see Proofs)

* coverage: every grid cell is covered by at least one brick;
* contiguity per cell: each cell's bricks form one contiguous plate column,
  no z gaps, no z overlaps, no duplicate (x,y,z) positions;
* surface: `|reconstructed_top - base_top| <= step` for every cell;
* ground: every brick bottom >= 0 (no underground brick);
* seal: a group's lowest brick bottom <= every covered cell's own lowest
  tower bottom (`bottom_min`), with no surplus hidden layer (minimal count);
* flat no-gap blocks (all `stacks == 1`, spread <= step) use one large brick.

## 2. Brick-budget autopilot (`budget_choose`)

Input: target `budget > 0` (clamped to `MAX_BRICKS`), requested grid dims.
Every candidate is counted with the real `classic_prepare` +
`classic_count_grid` (same merge/wedge logic as emission), so the reported
estimate **is** the emitted brick count.

1. Cap the requested grid to `MAX_PIXELS` (aspect preserved) — a budget run
   may start above the column guard and downscale itself below it.
2. Count the requested grid; if `<= budget`, keep full resolution.
3. Otherwise scale both axes by `sqrt(budget / count)` and recount, up to 10
   rounds; if still over, step 0.95x down to `BUDGET_MIN_DIM = 16`.
4. Grow back in <=2% steps (max 6 rounds) while the count still fits.

Reported in the status line:
`N bricks -> path (WxH), budget T: chosen WxH est N bricks[, LOD P%]` and in
the preview estimate (`eff WxH` + `LOD P% cells`).
If even the minimum 16x16 grid exceeds the target the run fails with
`budget T too small: even 16x16 needs N bricks (...)`.

**Documented tolerance**: the chosen count is always `<= budget`; the
grow-back lands within ~3% below the target on the 512²/120k test (119,716
with no LOD; 116,550 with LOD, which keeps 509x509 resolution instead of
346x346). The budget only changes effective resolution — the LOD toggle is
honoured as set. The initial probe grid must still load, and each candidate
reloads the grids at its size (same stb resize path as a Width/Height
change); a 512² budget run takes ~0.5 s, a 1025→676 downscale ~1.9 s.

Effective dims == preview dims: `preview_compute` runs the same
`budget_choose` and `classic_exact_count` when `lod || budget > 0` and takes
the exact counts, like ModTer Full's exact rebuild. `est_bricks` equals the
saved `Linecount` for LOD, budget, and budget+LOD (verified below).

## 3. Settings / CLI / GUI (append-only)

* `Generate_Params`: `lod: bool`, `budget: int` appended after `cancel`.
* `Settings`: `lod: bool`, `budget: int` appended after `last_out_ns`
  (no `SETTINGS_VERSION` bump; old files load as off/0).
* CLI: `--lod` / `--no-lod`, `--budget N` (default off/0). Works for `gen`
  and `make`, and `--save-settings`/`--settings` round-trips both fields.
* GUI: classic presets get a `LOD (adaptive large bricks)` checkbox after
  Optimise; non-Full presets get a `Brick budget (0 = off)` numeric row
  below Ownership. Both feed `Generate_Params`, the preview key and the
  voxel worker.

## 3b. Integration with wave2 colour sources and colour FX

`feat/wave2` adds `Colour_Source` (`File` / `Auto_Biome` / `Auto_Material`,
auto grids synthesised from the heights via `synth_colours` with no colormap
input), `Color_Map_Opts` (`map_colors_opts`: perceptual CIELAB + ordered
dither) and colour post-processing (`postprocess_colours`: hillshade /
slope_tint). The merged pipeline keeps the `classic_prepare` refactor and
extends it:

* `classic_prepare` maps colours through `map_colors_opts` with the run's
  `Color_Map_Opts`. For `File` it maps the loaded/override colour grid; for
  the auto sources it synthesises a colour grid from the 0..1 source heights
  (`synth_colours(hf, w, h, colour_source, colour_theme, colour_seed)`) and
  maps that — no `cm_img` is loaded or needed. Hillshade / slope_tint run via
  `postprocess_colours` on the finalised plate grid BEFORE the X mirror, so
  preview and save derive the same shade per source cell (exactly the wave2
  ordering).
* Budget: the candidate count (`budget_count_at`) and the generated run both
  skip the colormap load for auto sources; when the budget downscales, only
  the heightmap is reloaded at the chosen size and the auto colour grid is
  synthesised at that size inside `classic_prepare`. `File` reloads both.
* Full keeps wave2's ordering (`map_colors_opts` / `synth_colours`, colour
  FX on the cell grid before the mirror, tiler); `lod` and `budget` are
  no-ops for Full/Layered-LOD as before.
* `preview_compute` carries both parameter sets (`perceptual_colour`,
  `colour_dither`, `hillshade`, `slope_tint`, `colour_source`, `colour_theme`,
  then `allocator`, `lod`, `budget`). Its exact LOD/budget mirror builds the
  same `Generate_Params` (colour source + FX included), so preview == save
  for File, Auto-biome and Auto-material with FX off/on and with lod/budget.
  Its Full exact rebuild also mirrors `full_heights` only once (previously
  mirrored twice, cancelling the flip and shifting the estimate ~0.5-1%).
  The plain (no lod/budget) classic estimate stays the legacy area-scaled
  approximation ("~N bricks") for every colour source; it is exact when the
  preview grid is uncapped (<=128x128) or when the source is Full.

## 4. Measured brick counts

Representative test map: `hm2bls-cli make --theme Grasslands --size 512`
(512², surfaced 8-bit height + biome colourmap), Default preset:

| step | optimize | LOD | reduction |
|---|---|---|---|
| 1 | 238,939 | 162,107 | 32.2% fewer |
| 3 | 224,173 | 131,113 | 41.5% fewer |
| 5 | 211,291 | 121,140 | 42.7% fewer |

Mini and MiniTall emit the same counts (same 2x2 ratio, same `shape_z`
family); shipped `heightmap_gradient.png` at 512²: step 1 optimize 161,536
vs LOD 97,536 (39.6% fewer), step 3 103,936 vs 78,336 (24.6% — optimize
already catches the aligned plateaus there).

Budget on the 512² Grasslands map, step 3:
* target 120,000, no LOD: 346x346, 119,716 bricks (0.24% under);
* target 120,000, LOD: 509x509, 116,550 bricks (2.9% under);
* target 50,000: 223x223, 49,729 bricks;
* ModTer Layered cell 4, target 120,000: 335x335, 119,783 bricks.

## 5. Proofs (branch `scratch/lod-budget`)

* Non-LOD baseline hash sweep (default/mini/minitall/layered/full, step/
  owner/gapfill/ground/optimize/flora variants): byte-identical to base
  commit `eb1ba06`.
* LOD saves: `scripts/savecheck.sh` 7/7; geometry checker on Default, Mini,
  MiniTall at steps 1 and 3: max height error 1 (step 1) / 3 (step 3),
  coverage 262,144/262,144 cells, 0 gap/overlap/duplicate/seal problems.
* Budget saves: savecheck 7/7, height error 0 without LOD / <= step with
  LOD, coverage full.
* Determinism: reruns byte-identical for LOD and budget+LOD.
* Preview == save: exact counts match for LOD (131,113), budget (119,716),
  budget+LOD (116,550), gradient LOD (97,536), MiniTall LOD (131,113).
* Settings round-trip via `--save-settings`/`--settings` byte-identical;
  legacy JSON without the fields loads as off.
* GUI: builds clean, headless smoke under private Xvfb clean.
* LOD underground-brick fix (2026-12-14): synthetic + 512² Default/Mini/
  MiniTall step 1/3/5 x gapfill on/off x cliffs/coast sweep: every brick
  bottom >= 0, 0 duplicate positions, exact coverage / 0 gap/overlap cells,
  max height error <= step, minimal stacks / flat no-gap blocks 1 brick,
  preview == save, determinism, non-LOD byte-identical to base `cdfceb7`,
  savecheck 7/7. mapLOD.bls parsed read-only: 43,033
  bricks, 372 with bottom < 0 (336 with centre z < 0, all 8x8 30brick,
  min bottom -89 plates); mapNOLOD 53,797 with 0 negative.
