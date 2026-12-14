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
- `Gen` on the Colour tab fills an **in-app buffer** of the 64 generated
  colours and opens the preview/editor modal — it writes nothing.
- `Preview/Edit` beside it reopens the buffer (generating first when nothing
  has been generated this session).
- The modal shows all 64 slots grouped by the 5 DIV groups, with slot indices;
  clicking a swatch edits that slot (R/G/B 0–255 sliders + number boxes, live
  swatch, hex, Reset slot back to the generated colour, Prev/Next, ←/→ cycling).
- `Save As` inside the modal is the only writer: native dialog (or the typed
  path when the session has no picker), never a silent overwrite. Edits never
  re-run the generator, so save is deterministic for a given buffer.
- Button-only refresh (never auto on Generate — no surprise shifts).

## Proofs

Loader round-trip yields exactly 64; pipeline accepts it; same grid →
byte-identical file; in-game load by the user.

## Open questions (user calls)

Tracked in `heightmap2bls/DECISIONS.md` (single source of truth) —
currently: sampling source (painted-pixels-first vs theme-table-always),
overwrite policy (always Save-As vs offer overwrite).

## Implemented (2026-12-13)

Engine: `hm2bls/utils/colorset_gen.odin` (`colorset_generate`,
`colorset_write`, `COLORSET_FIXED_RGB`). CLI: `hm2bls-cli colorset`.
GUI: the `Gen` row at the top of the Colour tab
(`hm2bls/gui/colorset_gen.odin`, drawn from `paint.odin`).

Resolved calls (per the recommended options): **painted pixels first**
(Biome layer when it is the active colour source, else the loaded/painted
colormap, theme table only when neither exists) and **always Save-As** (or
the typed path when the session has no native picker — never a silent
overwrite; the loaded Colorset row is left untouched).

Deviations from the text above, for the record:

- **0..1 float format**, not 0–255 ints: the loader accepts both, the
  shipped default mixes both, and floats keep the writer exact (6 decimals).
- Groups are `Nature 16 / Rock 12 / Water 8 / Builds 19 / Biome 9` (the
  55 fixed slots are grouped by ramp, not as one `Base` block); the DIV
  labels exist only for the 3D palette overlay's columns.
- The button sits on the Colour tab rather than the Colorset file row, so
  it lives next to the grid it samples and can show a target-path box for
  the no-picker fallback; it still never re-loads the row on its own.

Sampling method (deterministic, no RNG): 32³ RGB histogram over the grid
(row-major, power-of-two stride so at most 262 144 pixels are examined;
fully transparent pixels skipped), each bin reduced to its mean colour and
pixel count, candidates sorted by (count desc, bin index asc), greedy
accept while ≥ 30 RGB units from the fixed base and from earlier picks,
halving the threshold down to a floor of 6, then a theme-palette top-up
(ramp order, then the dominant colour) if fewer than 9 were found. Integer
histogram sums only — the file is byte-identical across runs and platforms.


## Preview + editor (2026-12-14)

`Gen` no longer writes. It fills an in-app buffer and opens a preview/editor
modal; the file only appears on an explicit **Save As** inside it.

- Buffer: `Colorset_Edit` in `hm2bls/utils/colorset_edit.odin` — the 64 live
  colours, a pristine copy of the generator output (`Reset slot` restores
  from it exactly), and the generation report. Fixed arrays only: no heap, so
  nothing new to free in `app_free`; the GUI keeps it in `App.cs_edit`
  (`cs_edit_open`, `cs_edit_sel`, `cs_edit_rgb` alongside).
- Serialising: `colorset_serialize` is the single layout source (5 DIV headers
  + 64 colour lines, 4 floats in 0..1, 6 decimals = 69 lines); both
  `colorset_write` (CLI) and the modal's save go through it, so the bytes are
  identical for the same buffer and an edited slot changes exactly one line.
- Modal (`hm2bls/gui/colorset_edit.odin`): the 64 swatches grouped by DIV
  group with slot indices, a click selects; the right pane edits the selected
  slot with the shared slider/int_box widgets (R/G/B 0..255), a large live
  swatch, hex + generated-value readouts, Prev/Next, `←`/`→` cycling (when no
  box is focused), Tab cycling the three channel boxes, Reset slot, and the
  Save-As row. Esc / Close / an outside click close it.
- Input/draw split: the frame's mouse edges are captured at the top and
  swallowed for the panels behind, then handed to the modal's single widget
  pass at the end of the frame (drawn on top). `widgets.odin` skips its slider
  drag reset while `ui.modal` is set, so a slider drag started in the modal
  survives the panels' pass. The pass is skipped on the frame that opens the
  modal, so the opening click can never read as an outside click.
- Save still never silently overwrites: the native dialog is seeded with the
  box path, and with no picker the box path is used as-is (with the status
  line saying so); the loaded Colorset row is left untouched.

Proofs: `odin check`/GUI+CLI builds, a headless harness over the pure layer
(54 checks: slot maths, set/reset, 69-line layout, 0..1 ranges, byte-identical
re-saves, `load_colorset` + `load_colorset_groups` round-trip), and an Xvfb
run of the GUI (modal open, slot selected, red slot 12, save, re-save hash
equal, reset, arrow cycling, Esc/outside close). The GUI-saved buffer is
byte-identical to `hm2bls-cli colorset` from the same grid + theme, and the
saved file feeds `gen` (savecheck 7/7).

## Palette from a save (2026-12-14)

`utils/bls_palette.odin` (`bls_extract_palette`) streams a `.bls` save in
4 KB chunks and stops at the 64th palette line (bounded at 256 KB of header;
the brick body is never read). Header line, description count/lines and the
64 `r g b a` lines are validated; malformed/truncated files return a static
error message. `path_is_bls` routes `.bls` paths through this reader in
`load_colorset` and `load_colorset_groups` (single `Save` DIV group for the
overlay), so the Colorset row, `gen --cs save.bls` and the preview worker all
accept a save. CLI: `colorset --from-save FILE.bls --out TXT` writes the
extracted palette through the shared 69-line serialiser. Proven on
`testdata/brickparams.bls` and `testdata/Blockland Sign.bls` (all 64 lines
byte-identical to the save header palette) plus empty/truncated/bad-header
error cases.

## Per-map colourset solver (2026-12-14)

`utils/colorset_solve.odin` (`colorset_solve`, `colorset_total_error`).

- Objective: squared Euclidean **RGB** distance in 0..255 units (opaque
  output; alpha ignored during clustering). `colorset_total_error` reports
  the pipeline's squared **RGBA** mapping error for benchmarking.
- Sampling: same row-major pixel walk, transparent skip, 32^3 histogram bins
  and power-of-two stride cap (`COLORSET_SAMPLE_CAP`) as the generator.
- Deterministic, no floating point in the optimisation loop: bins in numeric
  key order; k-means++ seeding with a fixed xorshift constant and integer
  `D2 * count` weights (u128 sum); 10 Lloyd iterations assigning each bin with
  exact rational centroid comparison (i128 cross-multiplication, ties keep
  lower cluster index); integer centroid sums/counts; rounded 0..255 output
  sorted by (luminance, r, g, b). Fewer than 64 distinct bins duplicates
  deterministic bins so all 64 slots stay valid.
- CLI: `colorset --solve [--cm C] [make opts] --out TXT`, also prints the
  solved error, the generated 55+9 palette error and the shipped default
  colourset error on the same grid. GUI: `Solve from map` in the colourset
  editor modal fills the 64-slot buffer + Reset baseline; existing slot
  editor + Save As unchanged. Normal `colorset` generation is untouched when
  `--solve` is not passed / the button is not pressed.
