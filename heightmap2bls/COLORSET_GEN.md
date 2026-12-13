# Colorset generation spec — heightmap2bls

One-click Blockland-compatible colorset: **55 fixed + 9 biome-sampled = 64 max**.
Roadmap item "Colorset generation" points here.

## Slot layout

- Slots 0–54: fixed base palette (curated once, hardcoded).
- Slots 55–63: biome-sampled, rewritten on every generation run.
- Writer emits DIV groups (`Base`, `Nature`, `Builds`, `Biome`) so the
  palette overlay renders them as columns (loader skips DIV lines).

## Base palette (55 fixed)

Greedy max-coverage pick in RGB space from the candidate pool (default
37 + all 38 biome palette/companion colours), then human eyeball review.
Must cover the nature ramp (soil browns, foliage greens, rock greys,
sand, water blues, snow) plus general-build staples (primaries,
black/white/greys, wood tones). All opaque (alpha 255).

## Biome sampling (9 slots)

Source priority: actual painted pixels — Biome layer if present, else
File colormap. Frequency histogram + min-distance distinctness filter →
top 9, deterministic iteration order with RGB tie-break. Fallback: the
active theme's palette table when no grid exists. Alpha follows the
source (colormap alpha is usually 1.0).

## Writer + UI

- 64 colour lines, 0–255 int format (matches most of the default file).
- `Gen` button on the Colorset file row: Save-As dialog with a generated
  default name, then auto-loads into the row. Status names the theme
  that filled the 9.
- Button-only refresh (never auto on Generate — no surprise shifts).

## Proofs

Loader round-trip yields exactly 64; pipeline accepts it; same grid →
byte-identical file; in-game load by the user.

## Open questions (user calls)

Tracked in `heightmap2bls/DECISIONS.md` (single source of truth) —
currently: sampling source (painted-pixels-first vs theme-table-always),
overwrite policy (always Save-As vs offer overwrite).

## Implemented (2026-12-13)

Engine: `hm2bls/utils/colorset_gen.odin` (`colorset_generate`,
`colorset_write`, `COLORSET_FIXED_RGB`). CLI: `hm2bls-cli colorset`.
GUI: the `Gen` row at the top of the Colour tab
(`hm2bls/gui/colorset_gen.odin`, drawn from `paint.odin`).

Resolved calls (per the recommended options): **painted pixels first**
(Biome layer when it is the active colour source, else the loaded/painted
colormap, theme table only when neither exists) and **always Save-As** (or
the typed path when the session has no native picker — never a silent
overwrite; the loaded Colorset row is left untouched).

Deviations from the text above, for the record:

- **0..1 float format**, not 0–255 ints: the loader accepts both, the
  shipped default mixes both, and floats keep the writer exact (6 decimals).
- Groups are `Nature 16 / Rock 12 / Water 8 / Builds 19 / Biome 9` (the
  55 fixed slots are grouped by ramp, not as one `Base` block); the DIV
  labels exist only for the 3D palette overlay's columns.
- The button sits on the Colour tab rather than the Colorset file row, so
  it lives next to the grid it samples and can show a target-path box for
  the no-picker fallback; it still never re-loads the row on its own.

Sampling method (deterministic, no RNG): 32³ RGB histogram over the grid
(row-major, power-of-two stride so at most 262 144 pixels are examined;
fully transparent pixels skipped), each bin reduced to its mean colour and
pixel count, candidates sorted by (count desc, bin index asc), greedy
accept while ≥ 30 RGB units from the fixed base and from earlier picks,
halving the threshold down to a floor of 6, then a theme-palette top-up
(ramp order, then the dominant colour) if fewer than 9 were found. Integer
histogram sums only — the file is byte-identical across runs and platforms.

