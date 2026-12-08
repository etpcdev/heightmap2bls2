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
- [ ] **Biome canvas helpers** (M, low priority): translucent heightmap
  overlay on the Biome-layer canvas with a transparency slider (view-only,
  never touches either grid; 0% = pure biome colours, 100% = heightmap),
  plus canvas zoom for detail painting on large layers (strokes land on
  the right pixels, overlay + brush ring track the zoom). Acceptance:
  hand-painting biomes against landforms by eye is practical at 4033px.
- [x] **Biome terrain logic** (L) — shipped 2026-10-13 (feat/biome-logic)
- [x] **Async biome painting** (M) — shipped 2026-10-13 (feat/async-biome)
- [x] **Biome paint performance** (M) — shipped 2026-10-14 (feat/biome-perf, feat/png-fast)
- [x] **Biome quality parity** (M) — shipped 2026-10-14 (feat/biome-parity)
- [x] **Exotic world-gen environments** (L) — shipped 2026-10-14 (feat/exotic-worlds)
- [x] **Flora & rocks generator** — shipped 2026-12-08 (`asset2bls/`, Flora
  tab, density + preview estimate; per-biome tuning tracked below).
- [x] **Cross-platform Linux/Windows builds** — shipped 2026-12-08: native
  Windows slice (#18) + one-toolchain cross-compile (`scripts/cross-windows.sh`,
  static single exe), byte-identical parity under wine, Windows smoke and
  in-game load verified.
- [x] **Headless CLI API coverage** (M) — shipped 2026-10-13 (feat/cli)
- [ ] **Colorset generation** (M, spec: `heightmap2bls/COLORSET_GEN.md`):
  derive a Blockland-compatible colorset with 55 fixed optimal colours
  (nature + general builds) plus 9 free slots filled by sampling the
  biome for its 9 most useful colours, behind a button in the editor.
  Acceptance: 64-entry file loads in-game and the save maps cleanly
  against it.

### Hotfixes (regressions — fix before polish)
- [ ] **Step-variable regression from flora merge** (S): the Step
  setting no longer takes effect after the flora-merge pipeline
  refactor — verify `clamp_step`/`finalize_heights` still receive the
  GUI/CLI step on every preset and restore it. Acceptance: Step 1 vs
  Step 3 gens differ exactly by plate-quantization on all presets.
  Findings 2026-12-07: not reproduced headlessly. Save output is
  byte-identical to the pre-flora commit (3241098) across 48 cells
  (default/mini/minitall × ground on/off × 64/128 × Step 1/2/3/5), and
  `preview_compute` heights honour Step with brick estimates matching the
  CLI. ModTer Layered ignores Step by design (cell-fixed). Still needed
  from the user: the preset, map, and Step value that showed it, and
  whether the symptom is in the 3D preview, the saved file, or the slider.
- [ ] **Per-biome flora placement tuning** (M): flora rules are global
  today, so nonsense placements slip through (e.g. trees on waterbed
  sand) — gate each asset class per biome by habitat (no trees on
  submerged/shore sand, no cacti in snow, etc.). Acceptance: a sweep
  over all biomes shows zero trees on waterbed sand with land forests
  intact.

### Product polish — end-user release (agreed 2026-10-14; docs first, then input QOL, then safety/feedback)
- [x] **End-user usage guide** — shipped 2026-12-08: `README.md` (download,
  run, first steps, features, files/settings) with `docs/screenshot.png`; the
  human contributor workflow lives in `CONTRIBUTING.md`.
- [x] **Per-user state + release pipeline** — shipped 2026-12-08: presets and
  output in user folders (`HM2BLS_PRESETS_DIR` override, legacy migration),
  `scripts/release.sh` (RC/final, add-ons in artifacts and as standalone assets).
- [x] **CLI reference** — shipped 2026-12-08 (`docs/cli.md` covers every
  subcommand/flag incl. `--times`, `--settings`, flora; matches `--help`).
- [ ] **In-app help panel** (S): own Help button opening a modal
  panel/tab (Quick start, Tabs, Shortcuts, Selection-float workflow,
  Troubleshooting), no extra floating labels. Acceptance: all
  shortcuts + workflows discoverable without reading source.
- [ ] **Tab through map-settings numerics** (S): `Tab`/`Shift+Tab`
  cycles Width→Length→MaxH→Step→BL_ID with type-immediately focus.
  Acceptance: type width, hit Tab, type length, no mouse.
- [ ] **Focus ring for Tab nav** (S): visible outline on the focused
  numeric box. Acceptance: keyboard position always obvious in-app.
- [ ] **Dropdown keyboard nav** (S): arrows + Enter/Esc drive Theme /
  preset / biome pickers. Acceptance: full selection without a mouse.
- [x] **File-dialog auto-detect** — shipped 2026-12-08 (#18): zenity/qarma/
  kdialog per `XDG_CURRENT_DESKTOP`, Win32 dialogs, typed-path fallback.
- [ ] **Contextual button colours** (S): buttons change colour where it
  matters — Generate green when ready / grey when preflight fails,
  Cancel + destructive actions red while armed, active tool
  highlighted. Acceptance: state readable by colour alone in-app.
- [ ] **Destructive-action confirms** (S): Clear/Reset/Delete preset
  need a two-press arm. Acceptance: no one-press data loss in-app.
- [ ] **Output-overwrite guard** (S): Generate warns when `map.bls`
  exists and is newer than inputs. Acceptance: clobbering needs a
  second press.
- [ ] **Generate progress + cancel** (S): Generate gains the same
  Cancel + busy status treatment biome/voxel jobs have. Acceptance:
  long gens abort cleanly mid-run.
- [ ] **Status history** (S): last ~5 status lines kept in the Help
  panel. Acceptance: an error survives the next action.
- [ ] **First-run defaults check** (S): missing Blockland roots explain
  where to point, not just red text. Acceptance: fresh install
  recovers without source knowledge.

## Explicitly dropped (do not re-propose)

- **Batch export profiles**: superseded by JSON presets (named,
  dropdown, session restore) — a queue runner would duplicate them.
- **Autosuggest/increment map names**: hotloading in-game requires
  overwriting an existing save — game limitation, user's call.
- **Roads mode**: parked, separate system.
- **Water plane**: trivial to add in-game, not the tool's job.
