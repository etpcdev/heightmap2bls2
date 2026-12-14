# Hydraulic erosion + continental masks (Make tab)

Implementation: `hm2bls/utils/procgen.odin` (`proc_erode_flow`,
`proc_erode_hydraulic`, `proc_apply_continental_mask`), wired into the Make tab
(`hm2bls/gui/paint.odin:make_tab` / `procgen_apply`) and the headless driver
(`hm2bls/cli/main.odin`: `make`, `colorset` synthesis).

## Defaults and old output

The shipped defaults are **unchanged**:

- `--mask none` / GUI mask **None** is a strict no-op (the field is not touched).
- `--age 0` / GUI **Age** 0 runs the legacy droplet engine exactly as before.
- `--erosion 0` still produces the old erosion-off output (droplets are a
  no-op, the 5 thermal talus passes run as before).

Therefore default `make` / Make-tab output is byte-identical to the previous
build (verified against the pre-change hashes). `Settings` JSON gained
`proc_mask` (0 = None) and `proc_age` (0 = legacy) without a version bump; old
preset files load as 0/0 and keep old output.

The new behaviour is opt-in:

- `--age N` (`N` 1..60) switches the hydraulic stage from droplets to the
  flow-accumulation solver; `--erosion` (0..60, default 12) is the erosion
  strength for that solver (and remains the droplet-count scale at age 0).
- `--mask none|island|archipelago|coastline|continent|atoll|twins|fjords|rift|inlandsea|isles`
  (default `none`). Legacy alias `peninsula` maps to **Coastline**; numeric
  index 3 stays Coastline so old presets keep loading. Other aliases:
  `arch`, `twin-continents`, `inland-sea`, `scattered-isles`, `coast`.

GUI: Make tab has a **full Mask menu** (2-column grid of all 11 presets:
None / Island / Archipelago / Coastline / Continent / Atoll / Twin Continents /
Fjords / Rift / Inland Sea / Scattered Isles) with hover tooltips on every
button, plus the Scale/Octaves/Erosion/Age/Sea sliders and the shared Water
level row; all round-trip through presets/autosave. `Settings` `proc_mask`
index is clamped to `0..PROC_MASK_COUNT-1` on apply (old values 0..4 remain
valid; 3 is Coastline). `--settings` / `--save-settings` carry both fields
alongside wave3's `water_level`.

## Flow / river-grade erosion (`proc_erode_flow`)

Per age pass, over the full grid (normalized heights):

1. **Routing**: D8 steepest-descent receiver per cell (8 neighbours, diagonal
   slope weighted by 1/sqrt2), strictly lower only; equal-slope tie order is
   rotated by `seed % 8` so routing is seeded and deterministic.
2. **Accumulation**: all cells start with unit rain, processed in descending
   height order using a binary max-heap with an index tie-break (total order).
   Flow is added to each cell's receiver. Normalized accumulation is scaled by
   `width/128` so channel strength stays comparable across 128..1024 maps.
3. **Incision**: each cell with a receiver lowers toward it by
   `k = clamp((erosion/60) * 70 * af^0.70, 0, 0.5)` of the local drop, where
   `af` is the normalized accumulation. `k < 1` guarantees cells never cross
   below their receiver: the global minimum never moves, heights stay finite
   and bounded by the input min/max (no NaN/out-of-range). High-accumulation
   channels incise much faster than hillslopes, producing dendritic valleys
   and channels. Thermal talus (`proc_erode`, 5 passes) still runs afterwards.

At `age == 0` `proc_erode_hydraulic` calls `proc_erode_droplets` with
`erosion * 2000` droplets and the old seed, byte-for-byte.

