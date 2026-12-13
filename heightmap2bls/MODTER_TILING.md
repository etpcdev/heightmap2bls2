# ModTer "Full" tiling — brick inventory, geometry decode, and the multi-size tiler

Status: design note for the `scratch/modter-full` slice. Written before the code in
`hm2bls/utils/modter_tile.odin`, which follows this note section by section.

Sources decoded for this note (no add-on is vendored; the zips in `brickpacks/` are the
ground truth):

| pack | zips | bricks |
|---|---|---|
| `Brick_ModTer_4xPack.zip` | `brickpacks/` | 12 (4x, full height only) |
| `Brick_ModTer_BasicPack.zip` | `brickpacks/` | 133 (8/16/32/64 x 5 height classes) |
| `Brick_ModTer_RampsPack.zip` | `brickpacks/` | 32 (4/8/16/32 half height + inverses) |

Every claim about a piece's solid comes from the `.blb` ASCII occupancy grid
(`Bricks/*.blb`, first line `W D H`, then one raster block per depth slice) plus the
`//COLLISION` quad lists and the `BrickIcons/*.png` renders (extracted to
`/tmp/opencode/` for this study). `uiName` strings are byte-exact from each pack's
`Server.cs`.

---

## 1. Inventory: what the packs actually ship

`uiName` strings are inconsistent about padding, and the save format cares: the full
cubes are `" 4x Cube"` (leading space), `"8x Cube "` … `"64x Cube "` (trailing space);
every fractional/ramp/wedge/corner name has no padding. `.blb` basenames and `uiName`
fields both carry the family.

### 1.1 Size × height-class matrix

`H` = the cube step of that size = 2.5 × footprint (4→10, 8→20, 16→40, 32→80,
64→160 plates). Each `.blb` states its own height (`4 4 10` = 4 studs × 4 studs ×
10 plates), which matches `H` × the class fraction exactly.

| class | 4x | 8x | 16x | 32x | 64x | plates at 4x / 8x / 16x / 32x / 64x |
|---|---|---|---|---|---|---|
| Full | ✅ (4xPack) | ✅ | ✅ | ✅ | ✅ | 10 / 20 / 40 / 80 / 160 |
| 3/4h | ❌ | ✅ | ✅ | ✅ | ✅ | – / 15 / 30 / 60 / 120 |
| 1/2h | ✅ (RampsPack) | ✅ | ✅ | ✅ | ✅ | 5 / 10 / 20 / 40 / 80 |
| 1/4h | ❌ | ✅ | ✅ | ✅ | ✅ | – / 5 / 10 / 20 / 40 |
| Steep (2×) | ❌ | ✅ | ✅ | ✅ | ❌ | – / 40 / 80 / 160 / – |

So **4x has half + full only, 64x has no steep**, and the 4x half-height family exists
only because the RampsPack adds it. This is exactly what `bricks.odin` encodes
(`modter_unit`, `modter_class_for_units`, `modter_has_steep`); the inventory confirms it
rather than changing it.

### 1.2 Shape families present in each class

| family | code | 4x | 8/16/32/64 | files |
|---|---|---|---|---|
| Cube | `c` | ✅ | ✅ | `4c`, `8c`, `8c1-2`, `8c1-4`, `8c3-4`, `8cSteep`, … |
| Ramp | `R` | ✅ | ✅ | same class suffixes |
| Wedge | `W` | ✅ | ✅ | same class suffixes |
| Corner A–D | `CA`…`CD` | ✅ (full) / A,B (1/2h) | ✅ | same class suffixes |
| Ramp Inv. | `Rinv` | ✅ (full, 4xPack) + 1/2h (Ramps) | 1/2h only (Ramps) | `4cRinv`, `8cRinv1-2`, … |
| Corner A/B Inv. | `CAinv`, `CBinv` | ✅ (full) + 1/2h | 1/2h only | `4cCAinv`, `8cCAinv1-2`, … |
| Corner C/D Inv. | `CCinv`, `CDinv` | ✅ (full only) | ❌ | `4cCCinv`, `4cCDinv` |

