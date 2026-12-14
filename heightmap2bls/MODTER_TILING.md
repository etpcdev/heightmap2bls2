# ModTer "Full" tiling — brick inventory, geometry decode, and the multi-size tiler

Status: design note for the `scratch/modter-full` slice. Written before the code in
`hm2bls/utils/modter_tile.odin`, which follows this note section by section.

Revision 2026-12-14 (`scratch/modter-corners`): correction of the open-bottom backing
band (§4.0), the corner A/B/C assignment from in-game testing (§2, §4), cooperative
cancellation (§4.1), adjustable smoothing (§3.1) and a permanent piece census (§7.1).

Revision 2026-12-14 (`scratch/modter-corners`, round 2 — the "jaggies" report): the ramp
flank check is a toe-seal test only (§4), slope planes are fitted from HEIGHTS so a block
whose base-size drop has no class still merges into a larger ramp (§6), a uniform 2×2
diagonal plane becomes one CornerA (§6.1 — round 3 replaced it with CornerB), and
CornerA's trigger accepts a diagonal one
step *below* its toe plane (§2, §4).

Revision 2026-12-14 (`scratch/modter-holes`, round 5 — the "CornerB everywhere" verdict):
**round 4's B-everywhere direction is reverted.** CornerB is a *concave fill* — flat over
its high half, sloping into one corner — so placing it on descending diagonals and on
skewed 2:1 slopes turned gentle ground into raised chamfer pads ("they stick out and are
showing up on flat sloped areas too", and the diagonal slopes read worse than before).

* **CornerA is the diagonal chamfer again**, per cell, with its backing cube one step
  below and its open sides sealed by the ring-reach ladder — and only with *exact*
  geometry: the two outside cardinals level with each other, the diagonal at or below that
  plane, and a class rise that matches the drop exactly. Anything else in the family
  (a skewed pair, a drop with no class) is a plain cube (§6.1).
* **CornerB keeps its original single job**: the concave pit / notch — no lower cardinal,
  one lower diagonal, exact class. `CC` still bevels that same shape when no class fits.
* **The 2:1 skewed pair stays a cube.** Rendered side by side at gran 8 (where a per-cell
  A *is* expressible), the cube stair of wide diagonal treads reads smoother than A's
  chamfer texture on the same ground (§6.1) — and at gran 4 an A there has no class at all.
* Everything round 4 got right stays: the 2×2 diagonal merge off (base-size pieces), the
  partial-rung filler ladder (§5), the edge-reach seal (§4.2), the hole/seam + too-steep
  proof and both censuses (§7.1).

Revision 2026-12-14 (`scratch/modter-holes`, round 4 — the two in-game verdicts on the
diagonal work):

* **The 2×2 diagonal merge is gone.** It read as lumps: on a gran-4 map the merge emitted
  one `size = 2·gran` CornerB per 2×2 block, i.e. 8x bricks on a 4x map, and those chunks
  dominated the diagonal's silhouette ("8x where they should be 4x"). The per-cell
  CornerB trigger expresses the same surface at the base size, so the merge had no unique
  job left (§6.1). Cost: +2.8 % / +2.4 % / +2.3 % bricks at gran 4/8/16 (§7.2).
* **CornerB now covers the whole perpendicular-pair family.** *(Reverted in round 5: B
  reads as a lump there; A owns the family again and the skewed pair stays a cube.)* It
  used to be CA only when the two lower cardinals are *level* — the skewed pair (cardinals
  one quantum apart) and any drop with no exact class stayed plain cubes, which is exactly
  the "three 4x cube tops where the chamfer should be CornerB" report. CA was then only
  the *level* corner; B took the descending diagonal plane, the skewed pair and the
  no-class step (§2, §4).
* **Per-cell corners in all eight orientations.** The old row-major order bug lived in the
  merge; with the merge gone the trigger is per cell and direction-symmetric, and the sweep
  proves it with an axis slope, a diagonal slope and a 2:1 skew slope in every orientation
  (§7.1).
* **A cube-pattern census** (`modtercheck`) names the local pattern of every cell that stays
  a plain cube — the instrument that found the skewed pair instead of guessing from a
  screenshot (§7.1).

Revision 2026-12-14 (`scratch/modter-holes`, round 3 — the "holes on steep inclines" and
"red underside" reports):

* **Seal against the neighbour's BODY at the shared edge, not its surface** (§4.2). On a
  slope the neighbour is a ramp or a corner whose body at that edge sits a whole rise
  below its nominal surface, so the filler ladder stopped short and left a vertical slot:
  a few plates of nothing between two columns — the thin dark seams, and the large red
  quad when the slot exposes a brick's underside. The census now reaches
  `modter_edge_reach` and every seal test uses it. Measured on a 120² gran-4 procedural
  map: 1616 slot samples before, 0 after (§7.2).
* **A merged ramp must land exactly on its toe plane** (§6): `heights[]` holds each
  cell's surface at its *uphill* edge, so a k-cell block only pins the plane at its own
  reference points; if the terrain does not continue the k-th step the piece bottoms out
  below the neighbouring surface — the reported "base too low, top lines up, too steep".
* **The 2×2 diagonal merge was orientation-dependent** (§6.1): the cells are visited in
  row-major order, so in one of the four diagonal orientations the distance-2 cell was
  compared against an unset drop and the whole family fell back to cubes. That is the
  "jagged edges only on some diagonals" half of the report.
* **CornerB owns the diagonal step** (§2, §4): the 2×2 diagonal plane now merges into one
  CornerB (flat over the high half, closed — one brick per block, no backing), and a
  diagonal step whose drop has no shipped class bevels with CornerB instead of staying a
  plain cube.
* **The proof is now structural** (§7.1): `modtercheck` reconstructs every piece's solid
  from the `.blb` quads, samples every cell boundary and every corner line, and fails on
  a slot; it also fails any piece that is taller than the drop it faces. A self-test
  damages a passing plan in both ways and requires the proof to notice.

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
| perpendicular lower pair, cardinals **level**, diagonal at or below that level, drop is an **exact class** | `CA` | `CA` | the **diagonal chamfer**: A's two zero-thickness open sides taper exactly onto the level cardinals' tops, and the diagonal sits at that plane (the convex / pit corner) or below it (the descending diagonal plane — the common smoothed hillside). **Open half-bottom → backing cube** |
| perpendicular lower pair, cardinals at **different levels** (a skewed 2:1 slope), or a drop with no exact class | `c` | `c` | plain cube. A needs the level pair (with a skew one of its open sides would sit above a neighbour), a shorter rise would leave its shelf over air, and a non-A corner reads as a lump here (§6.1 has the render comparison) |
| flat-bound pocket with a level far pair + relief | `CA` | `CA` | in-game-verified pocket tip; needs backing |
| exactly one lower diagonal + one lower cardinal | `R` | `R` | the diagonal touches a corner, not a side, so the ramp's landing and flanks are unaffected |
| steep cliff (drop ≫ H) | `c` stack + fillers | same | fillers are cubes of the piece size |

**Corner assignment (in-game testing, 2026-12-14; round 5 settled it):** `CA` owns the
**diagonal chamfer** — the level perpendicular pair with an exact class, which covers both
the convex / pit corner (diagonal level with the cardinals) and the descending diagonal
plane (diagonal below them) — plus the flat-bound pocket. `CB` owns only the **concave
pit / notch** (no lower cardinal, one lower diagonal, exact class); `CC` bevels that same
shape when the drop has no class. A skewed 2:1 pair is a plain cube. `CC` was the convex
choice before the first in-game test and read as the wrong cap on most corners; the wedge
is no longer wired (every size/class with a `CA` also has a wedge).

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

Round 3 (`scratch/modter-holes`) finished the job the flank relaxation started: a test
that only looks at the neighbour's *nominal surface* cannot decide whether the two
bodies actually meet, because a ramp or a corner is only full-height on some of its
edges. Every seal test and the filler census now use `modter_edge_reach` (§4.2):

* **Ramp landing** was a kind test (cube / CornerB / identical ramp). It is now the
  neighbour's reach at the shared edge ≥ the toe. That admits a landing on a
  perpendicular ramp or a corner (a cube there was a big part of the "cube steps on
  slopes" read) and still rejects a landing that cannot reach the toe.
* **Ramp flank** keeps the round-2 height test (nominal surface ≥ toe); what makes it
  safe is the census, not the test.
* **Corner A/B triggers** are unchanged in shape; CornerB's job is the concave pit (§2).

Round 5 settled the family on **CornerA with exact geometry**, which is the only corner
shape that can be sealed flush here:

* **the shape.** Two lower cardinals, perpendicular, **level with each other** — that
  shared level is A's bottom plane, so both of its zero-thickness open sides taper exactly
  onto their tops — and the diagonal between them **at or below** that plane. Equal is the
  convex / pit corner; below is the descending diagonal plane (cardinals one step down, the
  cell's diagonal one below them), which is the common smoothed hillside.
* **the class must be exact.** A shorter rise leaves A's shelf *above* the cardinals, so an
  open side overhangs air and its underside shows; a taller one buries the piece. No class
  → plain cube (this is why 20 plates/cell at gran 4, 63°, is cubes, and 10 plates/cell at
  gran 4, 45°, is the chamfer field).
* **sealing.** A keeps its backing cube one step below (`fillers == 0` gate) and the
  ring-reach filler ladder (§4.2) covers whatever is left under its open half.
* **everything else in the family is a cube**: a *skewed* pair (the two cardinals one
  quantum apart, i.e. every 2:1 slope), a drop with no exact class, a 3- or 4-cardinal
  peak. No CornerB, no CC there — round 4 put B on all of those and the in-game verdict was
  "they stick out and are showing up on flat sloped areas too".
* **CornerB is the concave pit only** (no lower cardinal, one lower diagonal, exact class),
  and `CC` bevels that same shape when no class fits.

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
so nothing is ever emitted twice. With the §4.2 census a piece takes fillers whenever any
ring neighbour's body is lower than its bottom, so `backing` now only fires when the ring
is entirely at or above the piece's bottom — i.e. exactly when no neighbour can be looked
under.

### 4.2 The boundary reach: what a piece's body actually covers

A plan cell is the column `[bot, pbot] ∪ [pbot, top(s,t)]`: the filler ladder / backing
cube below, the piece's own solid above. Two neighbouring columns leave a **slot** (a
thin vertical gap you can see into — the exposed underside the in-game report showed as a
red quad) wherever one column's top is below the other's bottom. The height that matters
is therefore the neighbour's *body at the shared edge*, not its surface, and for every
shipped family that is derivable from the `.blb` quads:

| family | reach at the edge facing (dx,dy) |
|---|---|
| Cube | its surface — full body on all four edges |
| Ramp | its surface on the high edge, its `pbot` (the toe) on the other three |
| Wedge, CornerB | its surface on the two closed local sides (+X/+Y), `pbot` on the two that taper into the corner |
| CornerA, CornerC, CornerD | `pbot` on every edge (they taper to their bottom on all four) |

`modter_edge_reach(piece, dx, dy)` is that table; the filler census (pass 7) takes the
minimum over the eight ring cells of the *neighbour's* reach toward the piece and stacks
fillers until the last rung is at or below it. A slot cannot survive that: the piece's
own column then reaches the neighbour's body, so the two intervals always overlap. It
costs bricks — on a slope-heavy 128² map 6874 → 9664 (−, §7.2 has the per-granularity
table) — because a 45° hillside is mostly ramps flanking ramps, which is exactly where
the slots were.

The corner (diagonal) ring cells use the shallower of the two axis reaches, so a corner
contact is sealed by construction too; the proof in §7.1 samples those corner lines
explicitly.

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
3. ~~2×2 diagonal-plane merge into one CornerB~~ — added in round 3, **removed in round 4**
   (§6.1): it emitted a piece one size above the map's own cell. The plane is now expressed
   per cell.
4. **Block-aware fillers.** Fillers are emitted at the footprint of the piece above
   them (`k·G`), stacked downward in whole steps of that size — plus one partial class cube
   when the last band is not a whole step (§5) — until they pass the lowest *reach* (body
   at the shared edge, §4.2) on the block's ring. A flat 16×16 block therefore costs
   1 brick + a handful, not 256 + fillers.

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
  so the filler ladder `pbot, pbot − H, pbot − 2H, …` lands on multiples of `H(S)`.
  Round 4 made the ladder finish with a **partial class cube** instead of clamping to
  plate 0: `modter_fill_ladder` takes full rungs while the next one stays at or above 0,
  then one flat class of the same size whose top is contiguous with them
  (`modter_fill_pick`: tallest class fitting the band, capped at one step). The old clamp
  put a full-size cube *into the piece's own band* — two bricks at one centre, which the
  game drops on load. Only when no class fits above the floor (the 32x/64x units are 20/40
  plates, so a 10-plate band cannot be expressed) does that last rung sit a little below
  plate 0, buried and sealed (§8.6).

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
* the landing ring (the `k` cells the block drains into) sits **exactly** on the toe
  plane, and the flank ring reaches the toe as well (the per-cell conditions, evaluated
  once for the whole edge). Exactness is not fussiness: `heights[]` holds each cell's
  surface at its *uphill* edge, so a `k`-cell block pins the plane only at its own `k`
  reference points and the toe is the plane's `k`-th step, one cell further. If the
  terrain does not continue that step (the landing is *above* the toe) the piece bottoms
  out below its neighbour — the "base too low, top lines up, the brick is too steep"
  report, with the underside showing in the groove it digs. A landing *below* the toe is
  the same over-dip the other way. Both are rejected, and the base pieces — whose rise IS
  the one-cell drop, so they are exact by construction — cover the block instead.

The geometry scales linearly with the size, so the sealing argument is the per-cell one;
the risk is bookkeeping, not new geometry.

### 6.1 Diagonal planes: per-cell CornerA (no merge)

A 2×2 block whose heights form a diagonal plane — high cell, its two orthogonal
neighbours one `drop` below, the diagonal cell two drops below — is the common smoothed
hillside. Round 3 merged it into one `size-2·G` corner; round 4 removed the merge (it
emitted 8x bricks on a 4x map, "oversized CornerBs… they read as lumps") and then put
CornerB on every cell, which the next in-game test rejected as lumps on flat slopes.
Round 5 keeps the merge off and puts **CornerA** on the plane, per cell.

**Why CornerA and not CornerB.** The two are complementary halves — A slopes over the
high half onto a flat shelf at its `pbot`, B is flat over the high half and slopes into
the low corner. B is a *concave* fill: on a diagonal incline, and even more on a 2:1
skewed slope, its flat half sits one drop above the plane over half of every cell, which
is exactly what reads as a raised chamfer pad ("they stick out"). A keeps its shelf *on*
the cardinals' plane, so the cell's surface never rises above the heightfield; the shelf
is the one place A can look like a groove, and at 45° (10 plates per cell at gran 4, the
steepest a gran-4 cell can express) the shelf is exactly the neighbouring cells' level.

**What each cell becomes.** `av, bv` = its two lower cardinals' surfaces, `dv` = the
diagonal between them:

| pattern | piece |
|---|---|
| `av == bv`, `dv <= av`, `hv − av` is an exact class | `CA`, rise = that class (level diagonal = the convex/pit corner, deeper diagonal = the descending plane) |
| `av == bv` but no exact class (e.g. 20 plates/cell at gran 4) | cube |
| `av != bv` (skewed pair — every 2:1 slope) | cube |
| 3 or 4 lower cardinals (peaks) | cube |

**The 2:1 skewed pair: cube, measured.** At gran 8 a per-cell A *is* expressible on a 2:1
slope (rise = the drop to the deeper cardinal, 20 plates = the full class), so the two
layouts were rendered side by side on the same 16×16-cell field:

| layout | look |
|---|---|
| `2:1` with plain cubes | a clean stair of wide diagonal treads with square risers |
| `2:1` with per-cell CornerA | the same stair broken into a busier chamfer texture, with the shelf shadowing every tread |

The cube stair reads smoother, and at gran 4 the A cannot even be expressed (a 20-plate
drop has no class), so the skewed pair stays a cube. The experiment was discarded; the
render pair is the evidence for that choice.

**Orientation.** The round-3 merge had a row-major order bug that left one of the four
diagonal orientations as cubes; that code is gone with the merge. The per-cell trigger is
direction-symmetric by construction — it reads the four cardinals and the diagonal between
the lower pair, with no traversal order involved — and §7.1 sweeps an axis slope, a
diagonal slope and a 2:1 skew slope in **all eight** orientations to keep it that way. On
a synthetic 45° diagonal (10 plates/cell, gran 4) every interior cell is a 4x CornerA in
all four diagonal orientations; on the 20-plates/cell (63°) version every cell is a cube,
as the class table requires.

**Cost of dropping the merge** (256² procedural map, gran 4/8/16) versus round 3: +2.8 %,
+2.4 %, +2.3 % bricks — four base pieces where the merge had one, of which A's backing cube
is one. The round-4 B version had been slightly cheaper (B is a closed piece); A is what
the in-game read wants. Numbers in §7.2.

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
They are now a permanent subcommand (`hm2bls/cli/modtercheck.odin`): 24 fields — flat,
single step, a slope in each of the four axis, four diagonal and two *skewed* (2:1)
orientations, plateau, pit, cliff, two-octave noise, border ring, lone column, diagonal
ridge, deep pit, plateau-corner pit, checkerboard, and a real procedural map (the Make
tab's `procgen_heights` Grasslands field) at smoothing 0 and 12 —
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

**The hole/seam + too-steep proof (`modter_check_seams`, `utils/modter_geom.odin`).** Each
shipped piece's solid is decoded from the packs' `//COLLISION` quads into a column
`[bot, top(s,t)]` (the table in `modter_geom.odin` is the whole of it: cube, ramp toe at
local −X, wedge/CA `s+t ≥ 1`, CB `min(1, s+t)`, CC `min(s,t)`), the plan's filler ladder is
recomputed and must match the tiler's own counts, and then:

* every **cell boundary** is sampled 8× along it, and the union of the two adjacent
  columns must be contiguous — a vertical gap between one column's top and the other's
  bottom is a slot you can look into, i.e. the thin seams and the red exposed underside;
* every **corner line** (four cells meeting) is sampled on all four sides: a diagonal
  pair that does not meet must be spanned by one of the other two columns;
* every **piece** must be able to span the drop it faces — ramp vs its landing ring,
  corner/wedge vs the ring cells on the side it opens onto, cube vs one step — otherwise
  its bottom is below the surface it lands on (the "too steep" report). Merged corners are
  exempt by construction (`pbot` IS the block's low cell).

A **self-test** keeps the proof honest: it takes a passing plan, strips one piece's filler
ladder, sinks one ramp and rotates one sloped piece by 180°, and requires the proof to
report all three (16 seam samples + 2 corner-line, 1 too-steep, and 1 too-steep for the
rotation — a flipped piece is usually *sealed*, which is exactly why the too-steep
invariant exists). A proof that passes those damaged plans would measure nothing.

**The pattern censuses.** Every cell in the sweep (colour 0 = merging on, gapfill on) is
classified by its local height pattern — how many cardinals are lower, whether they share
a level, how many diagonals are lower and where the shallowest one sits (diag-hi /
diag-level / diag-lo) — and printed two ways: the cube cells by pattern (the population a
corner trigger could still cover) and **pattern → piece** for every base-size piece (what
the trigger set actually does). The second is the one to read; grouped over all
granularities it currently says:

| pattern | piece |
|---|---|
| `2c=1 d1=2 diag-lo` — perpendicular pair, cardinals level, diagonal deeper | **A** (gran 4/8/16); cube at gran 32/64 (a 10-plate drop has no class there) |
| `2c=1 d1=1 diag-level` / `2c=1 d2=1 diag-level` | **A** where a class fits, else cube |
| `2cskew(...)` — skewed pair (2:1 slope), every variant | **cube** |
| `0c d1=<class>` — no lower cardinal, one lower diagonal | **B** (the concave pit) |
| `0c d1=<no class>` | **C** (bevel) where any class fits, else cube |
| `1c=...` — one lower cardinal | **ramp** where the drop is a class, else cube |
| `3c…`, `4c…` — peaks | **cube** |
| `flat` | **cube** |

Before round 5 the same table had `2cskew` and `2c=1 … diag-lo` at CornerB as well; pulling
B back out moves the cube census from 15 073 to 25 487 cells with a lower diagonal — the
skew cells plus the gran-4 A cells that B had been covering — which is the price of the
in-game read, not an oversight.

Because a wrong brick angle still yields a legal, plausible plan, the sweep also covers
every rotation each trigger can produce and prints the census it exercised:

```
orientation census (angle 0..3, corner variant x angle):
  cornerA  10396  10248  10548  10388
  cornerB    508    568    816    580
  cornerC     64     84     60     64
  cornerD      0      0      0      0
  ramp      8362   7472   7512   8368
```

```
$ odin build hm2bls/cli -out:hm2bls/hm2bls-cli && hm2bls/hm2bls-cli modtercheck
detector self-test: stripped filler -> 8 seam samples (+0 corner-line), sunk ramp -> 1 too-steep, flipped angle -> 0 seam + 1 too-steep (all > 0, so the proof bites)
gran  4: cornerA 13680 cornerB   624 cornerC   172 merged  1750 seams    0 too-steep   0 ok
gran  8: cornerA 13780 cornerB   740 cornerC    68 merged  1778 seams    0 too-steep   0 ok
gran 16: cornerA 13800 cornerB   776 cornerC    32 merged  2144 seams    0 too-steep   0 ok
gran 32: cornerA   208 cornerB   232 cornerC     0 merged  4142 seams    0 too-steep   0 ok
gran 64: cornerA   112 cornerB   100 cornerC     0 merged     0 seams    0 too-steep   0 ok

pieces 354270: cube 278232 ramp 31714 wedge 0 corner 44324 (A 41580 B 2472 C 272 D 0)
fillers 49792 backings 21373 across 65 variants:
modtercheck: PASSED
```

Non-vacuity, both directions: with the old backing band mirrored back into the checker it
reports 122 duplicate-position failures; with the *old* filler census (nominal surfaces
instead of the §4.2 reach) the same sweep reports 112 / 80 / 64 / 56 seam samples at gran
4/8/16/32 and 26/40/… too-steep pieces; on the current tiler both are 0, in 1.3 s
(24 fields × 5 granularities × 2 colour modes × gapfill on/off = 480 plans).

### 7.2 Real maps: brick counts by granularity

`hm2bls-cli make --cs … --preset full --gran N --size 256 --seed 7` (procedural
Grasslands, same terrain at every granularity, smooth 0):

| gran | round 2 | round 3 (seal) | round 4 (no merge) | round 4 (+ B branch) |
|---|---|---|---|---|
| 4 | 79 828 | 82 277 | 84 558 (+2.8 %) | **83 606** (+1.6 % vs r3) |
| 8 | 22 253 | 23 447 | 24 002 (+2.4 %) | **22 726** (−3.1 %) |
| 16 | 5 798 | 6 260 | 6 404 (+2.3 %) | **6 223** (−0.6 %) |
| 32 | 1 375 | 1 365 | 1 365 (merge never fired here) | **1 459** (+6.9 %) |
| 64 | 327 | 316 | 316 | **348** (+10.1 %) |

Two separate costs, and they partly cancel:

* **dropping the 2×2 merge** adds bricks where it used to fire (gran 4/8/16: four base
  pieces instead of one 2×2 block; at gran 32 it never fired on this map, so that row is
  unchanged);
* **the B branch** *removes* bricks: it replaces plain cubes (one brick) plus, on the
  diagonal planes, CornerA + its backing cube (two) with one closed CornerB.

The 128² 45°-gradient map is unchanged at every granularity (9 664 / 3 904 / 506 / 206 /
82): it has no diagonal *planes*, only axis slopes, and the reach-based filler count is
untouched by round 4.

**Corner census**, 120×120 procedural map at gran 4 (pieces by kind and size):

| field | round 3 | round 4 |
|---|---|---|
| 4x Cube | 8 357 | 5 915 |
| 4x CornerB | 1 396 | **5 032** |
| 4x CornerA | 1 017 | 521 |
| 4x Ramp | 2 289 | 2 581 |
| 8x CornerB | 237 | **0** |
| 4x CornerC | 141 | 143 |
| pieces (total) | 13 500 | 14 244 |

Every remaining base-size CornerA on that map (508 of them) sits on a **level trio** — all
three lower neighbours on one plane — i.e. no CA is left on a descending diagonal, which is
what the user asked for. On synthetic diagonal planes (10 and 20 plates/cell, all four
diagonal orientations) and on 2:1 skewed slopes the numbers are stark:

| field (40×40 cells, gran 4) | round 3 | round 4 |
|---|---|---|
| uniform diagonal, 20 plates/cell | 400 × **8x** CornerB | 1 521 × **4x** CornerB (+79 border cubes) |
| 2:1 skewed slope | 1 600 × 4x Cube | 1 521 × 4x CornerB (+79 border cubes) |
| diagonal ridge / valley | 4x CornerA | 4x CornerB |

**The seam count, before/after** (120×120 procedural field, four combinations of
granularity and smoothing, `modter_check_seams`'s boundary samples):

| gran | smooth | slots (round 2) | slots (round 3/4) |
|---|---|---|---|
| 4 | 0 | 1616 | 0 |
| 4 | 12 | 272 | 0 |
| 8 | 0 | 1200 | 0 |
| 8 | 12 | 272 | 0 |

`scripts/savecheck.sh` passes 7/7 on all five gran outputs (`Linecount` == counted lines,
CRLF, 64 palette lines, 12 fields per brick). Same inputs → byte-identical saves at every
granularity (`cmp` on two runs of the same 200² gen: identical).

512×512 at gran 4: generation is dominated by the tiler as before (the reach lookup is
one small switch per ring cell; the census is unchanged in shape), 75 639 bricks on the
250×250 `make` in 0.32 s wall.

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

1. **The corner mapping still needs an in-game pass.** Round 4 changed *which* piece owns
   each diagonal pattern (per-cell CornerB, no 2×2 chunk; the skewed pair covered), so the
   set the game sees is different from the one the user tested. `modtercheck` proves the
   structural side (no slots, no duplicate positions, every uiName shipped, every open
   bottom backed, nothing too tall, every piece at the base size) but not the read:
   generate a 250×250 gran-4 Full map on a steep diagonal seed and reload it in game,
   looking specifically at (a) the diagonal's rhythm — 4x chamfers, no lumps, (b) the cells
   that used to be bare cubes on a 2:1 slope, (c) the formerly dark seams on cube terraces.
2. **The diagonal-plane halves are not a true diagonal ramp.** No shipped piece has a
   diagonal top plane: CornerA (slope over the high half + shelf on the toe) and CornerB
   (flat over the high half + slope into the low corner) are complementary, each
   over- or under-estimating the plane by up to `drop` over half the cell. CornerB bulges
   up (front-facing, cannot expose an underside), CornerA grooves down — hence B on a
   descending diagonal. A bevel (a rise shorter than the drop, the usual case at 4x:
   a 10-plate class over a 20-plate drop) leaves a short vertical toe that the filler
   ladder seals, so a steep diagonal reads as a fine stair along the diagonal rather than
   one smooth ramp.
3. **`CC` orientation on the bevel trigger is unverified.** It uses the same angle
   convention as `CB` (drop diagonal = the piece's draining corner), which is consistent
   with `CB`'s verified behaviour but has not been looked at in game.
4. **The seal and the per-cell corners cost bricks.** Slope-heavy maps pay +1.6…3 % at
   gran 4/8 for the reach-based fillers (a synthetic 45° plane everywhere pays +41 %),
   and dropping the 2×2 merge adds up to 2.8 %. The B branch claws part of it back by
   replacing cubes and CA+backing. Cutting it further needs per-boundary tapered fillers,
   which the brick set does not offer.
5. **Unrampable drops.** A drop that is not a class is a vertical face: at 8x with the
   fixed 10-plate quantum, 10/20/40-plate drops ramp but 30 does not (the pack has no
   30-plate class). 4x is the smoothest because every drop there is exactly one class.
   `modter_smooth` is the tool for softening these instead — and CornerB now bevels the
   *diagonal* version of it (§2).
6. **Sub-class filler bands at gran 32/64.** The ladder's last rung is a flat class *of the
   piece's size*. At 32x the unit is 20 plates and at 64x it is 40, so a 10-plate band has
   no class: the ladder finishes with the smallest class and that rung can sit up to 30
   plates below plate 0 — buried under the map, sealed, and never overlapping the piece
   (the alternative was the overlap bug of §7.2). At gran 4/8/16 (unit 5/10) the band is
   always expressible exactly.
7. **`CD` and the inverse family** stay unused (§2), documented rather than wired.
8. **The wedge family is no longer placed by Full** (§2). It stays wired as `CA`'s
   fallback; if a future trigger wants a plan-view chamfer with a *flat* top, it is
   available.
9. **Flora scale.** Flora scatters on the cell grid (`shape_x = G`), so a coarse build
   has fewer, larger footprints over the same world rectangle — counts change with `G`
   by design.
10. **The in-app preview cannot show a slot.** It is a voxel column mesh (walls always run
   down to the neighbour's surface), so it looked sealed even when the bricks were not.
   The structural proof is `modtercheck`; a plan-to-OBJ/mesh view of the actual piece
   solids was used to *diagnose* round 3 but is not shipped.
11. **Bookkeeping for the main agent** (not done here, out of this branch's scope):
   `docs/cli.md` needs `--gran` (+ the `--cell` alias note), `--smooth` and the
   `modtercheck` subcommand (now 24 fields + the self-test + the cube-pattern census); `README.md`'s preset section
   needs "Full = granularity, smooth"; `ROADMAP.md` needs the done line; and `AGENTS.md`
   §3/§8 should list `utils/modter_tile.odin`, `utils/modter_geom.odin`,
   `cli/modtercheck.odin` and the new Full semantics (no per-size step, 1 px = 4 studs,
   granularity = base cell, smoothing before quantization, corner A/B/C assignment, the
   edge-reach seal).
