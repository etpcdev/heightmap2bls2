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
- `--mask none|island|archipelago|peninsula|continent` (default `none`).

GUI: Make tab has a **Mask** button grid (None / Island / Archipelago /
Peninsula / Continent) and an **Age** slider next to Erosion; both round-trip
through presets/autosave. `--settings` / `--save-settings` carry both fields.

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
Grasslands seed 1234 erosion 12):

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
Coastlines and the archipelago island layout are deterministic from the seed.
`none` returns before touching the field.

- **island**: noisy radial falloff centred on the map (one island + ocean rim).
- **archipelago**: 8 seeded radial islands (seeded centres/radii, low-frequency
  coastline warp) in a surrounding sea.
- **peninsula**: land anchored to the left map edge, sea on the right with a
  noisy coastline.
- **continent**: broad central landmass with an ocean rim on all sides.

Land/water ratios measured at the same seed (Grasslands, erosion 12 legacy,
`makecheck`): `none 1.000`, `island 0.300`, `archipelago 0.180`,
`peninsula 0.453`, `continent 0.714` at 128²; with erosion off:
`none 1.000`, `island 0.560`, `archipelago 0.499`, `peninsula 0.620`,
`continent 0.907`. At 512² legacy: `island 0.548`, `archipelago 0.483`,
`peninsula 0.614`, `continent 0.901` (all measurably different from none and
from each other). Sea slider 0 (drier) raises land ratio, 100 (flooded)
lowers it.

## Verification

- `hm2bls-cli makecheck` (new subcommand, `hm2bls/cli/makecheck.odin`):
  old-path byte-identity (mask none + age 0, erosion 0), determinism per
  mask/age, mask ratio deltas/distinctness, flow incision vs base/legacy,
  finite/in-range max age/erosion, mask+flow combined determinism.
- `scripts/savecheck.sh` 7/7 on `make` saves for default, every mask, flow
  age 20, and mask+flow (128² and 512² flow age20).
- GUI smoke under private Xvfb with the built binary (`scripts/smoke.sh`).
