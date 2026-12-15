# Hydraulic erosion + continental/feature masks (Make tab)

Implementation: `hm2bls/utils/procgen.odin` (`proc_erode_flow`,
`proc_erode_hydraulic`, `proc_apply_continental_mask` plus the pure island
layout / feature sampling helpers), wired into the Make tab
(`hm2bls/gui/paint.odin:make_tab` / `procgen_apply`) and the headless driver
(`hm2bls/cli/main.odin`: `make`, `colorset` synthesis).

## Defaults and old output

The shipped defaults are **unchanged**:

- `--mask none` / GUI mask **None** is a strict no-op (the field is not touched).
- `--age 0` / GUI **Age** 0 runs the legacy droplet engine exactly as before.
- `--erosion 0` still produces the old erosion-off output (droplets are a
  no-op, the 5 thermal talus passes run as before).
- Default `make` / Make-tab output is byte-identical to the previous build
  (parity hash `1cb4e87b455eb70a1fab8085db9f77718981ed22913078caf897a5d3f990d298`
  unchanged); other coastal mask layouts (except Archipelago/Scattered Isles)
  keep their exact historical RNG stream/layouts.
- `Settings` JSON carries `proc_mask` (0 = None) and `proc_age` (0 = legacy)
  without a version bump; old preset files load as 0/0 and keep old output.
  `proc_mask` is clamped to `0..PROC_MASK_COUNT-1` (now 0..14).

The new behaviour is opt-in:

- `--age N` (`N` 1..60) switches the hydraulic stage from droplets to the
  flow-accumulation solver; `--erosion` (0..60, default 12) is the erosion
  strength for that solver (and remains the droplet-count scale at age 0).
- `--mask none|island|archipelago|coastline|continent|atoll|twins|fjords|rift|inlandsea|isles|mountainrange|volcano|canyon|mesas`
  (default `none`), plus numeric `0..14`.
  - Legacy alias `peninsula` maps to **Coastline**; numeric index 3 stays
    Coastline so old presets keep loading.
  - Other aliases: `arch`, `twin-continents`/`twin_continents`, `inland-sea`/
    `inland_sea`, `scattered-isles`/`scatteredisles`, `mountain`/`mountains`/
    `mountain-range`, `gorge` (Canyon), `mesa`/`badlands` (Mesas).
  - Enum numeric values 0..10 are preserved exactly; the 4 feature masks are
    appended at indices 11..14 (`PROC_MASK_COUNT = 15`).

GUI: Make tab has a **full Mask menu** (2-column grid of all 15 presets:
None / Island / Archipelago / Coastline / Continent / Atoll / Twin Continents /
Fjords / Rift / Inland Sea / Scattered Isles / Mountain Range / Volcano /
Canyon / Mesas) with hover tooltips on every button, plus the
Scale/Octaves/Erosion/Age/Sea sliders and the shared Water level row (given
its own label gap); all fit the default window height and round-trip through
presets/autosave. `Settings` `proc_mask` index is clamped to
`0..PROC_MASK_COUNT-1` on apply; indices 11..14 round-trip and regenerate
byte-identically. `--settings` / `--save-settings` carry both fields alongside
wave3's `water_level`.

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
default is 256² and reports base/legacy/flow-age20 concavity
0.00006 / 0.00160 / 0.00318):

| config | concavity | incised-cell share |
|---|---|---|
| no erosion (`--erosion 0`) | 0.00025 | 0.000 |
| legacy droplets (`--erosion 12`, age 0) | 0.00310 | 0.184 |
| flow (`--erosion 12 --age 20`) | 0.00524 | 0.199 |
| flow (`--erosion 12 --age 40`) | 0.00823 | 0.286 |

At 512² flow age 20 is ~2.9x the legacy concavity (0.00167 vs 0.00058) and
~8.6x the incised-cell share.

## Coastal masks (`proc_apply_continental_mask`)

Low-frequency additive bias on the recipe height field, applied before
erosion; scaled by `clamp(recipe.amp / 0.48, 0.7, 1.55)` so relief-heavy
themes still get coastlines and drowned themes stay wet. It composes with the
Sea slider (which still adds its -0.2..+0.2 offset) and theme sea offset.
Coastlines and island layouts are deterministic from the seed. `none` returns
before touching the field (byte-identical old path).

