# Height curve editor

Monotone levels/curve remap on the height grid (ROADMAP P3). Edits the height
grid only; the colour grid is never touched. Implemented in
`hm2bls/utils/height_curve.odin` (pure) and `hm2bls/gui/height_curve.odin`
(modal + preview/undo glue).

## Curve model (`utils/height_curve.odin`)

- `Height_Curve`: up to 7 control points (`count`, `xs[7]`, `ys[7]`) over
  input/output height 0..1. The editor uses 3..7 points; the default is the
  5-point identity `(0,0) (0.25,0.25) (0.5,0.5) (0.75,0.75) (1,1)`.
- Endpoints have x fixed at 0 and 1; their y is editable within 0..1.
  Interior x is strictly increasing inside `(0,1)` with `HEIGHT_CURVE_MIN_GAP`
  (0.02). All y values are clamped to 0..1 and forced non-decreasing, so the
  curve is always a monotone levels remap (any non-monotone input, e.g. a
  hand-edited preset, is repaired by `height_curve_normalized`).
- Evaluation is monotone cubic Hermite interpolation (PCHIP-style weighted
  harmonic-mean tangents + Fritsch-Carlson `a^2 + b^2 <= 9` clamp) between
  control points. Endpoints evaluate exactly to `ys[0]` / `ys[n-1]`.
- **Identity is an exact no-op**: a zero/absent curve or one whose control
  points all lie on `y == x` is detected by `height_curve_is_identity`.
  `height_curve_map_f32` returns `x` bit-identically, `height_curve_apply_image`
  returns `false` and touches neither `rgba` nor `h16`.
- **Apply** (`height_curve_apply_image`): 16-bit grids map their `h16` truth
  through a full 65536-entry rounding LUT and re-derive the 8-bit display copy
  with the same pair rule as `paint_set_h` (`v = (h*255 + 32767)/65535`);
  legacy 8-bit grids map the R byte through a 256-entry LUT. Alpha is kept.
  Deterministic (no RNG/time).
- Control-point helpers `height_curve_add_point`, `height_curve_remove_point`,
  `height_curve_set_point` preserve count 3..7, ordering and monotonic y.

## GUI (`gui/height_curve.odin`)

- Entry: Height tab -> **Curve...** (next to Export PNG) opens a modal with a
  0..1 graph: quarter grid, identity diagonal, input-height histogram
  (64 bins of the baseline grid), monotone curve polyline, draggable control
  handles (selected point ringed). Right pane shows selected point x/y,
  `+ Point` / `- Point`, and a live heightmap preview thumbnail.
- Mouse: drag handles (endpoints move in y only; interior x/y constrained
  between neighbours); double-click the graph to add a point on the curve;
  clicking outside the modal cancels; footer `Apply`, `Reset`, `Cancel`.
- Keyboard (modal, no box focus): Left/Right select point, Up/Down nudge y by
  0.01 (Shift 0.05), Delete/Backspace remove interior point, Enter/KP_Enter
  apply, Esc cancel. `+/-` buttons add/remove as well.
- **Live preview**: opening snapshots the current grid (`rgba` + paired
  `h16`) into `App.curve_base_*`. Every curve change re-derives the visible
  grid from that baseline through the working curve (never compounding),
  uploads `hm_tex` and bumps `paint_seq`, so the 2D heightmap pane and the
  voxel worker follow. The modal's own thumbnail shows the preview; Reset
  returns to identity and restores the baseline.
- **Apply / undo**: Apply restores the baseline grid, calls
  `paint_begin_stroke(app)` (one paired `rgba`+`h16` snapshot on the existing
  height undo stack, clearing redo), then applies the curve, uploads, bumps
  `paint_seq` and marks `edited = true`. Ctrl+Z / Undo restores the exact
  pre-curve `rgba` + `h16`; Ctrl+Y / Redo restores the curved grid exactly.
  Cancel restores the baseline grid and the pre-open `paint_seq`/`edited`
  state and pushes no undo entry. Identity Apply restores the baseline and is
  a no-op (no undo push, no output change).
- Works on any loaded/painted/Make-generated height grid; does not read or
  write `cm_img`, `bm_img` or selection masks.

## Persistence (`utils/presets.odin`)

- `Settings.height_curve: Height_Curve` is appended at the end without
  bumping `SETTINGS_VERSION`. Old preset JSON without the field unmarshals to
  the zero curve (`count = 0`), which normalizes to identity (off).
- GUI `app_to_settings` / `apply_settings` and CLI `--settings` /
  `--save-settings` (`Gen_Opts.height_curve`) both round-trip the field.
  The CLI `gen`/`make` pipeline never applies the curve automatically:
  output bytes are unchanged unless the editor Apply was used (or a caller
  applies the util directly to a grid).

## Proofs

- `hm2bls-cli curvecheck`: identity exact no-op (map/apply untouched), 200
  deterministic random 3..7 point monotone curves (endpoints exact, 512 f32
  samples non-decreasing), full 65536-entry h16 LUT non-decreasing + sub-8-bit
  precision + pair rounding + alpha kept, point helpers, Settings JSON and
  `HM2BLS_PRESETS_DIR` preset-file round-trip (exact f32), legacy 8-bit apply
  formula/determinism.
- Headless GUI harness (temporary, not committed): actual
  `curve_modal_open` -> preview (no undo push) -> commit (one paired undo
  snapshot) -> `paint_undo_op` exact `rgba`+`h16` restore -> `paint_redo_op`
  exact curved grid; cancel exact restore + undo/seq untouched; identity
  no-op; legacy 8-bit undo snapshot nil h16; `app_to_settings`/`apply_settings`
  round-trip including absent curve = identity.
- CLI fingerprint: `gen` with a preset JSON carrying a non-identity
  `height_curve` produced the same `.bls` sha256 as without it
  (`1cb4e87b...` parity hash), and `--save-settings` preserved the curve.
- GUI smoke + screenshots on private Xvfb: modal opened from Height tab,
  dragged point showed monotone curve + histogram + brightened live preview,
  Apply updated grid/3D preview/status `*edited`, Ctrl+Z restored the
  original grid/3D preview and stats.

## Gaps / integration notes

- Curve is applied immediately to the height grid (like a brush/selection
  edit), not as a deferred pipeline stage; preset load restores the curve
  controls but does not re-apply them to the current grid (re-applying would
  compound). Applying the same non-identity curve twice applies it twice.
- GUI-level interaction was exercised through Xvfb synthetic input (mouse
  drag/Apply/Ctrl+Z); real mouse feel/large-map drag latency was not
  benchmarked (preview LUT build is 65536 evals per change on h16 grids).
- No CLI `--curve` apply flag was added; util + GUI cover the roadmap
  acceptance. `curvecheck` is the permanent headless proof.
