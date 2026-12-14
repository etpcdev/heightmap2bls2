# Roadmap — heightmap2bls

Prioritized feature checklist, agreed with the user 2026-10-12. Dropped
ideas are recorded at the bottom so they aren't re-proposed.

Conventions: `- [ ]` = not started. Each open item states acceptance in one
line. Estimates are rough (S < 1 day, M = 1–3 days, L = big swing). Done
items (`- [x]`) are one line: shipped date + branch. Details live in git
history and PR bodies.

## P0 — top of the list

- [x] **Paintable heightmap editor** (L) — shipped 2026-10-12 (feat/paint-editor)
- [x] **Biome brush** (M) — shipped 2026-10-12 (feat/biome-brush)

## P1 — next

- [x] **Settings persistence** (S) — shipped 2026-10-12 (feat/presets)
- [x] **Brick-limit indicator** (S) — shipped 2026-10-12 (feat/brick-limit)
- [x] **Estimate breakdown** (S) — shipped 2026-10-12 (feat/estimate-breakdown)
- [x] **Auto-biome by altitude/slope** (M) — shipped 2026-10-12 (feat/biome-brush); zoned upgrade 2026-10-13 (feat/autobiome-zones)

## P2 — later (batched: one branch per group, in order)

### Batch 1 — terrain stats (one grid pass, one panel block)
- [x] **Height histogram + min/max/mean** (S) — shipped 2026-10-12 (feat/terrain-stats)
- [x] **Slope/grade map** (M) — shipped 2026-10-12 (feat/terrain-stats)

### Batch 2 — colour insight (one colorset load, shared palette thinking)
- [x] **Colour coverage** (S) — shipped 2026-10-12 (feat/colour-insight)
- [x] **Colorset preview** (S) — shipped 2026-10-12 (feat/colour-insight)
- [x] **Raw vs mapped 3D toggle** (S) — shipped 2026-10-12 (feat/colour-insight)

### Batch 3 — generate UX (all small, all around Generate/status)
- [x] **Generation time breakdown** (S) — shipped 2026-10-12 (feat/generate-ux)
- [x] **Keyboard shortcuts** (S) — shipped 2026-10-12 (feat/generate-ux)
- [x] **Preflight validate-then-generate** (S) — shipped 2026-10-12 (feat/generate-ux)

