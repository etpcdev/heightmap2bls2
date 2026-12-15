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
- [x] **ModTer Full in-game seal pass** — shipped 2026-12-14: edge-reach
  sealing (no slots/red undersides), exact toe landing (no over-steep
  pieces), partial-rung filler ladders (no overlaps), CornerA diagonals +
  CornerB pits only + 4x corners, 8x/16x Steep ramps where exact; the
  `modtercheck` 25-field seam/too-steep/orientation proof.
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
- [x] **Sampled flora estimate overlap** — shipped 2026-12-14: whole-map exact to 512, non-overlapping windows + anchor counting; (S, pre-existing): for maps under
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
- [x] **Update check** — shipped 2026-12-14 (opt-in, core TLS, Windows gate; AGENTS §2 exception): (S): once per launch, when enabled, ask the GitHub
  releases API for the latest tag and show version + download link when it is
  newer; short timeout, silent on failure, off by default. Acceptance: a newer
  release is reported in-app, and no request is made when disabled. (Needs
  AGENTS §2's "no network access" rule amended for this opt-in check — user
  call.)

## P3 — creative wave (agreed 2026-12-14)

Bigger, higher-variance features. Anything marked *optional* ships behind a
default-off toggle and must leave the current output byte-identical when off.

### Batch A — generation unlocks
- [x] **Heightmap-only mode** — shipped 2026-12-14: File / Auto-biome / Auto-material Generate, no colourmap needed: (M): Generate accepts a heightmap with no
  colourmap, painting colours from the active theme via `biome_paint`; GUI
  gets a "Colour from heightmap" button. Acceptance: `gen --hm H --theme
  Jungle` produces a clean save with no colormap; with one, bytes unchanged.
- [x] **Brick-budget autopilot** — shipped 2026-12-14: target count lowers effective resolution; 120k budget hits within ~1%: (M): optimize merges within a configurable
  plate tolerance and ≤1 slot of colour drift, and a target-brick budget
  picks resolution + large-brick coverage. Acceptance: a 512² map hits a
  120k target with no height error beyond Step and no visible seams.
- [x] **Adaptive multi-size LOD** — shipped 2026-12-14: classic presets merge large bricks per region; 32-43% fewer bricks vs optimize: (M): classic presets (not just ModTer Full)
  use the largest available brick on flats and the small brick on detail,
  chosen per region. Acceptance: ≥30% fewer bricks than optimize on a test
  map at equal step error.
- **Removed after user feedback (2026-12-14):** Playability / stair-route pass
  (tried in wave3; removed because the carved stair routes did not look good).
- [x] **Dither + perceptual colour** — shipped 2026-12-14: CIELAB nearest + 64x64 blue-noise dither, both default off: (S): optional ordered/blue-noise dither
  between the two nearest slots and CIELAB distance in the mapping.
  Acceptance: same grid/seed byte-identical; a gradient swatch shows more
  perceived steps; off = current bytes.
- [x] **Auto-material colourmap** — shipped 2026-12-14: theme-free rock/scree/sand/snow/grass rules over any colorset (materialcheck); (M): heightmap-only saves colour by slope,
  altitude and shore rules (rock on steeps, sand at water, snow on flat
  highland). Acceptance: a heightmap with no colourmap generates a coherent
  material map, deterministic across reruns.
- [x] **Hydraulic erosion** — shipped 2026-12-14: opt-in flow/river age solver beside legacy droplets: (M): seeded droplet/flow erosion beside the
  existing thermal talus, with an erode/age slider. Acceptance: same seed
  byte-identical; eroded output has measurably more valley incision.
- [x] **River networks** — shipped 2026-12-15: priority-flood channels carved as inset water-only channels, reeds, every river reaches a sink (hydrocheck): (L): flow accumulation carves channels, colours beds
  and banks, and seeds reeds along them. Acceptance: every river reaches a
  lake/sea without an uphill segment.
- [x] **Lake flooding** — shipped 2026-12-14: opt-in basin flatten to water plane, dry land unchanged: (M, optional): flatten below a chosen sea level and
  fill with water-coloured bricks. Acceptance: flooded basins are flat at the
  plane, dry land is unchanged, off = byte-identical.
