# P3 editor tools — mirror, image brush, brush stamps

Design contract for the three P3 editor-batch features (pure kernels in
`hm2bls/utils/mirror.odin`, `image_brush.odin`, `stamp_shapes.odin`; GUI
wiring in `gui/paint_mirror.odin`, `gui/paint_tools.odin`, `gui/paint.odin`).
All three are session-local paint tools: they never touch Generate/CLI
pipeline behaviour and are not written to presets.

## 1. Mirror / symmetry painting

- **Controls**: `Mirror` checkbox + `Vertical` / `Horizontal` / `Both`
  axis buttons on both the Height tab and the Colour File tab. Default
  **off**; the off dispatch is the original stroke code (byte-identical).
- **Axes**: `Vertical` reflects left↔right (`x -> w-1-x`), `Horizontal`
  reflects top↔bottom (`y -> h-1-y`), `Both` applies both. A cell on the
  axis is deduplicated (one write, not two).
- **Mechanism**: every source pixel in the active dab computes its
  delta/colour once and applies it to every unique in-bounds orbit cell
  from `mirror_orbit`. Height strokes (Raise/Lower/Smudge/Noise/Flat), the
  colour File brush (Scatter/Solid), image stamps and terrain stamps all
  use the same rule. From a symmetric grid, mirrored cells stay identical
  within one quantisation step; brush radius/shape/strength are unchanged
  (falloff/weight comes from the source offset, so Ridge/Blob/Cluster stay
  identical across mirror pairs).
- **Determinism**: mirrored Noise/Scatter use a per-stroke deterministic
  hash (`paint_stroke_seed`) instead of shared RNG order, and colour
  strokes roll that seed in `biome_begin_stroke` only while mirroring is
  on. Same inputs/seed → identical grid.
- **Undo**: mirroring happens inside the existing dab calls, so one
  click-drag is still one snapshot on the active undo stack (Height or
  Colour File).
- **Canvas/zoom/wheel**: strokes still resolve through `canvas_px_at`
  (shared `canvas_view` mapping); reupload bboxes expand to cover mirror
  copies via `mirror_expand_bbox`; plain/ctrl/alt/shift wheel bindings are
  untouched. Brush rings draw dim mirrored ghosts.
- **Selections**: selection-armed drags return before brush painting, so
  mirror never intercepts selection tools.

## 2. Image brush

- **Controls** (Height and Colour File tabs, one compact row):
  typed path textbox (native picker `...` beside it), `Load`, `Clear`,
  `Img: ON/OFF`. The row uses `browse_file` (existing native dialog) with
  the textbox as the typed fallback; empty sessions report the normal
  "type or paste the path" status. `Load` enables the brush and turns
  stamp mode off; `Clear` frees the image and disables it.
- **Footprint / scale**: the brush **Size** slider (and wheel) is the
  footprint radius. `image_brush_footprint` picks the largest odd-sized
  rectangle inside the `2r+1` ring, preserving the source aspect ratio;
  odd dimensions keep the footprint centred on the cursor pixel. The
  cursor overlay draws the exact footprint rectangle plus the ring (and
  dim copies at mirror ghosts).
- **Height semantics** (`Paint_Mode`):
  - source height `g` is bilinear-sampled; source `h16` truth is used when
    the loaded PNG has 16-bit height data, otherwise `R/255`. Target h16
    grids update the paired display byte through the shared formula;
  - **Raise / Lower** (and Smudge/Noise, which use relief): signed delta
    `(g - 0.5) * 2 * strength * sign` (Raise `+1`, Lower `-1`) in 8-bit
    units (x257 for target h16); grey 0.5 is neutral, bright raises dark
    lowers;
  - **Flat**: writes `g` as the absolute height (8-bit or u16 truth) and
    ignores strength, matching Flat-dab semantics.
- **Colour semantics**: active on Colour File; bilinear RGB, lerped from
  the destination by `strength/100 * source_alpha`; destination alpha is
  left untouched.
- **Determinism/bounds**: no RNG; same image + cursor + radius + mode +
  strength is byte-identical. Every changed target cell is inside the
  clipped footprint rectangle.
- **Undo**: a click-drag is one stroke snapshot on the target grid's
  undo stack; segment drags skip re-stamping the click cell.

## 3. Brush stamps

- **Controls**: Height-tab row `Off / Crater / Ridge / Cliff / Plateau /
  Arch`. Picking a shape arms stamp mode; picking Off disarms it or
  picking the image brush disarms stamps (mutually exclusive shape tools).
- **Geometry**: footprint radius = brush **Size** (same disc as the brush
  ring), amplitude = **Str** in 8-bit plates (x257 on h16 grids). The
  stamp lands centred on the cursor pixel exactly where the ring is.
- **Shapes** (`stamp_height_at`, deterministic, no RNG, signed in [-1,1]
  inside the disc):
  - *Crater*: lowered bowl inside ~0.58r, raised rim 0.58r..r;
  - *Ridge*: horizontal raised ridge along X (fixed orientation);
  - *Cliff*: vertical escarpment, left lowered / right raised;
  - *Plateau*: flat-topped mesa at +1 inside 0.68r fading to the rim;
  - *Archipelago*: four fixed island bumps inside the disc.
- **Click/drag**: click places one stamp; drag places stamps along the
  segment at ~Size/2 spacing (skipping the already-stamped start cell),
  all inside one undo snapshot. Deterministic heights for the same shape/
  position/size/strength/mirror settings.
- **Colour behaviour**: stamps edit the height grid only; the colour grid
  is untouched (Auto-biome / Make derive colours from the edited heights).
  Mirroring applies to stamps through the same orbit rule.

## Proofs

- `hm2bls-cli editorcheck` (headless) covers mirror orbit/bbox math,
  mirrored stamps/image symmetry across all axes, image height/colour
  determinism + footprint bounds + h16 handling + Flat/Raise/Lower,
  all five stamp shapes deterministic/bounded/ring-reaching/h16-paired,
  shape distinctness, strength scaling, legacy 8-bit, and snapshot undo.
- App-level headless probe (temporary harness, removed after the run)
  exercises the GUI undo stacks for mirror height/colour strokes, image
  brush load/stamp/undo and all five stamps.
- GUI smoke + screenshots run on a private Xvfb display; default output
  hash and `savecheck.sh` are unchanged when the tools stay unused.
