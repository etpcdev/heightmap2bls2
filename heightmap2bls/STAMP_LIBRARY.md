# P3 stamp library — named selections persisted and reused across maps

Design contract for the named stamp library (Pure kernels/storage in
`hm2bls/utils/stamp_library.odin`, paths in `utils/paths.odin`, GUI in
`gui/stamp_library.odin`, wiring in `gui/paint.odin` + `gui/gui.odin`).
Headless proofs: `hm2bls-cli stampcheck`.

## Storage

- Folder: `<presets>/stamps/` where `presets` is `presets_dir()`
  (`$HM2BLS_PRESETS_DIR` when set, else `<config>/hm2bls2/presets`). The
  env override therefore isolates headless tests and portable installs.
- One JSON file per stamp: `<name>.json`. Names use the safe preset
  alphabet (a-z A-Z 0-9 `-` `_` space, max 48, no `..`/separators).
- Version-tagged (`version: 1`) `Stamp_File` metadata + standard base64
  binary planes:
  - `mask`: `w*h` bytes, `1` = covered; stored cropped to the selection
    tight bbox (holes in ellipse/lasso masks stay `0`);
  - `height_rgba`: `w*h*4` exact RGBA bytes from the height grid;
  - `height_h16`: `w*h*2` bytes, little-endian u16 height truth (only when
    the source grid carried h16);
  - `colour_rgba`: `w*h*4` exact RGBA bytes from the active colour grid
    (File colormap or Biome layer; `colour_source` records 0/1);
  - metadata: `name`, `width`, `height`, `mask_count`, `has_height`,
    `has_h16`, `has_colour`, `colour_source`, `origin_x`, `origin_y`
    (source bbox top-left).
- Uncovered cells are stored as zero, so the same selection always
  produces identical file bytes (no timestamps, deterministic JSON).
- `stamp_save` validates dimensions/buffer lengths/mask_count; `stamp_load`
  re-validates every buffer length, mask count, version and base64 size and
  fails cleanly on corrupt/truncated files.
- `stamp_list` returns sorted valid stems; `stamp_rename` refuses to
  clobber another stamp and rewrites the embedded name; `stamp_delete`
  removes the file.

## Capture

`stamp_capture(name, x0, y0, x1, y1, mask, mask_w, mask_h, height_grid,
colour_grid, colour_source)` crops the inclusive selection bbox:
- the height plane is captured when `height_grid` matches the mask
  dimensions (always true for a Height-tab selection; also captured from a
  Colour-tab selection when the heightmap has the same dimensions);
- h16 truth is captured whenever that height grid carries a valid `h16`
  array;
- the colour plane is captured when the active colour grid
  (`cm_img` for File, `bm_img` for Biome) matches the mask dimensions;
- the selection mask itself is always stored; uncovered bbox cells are
  empty.

In the GUI: the Height/Colour Select block has **Save as stamp...**
(opens the library with the name box focused) and **Stamps...** (opens the
library). Save uses the active tab's selection (`sel_h` / `sel_c`); the
name box is shared for save and rename.

## Paste / anchor semantics

- **Anchor**: the clicked canvas pixel is the destination image coordinate
  of the stamp's top-left local cell `(0,0)`. Local cell `(sx, sy)` lands at
  `(ax+sx, ay+sy)`.
- **Layer/source routing (respects current layer/source)**:
  - Height tab -> `app.hm_img` (height plane; h16 paired); colour grid is
    untouched.
  - Colour tab -> the active colour source grid via `sel_grid_ptr`: File
    writes `app.cm_img`, Biome writes `app.bm_img`; heights untouched.
  A stamp stores both planes, so the same stamp can be placed once on
  Height and once on Colour/source; neither placement writes the other
  layer. There is no separate overlay layer in the editor: the view-only
  heightmap overlay on colour canvases is a view guide, not a paste
  target; the amber footprint rectangle/semi-transparent overlay drawn
  under the cursor is the placement preview (clipped to the image).