- [x] **Height curve editor** — shipped 2026-12-14: monotone PCHIP curve, live preview, one undo step, preset round-trip: (S): monotone levels/curve remap on heights
  beyond the current resize/clamp. Acceptance: curve is undoable and
  round-trips through presets.
- [x] **Biome transition blending** — shipped 2026-12-14: altitude-band two-theme smoothstep blend, no seam; off byte-identical: (M): adjacent themes fade over a band
  instead of joining at a hard seam. Acceptance: a two-theme map shows a
  graded band and no single-pixel seam.
- [x] **Continental masks** — shipped 2026-12-15: 15-mask menu — smooth coasts, organic clustered Archipelago/Scattered Isles, plus forced-feature Mountain Range, Volcano, Canyon, Mesas; default off: (M): island/archipelago/peninsula/continent
  presets for the Make tab. Acceptance: each changes the land/water ratio
  measurably at the same seed.
- [x] **Water level, 3D plane, underwater flora rules** — shipped 2026-12-14:
  explicit water level (Auto/Make Sea), 3D Water toggle plane, trees denied
  at/below water, coral underwater-only (`watercheck` 41).
- [x] **Brush stamps** — shipped 2026-12-14: crater/ridge/cliff/plateau/archipelago, deterministic and undoable: (M): crater, ridge, cliff, plateau and archipelago
  stamps painted like brushes. Acceptance: each stamp is undoable and lands
  where the brush ring shows.
- [x] **Mirror/symmetry painting** — shipped 2026-12-14: vertical/horizontal/both on height and colour: (S): mirror strokes across the chosen axis
  on both grids. Acceptance: mirrored cells are identical within one pixel.
- [x] **Caves, arches, overhangs** — shipped 2026-12-15: ModTer Full thin-shell caves, heightmap-aware Auto caves (4-stud minimum cell) and a one-brush 3D cave editor with elastic smooth-follow point dragging + cavecheck; (L): ModTer Full only — 3D carve brush,
  tunnel ceilings and arch rings. Acceptance: a walkable tunnel with a solid
  ceiling and no floating/unreachable bricks; non-Full presets unchanged.
- [ ] **Road/bridge carving** (L, optional): A* over a height/flatness cost
  field, flattened road surface, bridge spans with supports over water.
  Acceptance: roads connect two chosen points with no step over the climb
  limit; off = byte-identical.
- [ ] **Settlement decorator** (L, optional): houses on flat sites, fences,
  wells and ruins placed after terrain, built with `asset2bls` like flora.
  Acceptance: N houses sit flush with zero terrain intersection; off =
  byte-identical.

### Batch B — output & safety
- [ ] **Multi-save megamap** (L): split a world above the brick limit into N
  saves plus a manifest. Acceptance: each tile loads independently and seams
  line up brick-for-brick.
- [x] **Add-on dependency check** — shipped 2026-12-14: preset pack mapping, root/Add-Ons detection, preflight/Help warning + addoncheck selftest: (S): read the Blockland `Add-Ons/` folder
  and warn when the chosen preset's pack is missing. Acceptance: Mini without
  its pack warns before Generate; nothing changes when the pack is present.
- **Removed after user feedback (2026-12-14):** Print-text signs (tried in
  wave3; removed per user request).
- [x] **Non-collidable decor layer** — shipped 2026-12-14: flora/sign decor collision 0 toggle; terrain solid: (S): flora/decor bricks emit collision 0
  so players walk through them. Acceptance: terrain and movement unchanged;
  decor no longer blocks.
- [x] **Generation report card** — shipped 2026-12-14: optional JSON/HTML report with exact counts/timings/size; GUI toggles live under Help -> Debug: (S): optional JSON/HTML report of bricks by
  colour, height histogram, biome coverage, timings and file size.
  Acceptance: report counts match the generated save exactly.
- [x] **Fuzz/property harness** — shipped 2026-12-14: hm2bls-cli fuzz, 14.5k+ cases; found four hardening bugs: (S): random settings/grids must produce a
  valid save or a clean error, never a crash or malformed line. Acceptance:
  a few thousand cases with 0 malformed outputs and 0 crashes.