**Limits / performance**: cost is O(age * N log N) per map. Measured native
Linux: 128² age 20 ~0.1 s, 256² age 20 ~0.9 s, 512² age 20 ~4.3 s (whole
`make` procgen+paint 4.7 s), 1024² age 20 ~4x that (~17 s); age scales
linearly (age 60 ~3x). The GUI runs `procgen_apply` synchronously, so keep
Age <= 20 at 1024² until the worker is moved off the UI thread; 512² is fine.
Erosion strength 0 disables the flow pass even when age > 0.

**Incision metric** (used by `makecheck`, local 4-neighbour concavity
`mean(max(0, avg4 - h))` and share of cells with concavity > 0.005, 128²
Grasslands seed 1234 erosion 12 via `makecheck --size 128`; makecheck's
default is now 256² and reports base/legacy/flow-age20 concavity
0.00006 / 0.00160 / 0.00318):

| config | concavity | incised-cell share |
|---|---|---|
| no erosion (`--erosion 0`) | 0.00025 | 0.000 |
| legacy droplets (`--erosion 12`, age 0) | 0.00310 | 0.184 |
| flow (`--erosion 12 --age 20`) | 0.00524 | 0.199 |
| flow (`--erosion 12 --age 40`) | 0.00823 | 0.286 |

At 512² flow age 20 is ~2.9x the legacy concavity (0.00167 vs 0.00058) and
~8.6x the incised-cell share.

## Continental masks (`proc_apply_continental_mask`)

Low-frequency additive bias on the recipe height field, applied before
erosion; scaled by `clamp(recipe.amp / 0.48, 0.7, 1.55)` so relief-heavy
themes still get coastlines and drowned themes stay wet. It composes with the
Sea slider (which still adds its -0.2..+0.2 offset) and theme sea offset.
Coastlines and island layouts are deterministic from the seed. `none` returns
before touching the field (byte-identical old path).

### Smooth coast design

Every mask builds a signed land potential `s` (coast at `s = 0`, positive =
land, negative = sea) and maps it through one common soft saturating curve:

```
delta = (PROC_MASK_AMP * soft(s) + PROC_MASK_BIAS) * scale
soft(s) = s / sqrt(1 + s*s)        PROC_MASK_AMP = 0.56, BIAS = -0.24
```

- Wide linear shelves: shape gradients are deliberately small (the old
  narrow 3-octave smoothstep coast cliff is gone). All masks have raw coast
  boundary gradient `<= 0.0105` per pixel at 128² (old Island `0.0169`,
  Archipelago `0.0471`, Peninsula `0.0161`, Continent `0.0155`).
- Coastline warp uses only low-frequency 2-octave value noise at `freq 0.85`
  (the old 1.55 × 3-octave warp roughened every shore).
- Potential shapes are built from linear cones / smooth max/min and an
  optional positive-only interior lift `s + k*s²` (derivative at `s = 0` is
  unchanged, so the coast shelf stays gentle while the land interior rises
  enough to survive erosion). Multi-island masks use smooth max to avoid
  creases where shelves meet.
- Features are broad: bays/peninsulas/inlets use wide elliptical linear cones
  (a slot-like narrow feature would re-create a cliff).

Mask inventory (all deterministic from `seed`):

- **Island**: one warped radial island; wide shelf.
- **Archipelago**: 9 sizeable islands on a jittered 3×3 spread (even seed
  coverage; the old random 8-island layout could clump and leave almost all
  water). Balanced land ratio; wide shelves with smooth max union.
- **Coastline** (was Peninsula): land on the left of a wavy low-frequency
  shoreline, sea on the right. `peninsula` remains a CLI alias.
- **Continent**: superellipse core with seeded rotation plus 2 wide bays,
  2 peninsulas and a long river-like inlet cutting from one shore into the
  interior (no longer just a larger island).
- **Atoll**: broad ring island around a central lagoon, ocean outside.
- **Twin Continents**: two separated continental lobes (seeded rotation and
  offset) with an open strait between them.
