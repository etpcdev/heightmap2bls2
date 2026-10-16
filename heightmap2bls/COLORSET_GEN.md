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