### Batch C — editor & preview
- [x] **Stamp library** — shipped 2026-12-14: named selection stamps (heights+colour+h16), lossless round-trip/cross-map reuse (stampcheck 59): (M): save a selection (heights + colour + h16) as a
  named stamp and paste it into any map with an anchor. Acceptance: a stamp
  round-trips losslessly and is reused across two maps.
- [x] **Undo timeline** — shipped 2026-12-14: History tab, labelled entries, exact jumps undoable (gui tests 13/13): (M): labelled history entries ("Raise 300px",
  "Auto-biome Jungle") with jump-to-state. Acceptance: jumping restores the
  exact grids and is itself undoable.
- [x] **Image brush** — shipped 2026-12-14: PNG height/colour stamp with footprint preview: (S): paint with a loaded PNG as a height/colour stamp.
  Acceptance: output is deterministic for the same image and position.
- [ ] **Walk-through preview** (M): eye-height camera in the 3D pane with a
  colour-coded climb indicator. Acceptance: the indicator matches the
  terrain climb verdict at sampled cells.
- [x] **Precise crop preview** — shipped 2026-12-14: exact region pipeline/crop in 3D pane + crop CLI: (M): run gapfill/optimize/autotile on a capped
  region so the preview equals the save there. Acceptance: the preview crop
  matches the generated crop brick-for-brick.
- [ ] **Before/after split** (S): aligned side-by-side crop of two states
  (pre/post brush or generation). Acceptance: both panes stay aligned while
  orbiting.
- [x] **Auto thumbnail** — shipped 2026-12-14: optional deterministic PNG next to the save: (S): write a PNG preview next to the generated
  `.bls`. Acceptance: thumbnail exists after every successful Generate and is
  optional in Settings.
- [x] **Colour-ramp editor** — shipped 2026-12-14: session per-theme ramp overrides with preview on map: (S): edit the auto-biome ramp and preview it
  live. Acceptance: ramp edits update the colour canvas without regenerating.

### Batch D — colour
- [x] **Per-map colourset solver** — shipped 2026-12-14: deterministic 64-colour k-means, ~10k× lower error than shipped default: (M): choose the 64 entries that minimise
  LAB error for *this* map, still honouring the fixed/sampled slot split.
  Acceptance: measured mapping error is lower than the default colourset on a
  test map and the file loads in-game.
- [x] **Palette from a save** — shipped 2026-12-14: bounded .bls palette extraction, accepted as a colourset: (S): read a `.bls` just far enough to extract
  its 64-colour palette. Acceptance: the extracted file loads as a colourset
  and maps a test image identically to the source save.

### Batch E — distribution
- [ ] **Browser demo + share codes** (L): compile the raylib-free `utils`
  pipeline to wasm with a small JS front-end (drop a PNG, get a `.bls`), plus
  a URL-safe recipe code (theme/seed/size/options). Acceptance: the demo
  generates a map with no install and the same code reproduces it
  byte-identically.

## P4 — UI rework (agreed 2026-12-14)

- [ ] **Full hierarchical UI rework** (L): flatten the current dense panel/editor
  stack into a clear hierarchy — top-level modes/tabs, grouped sections with
  collapsible advanced options, consistent toolbars and icon+tooltip controls,
  one shared tooltip system, scalable layout for small and large windows.
  Acceptance: every existing feature is reachable in at most two navigation
  levels, no control is hidden or orphaned, keyboard flow (Tab/Esc/F1) works
  across the new structure, and no visual regression in the 3D preview or
  editor canvases.

## Re-opened (2026-12-14)

- **Roads mode** and **water plane** are no longer dropped: both return as
  optional, default-off toggles in P3 (road/bridge carving, lake flooding).

## Explicitly dropped (do not re-propose)

- **Baked hillshade + slope tint**: tried in wave 2; removed 2026-12-14 after in-game feedback (did not look good).
- **Playability/stair-route pass**: tried in wave 3; removed 2026-12-14 after user feedback.
- **Print-text signs**: tried in wave 3; removed 2026-12-14 per user request.
- **Painting river sand/soil banks**: wave 3 rivers painted wide bank rings; removed 2026-12-15 so only the inset water channel is coloured.
- **Batch export profiles**: superseded by JSON presets (named,
  dropdown, session restore) — a queue runner would duplicate them.
- **Autosuggest/increment map names**: hotloading in-game requires
  overwriting an existing save — game limitation, user's call.
