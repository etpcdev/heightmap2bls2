# Precise crop preview (`utils/crop.odin`)

Roadmap P3: "run gapfill/optimize/autotile on a capped preview region" so the
preview equals the saved `.bls` brick-for-brick inside the crop. This file
records the design, the one documented boundary rule, the proof commands and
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
  piece (and its fillers/backing) that straddles a boundary is included whole
  or excluded whole, never split. This is the rule the proof filter applies
  too, so no geometry is approximated — only the spatial cut for bricks whose
  center sits outside the rectangle.
- **Exact brick lines + count**: the returned `bricks` string is real
  `brick_line` output (same uiName/positions/z/angle/colorIndex/print/OWNER)
  and `brick_count` is the exact emitted count for the region. The result also
  carries a `Preview` display grid (target-region heights/colors/raw,
  `precise=true`, crop bounds/grid) for the existing voxel mesh builder.

## Pipeline reuse (wave2 tree)

Every stage that affects brick identity/count/colour goes through the shared
pipeline code, never a re-implementation:

| stage | classic / Layered | ModTer Full |
|---|---|---|
| load / resize / overrides | `load_hm_at`, `load_cm_at` | same |
| target/budget guard + budget autopilot | exact `generate` sequence, including `budget_choose` and effective-size reload | Full is excluded from budget as in generate |
| colour source + options + FX | `classic_prepare` (`synth_colours`, `map_colors_opts` perceptual/dither, `postprocess_colours` hillshade/slope-tint before mirror, finalize, mirror, `stacks` gapfill) | same colour source/options/FX (`synth_colours`/`map_colors_opts`/`postprocess_colours`) then `modter_reduce_*`, `modter_prepare_heights`, mirror |
| optimize / LOD | `classic_optimize` (fixed block) or `lod_plan_build` (global greedy) | n/a |
| wedge census (Layered) | `modter_layered_wedges` | n/a |
| tiling | n/a | real `modter_tile` on a padded window (origin aligned to the preset's max span, margin `3*max_span + 4` cells) |
| emission | same loop/format as `generate`, restricted to the expanded region window and filtered by the center rule | same piece/filler/backing emission as `generate`, filtered by the center rule |

Why some prep is full-grid: global min/max grounding (`resize_z`/`ground`),
ModTer smoothing/ground/lift and colour FX are global; computing them on a
crop would change values. Wave2's `classic_prepare` also computes gapfill
stacks on the full grid; `classic_optimize`/LOD/wedge census are cheap linear
passes (LOD is globally greedy, so cropping it would not be deterministic
without running the global planner). The brick emission is region-limited and
the Full tiler is windowed + haloed, so the heavy work is bounded by the crop
plus a small halo. Cancel is polled at phase boundaries, every 16 rows in the
classic emission, in the Full tiler (`modter_tile`), and inside
`modter_smooth_heights`/`modter_prepare_heights` (optional cancel arg added
with nil default so other callers are unchanged).

Colour FX/auto colour: `colour_source` (File / Auto-biome / Auto-material),
`perceptual_colour`, `colour_dither`, `hillshade`, `slope_tint` all match
`generate` (proven below). Terrain bricks use `colorFx=0` as in the pipeline;
asset colours/fx are a flora concern.

## GUI

3D pane header gains a **Crop** checkbox plus X/Y/W/H number boxes (generation
grid cells, game orientation). When on:

- title reads `PRECISE CROP — exact .bls bricks (game grid)`;
- the pane gets an accent border and a `PRECISE CROP` corner tag;
- the estimate line reports `Precise crop: N bricks exact`, the region and
  `terrain bricks exact (no flora)`; the save-size line stays the last
  Generate's exact size;
- the preview worker runs `crop_compute` instead of `preview_compute`,
  inherits the existing cancel/cooldown/rebuild plumbing, re-frames the camera
  when entering/leaving or changing the region, and shows crop errors in the
  pane (e.g. out-of-map / too-large region);
- the palette overlay uses the crop's mapped slots; Raw uses source colours
  (mapped fallback for auto colour sources in classic presets, since
  `classic_prepare` does not retain the synthesised grid).

With Crop off, `preview_key` is byte-identical to the wave2 key and the
existing capped preview path/estimate is untouched.

The displayed crop mesh is still the preview model's per-cell **column-top**
mesh (step-shaped columns, game orientation) — it shows the exact region's
final surface/colours, not decoded ramp/wedge/corner solids. The exact brick
lines/count come from the real pipeline output; only the mesh visualization
is approximate.

## CLI

```
hm2bls-cli crop --hm H [--cm C | --colour-source biome|material] --cs S \
    --out O --crop X Y W H [same gen options as gen]
```

Writes a valid `.bls` (same header/description/64-line palette) containing
only the crop's bricks and prints the exact count + snapped region/grid.
`--times` prints stage timings.

## Proofs (run on the wave2 tree, 2026-12-14)

Test inputs: procedural 64×64 and 256×256 maps (`make --hm-out/--cm-out`) and
a 60×40 non-square map.

1. **Brick-for-brick parity**: for each case, run `gen` for the full save and
   `crop` for multiple regions; filter the full save's brick chunks by the
   same center rule and compare byte-for-byte with the crop save's brick
   lines + counts. All passed:
   - presets default / mini / minitall / layered (4/8/16 cells, wedges on/off)
     / full (gran 4/8/16, smooth 0..20, gapfill on/off), optimize on/off,
     ground, owner (`+-OWNER`), non-square `60x40`, edge/negative region clip;
   - colour options: perceptual, dither, perceptual+dither, hillshade,
     slope-tint, all combined; auto colour sources biome/material on classic,
     Layered and Full; FX combined with LOD;
   - LOD on default/mini/minitall (with and without optimize), odd
     non-block-aligned crop boundaries;
   - budget autopilot: default `--budget 4000` on 64² → chosen 49×49; mini
     `--budget 1200 --lod` → chosen 26×26; verified crop regions in the
     effective grid match the full save built with the same budget.
2. **Determinism**: two `crop` runs with LOD write byte-identical `.bls`
   (`cmp`); headless harness reruns with auto-biome + FX + LOD return equal
   bricks/count/heights/colors.
3. **Cancel responsiveness**: headless thread harness on a 512² map,
   cancelling mid-run returned `cancelled=true, ok=false, bricks=0` with
   post-cancel latency ≤ 0.18 s across ModTer Full gran-4 smooth-20+FX and
   classic LOD+FX (the Full case had 0.176 s post-cancel at a 100 ms cancel;
   a 350 ms cancel landed in 0.002 s).
4. **Errors**: budget too small, region outside map, region over the cell cap,
   invalid ModTer print name all exit 1 with the pipeline's message; GUI shows
   crop errors in the pane.
5. **GUI smoke/screenshots** (private `xvfb-run -a` display, isolated
   `HOME`/`HM2BLS_PRESETS_DIR`, clean raylib log, no error signatures):
   - default off: `Est: ~9216 bricks` unchanged full-map preview;
   - Crop on: title/controls/accent border/`PRECISE CROP` tag, header
     `Precise crop: 1024 bricks exact`, region `0,0 64x64 of 96x96` on a flat
     96²/optimize map (4096 cells / 2x2 optimize = 1024 bricks);
   - editing W to 6324 (clipped to 96) re-runs exact crop → 1536 bricks
     (96x64 / 2x2), confirming region edit triggers exact rebuild;
   - Crop off returns to the unchanged default estimate/preview.
6. Regression: `odin check hm2bls`, `odin check hm2bls/cli`, GUI build,
   `modtercheck` PASSED, `fuzz --iters 30 --flags 20 --size 32` PASS. (A
   separate `makecheck` run fails two pre-existing wave2 mask land/water ratio
   assertions unrelated to crop; left untouched.)

## Known gaps / follow-ups

- Flora is not included in the crop (terrain only): flora scatter is global
  and its placement stream depends on the whole map; the header says so.
- Classic gapfill/optimize/LOD/wedge prep run on the full effective grid
  (cheap linear passes / shared `classic_prepare`); only emission is
  region-filtered. Full tiling is genuinely windowed. For maps at the 1M
  limit, classic prep still scales with the full grid (same as generate's
  mapping/ground requirements).
- Mesh shows column tops, not decoded ramp/wedge/corner geometry; slopes look
  stepped exactly like the existing preview.
- Auto colour sources show mapped colours in the Raw toggle for classic
  presets (Full samples the synthesised pixel grid).
- Crop coordinates snap outward to merge alignment; a region whose requested
  size would exceed the 128² cap errors rather than silently shrinking.
