# Precise crop preview (`utils/crop.odin`)

Roadmap P3: "run gapfill/optimize/autotile on a capped preview region" so the
preview equals the saved `.bls` brick-for-brick inside the crop. This file
records the design (wave3 tree), the boundary rule, the proof commands and
the remaining gaps.

## What it does

`crop_compute(Generate_Params, x, y, w, h) -> Crop_Result` runs the real
pipeline for a region of the **generation grid** (game orientation — the grid
after the pipeline's X mirror):

- **Coordinates / units**: pixels for classic / ModTer Layered; base cells
  (`gran/4` px per axis) for ModTer Full. With `budget > 0` the budget's
  chosen effective grid is the generation grid (reported as `grid_w/h`).
- **Region**: requested rect is clipped to the map and snapped outward to the
  preset merge alignment (classic optimize block size, Full's largest piece
  span; 1 for LOD), then capped at `PREVIEW_CROP_MAX_CELLS` (128² = 16384
  cells). Empty/outside/oversized regions return a clean error.
- **Membership rule (boundary approximation)**: a brick belongs to the crop
  iff its emitted world **center** lies in
  `[pitch*x, pitch*(x+w)) x [pitch*y, pitch*(y+h))`. A merged block / ModTer
  piece (and its fillers/backing) or cave shell brick that straddles a
  boundary is included whole or excluded whole, never split. This is the rule
  the proof filter applies too, so no geometry is approximated — only the
  spatial cut for bricks whose center sits outside the rectangle.
- **Exact brick lines + count**: the returned `bricks` string is real
  `brick_line` output (same uiName/positions/z/angle/colorIndex/print/OWNER)
  and `brick_count` is the exact emitted count for the region (terrain +
  cave shell; no flora/signs). The result also carries a `Preview` display
  grid (target-region heights/colors/raw, crop bounds/grid, `precise=true`,
  cave boxes, playability report, water plane, pitch) for the existing voxel
  mesh builder.

## Pipeline reuse (wave3 tree)

Every stage that affects brick identity/count/colour goes through the shared
pipeline code, never a re-implementation:

| stage | classic / Layered | ModTer Full |
|---|---|---|
| load / resize / overrides | `load_hm_at`, `load_cm_at` | same |
| target/budget guard + budget autopilot | exact `generate` sequence, including `budget_choose` and effective-size reload | Full is excluded from budget as in generate |
| colour source + options | `classic_prepare` (`synth_colours`, `map_colors_opts` perceptual + blue-noise dither) | `synth_colours`/`map_colors_opts` then `modter_reduce_*` |
| heights / playability / caves | `classic_prepare` (`finalize`, `playability_apply` before mirror, `mirror_columns`, `stacks` gapfill) | `modter_prepare_heights`, `playability_apply`, `cave_rasterize`/`cave_apply_portals`, mirror, `cave_shell_mask` |
| optimize / LOD | `classic_optimize` (fixed block) or `lod_plan_build` (global greedy) | n/a |
| wedge census (Layered) | `modter_layered_wedges` | n/a |
| tiling | n/a | real `modter_tile` on a padded window (origin aligned to the preset's max span, margin `3*max_span + 4` cells) with the cave shell mask; `crop_cave_volume_crop` + `cave_build_plan` on the window plan |
| emission | same loop/format as `generate`, restricted to the expanded region window and filtered by the center rule | same piece/filler/backing + cave-brick emission as `generate`, filtered by the center rule |

Why some prep is full-grid: global min/max grounding (`resize_z`/`ground`),
ModTer smoothing/ground/lift, playability carving and cave portals/volume are
global; computing them on a crop would change values. Wave3's
`classic_prepare` also computes gapfill stacks on the full grid;
`classic_optimize`/LOD/wedge census are cheap linear passes (LOD is globally
greedy, so cropping it would not be deterministic without running the global
planner). Brick emission is region-limited and the Full tiler is windowed +
haloed, so the heavy work is bounded by the crop plus a small halo. Cancel is
polled at phase boundaries, every 16 rows in classic emission, in the Full
tiler (`modter_tile`), and inside `modter_smooth_heights`/`modter_prepare_heights`
(optional cancel arg added with nil default so other callers are unchanged).

Colour options: `colour_source` (File / Auto-biome / Auto-material),
`perceptual_colour` and `colour_dither` (wave3 blue-noise threshold tile) all
match `generate` (proven below). Terrain bricks use `colorFx=0` as in the
pipeline; asset colours/fx are a flora concern.

Wave3 features:
- **Playability** (`playable`/`play_step`): `classic_prepare` applies it for
  classic/Layered; the Full branch calls `playability_apply` before caves and
  mirror in the exact generate order. The crop `Preview` carries the
  `Play_Report` so the 3D header shows the same route/cliff line.
- **Caves** (`cave_ops`, ModTer Full only): rasterised/mirrored on the full
  cell grid, shell mask passed to the windowed tiler, windowed `Cave_Volume`
  sliced for `cave_build_plan`; cave shell bricks are emitted with the same
  center rule and included in the exact count. Their boxes are also added to
  the crop `Preview` mesh (`cave_boxes` in crop-local coordinates).
- **Water level** (`water_level`): drives flora gates and the view-only 3D
  water plane. Crop terrain bricks do not depend on it; the crop `Preview`
  resolves the water plate against the full effective height grid so the
  water plane sits at the same level as the full preview/save.

## GUI

3D pane header gains a **Crop** checkbox plus X/Y/W/H number boxes (generation
grid cells, game orientation), placed after wave3's Shade/Raw/Pal/Water
toggles and with tooltips on the checkbox, each field and the pane hint.
When on:

- title reads `PRECISE CROP — exact .bls bricks (game grid)`;
- the pane gets an accent border and a `PRECISE CROP` corner tag;
- the estimate line reports `Precise crop: N bricks exact`, the region and
  `terrain bricks exact (no flora)` (+ `· cave N` when caves are on), with the
  playability line when active; the save-size line stays the last Generate's
  exact size;
- the preview worker runs `crop_compute` instead of `preview_compute`,
  inherits the existing cancel/cooldown/rebuild plumbing, re-frames the camera
  when entering/leaving or changing the region, and shows crop errors in the
  pane (e.g. out-of-map / too-large region);
- the palette overlay uses the crop's mapped slots; Raw uses source colours
  (mapped fallback for auto colour sources in classic presets, since
  `classic_prepare` does not retain the synthesised grid).

With Crop off, `preview_key` is byte-identical to the wave3 key and the
existing capped preview path/estimate (incl. playability, caves, water plane)
is untouched. All wave3 controls and tooltips are preserved; crop fields use
new unique widget ids (62..65) clear of ramp/play-step/cave/water ids.

The displayed crop mesh is still the preview model's per-cell **column-top**
mesh (step-shaped columns, game orientation), plus cave boxes when caves are
active — not decoded ramp/wedge/corner solids. The exact brick lines/count
come from the real pipeline output; only the mesh visualization is
approximate.

## CLI

```
hm2bls-cli crop --hm H [--cm C | --colour-source biome|material] --cs S \
    --out O --crop X Y W H [same gen options as gen]
```

Writes a valid `.bls` (same header/description/64-line palette) containing
only the crop's bricks and prints the exact count + snapped region/grid.
`--times` prints stage timings. Output extras (`--report*`, `--thumbnail`)
are accepted but not written by `crop`; flora and print `--signs` are not
part of the crop (terrain + cave shell only).

## Integration note for rivers/lakes

`crop_compute` takes the full `Generate_Params` (no extra crop-specific
preview parameter list), so new preview/pipeline fields on `Generate_Params`
flow through without signature churn: add the field to `Generate_Params`, set
it in `preview3d`'s crop `Generate_Params` builder (and CLI
`gen_params_from_opts`), and handle it in `crop_compute` if it changes emitted
bricks or the preview mesh. The worker job snapshots the wave3 fields
(`playable/play_step/cave_ops/water_level`) alongside the crop fields so the
crop and normal preview paths stay in lockstep.

## Proofs (run on the wave3 tree, 2026-12-14)

Test inputs: procedural 64×64, 256×256 and non-square 60×40 maps
(`make --hm-out/--cm-out`).

1. **Brick-for-brick parity**: for each case, run `gen` for the full save and
   `crop` for multiple regions; filter the full save's brick chunks by the
   same center rule and compare byte-for-byte with the crop save's brick
   lines + counts. All passed:
   - presets default / mini / minitall / layered (4/8/16 cells, wedges on/off)
     / full (gran 4/8/16, smooth 0..20, gapfill on/off), optimize on/off,
     ground, owner (`+-OWNER`), non-square `60x40`, edge/negative region clip;
   - colour options: perceptual, blue-noise dither, perceptual+dither;
     auto colour sources biome/material on classic, Layered and Full; FX
     combined with LOD;
   - LOD on default/mini/minitall (with and without optimize), odd
     non-block-aligned crop boundaries;
   - budget autopilot: default `--budget 4000` on 64² → chosen 49×49; mini
     `--budget 1200 --lod` → chosen 26×26; verified crop regions in the
     effective grid match the full save built with the same budget;
   - playability (`--playable --play-step`) on default/mini/layered/Full
     (gran 4 and 8), combined with caves + FX;
   - caves (`--cave-tunnel`, `--cave-portal`, `--cave-ring`, arch variant) on
     Full gran 4/8; verified cave shell bricks are included in the crop
     (region 32,32 32²: 1972 vs 1966 no-cave bricks, matched full save);
   - water level (`--water 60`, `--water 25`) on default and Full; terrain
     parity holds (terrain independent of water; crop Preview resolves plane).
2. **Determinism**: two `crop` runs with full caves+playable+dither write
   byte-identical `.bls` (`cmp`); auto-biome + budget + LOD reruns also
   byte-identical.
3. **Cancel responsiveness**: headless thread harness on a 512² map,
   cancelling mid-run returned `cancelled=true, ok=false, bricks=0` with
   post-cancel latency ≤ 0.18 s across ModTer Full gran-4 smooth-20+FX and
   classic LOD+FX.
4. **Save structure**: `scripts/savecheck.sh` passes 7/7 on crop saves
   covering cave+playable+FX, playable, water, dither/perceptual and the
   non-square edge clip.
5. **Errors**: budget too small, region outside map, region over the cell cap,
   invalid ModTer print name all exit 1 with the pipeline's message; GUI shows
   crop errors in the pane.
6. **GUI smoke/screenshots** (private `xvfb-run -a` display, isolated
   `HOME`/`HM2BLS_PRESETS_DIR`, clean raylib log, no error signatures):
   - default off: full-map preview estimate unchanged (incl. Water toggle and
     wave3 controls/tooltips);
   - Crop on: title/controls/accent border/`PRECISE CROP` tag, header
     `Precise crop: 1024 bricks exact`, region `0,0 64x64 of 96x96` on a flat
     96²/optimize map (4096 cells / 2x2 optimize = 1024 bricks);
   - editing W re-runs exact crop and updates the count; Crop off returns to
     the unchanged default estimate/preview.
7. Regression: `odin check hm2bls`, `odin check hm2bls/cli`,
   `scripts/check.sh --build`, GUI build, `modtercheck`, `cavecheck` PASS.

## Known gaps / follow-ups

- Flora and print signs are not included in the crop (terrain + cave shell
  only): both are globally placed and their streams depend on the whole map;
  the header says `no flora`. Output extras (report/thumbnail) are ignored by
  `crop`.
- Classic gapfill/optimize/LOD/wedge prep run on the full effective grid
  (cheap linear passes / shared `classic_prepare`); only emission is
  region-filtered. Full tiling is genuinely windowed. For maps at the 1M
  limit, classic prep still scales with the full grid (same as generate's
  mapping/ground requirements).
- Mesh shows column tops plus cave boxes, not decoded ramp/wedge/corner
  geometry; slopes look stepped exactly like the existing preview.
- Auto colour sources show mapped colours in the Raw toggle for classic
  presets (Full samples the synthesised pixel grid).
- Crop coordinates snap outward to merge alignment; a region whose requested
  size would exceed the 128² cap errors rather than silently shrinking.