**Answer to "what do the BasicPack 1-2 / 1-4 / 3-4 families mean versus Full/Steep":**
they are *height classes*, not different shapes. `1-2` = 1/2h (half the cube step),
`1-4` = 1/4h, `3-4` = 3/4h, no suffix = Full, `Steep` = 2× the step. Every class ships
the same eight shape families. The BasicPack has no 4x bricks (the 4xPack does) and the
RampsPack is the only source of 4x half-height and of the inverse ramp/corner pieces.

### 1.3 Decoded solid geometry (what each family is, in plan and elevation)

Confidence: **verified** = read off the `.blb` quads *and* the ASCII occupancy *and*
the icon render; **inferred** = quads+icon agree but the engine-side detail is not
tested in game here.

| family | solid | top surface | bottom | side quads (angle 0) | verdict |
|---|---|---|---|---|---|
| **Cube** `c` | full box | flat at +H | full | N E S W all full | verified. Seals on every side; the universal filler. |
| **Ramp** `R` | full footprint, 45° plane | slope descending toward **−X**, high edge at +X; 0 at the low edge | full | N E S full, **W none** | verified. The W "open" side is not a hole: the plane reaches z=0 exactly at that edge, so it has zero area and seals against a neighbour whose top is exactly at the toe (`H` below ours). |
| **Ramp Inv.** `Rinv` | full footprint, 45° plane as a *ceiling* | **flat, full** at +H | **none** | N E S full, W none | verified. Flat-topped, hollow underneath. **Useless as a terrain top**: from above it is a cube with less material. Only for overhangs. |
| **Wedge** `W` | half-footprint **vertical** prism in the +X+Y corner (plan chamfer) | flat, half area (triangle on the +X+Y diagonal) | half (triangle) | N E full, **S W none**, 1 vertical diagonal | verified. Not a slope — a plan-view bevel. Open half-bottom → needs a cube behind it. |
| **Corner A** `CA` | tetra: vertical edge at the +X+Y corner, sloping down to the −X–−Y diagonal | single corner point (no top quad) | half (triangle) | N E full, S W none, 1 slope | verified. The **diagonal chamfer**: surface slopes down toward the −X−Y diagonal. Open half-bottom → needs a cube behind it. |
| **Corner B** `CB` | box minus the tetra at the top −X−Y corner | half flat + one slope draining into the −X−Y corner | full | N E S W all full | verified. **Concave corner fill** (closed) — turns an inside corner into a diagonal dip. |
| **Corner C** `CC` | pyramid, apex at the +X+Y top corner | corner point, 2 slopes | full | N E full, S W none, 2 slopes | verified. **Convex corner cap** (closed bottom). |
| **Corner D** `CD` | box minus a two-plane valley in the −X−Y half | valley draining to the −X−Y bottom | full | all 4 full, 2 slopes | verified. Concave bowl, i.e. the inverse of CC. Currently benched in `bricks.odin` (no distinct safe trigger left: pits = CB, convex = CC). |
| **CAinv / CBinv / CCinv / CDinv** | the above mirrored in Z | **flat, full** at +H | none or partial | as their base | verified. **Flat-topped** in every case → cannot improve a heightfield top surface. Documented, unused. |

Rule of thumb for the tiler: a piece is usable as a *top* only if it has a top surface
that is not simply the full flat square (or if it is the flat square we want anyway).
That keeps `c`, `R`, `W`, `CA`, `CB`, `CC`, `CD` and drops `Rinv` and the whole `*inv`
family as terrain tops.

---

## 2. Coverage matrix: local heightfield pattern → best piece

For a cell with its own surface level `h` and the four cardinal neighbours, in the
*proven* trigger set (see §4 for what is actually wired up). "Open" marks pieces whose
half-bottom needs a cube behind/below it.