### Smooth coast design

Every coastal mask builds a signed land potential `s` (coast at `s = 0`,
positive = land, negative = sea) and maps it through one common soft
saturating curve:

```
delta = (PROC_MASK_AMP * soft(s) + PROC_MASK_BIAS) * scale
soft(s) = s / sqrt(1 + s*s)        PROC_MASK_AMP = 0.56, BIAS = -0.24
```

- Wide linear shelves: shape gradients are deliberately small (the old
  narrow 3-octave smoothstep coast cliff is gone). All coastal masks have raw
  coast boundary gradient `<= 0.0105` per pixel at 128² (old Island `0.0169`,
  Archipelago `0.0471`, Peninsula `0.0161`, Continent `0.0155`).
- Coastline warp uses only low-frequency 2-octave value noise at `freq 0.85`
  (the old 1.55 × 3-octave warp roughened every shore).
- Potential shapes are built from linear cones / smooth max/min and an
  optional positive-only interior lift `s + k*s²` (derivative at `s = 0` is
  unchanged, so the coast shelf stays gentle while the land interior rises
  enough to survive erosion).
- Feature masks (Mountain Range / Canyon / Mesas / Volcano) are sorted as
  **feature masks** (`int(mask) >= 11`): steep cliffs/relief are intentional,
  so they are excluded from the strict coast-gradient/width assertions
  (Volcano's coherent island shelf is still checked separately and stays
  `0.0084` max-gradient / `5.7 px` width).

### Reworked organic island masks

Both mask layouts are generated by seeded pure helpers
(`proc_mask_archipelago_layout` / `proc_mask_scattered_layout`) using
rejection placement instead of a jittered grid, and their union is evaluated
with a log-sum-exp smooth max (`proc_mask_islands_potential`, k = 0.01)
instead of repeated pairwise `smax` — repeated `smax` added a positive bias
per island that inflated small islands and merged clusters. Their shelf
potential is centred on the field mean by a clamped bias adjustment
(`clamp(0.24*scale - mean_h, -0.06, 0.06)`, bounded so the Sea slider still
shifts the water table), which removed the seed-to-seed all-water/merged-blob
failure while keeping the nominal island radius as the coastline.

- **Archipelago** (index 2): 4 main islands with a shuffled radius set
  `{0.295, 0.235, 0.180, 0.135}` (each ×0.92..1.08), placed by seeded
  rejection within `±0.56` with minimum separation `1.04·(r_i+r_j)` so they
  stay distinct with occasional near-touch. Six satellite islets
  (`r 0.048..0.120`) cluster around random parents at `0.96..1.86·r_parent`
  plus two open-water outliers (`r 0.052..0.102`). Shelf widths `1.18..1.30`,
  interior lift `14`. Layout per seed is clearly different (mask-only 128²
  seed 1234 vs 1235: 7 land components, area CV 0.75, max/min area 20.5x,
  largest component 30% of land, 28% land-mask mismatch between seeds).
  Multi-seed legacy-erosion land ratio at 256²: mean 0.196, range 0.098..0.231;
  at 512²: mean 0.249, range 0.128..0.288 (never near 0 or 1).
- **Scattered Isles** (index 10): 16 varied-size islands (`r 0.027..0.119`,
  shuffled, ×0.90..1.10), 68% gathered around three seeded loose cluster
  centres (`radius 0.06..0.36`), the rest free-floating; Poisson-like
  rejection spacing `1.08·(r_i+r_j)` avoids a grid while allowing close pairs
  and open water. Shelf widths `1.22..1.34`, interior lift `40`. Mask-only
  128² seed 1234: 14 components, area CV 0.89, max/min 20.7x, largest 22%,
  8% land-mask mismatch vs seed 1235. Multi-seed legacy land ratio at 256²:
  mean 0.104, range 0.054..0.188; at 512²: mean 0.132, range 0.072..0.230.

### Feature masks (indices 11..14, forced landforms)

