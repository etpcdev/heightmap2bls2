# ModTer "Full" tiling — brick inventory, geometry decode, and the multi-size tiler

Status: design note for the `scratch/modter-full` slice. Written before the code in
`hm2bls/utils/modter_tile.odin`, which follows this note section by section.

Revision 2026-12-14 (`scratch/modter-corners`): correction of the open-bottom backing
band (§4.0), the corner A/B/C assignment from in-game testing (§2, §4), cooperative
cancellation (§4.1), adjustable smoothing (§3.1) and a permanent piece census (§7.1).

Revision 2026-12-14 (`scratch/modter-corners`, round 2 — the "jaggies" report): the ramp
flank check is a toe-seal test only (§4), slope planes are fitted from HEIGHTS so a block
whose base-size drop has no class still merges into a larger ramp (§6), a uniform 2×2
diagonal plane becomes one CornerA (§6.1), and CornerA's trigger accepts a diagonal one
step *below* its toe plane (§2, §4).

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
| exactly one lower cardinal, drop not a base class, but the cell is on a uniform plane whose block rise is a class of a larger size | `c` alone; merged `R` of size k·G when the plane merges | same | §6; e.g. 20 plates/cell at gran 4 → 8x `Ramp Steep` |
| exactly one lower cardinal, drop not expressible at any merge size | `c` | `c` | vertical face; no shipped class (e.g. 30 plates/cell at gran 4) |
| no lower cardinal, one diagonal exactly `d` below, `d` is a class | `CB` | `CB` | pit bevel (closed, no backing) |
| no lower cardinal, exactly one diagonal lower, `d` is **not** a class | `CC` | `CC` | corner bevel at the tallest class under `d`; the face below the toe is filler. Previously stayed a plain cube (the "corners are cubes" report) |
| perpendicular lower pair, cardinals level, diagonal at or below that level | `CA` (wedge where CA doesn't ship) | `CA` | convex corner: the single diagonal chamfer; the diagonal plane (cardinals one step down, diagonal one below them) is the common smoothed-hill case. **Open half-bottom → backing cube** |
| flat-bound pocket with a level far pair + relief | `CA` | `CA` | in-game-verified pocket tip; needs backing |
| exactly one lower diagonal + one lower cardinal | `R` | `R` | the diagonal touches a corner, not a side, so the ramp's landing and flanks are unaffected |
| steep cliff (drop ≫ H) | `c` stack + fillers | same | fillers are cubes of the piece size |

**Corner assignment (in-game testing, 2026-12-14):** `CA` owns the convex corner and
the pockets, `CB` owns pits, `CC` bevels the corner cells that used to stay cubes.
`CC` was the convex choice before that test and read as the wrong cap on most corners;
it is now used only where a drop has no height class. The wedge remains as the fallback
for classes `CA` does not ship — unreachable today, because every size/class with a
`CA` also has a wedge.

Unused pieces and whether they can help:

* **`CD`** — concave bowl. Every pattern it could cover is already covered by `CB`
  (pits) or `CA` (pockets) with verified triggers. **No safe new trigger**: benched.
* **`CD`/`W` as a *terrain* alternative** — the wedge family is no longer placed by
  Full (CA covers every class a wedge ships at). It stays wired as a fallback.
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

### 3.1 Smoothing (Full only, 0..20 passes)

`smooth` passes of a 3x3 box average over the **cell** height field, run inside
`modter_prepare_heights` **after** the max-height rescale and **before** the 10-plate
quantization — i.e. on the continuous field, never on the quantized plates. That order
is what keeps the invariants:

* the average can lower the field's minimum, and `ground` (the next step) re-establishes
  plate 0 from the *smoothed* minimum, so no pass count can push a surface — or a piece
  bottom — below the floor;
* the quantization then re-snaps to the 10-plate grid, so the emitted terrain is still
  on the same plate lattice as an unsmoothed run (smoothing changes which class each
  cell gets, not the lattice);
* edge cells average only the neighbours they have (out-of-bounds is skipped), so the
  map border keeps its own height instead of being dragged toward a void.

The pipeline, the live preview estimate and the flora estimate all call the same
`modter_prepare_heights(... smooth ...)`, so preview == save by construction (§7.4).
Deterministic: fixed row-major traversal into a scratch buffer, one pass at a time.
0 = off (the default; old presets load 0).

---

## 4. Piece selection: what stays, what is new

The per-cell autotile (pass 1 candidates + CA pockets, then the ramp landing/flank
refine, then the open-face chain breaking) keeps the part verified in game: the landing
and toe-seal conditions that stop a piece hanging over a slit. Round 2 narrowed two tests
that were not sealing conditions and so left cube tops on slopes:

* **Flank check.** A ramp is a closed solid over its whole footprint (full bottom at
  `toe`, triangular flank faces, zero-area toe edge), so the only thing that can open a
  slit under a flank is the neighbour's top sitting **below** the ramp's toe. The old
  check also demanded the neighbour be a flat top (cube/CB) or an identical ramp; that
  kind test is gone (~920 cells became ramps on the 128² gran-4 map at smooth 20).
* **CornerA trigger.** The two outside cardinals must share one level (the piece's
  bottom plane) — that is what makes both zero-thickness sides flush — but the outside
  diagonal may now sit **at or below** that plane. On a diagonal plane (cardinals one
  step down, diagonal one below them) only the corner point touches the diagonal cell,
  and the backing half's floor seals it. Cardinals at different levels still stay cubes
  (the piece would need a wall no shipped corner expresses).

Changed on in-game evidence (2026-12-14): the **convex trigger now places `CA`**, not
`CC` (user: corner C is the wrong cap for most corners; A and B are right). `CA` is
open-bottom, so its trigger **requires the backing cube of §4.0** — that is the price of
the swap and the reason the backing rule had to become correct first. Cells with exactly
one lower diagonal whose drop has no height class now take `CC` (§2) instead of staying
plain cubes.

### 4.0 Open-bottom backing (the duplicate-position bug)

`W` and `CA` have half a bottom (and nothing under their slope), so each needs one solid
step **directly under the piece**: a cube in `[pbot − step, pbot)`, same footprint. The
first implementation put it at `[h − step, h)` — the piece's **own** band, at the same
x/y — which is an exact duplicate position; Blockland silently drops those on load
(measured: 78 `" 4x Cube"`/`"4x CornerA"` pairs on a 250x250 gran-4 map, which is the
"78898 of 78904 bricks loaded" report). Two guards keep the corrected rule local:

* the tiler only sets `backing` when `pbot ≥ step` (the cube's bottom is then ≥ 0);
* pass 6.5, before the filler census, downgrades any open-bottom piece that sits lower
  to a closed flat cube (a cube needs no backing and cannot overlap anything). It is
  unreachable today — a base piece's rise equals a neighbour's drop, so `pbot` is that
  neighbour's surface and the one-cube lift keeps it ≥ `step` — but it makes the
  invariant a property of the tiler rather than of the trigger set.

Fillers and backing are mutually exclusive per piece (`fillers == 0` gates the backing),
so nothing is ever emitted twice.

### 4.1 Cancellation

`modter_tile` takes the GUI's cooperative cancel flag (nil = never cancel, which is what
the CLI and the census pass) and returns `(plan, cancelled)`. It polls every 16 rows in
the passes it owns and every 4096 pieces in the filler census; `modter_full_topkinds`
and `modter_base_kinds` take the same flag and poll their own row loops; the pipeline's
emit loop polls every 4096 bricks. A cancelled run destroys the partial plan and writes
nothing. Before this, Cancel only landed at a pipeline phase boundary — 0.43 s of
tiling plus 0.57 s of emit on a 512x512 gran-4 map, which read as "Cancel does nothing".

What is new:

1. **Multi-size merge of flat regions.** For each aligned `k×k` cell block, largest `k`
   first (`k = G, 2G, 4G, 8G, 16G` capped at 64), claim the block as one cube when every
   cell is a flat cube of the *same* height *and* the same colourset index. One brick
   replaces `k²` bricks; the surface is unchanged by construction (the piece's top is
   the block's single surface level, and the class is the block-size remainder class so
   its bottom stays on the block's own step grid).
2. **Multi-size merge of uniform slopes** (see §6) — same idea for ramps, but fitted
   from the block's HEIGHTS so a plane whose base-size drop has no class still merges at
   a size whose class table expresses the block rise.
3. **2×2 diagonal-plane merge into one CornerA** (see §6.1) — the only shipped piece
   that expresses a diagonal plane whose base size has no class.
4. **Block-aware fillers.** Fillers are emitted at the footprint of the piece above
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

An aligned `k×k` block of unclaimed cells merges into one ramp of size `k·G` when all of:

* every cell is a cube or a ramp (a mixed block is fine: a slope that starts or ends
  inside the block is still one plane); a corner or wedge cell rejects the block;
* the block's HEIGHTS are one axis plane: `h(i) = h(0) − drop·u`, `u` the cell's
  progress downhill, with one strictly positive `drop` for the whole block. The fit
  derives the fall direction and `drop` from the cells, so a plane whose per-cell drop
  has no class at the base size still merges at a bigger size;
* the block's total rise `k · drop` is a class of size `k·G` (`modter_class_for_units`
  plus an exact rise check), and that size ships the ramp. At gran 4 a 20-plate/cell
  slope is four cubes, while a 2×2 block is an 8x `Ramp Steep` (rise 40); 30 plates/cell
  has no class at any size and stays cubes;
* all cells share one colourset index (a merged brick has one colour — colour-uniform
  blocks only, same rule as the flat merge);
* the landing ring (the `k` cells the block drains into) is at or above the toe plane
  and the flank ring reaches the toe as well (the per-cell conditions, evaluated once
  for the whole edge).

The geometry scales linearly with the size, so the sealing argument is the per-cell one;
the risk is bookkeeping, not new geometry.

### 6.1 Diagonal planes: one 2×2 CornerA

A 2×2 block whose heights form a diagonal plane — high cell, its two orthogonal
neighbours one `drop` below, the diagonal cell two drops below — is exactly a
size-`2G` CornerA with rise `2·drop`: its slope runs from the block's high corner to
the toe diagonal, and its flat open half sits on the toe plane (the low cell's height)
over a backing cube. This is the only shipped piece that expresses a diagonal plane the
base size cannot: at gran 4 with 10 plates/cell the rise is 20 (`8x CornerA 1/2h`), with
20 plates/cell it is 40 (`8x CornerA Steep`).

The merge is fixed at span 2. For `k > 2` a corner's flat half would fall below the mid
cells' surfaces (their plane values are above the toe), so the footprint would hang over
air; at `k = 2` the low cell's surface *is* the toe, which is what makes it valid.
Conditions: all four cells unclaimed, one colour, unique highest cell, the class exists
at `2G`, and `pbot ≥ step(2G)` (the backing cube's bottom must stay at or above plate 0;
pass 6.5 would otherwise replace the piece with a cube).

---

## 7. What landed, and how it was proved

Implemented in `hm2bls/utils/modter_tile.odin` (this note's §3–§6 are the spec it
follows). Wiring: `pipeline.odin` (emit + guard), `preview.odin` (mesh grid, exact
estimate, flora), `flora.odin` (slope mask + cell footprint), `gui/gui.odin`
(Granularity + Smooth rows), `gui/preview3d.odin` (mesh pitch, job snapshot),
`cli/main.odin` (`--gran`, `--cell` kept as an alias, `--smooth`), `utils/presets.odin`
(`modter_gran`, `modter_smooth`, both load-compatible).

### 7.1 Coverage + piece census: `hm2bls-cli modtercheck`

The original coverage proof was a throwaway harness, so nothing guarded its invariants.
They are now a permanent subcommand (`hm2bls/cli/modtercheck.odin`): 14 synthetic fields
— flat, single step, axis slope, diagonal slope, plateau, pit, cliff, two-octave noise,
border ring, lone column, diagonal ridge, deep pit, plateau-corner pit, checkerboard —
at 33×27 cells (odd, so the last row/column is partial), for every granularity
4/8/16/32/64, uniform and checkerboard colours (maximal merging vs none), gapfill on and
off.

Per piece: footprint in bounds and aligned, `size == span·gran` and ≤ 64 studs, the
uiName is in the shipped piece tables (byte-exact pack `Server.cs` copies) with
`shape_x == size` and `shape_z == rise` (the emit z comes from that field), `pbot ≥ 0`,
an open-bottom piece is never left unsupported (filler or backing), and **no two emitted
bricks share a position** — the §4.0 bug, mirrored into the checker. Per grid: every cell
owned exactly once, `plan.bricks` equals the emitted line count, base pieces top out at
their cell's surface, and two runs produce identical plans. Blind spots fail the run:
`CA` and `CB` must appear at every granularity, merged blocks at every granularity below
64, and `CC` somewhere.

```
$ odin build hm2bls/cli -out:hm2bls/hm2bls-cli && hm2bls/hm2bls-cli modtercheck
gran  4: cornerA  2152 cornerB   212 cornerC    76 merged  1728 ok
gran  8: cornerA  2220 cornerB   264 cornerC    24 merged  1748 ok
gran 16: cornerA  2238 cornerB   272 cornerC    16 merged  2084 ok
gran 32: cornerA   136 cornerB    88 cornerC     0 merged  3964 ok
gran 64: cornerA    72 cornerB    64 cornerC     0 merged     0 ok

pieces 186252: cube 166472 ramp 11946 wedge 0 corner 7834 (A 6818 B 900 C 116 D 0)
fillers 13266 backings 3607 across 65 variants:
modtercheck: PASSED
```

Non-vacuity, both directions: with the old backing band mirrored back into the checker it
reports 122 duplicate-position failures; on the current tiler it passes in 0.45 s.

### 7.2 Real maps: brick counts by granularity

`hm2bls-cli make --w 256 --l 256 --z 300 --preset full --gran N --size 256 --seed 7`
(procedural Grasslands, same terrain at every granularity, smooth 0):

| gran | bricks | cells | notes |
|---|---|---|---|
| 4 | 89 258 | 65 536 | 1 px/cell; plane merges + more CornerA |
| 8 | 23 582 | 16 384 | |
| 16 | 6 049 | 4 096 | |
| 32 | 1 402 | 1 024 | |
| 64 | 320 | 256 | 5.6 bricks per 1000 |

Round 2 rewrote the slope/corner handling and the counts moved less than 1 % at gran 4
(89 968 → 89 258) despite ~7 300 more CornerA pieces: the flank relax removes cube tops
without adding bricks, the plane merge removes bricks, and each open-bottom `CA` costs
one backing cube (§4.0). At gran 8/16/32 the total rises slightly (23 601 → 23 582,
6 001 → 6 049, 1 374 → 1 402) because more corners are covered at those sizes.

`scripts/savecheck.sh` passes 7/7 on all five (`Linecount` == counted lines, CRLF, 64
palette lines, 12 fields per brick). Same inputs → byte-identical saves at every
granularity (`cmp` on two runs: identical, sha256 prefix 141d20105eaf…, 6deb3c548cee…,
8fa009b7fd46…, 5ff245e7579b…, cca44dab4b71…).

512×512 at gran 4 (265 041 bricks, 16 MB): load 0.02 s, map (incl. tiling) 0.43 s,
emit 0.57 s, savecheck clean.

### 7.3 Preview / flora parity

The preview's estimate is not an approximation for Full any more: it rebuilds the
full-res cell grid (same reduction, same surface model — smoothing included — and the
same tiler) and reports the tiler's own counts. Measured against the emitted save on the
256² map above (source PNGs written by `make --hm-out/--cm-out`), every granularity at
smooth 0/4/12:

```
  gran  4 smooth  0  actual   89258  estimate   89258  (+0.0%)
  gran  4 smooth  4  actual   77647  estimate   77647  (+0.0%)
  gran  4 smooth 12  actual   73682  estimate   73682  (+0.0%)
  gran  8 smooth  0  actual   23582  estimate   23582  (+0.0%)
  gran  8 smooth  4  actual   21277  estimate   21277  (+0.0%)
  gran  8 smooth 12  actual   20421  estimate   20421  (+0.0%)
  gran 16 smooth  0  actual    6049  estimate    6049  (+0.0%)
  gran 16 smooth  4  actual    5442  estimate    5442  (+0.0%)
  gran 16 smooth 12  actual    5362  estimate    5362  (+0.0%)
  gran 32 smooth  0  actual    1402  estimate    1402  (+0.0%)
  gran 32 smooth  4  actual    1175  estimate    1175  (+0.0%)
  gran 32 smooth 12  actual    1020  estimate    1020  (+0.0%)
  gran 64 smooth  0  actual     320  estimate     320  (+0.0%)
  gran 64 smooth  4  actual     256  estimate     256  (+0.0%)
  gran 64 smooth 12  actual     256  estimate     256  (+0.0%)
```

Smoothing also shows why it exists: at gran 4, 12 passes cut the brick count by 17 %
(89 258 → 73 682) with no change to the plate grid.

### 7.4 No regression on the other presets

`default`, `mini`, `minitall` and `layered` (cells 4/8/16, with and without flora) are
**byte-identical** to the pre-change build: `cmp` against a CLI built from the commit
before this work, 12/12 identical, plus `layered+flora` identical. `--smooth` is a
no-op outside Full (`cmp`: `default` at smooth 0 and smooth 12 are identical).

### 7.5 GUI

Xvfb smoke run: the Full preset shows "Step 10 plates | gran 16x = 4 px/cell", the
Granularity row (4x…64x) with the selected cell, the Smooth slider/box (0..20, read back
from a saved preset), and a terrain mesh; the estimate and the written save agree.
Layered keeps its "Cell size" row and the wedge toggle.

### 7.6 Cancel latency

512×512 gran-4 Full, cooperative cancel 200 ms in, three runs: status `"cancelled"`,
`ok = false`, **no output file**, and the pipeline returned 5 / 5 / 10 ms after the flag
flipped (the whole run is 1.03 s). Before the tiler polled, the same cancel point could
wait out the remainder of the tiling plus the emit (0.43 s + 0.57 s).

### 7.7 Typed size values

Width, Length and Max height accept any typed value from 0 up (0 = Auto) — the slider
track (16..1000 / 10..1000) only clamps its thumb. A value the pipeline cannot honour is
refused by the guards with a reason ("too big: 5000x5000 columns (limit 1048576),
downscale first"), which is the intended user-error path. Step keeps its clamp.

---

## 8. Known gaps / follow-ups

1. **The corner mapping needs an in-game pass.** `CA` on the convex trigger, `CC` on the
   no-class diagonal drops and `CB` on pits are wired per the 2026-12-14 in-game report,
   but only `CA`-as-pocket and `CB`-as-pit had a load test behind them before. Re-test by
   generating a 250×250 gran-4 Full map (the reported case) and reloading the save:
   the whole file must load (`modtercheck` proves the structural side: no duplicate
   positions, every uiName shipped, every open bottom backed).
2. **`CC` orientation on the bevel trigger is unverified.** It uses the same angle
   convention as `CB` (drop diagonal = the piece's draining corner), which is consistent
   with `CB`'s verified behaviour but has not been looked at in game.
3. **Unrampable drops.** A drop that is not a class is a vertical face: at 8x with the
   fixed 10-plate quantum, 10/20/40-plate drops ramp but 30 does not (the pack has no
   30-plate class). 4x is the smoothest because every drop there is exactly one class.
   `modter_smooth` is the tool for softening these instead.
4. **`CD` and the inverse family** stay unused (§2), documented rather than wired.
5. **The wedge family is no longer placed by Full** (§2). It stays wired as `CA`'s
   fallback; if a future trigger wants a plan-view chamfer with a *flat* top, it is
   available.
6. **Flora scale.** Flora scatters on the cell grid (`shape_x = G`), so a coarse build
   has fewer, larger footprints over the same world rectangle — counts change with `G`
   by design.
7. **Bookkeeping for the main agent** (not done here, out of this branch's scope):
   `docs/cli.md` needs `--gran` (+ the `--cell` alias note), `--smooth` and the new
   `modtercheck` subcommand; `README.md`'s preset section needs "Full = granularity,
   smooth"; `ROADMAP.md` needs the done line; and `AGENTS.md` §3/§8 should list
   `utils/modter_tile.odin`, `cli/modtercheck.odin` and the new Full semantics (no
   per-size step, 1 px = 4 studs, granularity = base cell, smoothing before quantization,
   corner A/B/C assignment).