- **Fjords**: large landmass cut by 3 broad elongated radial inlets.
- **Rift**: a broad curved sea channel splitting a landmass in two.
- **Inland Sea**: outer land ring surrounding a central inland sea.
- **Scattered Isles**: 12 smaller islands on a jittered 4×3 spread.

### Land/water ratios

Grasslands, seed 1234, erosion 12 legacy age 0 (`makecheck` default 256²):

| mask | 256² legacy | 256² erosion 0 | 512² legacy | 512² erosion 0 |
|---|---|---|---|---|
| none | 1.000 | 1.000 | 1.000 | 1.000 |
| island | 0.497 | 0.575 | 0.563 | 0.574 |
| archipelago | 0.344 | 0.458 | 0.438 | 0.458 |
| coastline | 0.586 | 0.618 | 0.614 | 0.618 |
| continent | 0.746 | 0.810 | 0.800 | 0.809 |
| atoll | 0.145 | 0.210 | 0.198 | 0.210 |
| twin continents | 0.424 | 0.498 | 0.488 | 0.498 |
| fjords | 0.687 | 0.759 | 0.748 | 0.759 |
| rift | 0.284 | 0.351 | 0.339 | 0.352 |
| inland sea | 0.631 | 0.726 | 0.711 | 0.726 |
| scattered isles | 0.227 | 0.314 | 0.297 | 0.314 |

All masks differ from none and from each other (grid checksums all distinct;
land-ratio spacing >= 0.03 at normal map sizes). At 128² the dense default
droplet count (24k droplets on 16k cells) erodes the low islands harder
(`archipelago 0.076`, `atoll 0.029`, `island 0.233`, ...), but every mask
still leaves both land and water (`0.02 < land < 0.98`).

### Coast smoothness metric (`makecheck`)

Mask-only field on a flat 0.25 pedestal (no erosion/stretch) at 128²:
`maxgrad` = max absolute neighbour height step on land/water boundary edges;
`width` = mean pixel width of the ±0.025 transition band across every
row/column land/water crossing.

| mask | new maxgrad | new width | old maxgrad | old width |
|---|---|---|---|---|
| island | 0.0080 | 6.2 | 0.0169 | 4.1 |
| archipelago | 0.0099 | 6.2 | 0.0471 | 2.4 |
| coastline (old peninsula) | 0.0077 | 18.4 | 0.0161 | 8.2 |
| continent | 0.0081 | 7.3 | 0.0155 | 3.9 |
| atoll | 0.0093 | 5.4 | — | — |
| twin continents | 0.0095 | 6.1 | — | — |
| fjords | 0.0099 | 5.9 | — | — |
| rift | 0.0066 | 8.5 | — | — |
| inland sea | 0.0096 | 5.5 | — | — |
| scattered isles | 0.0086 | 6.4 | — | — |

Every mask is `<= 0.0105` max-gradient and `>= 5 px` transition width; the
four pre-existing masks are `<= 0.65×` the old max gradient and
`>= 1.4×` the old width (makecheck asserts both against a test-only copy of
the old formulas).

## Verification

- `hm2bls-cli makecheck` (default 256² since the mask menu update; also passes
  `--size 128` and `--size 512`): old-path byte-identity (mask none + age 0,
  erosion 0), determinism per mask/age, mask ratio deltas/distinctness,
  coast max-gradient/transition-width smoothness vs the old mask reference,
  Sea-slider composition for every mask, flow incision vs base/legacy,
  finite/in-range max age/erosion, mask+flow combined determinism, CLI mask
  names/aliases (including `peninsula -> coastline`).
- `scripts/savecheck.sh` 7/7 on `make` saves for default, every mask/alias
  (including `peninsula`, `twin-continents`, `inland-sea`,
  `scattered-isles`), flow age 20, and mask+flow+water; settings JSON
  round-trip with `proc_mask = 3` (Coastline) + `water_level` is
  byte-identical.
- GUI smoke under private Xvfb with the built binary (`scripts/smoke.sh`).