Feature masks add fixed absolute relief/shape **independent of the recipe
amplitude** (no `recipe.amp` scaling), so they force the feature on low-relief
themes such as Plains/Grasslands as well as on high-relief themes. All
parameters (orientation, peak/centre placement, size, winding) come from a
dedicated seeded RNG stream (`fst`, derived from the mask seed) and sampling
is done by pure procs in `procgen.odin`.

- **Mountain Range** (11, CLI `mountainrange`, aliases `mountain`, `mountains`):
  `proc_mask_prepare_mountain` / `proc_mask_mountain_sample`. Seeded
  orientation (0..π), curved elongated spine (`half_len 0.88`, width
  `sw 0.30..0.36`, curve amplitude ±0.17), 5 varied peaks distributed across
  the map (amplitudes `0.44..0.88`, lengths `0.23..0.34`, widths
  `0.26..0.36`), a broad foothill term and ridged-noise crags. Additive
  positive-only delta; on Grasslands p95-p50 relief is `0.56` vs `0.18` for
  None (3.1x) at 128/256/512.
- **Volcano** (12, CLI `volcano`): seeded centre `±0.10`, orientation, ellipse
  aspect `0.86..1.08`, island radius `0.66..0.78`, cone radius `0.50..0.58`,
  crater radius fraction `0.34..0.41`, cone height `0.72..0.86`, crater depth
  `0.42..0.52`, 5..8 radial flank ridges. Coherent shelf via the common soft
  coast curve (fixed scale) plus a tall cone whose central caldera dips below
  the rim. On Grasslands: crater dip `0.365 / 0.333 / 0.347` (128/256/512),
  summit minus outside `0.877 / 0.864 / 0.853`, land ratio `0.494` (erosion
  0) / `0.224` (legacy 128) / `0.423` (legacy 256) / `0.483` (legacy 512).
- **Canyon** (13, CLI `canyon`, alias `gorge`): seeded orientation, offset
  ±0.12, winding centreline = two seeded sine terms (`amp 0.14..0.26` +
  `0.05..0.11`, freqs `1.1..1.9` and `2.2..3.5`) plus low-frequency noise
  (`0.14`), variable half-width `0.085..0.120`, steep smoothstep walls
  (`0.055..0.080`), plateau lift `0.40..0.46`, carve depth `0.46..0.56`.
  On Grasslands: p50 ≈ `0.89`, p05 ≈ `0.28..0.30`, p90-p05 ≈ `0.67..0.69`,
  low-notch share (`< p50-0.25`) 0.14..0.15; wholly dry on the default low
  theme (can be flooded by a wet theme/Sea).
- **Mesas** (14, CLI `mesas`, aliases `mesa`, `badlands`): 6 seeded mesas with
  shuffled radii `{0.44, 0.37, 0.31, 0.26, 0.21, 0.17}` (×0.92..1.08, aspect
  0.78..1.02, random rotation), placed by rejection `0.82·(rx_i+rx_j)` within
  `±0.48`. The elliptical distance is warped by low-frequency noise, then
  produces three flat terrace heights (`h_top 0.96`, `h_mid 0.82`,
  `h_low 0.68`, each ±0.03 seeded) with steep smoothstep risers
  (`d 0.60..0.67`, `0.80..0.86`) and an outer cliff blend (`0.92..1.02`).
  Inside the footprint the terrain is blended to the target terrace height, so
  the flat tops are forced even on noisy themes. On Grasslands (erosion 0):
  >0.60 height share `0.26`, flat (`grad<0.004`) map share `0.04 / 0.09 / 0.15`
  and flat-of-high `0.14 / 0.34 / 0.57` at 128/256/512 (talus smooths cliff
  edges more at coarse sizes; all sizes keep a clear high flat plateau share).

### Mask inventory

All 15 masks are deterministic from `seed`; indices 0..10 are the coastal
masks, 11..14 the forced feature masks:

| idx | name | CLI canonical | kind |
|---|---|---|---|
| 0 | None | `none` | no-op (strict) |
| 1 | Island | `island` | coastal: central warped island |
| 2 | Archipelago | `archipelago` | coastal: seeded organic main islands + satellites |
| 3 | Coastline | `coastline` | coastal: land one side (was Peninsula; `peninsula` alias) |
| 4 | Continent | `continent` | coastal: core landmass + bays/peninsulas/inlet |
| 5 | Atoll | `atoll` | coastal: ring island + lagoon |
| 6 | Twin Continents | `twins` | coastal: two lobes + strait |
| 7 | Fjords | `fjords` | coastal: landmass with broad radial inlets |
| 8 | Rift | `rift` | coastal: curved sea channel splitting land |
| 9 | Inland Sea | `inlandsea` | coastal: land ring around central sea |
| 10 | Scattered Isles | `isles` | coastal: many varied-size clustered islands |
| 11 | Mountain Range | `mountainrange` | feature: elongated multi-peak spine |
| 12 | Volcano | `volcano` | feature: island cone + caldera + radial ridges |
| 13 | Canyon | `canyon` | feature: high plateau + deep winding gorge |
| 14 | Mesas | `mesas` | feature: flat stepped mesas/terraces |

### Land/water ratios

Grasslands, seed 1234 (`makecheck`, 256² default and 512²; legacy erosion 12,
age 0 and erosion 0):

| mask | 256² legacy | 256² erosion 0 | 512² legacy | 512² erosion 0 |
|---|---|---|---|---|
| none | 1.000 | 1.000 | 1.000 | 1.000 |
| island | 0.497 | 0.575 | 0.563 | 0.574 |
| archipelago | 0.223 | 0.303 | 0.288 | 0.303 |
| coastline | 0.586 | 0.618 | 0.614 | 0.618 |
| continent | 0.746 | 0.810 | 0.800 | 0.809 |
| atoll | 0.145 | 0.210 | 0.198 | 0.210 |
| twin continents | 0.424 | 0.498 | 0.488 | 0.498 |
| fjords | 0.687 | 0.759 | 0.748 | 0.759 |
| rift | 0.284 | 0.351 | 0.339 | 0.352 |
| inland sea | 0.631 | 0.726 | 0.711 | 0.726 |
| scattered isles | 0.188 | 0.241 | 0.230 | 0.241 |
| mountain range | 1.000 | 1.000 | 1.000 | 1.000 |
| volcano | 0.423 | 0.494 | 0.483 | 0.494 |
| canyon | 1.000 | 1.000 | 1.000 | 1.000 |
| mesas | 1.000 | 1.000 | 1.000 | 1.000 |

Coastal masks all change the ratio vs none (`>= 0.05`), keep both land and
water (`0.05 < land < 0.95` at normal sizes, relaxed to `0.02..0.98` at 128²
because the dense default droplet count erodes low land hard), and have
pairwise-spaced ratios (`>= 0.03` at 256²/512²). Feature masks are checked
separately for non-degenerate ratio bounds (`>2%` land, `<=1.0`) and shape
proofs below (Mountain Range/Canyon/Mesas are intentionally dry on the
low-relief Grasslands theme; Volcano has a coherent coast/island).
At 128² legacy ratios (heavy droplets): archipelago 0.040, scattered isles
0.023, volcano 0.224; all still pass the `0.02 < land < 0.98` band.

### Organic layout proof (`makecheck`)

Mask-only field on a flat 0.25 pedestal, 128², seed 1234 vs 1235:

| mask | land components (>=4 px) | area CV | max/min area | largest share | seed land-mask mismatch |
|---|---|---|---|---|---|
| archipelago | 7 | 0.75 | 20.5x | 30% | 28% |
| scattered isles | 14 | 0.89 | 20.7x | 22% | 8% |

Both have multiple separate islands, strongly varied sizes (no single blob),
and a clearly different layout at the next seed — i.e. organic seeded
clusters/open water rather than a uniform jittered grid.

### Feature proof table (`makecheck`, low-relief Grasslands, erosion 0)

| feature | metric | 128² | 256² | 512² |
|---|---|---|---|---|
| Mountain Range | p95-p50 relief (None = 0.18) | 0.565 | 0.560 | 0.556 |
| Volcano | crater dip / summit / land | 0.365 / 0.877 / 0.494 | 0.333 / 0.864 / 0.494 | 0.347 / 0.853 / 0.494 |
| Canyon | p05 / p50 / p90; deep-drop; low-share | 0.300 / 0.885 / 0.971; 0.670; 0.15 | 0.286 / 0.887 / 0.971; 0.685; 0.14 | 0.281 / 0.888 / 0.971; 0.690; 0.14 |
| Mesas | >0.60 share; flat share; flat-of-high | 0.26; 0.04; 0.14 | 0.26; 0.09; 0.34 | 0.27; 0.15; 0.57 |