- **Exactness**: only `mask != 0` cells are written, and their bytes are
  copied exact:
  - height: 4 RGBA bytes exact; h16 copied exact when both stamp and target
    carry h16. A target with h16 receiving an 8-bit-only stamp pairs
    `h16 = R * 257` (keeps the grid invariant; display bytes exact). A
    stamp with h16 pasted into an 8-bit-only target writes its exact 8-bit
    display bytes and leaves h16 nil.
  - colour: 4 RGBA bytes exact (alpha included) into the colour grid.
  - uncovered cells in the bbox and everything outside are untouched.
- **Bounds**: cells outside the destination image are clipped (right/bottom
  for on-canvas clicks in the GUI; negative anchors clip left/top in the
  API). No wrap, no crash. An anchor whose stamp lands entirely outside
  returns `Off_Grid` and changes nothing.
- **Undo**: a placement checks plane/grid/bounds first, then takes exactly
  one snapshot through `sel_push_undo` (Height stroke stack incl. paired
  h16; Colour File stack; Biome single-level backup), writes, reuploads
  the dirty rect and bumps the target seq. Refused/off-grid clicks push no
  undo. Placement mode stays armed for repeated placements until Esc (the
  Esc hierarchy cancels placement before deselecting/undocking) or another
  modal/tool action.
- **Determinism**: both paste kernels are pure byte loops with no RNG or
  host state; re-pasting the same stamp is idempotent; the same stamp into
  two different maps/layers gives identical coverage bytes in the landing
  region.

## UI

The **Stamp library** modal (two-pass mouse capture like the curve modal)
has:
- left scrollable list of saved stamps (click selects; thumb-wheel scroll);
- right thumbnail preview (colour plane if present else height plane, mask
  holes dark) plus dimensions, covered-cell count, plane/colour-source
  metadata, captured-from origin and folder path;
- Name box + **Save selection** + **Rename** + **Delete** (two-press arm);
- **Place on canvas** (arms placement with the selected stamp loaded fresh
  from disk and closes the modal) + **Close**; a status line.
- While placement is armed the Select block shows
  `placing '<name>' - click canvas anchor, Esc cancels`, cursor brush rings
  are suppressed, and the canvas draws the clipped amber footprint.

## Proofs

- `hm2bls-cli stampcheck` (59 checks): env path override + name
  validation; capture exact bytes/metadata/mask holes; save file locator +
  deterministic bytes + full save/load equality; height-only 8-bit round
  trip; rename/no-clobber/delete/corrupt rejection; paste inside bounds,
  right/bottom and negative left/top clipping, off-grid refusal, mask-hole
  preservation, cross-map reuse on two differently sized maps, determinism
  and idempotence; colour plane paste exactness/determinism/clipping;
  missing-plane refusals; h16/8-bit pairing rules.
- Temporary app-level headless probe (removed after the run): GUI
  `stamp_save_selection` from Height and Colour/Biome selections, paste
  from reloaded stamp, undo/redo exact grid + h16 restore on Height,
  Colour File undo/redo and Biome single-level undo, reuse on a second
  height map, off-grid refusal leaves grid + undo stack untouched.
- GUI smoke + screenshots on a private Xvfb display: editor Select block
  row, Save as stamp modal with list/preview/metadata, placement footprint
  overlay on Height and Colour canvases, paste status + `*edited`, clean
  raylib log.
- No output change when unused: fixed 128×128 `gen` still hashes
  `1cb4e87b455eb70a1fab8085db9f77718981ed22913078caf897a5d3f990d298`
  and `scripts/savecheck.sh` passes 7/7.

## Known gaps / notes

- Feather is not baked into saved stamps: the selection mask is stored
  binary (exact hard paste); the feather slider only affects float
  operations.
- Stamps are not auto-migrated from the legacy in-repo `hm2bls/presets`
  folder (unlike named settings presets); the library is new.
- Preview thumbnails are capped at 256 px (nearest-sampled) and rebuilt on
  selection; no persisted thumbnail cache is written.
- Placing on the Biome layer uses the existing single-level backup, so the
  prior Biome generation is the one undo step (same as other Biome-layer
  commits).
- Cross-OS stamp files are deterministic bytes (base64 + LF JSON; h16
  little-endian) but only Linux builds were exercised here.
