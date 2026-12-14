# Biome transition blending (P3)

Two-theme biome paint: the selected **primary** theme paints the lowlands,
a chosen **secondary** theme paints the highlands, and the two fade into
each other across a graded altitude band instead of meeting at a hard
seam. Off by default (`band = 0`), in which case the painter takes the
original single-theme path and output is byte-identical.

## Criterion: relative altitude band

The blend factor at pixel height `h01` (normalized 0..1, after the painter's
existing `height_ref` rescale) is a smoothstep over a band centred on the
middle of the map's own elevation range:

```
span   = hmax - hmin                   (full-grid min/max prepass)
center = hmin + 0.5 * span
half   = span * (band_percent / 100) / 2
t      = smoothstep((h01 - (center - half)) / (2 * half))   clamped 0..1
colour = (1 - t) * shade(primary, pixel) + t * shade(secondary, pixel)
```

- Below the band `t = 0` -> pure primary; above `t = 1` -> pure secondary.
- Inside the band both themes are shaded on the same stencil/character/roll
  inputs, then RGB is lerped continuously. No per-pixel switch or seam.
- Relative to the map's own range, so native file maps and Make maps both
  use the full band regardless of absolute height scale.
- Deterministic: fixed min/max scan, pure arithmetic, no RNG state; cancels
  at the same row boundaries as the rest of the painter (a cancelled run
  commits nothing).

Why altitude: it is the landscape gradient the zoned painter already uses
for shore/lowland/peak/snow companions, and it produces natural contour-
following transitions (forest -> alpine, grass -> desert plateau) without
requiring the user to draw or place a boundary.

## Code

- `hm2bls/utils/biome.odin`
  - `Biome_Blend{secondary, width}` (width = band percent 0..100; 0 = off).
  - `biome_height_range` (blend-only min/max prepass).
  - `biome_blend_weight` (smoothstep band weight).
  - `biome_shade` (the existing per-pixel rule body parameterized by theme;
    single-theme calls it once, blend calls it twice and lerps).
  - `biome_paint(..., blend: Biome_Blend = {})` shared by GUI Auto-biome,
    Make, CLI `paint`/`make`/`colorset` synth.
- GUI: Colour tab -> Biome view has a **Blend** secondary-theme picker
  (reuses the 2-column theme menu in secondary mode) and a **Band %**
  slider/number (0 = off). Make-tab Generate and Auto-biome both call the
  shared painter with the current settings; status/caption notes the blend.
- CLI: `--theme2 NAME|N` and `--blend N` (0..100) on `paint`, `make`,
  `colorset` (and accepted by `gen` for settings round-trip).
- Settings: `biome_sec` and `biome_blend` appended to `Settings`
  (SETTINGS_VERSION stays 1; old files load 0/0 = off).

## Acceptance proofs

- Single-theme parity: fixed `make`/`paint` outputs unchanged when blend
  off (width 0 or secondary == primary) — byte-identical hashes.
- Determinism: reruns byte-identical (CLI + probe).
- Graded band: 256x256 synthetic altitude ramp, Grasslands -> Snowfield,
  band 30% shows 76 graded rows; adjacent-row mean delta peaks at 4.8 RGB
  vs 130.8 RGB at the equivalent hard seam (27x smaller); blend row means
  track `(1-t)A + tB` within 0.31 RGB.
- Real map: 512x512 resized appalachia heightmap contour slice colour jump
  10.3 RGB vs 105.4 hard; contour-crossing adjacent pairs 11.4 vs 105.8;
  full 4033x4033 paint deterministic.
- Preview == save: preview raw grid equals the blended biome layer;
  override-seam save (GUI path) equals the save from lossless exported
  height+colour grids byte-for-byte.
- `savecheck.sh` passes; GUI smoke clean under private Xvfb.