Feature forcing is independent of theme amplitude (fixed-strength additive or
terrace-blend delta). On the default eroded build Mountain Range still raises
p95-p50 relief from `0.320` to `0.474` at 128² and `0.183` to `0.551` at 512²;
Volcano's crater survives default erosion at 128² (`dip 0.096`, summit 1.0)
and at 256²/512² (`0.30`/`0.35`).

### Coast smoothness metric (`makecheck`)

Mask-only field on a flat 0.25 pedestal (no erosion/stretch) at 128²:
`maxgrad` = max absolute neighbour height step on land/water boundary edges;
`width` = mean pixel width of the ±0.025 transition band across every
row/column land/water crossing.

| mask | new maxgrad | new width | old maxgrad | old width |
|---|---|---|---|---|
| island | 0.0080 | 6.2 | 0.0169 | 4.1 |
| archipelago | 0.0091 | 6.0 | 0.0471 | 2.4 |
| coastline (old peninsula) | 0.0077 | 18.4 | 0.0161 | 8.2 |
| continent | 0.0081 | 7.3 | 0.0155 | 3.9 |
| atoll | 0.0093 | 5.4 | — | — |
| twin continents | 0.0095 | 6.1 | — | — |
| fjords | 0.0099 | 5.9 | — | — |
| rift | 0.0066 | 8.5 | — | — |
| inland sea | 0.0096 | 5.5 | — | — |
| scattered isles | 0.0100 | 5.4 | — | — |
| volcano (feature coast) | 0.0084 | 5.7 | — | — |
| mountain range / canyon / mesas | feature masks: steep relief intentional, applicable coast bound excluded | — | — | — |

Every coastal mask is `<= 0.0105` max-gradient and `>= 5 px` transition width;
the four pre-existing masks are `<= 0.65×` the old max gradient and
`>= 1.4×` the old width (makecheck asserts both against a test-only copy of
the old formulas). Volcano's island shelf passes the same coastal bound.

## Verification

- `hm2bls-cli makecheck` — passes at default 256² and at `--size 128` and
  `--size 512` (all checks passed; exit 0):
  - old-path byte-identity (mask none + age 0, erosion 0);
  - determinism per mask/age for all 15 masks;
  - coastal mask ratio delta/band/pairwise spacing; feature ratio bounds;
  - coast max-gradient/transition-width smoothness vs the old mask reference
    for coastal masks + Volcano shelf;
  - organic/non-uniform layout checks for Archipelago/Scattered Isles
    (component count/size CV/max-min ratio/largest share/seed mismatch);
  - explicit feature proofs (Mountain relief, Volcano crater+summit, Canyon
    notch/plateau, Mesas high flat plateau);
  - Sea-slider composition for coastal masks; flow incision vs base/legacy;
    finite/in-range max age/erosion; mask+flow combined determinism;
  - CLI mask names/aliases/numeric values 0..14 (incl. `peninsula ->
    coastline`, `mountain`/`mountains`, `gorge`, `mesa`/`badlands`).
- `scripts/savecheck.sh` 7/7 on `make` saves for archipelago,
  scattered-isles, mountain/mountainrange/mountains, volcano, gorge/canyon,
  mesas/badlands, and numeric `11..14`.
- `scripts/parity.sh` default hash unchanged:
  `1cb4e87b455eb70a1fab8085db9f77718981ed22913078caf897a5d3f990d298`.
- Settings round-trip: `--mask 11..14 --save-settings` records `proc_mask`
  11..14 and reloading via `--settings` reproduces the same save bytes.
- GUI smoke under private Xvfb with isolated HOME/presets: all 15 mask
  buttons fit in the default 1200×936 window (docked 1680×936) and each click
  selects its mask (screenshot-verified accent state), with tooltips wired for
  every button and the Water-level row no longer overlapping Sea.