| local pattern (cell + cardinals) | 4x | 8/16/32/64 | note |
|---|---|---|---|
| flat (no lower cardinal) | `c` (or fractional `c` by remainder) | same | the flat class only depends on `h mod H` |
| exactly one lower cardinal, drop = a class | `R` (full) | `R` (that class, `Steep` for 2H) | 45° at 4x |
| exactly one lower cardinal, drop > shipped class or not a class | `c` | `c` | vertical face; not fixable with any piece |
| no lower cardinal, one diagonal exactly `d` below | `CB` | `CB` | pit bevel |
| perpendicular lower pair, diagonal at the same toe | `CC` / `W` (where CC's class is missing) | `CC` | convex corner |
| flat-bound pocket with a level far pair + relief | `CA` | `CA` | in-game-verified pocket tip; needs backing |
| convex plan corner (single step down, bevel wanted) | `W` | `W` | cosmetic chamfer, brick-count neutral |
| exactly one lower *diagonal* neighbour | `c` (nothing proven) | `c` | `CA` is geometrically the right piece (diagonal chamfer) but the flank/landing conditions are not verified in game — see §4 |
| steep cliff (drop ≫ H) | `c` stack + fillers | same | fillers are cubes of the piece size |

Unused pieces and whether they can help:

* **`CD`** — concave bowl. Every pattern it could cover is already covered by `CB`
  (pits) or `CA` (pockets) with verified triggers. **No safe new trigger**: benched.
* **`Rinv`, `CAinv`, `CBinv`, `CCinv`, `CDinv`** — all flat-topped with the feature on
  the *underside*. A heightfield top gets nothing from them, and swapping them for a
  cube cannot reduce brick count (one brick either way) or seal anything a cube does not
  already seal. **Correctly unused as tops.** (They would matter for cave/overhang
  authoring, which this tool does not do.)
* **Fractional classes (1/4h, 3/4h)** — already used through `modter_class_for_units`
  wherever a drop or remainder matches. With the quantum fixed at 10 plates (§3) the
  classes that can still appear are: 4x full only; 8x full + 1/2h; 16x all four;
  32x and 64x the classes whose rise is a multiple of 10.
* **Steep** — used for ramps with a 2H drop at 8/16/32; 4x and 64x ship none.

---

## 3. Sampling model: one world scale, fixed vertical quantum

Replaces "pick a cube size". Two independent knobs:

* **Granularity `G`** ∈ {4, 8, 16, 32, 64} studs — the *base cell* (and the minimum
  brick footprint). It is a pure LOD knob.
* **Vertical quantum `q` = 10 plates** — fixed, always, at every `G`. That is the 4x
  cube's step, i.e. "the smallest modter size", and it no longer follows the coarse
  size's own step (the old build quantized 64x output to 40-plate steps).

**World pitch is pinned to the base module: 1 heightmap pixel = 4 studs = 2 world
units**, at every granularity. Therefore one `G`-cell covers `G/4` pixels per axis, the
cell grid is `(w / (G/4)) × (h / (G/4))` of the loaded image, and the *map's world
size does not change with `G`* — only the brick size and the number of bricks do. That
is the whole point of the granularity control: same terrain, coarser bricks, fewer
bricks. (The old build scaled the world with the cube size instead, so "size" doubled
the map and left the brick count identical.)

Height reduction: box-average the f32 height field over each `G`-cell (exact mean, no
resampling kernel), then quantize. Colour reduction: map colours per pixel (unchanged,
cached), then take the *mode* per cell with the centre pixel breaking ties.

Vertical consequences of a fixed 10-plate quantum:

| G | cell step H = 2.5G | max visible step per cell | effect |
|---|---|---|---|
| 4 | 10 | 2 units / 2 units = 45° | finest terrain, every drop is a full ramp |
| 8 | 20 | 2 / 4 = 26.5° | half the old vertical exaggeration |
| 16 | 40 | 2 / 8 = 14° | |
| 32 | 80 | 2 / 16 = 7° | |
| 64 | 160 | 2 / 32 = 3.6° | old build: 8 units (4× coarser) |

`q` is expressible at every size: every class rise is a multiple of 5 and `q = 10`, so
a quantized height always has *some* class whose rise is ≤ `h`, and fillers stay on the
10-plate grid. Where `q` is finer than the size's own finest class (32x: 20, 64x: 40),
cubes fall back to `Full` (the remainder class does not exist) — that only makes the
piece's bottom deeper, never higher, so it cannot open a hole.

**The 5-plate ("1/2h at 4x", "1/4h at 8x") rule.** The quantum is 10 plates, so every
surface sits on a 10-plate grid and a *5-plate step between two surfaces cannot occur*.
The half-height and quarter-height classes are therefore used as **piece heights** (a
class whose rise matches the drop/remainder the 10-plate grid produces), never as a
sub-quantum surface offset: at 4x the only classes are 5 and 10, and the tiler only ever
asks for the class that equals `h mod 10` (= 0 → `Full`) or a ramp rise that equals a
multiple of 10 — so a 4x half-piece appears only where a 5-plate *rise* is asked for,
which the 10-plate grid never does. In practice: 4x emits full cubes and full ramps;
8x emits full + 1/2h; 16x emits all four classes; 32x/64x emit the classes whose rise is
a multiple of 10. Nothing is emitted that would need a 5-plate surface offset, so no
hole can appear from the coarser quantum.

Surface model (unchanged from the current Full build, and it is what makes "never below
plate 0" provable): `heights[]` holds *surface* levels; every piece hangs *below* its
surface; the field is grounded and then lifted by `H(G)`, so the lowest surface sits
exactly one full cube off the floor. Any ramp/steep piece requires a lower neighbour
exactly its rise below, so its bottom = `h − rise ≥ H(G) > 0`; a flat piece's bottom is
kept ≥ 0 by class choice (§5).

---

## 4. Piece selection: what stays, what is new

The per-cell autotile of the current build (pass 1 candidates + CA pockets, then the
ramp landing/flank refine, then the open-face chain breaking) is kept **as is**. It is
the part that has been verified in game, and it is the part whose "hole-free in this
context" claim has evidence behind it. Every piece it places is used at every size and
class it can be placed at, which is what "use all the brick types" means here.

Not changed, deliberately: **no new `CA`/`CD` trigger**. `CA` is geometrically the
right piece for a single-lower-diagonal cell (a diagonal chamfer), but its flank
condition is not the ramp's: its surface meets the shared edge at a *point* height, so
a flank that is merely "at or above the toe" is not provably sealing. Wiring that
trigger without an in-game test would risk a hole, which the task forbids. It is listed
as the top follow-up in §8.

What is new:

1. **Multi-size merge of flat regions.** For each aligned `k×k` cell block, largest `k`
   first (`k = G, 2G, 4G, 8G, 16G` capped at 64), claim the block as one cube when every
   cell is a flat cube of the *same* height *and* the same colourset index. One brick
   replaces `k²` bricks; the surface is unchanged by construction (the piece's top is
   the block's single surface level, and the class is the block-size remainder class so
   its bottom stays on the block's own step grid).
2. **Multi-size merge of uniform slopes** (see §6) — same idea for ramps, only where the
   whole block is one plane in one direction.
3. **Block-aware fillers.** Fillers are emitted at the footprint of the piece above
   them (`k·G`), stacked downward in whole steps of that size until they pass the lowest
   surface on the block's ring. A flat 16×16 block therefore costs 1 brick + a handful,
   not 256 + fillers.

Coverage is exact and non-overlapping by construction: a cell is claimed by exactly one
top piece (either a merged block or a base cell), and the merge only takes *whole*
aligned blocks of unclaimed cells, largest first.

---

## 5. Height classes per piece size

For a piece of size `S` (step `H(S) = 2.5S`), class rises are `H/4, H/2, 3H/4, H` plus
`2H` (Steep, 8/16/32 only). Flat pieces take `flat_class(h, S)` = the class matching
`h mod H(S)`, falling back to `Full` when that remainder has no class. Two extra guards
that follow from the "never below plate 0" rule:

* a chosen class rise must be `≤ h` (otherwise the piece's bottom would be negative);
  if it is not, the block is not merged at that size and falls back to the next `k`
  down (the base cell always qualifies, because `h ≥ H(G) ≥ H(G)/4`).
* the piece bottom `pbot = h − rise` is a multiple of `H(S)` (by the remainder rule),
  so the filler ladder `pbot, pbot − H, pbot − 2H, …` lands on multiples of `H(S)` and
  can never step below 0: the last rung it needs is exactly 0.

---

## 6. Slope merging (landed after flat merging)

An aligned `k×k` block merges into one ramp of size `k·G` when all of:

* all `k²` cells are `MT_RAMP` with the same angle;
* their heights depend only on the coordinate along the fall direction and step by the
  same per-cell drop (a geometric plane, not just "all ramps");
* the block's required rise `k · drop` is a class of size `k·G`
  (`16/G ∈ {1,2,3,4}` quarters — true for `G` ≤ 16, which is where it matters);
* the landing ring (the `k` cells the block drains into) all sit exactly at the toe
  plane, and the flank ring is at or above the toe (the same conditions the per-cell
  pass already enforces, evaluated once for the whole edge).

The geometry scales linearly with the size, so the sealing argument is the per-cell one;
the risk is bookkeeping, not new geometry.

---

## 7. What landed, and how it was proved

Implemented in `hm2bls/utils/modter_tile.odin` (this note's §3–§6 are the spec it
follows). Wiring: `pipeline.odin` (emit + guard), `preview.odin` (mesh grid, exact
estimate, flora), `flora.odin` (slope mask + cell footprint), `gui/gui.odin`
(Granularity row), `gui/preview3d.odin` (mesh pitch), `cli/main.odin` (`--gran`,
`--cell` kept as an alias), `utils/presets.odin` (`modter_gran`, load-compatible).

### 7.1 Coverage proof (temporary harness, deleted before hand-off)

Ten synthetic heightfields — flat, single step, axis slope, diagonal slope, convex
plateau, concave pit, hard cliff, two-octave noise, border steps, lone column — at
33×27 cells (odd, so the last row/column is partial), for every granularity 4/8/16/32/64,
with gapfill on and off. Asserted per piece: footprint in bounds and aligned, size =
span·gran, the brick ships (`uiName` non-empty, `shape_z == rise`), `pbot ≥ 0`, every
filler rung `≥ 0`, the piece top equals the highest surface it covers, cube blocks are
single-level, ramp toes land on a neighbour surface at exactly the toe plane; per grid:
every cell owned by exactly one piece, `plan.bricks` equals the emitted line count, the
filler ladder reaches the footprint ring, and two runs produce identical plans. Result:

```
$ odin run hm2bls/tmp_cover      (harness removed afterwards)
merged cubes    508  merged ramps     57  base pieces  11576   (gran 4)
merged cubes    154  merged ramps     20  base pieces   3380   (gran 8)
merged cubes     30  merged ramps      6  base pieces   1044   (gran 16)
merged cubes     16  merged ramps      0  base pieces    336   (gran 32)
merged cubes      0  merged ramps      0  base pieces    120   (gran 64)
COVERAGE PROOF PASSED
```

(The merge counters exist so the proof cannot pass vacuously: both merge paths are
exercised.)

### 7.2 Real maps: brick counts by granularity

`hm2bls-cli make --w 256 --l 256 --z 300 --preset full --gran N --size 256 --seed 7`
(procedural Grasslands, same terrain at every granularity):

| gran | bricks | cells | notes |
|---|---|---|---|
| 4 | 86 698 | 65 536 | 1 px/cell, every drop is a full 4x ramp |
| 8 | 22 819 | 16 384 | |
| 16 | 5 855 | 4 096 | |
| 32 | 1 369 | 1 024 | |
| 64 | 320 | 256 | 5.6 bricks per 1000 |

`scripts/savecheck.sh` passes 7/7 on all five (`Linecount` == counted lines, CRLF, 64
palette lines, 12 fields per brick). Same inputs → byte-identical saves at every
granularity (`cmp` on two runs: identical, sha256 prefix 738a55e8…, 7b1677db…,
e4674799…, 01e103bc…, 77c2b341…).

512×512 at gran 4 (249 359 bricks, 15 MB): emit 1.6 s, savecheck clean.

### 7.3 Preview / flora parity

The preview's estimate is not an approximation for Full any more: it rebuilds the
full-res cell grid (same reduction, same tiler, same colour mode) and reports the
tiler's own counts. Measured against the emitted save on a 256² procedural map:

```
  gran 4   actual   88200  estimate   88200  (+0.0%)  pieces 60802 fill 27311 back 87
  gran 8   actual   23288  estimate   23288  (+0.0%)  pieces 15802 fill  7422 back 64
  gran 16  actual    5920  estimate    5920  (+0.0%)  pieces  4033 fill  1869 back 18
  gran 32  actual    1389  estimate    1389  (+0.0%)  pieces  1021 fill   365 back  3
  gran 64  actual     317  estimate     317  (+0.0%)  pieces   256 fill    60 back  1
```

### 7.4 No regression on the other presets

`default`, `mini`, `minitall` and `layered` (cells 4/8/16, with and without flora) are
**byte-identical** to the pre-change build: `cmp` against a CLI built from the commit
before this work, 12/12 identical, plus `layered+flora` identical.

### 7.5 GUI

Xvfb smoke run: the Full preset shows "Step 10 plates | gran 16x = 4 px/cell", the
Granularity row (4x…64x) with the selected cell, and a terrain mesh; Ctrl+G wrote a
save whose brick count matched the on-screen estimate exactly (64 bricks, 6.5 KiB,
`savecheck` clean). Layered keeps its "Cell size" row and the wedge toggle.

---

## 8. Known gaps / follow-ups

1. **Diagonal slopes stay cubes.** A cell with one lower *diagonal* neighbour keeps a
   cube; `CA` (diagonal chamfer) is the right piece but its flank/landing conditions
   need an in-game test before it can be trusted: its surface meets the shared edge at a
   point height, so "flank at or above the toe" is not provably sealing the way a ramp's
   flat flank face is. This is the single biggest remaining source of "jagged" looks on
   diagonal hillsides, and the top candidate for a follow-up branch (with an in-game
   load test, not just the structural proof).
2. **Unrampable drops.** A drop that is not a class is a vertical face: at 8x with the
   fixed 10-plate quantum, 10/20/40-plate drops ramp but 30 does not (the pack has no
   30-plate class). 4x is the smoothest because every drop there is exactly one class.
3. **`CD` and the inverse family** stay unused (§2), documented rather than wired.
4. **Flora scale.** Flora scatters on the cell grid (`shape_x = G`), so a coarse build
   has fewer, larger footprints over the same world rectangle — counts change with `G`
   by design.
5. **Bookkeeping for the main agent** (not done here, out of this branch's scope):
   `docs/cli.md` needs `--gran` (+ the `--cell` alias note), `README.md`'s preset
   section needs "Full = granularity, smooth", `ROADMAP.md` needs the done line, and
   `AGENTS.md` §3/§8 should list `utils/modter_tile.odin` and the new Full semantics
   (no per-size step, 1 px = 4 studs, granularity = base cell).