### Solo items (own branches: worker surgery / perf)
- [x] **Cancel preview rebuild** (S) — shipped 2026-10-12 (feat/preview-cancel)
- [x] **Optimize smudge** (S) — shipped 2026-10-12 (feat/smudge-opt)
- [x] **Large brushes** (S) — shipped 2026-10-12 (feat/large-brushes)
- [x] **Recent files / last dirs** (S) — closed 2026-10-12 without code (dialogs already seed from the row's path)

### Queued next (own branches)
- [x] **Preset/image separation** (S) — shipped 2026-10-12 (feat/preset-images)
- [x] **Flat layer brush** (S) — shipped 2026-10-12 (feat/flat-brush)
- [x] **Nature brushes + brush shapes** (M) — shipped 2026-10-12 (feat/nature-brushes)
- [x] **Procedural map menu** (L) — shipped 2026-10-12 (feat/proc-menu)
- [x] **Image editing tools** — shipped 2026-12-08 (`select.odin` +
  `sel_height`/`sel_colour`: Rect/Ellipse/Lasso, float move, cut/copy/paste,
  feather, Replace/Add/Sub/Inter, h16 preserved).
- [x] **Biome canvas helpers** — shipped 2026-12-13 (`utils/canvas_view.odin`,
  `gui/canvas.odin`): heightmap overlay slider on both Colour canvases and
  zoom/pan on the Height + Colour canvases, one mapping for painter,
  strokes, brush ring and selection.
- [x] **Biome terrain logic** (L) — shipped 2026-10-13 (feat/biome-logic)
- [x] **Async biome painting** (M) — shipped 2026-10-13 (feat/async-biome)
- [x] **Biome paint performance** (M) — shipped 2026-10-14 (feat/biome-perf, feat/png-fast)
- [x] **Biome quality parity** (M) — shipped 2026-10-14 (feat/biome-parity)
- [x] **Exotic world-gen environments** (L) — shipped 2026-10-14 (feat/exotic-worlds)
- [x] **ModTer Full multi-size tiler** — shipped 2026-12-13
  (`utils/modter_tile.odin`): whole ModTer family, fixed 10-plate step,
  4-stud base cell, larger bricks auto-merged, granularity 4..64; coverage
  proof + non-Full byte parity.
- [x] **ModTer Full round 2** — shipped 2026-12-14: CornerA convex corners +
  CornerC bevels (CornerB pits), corrected CornerA under-fill (the overlap
  that dropped 6 bricks in game), real cancel checks inside the tiler,
  0..20 smoothing passes (`--smooth`), free typed Width/Length/Max height.
- [x] **Flora & rocks generator** — shipped 2026-12-08 (`asset2bls/`, Flora
  tab, density + preview estimate; per-biome tuning tracked below).
- [x] **Cross-platform Linux/Windows builds** — shipped 2026-12-08: native
  Windows slice (#18) + one-toolchain cross-compile (`scripts/cross-windows.sh`,
  static single exe), byte-identical parity under wine, Windows smoke and
  in-game load verified.
- [x] **Headless CLI API coverage** (M) — shipped 2026-10-13 (feat/cli)
- [x] **Colorset generation** — shipped 2026-12-13: 55 curated + 9 sampled
  colours (`utils/colorset_gen.odin`), Colour-tab Gen row with Save-As,
  `hm2bls-cli colorset`. Preview + per-slot RGB editor added 2026-12-14
  (`utils/colorset_edit.odin`, `gui/colorset_edit.odin`). In-game load still
  to be confirmed by the user.

### Hotfixes (regressions — fix before polish)
- [x] **Step-variable regression from flora merge** — closed 2026-12-13:
  user confirmed resolved. It was never reproducible headlessly (48-cell
  sweep byte-identical to the pre-flora commit, preview honoured Step).
- [x] **Per-biome flora habitat** — shipped 2026-12-13 (`utils/habitat.odin`,
  `floracheck`): asset classes gated per waterbed/shore/land + biome denies
  (no trees on submerged/shore sand, no cactus in frost, no living conifer
  in dry); sweep proves zero waterbed/shore trees with land counts unchanged.
- [ ] **Sampled flora estimate overlap** (S, pre-existing): for maps under
  384 studs the 3x3 estimate windows overlap, so the predicted flora count
  can be ~44% low (257x257 measured 869 vs 1550). Whole-map path is exact.
  Fix the window stride/whole-map switch in `utils/flora.odin`.

### Product polish — end-user release (agreed 2026-10-14; docs first, then input QOL, then safety/feedback)
- [x] **End-user usage guide** — shipped 2026-12-08: `README.md` (download,
  run, first steps, features, files/settings) with `docs/screenshot.png`; the
  human contributor workflow lives in `CONTRIBUTING.md`.
- [x] **Per-user state + release pipeline** — shipped 2026-12-08: presets and
  output in user folders (`HM2BLS_PRESETS_DIR` override, legacy migration),
  `scripts/release.sh` (RC/final, add-ons in artifacts and as standalone assets).
- [x] **CLI reference** — shipped 2026-12-08 (`docs/cli.md` covers every
  subcommand/flag incl. `--times`, `--settings`, flora; matches `--help`).
- [x] **In-app help panel** — shipped 2026-12-13 (`gui/help.odin`, F1/Help).
- [x] **Tab through map-settings numerics** — shipped 2026-12-13.
- [x] **Focus ring for Tab nav** — shipped 2026-12-13.
- [x] **Dropdown keyboard nav** — shipped 2026-12-13 (preset + theme grid).
- [x] **File-dialog auto-detect** — shipped 2026-12-08 (#18): zenity/qarma/
  kdialog per `XDG_CURRENT_DESKTOP`, Win32 dialogs, typed-path fallback.
- [x] **Contextual button colours** — shipped 2026-12-13.
- [x] **Destructive-action confirms** — shipped 2026-12-13 (5 s two-press arms).
- [x] **Output-overwrite guard** — shipped 2026-12-13 (second press, own writes exempt).
- [x] **Generate progress + cancel** — shipped 2026-12-13 (worker thread,
  cooperative cancel, nothing written on abort).
- [x] **Status history** — shipped 2026-12-13 (last 5 lines in Help).
- [x] **First-run defaults check** — shipped 2026-12-13 (named missing file/root + where to point).

## Explicitly dropped (do not re-propose)

- **Batch export profiles**: superseded by JSON presets (named,
  dropdown, session restore) — a queue runner would duplicate them.
- **Autosuggest/increment map names**: hotloading in-game requires
  overwriting an existing save — game limitation, user's call.
- **Roads mode**: parked, separate system.
- **Water plane**: trivial to add in-game, not the tool's job.
