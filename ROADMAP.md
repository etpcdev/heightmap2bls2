# Roadmap — heightmap2bls

Prioritized feature checklist, agreed with the user 2026-10-12. Dropped
ideas are recorded at the bottom so they aren't re-proposed.

Conventions: `- [ ]` = not started. Each item states acceptance in one
line. Estimates are rough (S < 1 day, M = 1–3 days, L = big swing).

## P0 — top of the list

- [x] **Paintable heightmap editor** (L): click-drag on the 2D heightmap
  preview raises/lowers terrain with a soft brush (size + strength
  controls); edits feed Generate directly. Turns the tool from converter
  into terrain authoring. Acceptance: paint strokes visibly reshape the
  3D voxel preview and the generated save. Shipped 2026-10-12 on
  feat/paint-editor: docked editor column (Raise/Lower/Smudge/Noise),
  ring cursor, slider+override rows, wheel size / ctrl+wheel strength,
  Ctrl+Z/Y, stroke undo (30, scaled by image), PNG export, dirty-rect
  uploads, movement-only stamping, black 1024 canvas + white 1024
  defaults, face-shaded 3D preview with Shade toggle.
- [x] **Biome brush** (M, with the editor): paint colours directly onto
  the colormap in the preview (same brush engine, colour pickup).
  Acceptance: painted colours survive to the save's colour indices.
  Shipped 2026-10-12 on feat/biome-brush: Height/Colour tabs in the
  docked editor, 28 real-RGB palettes (16 natural + 12 exotic) in a
  2-column grid, Scatter (density) / Solid (base coat) modes sharing
  Size/Str + wheel bindings, movement-only stamping, per-layer undo
  (Ctrl+Z targets the active tab), colour Export PNG, cm_override seam
  through Generate + preview worker (painted colours show mapped in
  3D). User approved all 28 palettes in-app.

## P1 — next

- [x] **Settings persistence** (S): paths/sliders/preset saved beside the
  binary, restored on launch. Acceptance: restart keeps yesterday's setup.
  Shipped 2026-10-12 on feat/presets (extended per user): named JSON
  presets in hm2bls/presets/ (Save/Del + name box), dropdown menu with
  Default + saved entries (modal, Esc closes first), Reset to factory
  defaults, last.json autosave on Generate + exit with silent restore
  ("restored last session"). Presets dir gitignored (user-local).
- [x] **Brick-limit indicator** (S): estimate readout gains thresholds —
  over 350k bricks orange ("may cause instability on non-dedicated
  servers"), over 1M red ("exceeds the game's brick limit"). Never blocks
  generation; user's choice. Acceptance: colours + texts trigger at exact
  counts in-app. Shipped 2026-10-12 on feat/brick-limit: exclusive
  boundaries (350001 warns, 1000001 red), exact save size stays normal
  text beside it. User verified in-app.
- [x] **Estimate breakdown** (S): split the `~N` estimate into top bricks
  vs. gapfill filler vs. backing cubes. Acceptance: three numbers sum to
  the total on every preset. Shipped 2026-10-12 on
  feat/estimate-breakdown: third 3D-header line (dimmer text), parts sum
  by construction (20/20 headless configs); backing exact on classic
  (0, no open pieces) via shared wedge census on Layered (pipeline
  refactored to call it, 20-config A/B byte-identical), absorbed into
  fill on Full. Layered totals now include backing (prior undercount
  fixed). User verified in-app.
- [x] **Auto-biome by altitude/slope** (M): gradient rules (e.g.
  sand→grass→rock→snow) generate a colormap from heights as an
  alternative to the colormap image. Acceptance: one click produces a
  plausible tinted preview without any colormap file. Shipped
  2026-10-12 on feat/biome-brush: themed around the selected biome
  (base + per-biome hi/steep/lo companions, 28x3 table), fixed-seed
  deterministic scatter, one-Ctrl+Z revert, creates the colour grid
  when none exists, status echoes the theme. User approved in-app.
  Upgraded 2026-10-13 on feat/autobiome-zones: zoned painter
  (altitude/slope bands + wandering borders + pick clumps, per-pixel
  scatter gone) painting a separate biome layer (File colormap never
  touched, File|Biome source switch feeds Generate + preview + slot,
  single-level undo, Save-As export); Make-tab generation paints the
  same layer. User eye-tested ("major improvement").

## P2 — later (batched: one branch per group, in order)

### Batch 1 — terrain stats (one grid pass, one panel block)
- [x] **Height histogram + min/max/mean** (S): tiny sparkline in the
  panel. Acceptance: flat-pancake and spike maps are obvious pre-generate.
  Shipped 2026-10-12 on feat/terrain-stats: 16-bin sparkline + 4th
  3D-header line from the preview grid (plates), flat reads as one bar.
  User verified in-app.
- [x] **Slope/grade map** (M): % of cells over steepness threshold,
  predicts ramps vs. cliffs + filler volume. Acceptance: numbers track
  actual gapfill bricks within ~10%. Shipped 2026-10-12 on
  feat/terrain-stats: steep% uses the gapfill trigger (drop > brick_h,
  diagonals for modTer) so it equals the gapfilled-column share;
  proven exact headlessly (92 steep cells = 92 filler bricks on a
  single-step cliff). User verified in-app.

### Batch 2 — colour insight (one colorset load, shared palette thinking)
- [x] **Colour coverage** (S): used/total colorset slots + dominant
  colours. Acceptance: "everything mapped to 3 greys" is visible early.
  Shipped 2026-10-12 on feat/colour-insight: distinct-slot count +
  top-3 dominants from the worker's real mapping; overlay title shows
  used/total, dominants get white borders. User approved in-app.
- [x] **Colorset preview** (S): render the colorset palette on screen
  (swatch strip), so exotic biome paints can be judged against what the
  save will actually map to. Acceptance: all loaded colorset slots
  visible in-app, updating on colorset change. Shipped 2026-10-12 on
  feat/colour-insight: DIV groups as columns bottom-left of the 3D
  viewport (Pal toggle, on by default), grouped parser mirrors the flat
  loader exactly. User approved in-app.
- [x] **Raw vs mapped 3D toggle** (S): switch the 3D voxel preview
  between raw colormap colours (what it looks like) and colorset-mapped
  colours (what it will look like in-game). Acceptance: one toggle
  flips the preview between both colourings without a rebuild. Shipped
  2026-10-12 on feat/colour-insight: raw twin mesh prebuilt in the
  worker (own buffers, instant swap, mapped fallback). User approved
  in-app.

### Batch 3 — generate UX (all small, all around Generate/status)
- [x] **Generation time breakdown** (S): load/map/emit/write timings in
  the status area. Acceptance: stages timed on every Generate. Shipped
  2026-10-12 on feat/generate-ux: Gen_Times sink in the pipeline,
  compact timer line with measured verbose/compact fallback, breakdown
  on successful runs only. User approved in-app.
- [x] **Keyboard shortcuts** (S): Ctrl+G generate, Ctrl+O heightmap
  picker at minimum. Acceptance: both work, listed in-app. Shipped
  2026-10-12 on feat/generate-ux: global keys + labels on the Generate
  button and Heightmap row. User approved in-app.
- [x] **Preflight validate-then-generate** (S): one status line (missing
  files, 0-size, >1M bricks) before the expensive run. Acceptance: bad
  setups fail fast with a reason, not mid-pipeline. Shipped 2026-10-12
  on feat/generate-ux: path/existence/loaded/empty/pixel/fresh-estimate
  guards, pipeline guards unchanged underneath. User approved in-app.

### Solo items (own branches: worker surgery / perf)
- [x] **Cancel preview rebuild** (S): generation counter lets stale
  worker jobs abort early during slider flurries. Acceptance: rapid
  drags never stack more than one live worker. Shipped 2026-10-12 on
  feat/preview-cancel: atomic cancel flag on Voxel_Job (main stores on
  key change, worker polls at phase boundaries), abort points inside
  preview_compute + before mesh/twin builds, cancelled jobs discarded
  silently (no stale commit, buffers freed), abort-before-join on exit.
  User approved in-app.
- [x] **Optimize smudge** (S): smudge lags on large brushes (fans ramp
  up); shrink the kernel/separable pass or dirty-region budget.
  Acceptance: large-brush smudge stays interactive on a 1024 canvas.
  Shipped 2026-10-12 on feat/smudge-opt: separable two-pass box blur
  (sliding horizontal + vertical combine, analytic counts), byte-identical
  output, ~10x faster (r=500: 587ms→64ms/dab). Dual-kawase tried on the
  branch (toggle default-on, v2 presets) and dropped per user: 4x slower
  than the box for no feel win. User approved the box in-app.
- [x] **Large brushes** (S): brush size caps at 200, inadequate for huge
  images (4033+). Raise the cap to ~3000+ or scale it to the image.
  Acceptance: a 1000px brush paints a 4033 canvas in broad strokes.
  Shipped 2026-10-12 on feat/large-brushes: PAINT_SIZE_MAX 200→3000
  (shared Height/Colour paths), scaled wheel step (2→400, ~26 notches
  12→1000), single 1000px dab ~0.09s headless. User approved in-app.
- [x] **Recent files / last dirs** (S): per-row dialog start dirs
  remembered (and/or a small recents list). Acceptance: second pick
  starts where the last one ended. Closed 2026-10-12 without code:
  browse_file already seeds every dialog from the row's current path,
  so start-dirs hold by construction; the optional recents list was
  never missed — re-propose only if it is.

### Queued next (own branches)
- [x] **Preset/image separation** (S): switching presets (or Reset) must
  not touch the loaded heightmap/colormap; per-preview reset buttons
  (bottom-right of each 2D preview) restore the shipped defaults
  instead. Acceptance: preset hop keeps current images, each image
  resets alone. Shipped 2026-10-12 on feat/preset-images: apply_settings
  + Reset wrapper preserve hm/cm (proven headlessly), slot buttons via
  the reload path with swallowed presses. Same branch: system-monospace
  UI font (fc-match/%WINDIR% lookup, fallbacks, default-raylib last
  resort; all 14 text sites). User approved in-app.
- [x] **Flat layer brush** (S): paint a constant height — select Z and
  the brush draws greyscale brightness Z/255 (e.g. Z = 25 draws
  brightness 25). Acceptance: strokes lay a perfectly flat plateau at
  the chosen level. Shipped 2026-10-12 on feat/flat-brush: fifth Height
  tool (hard-edged disc, no falloff, strength ignored, 0..255 clamped,
  shared stroke undo/seam), Altitude slider row (type-in box, Alt+wheel
  adjust). Proven headlessly (edge-exact, overlap-flat, undo/redo);
  user approved in-app.
- [x] **Nature brushes + brush shapes** (M): textured brushes and
  non-round footprints (soft blobs, ridges, scattered clusters) for
  natural-looking formations instead of smooth discs. Acceptance: a few
  strokes read as terrain, not airbrush circles. Shipped 2026-10-12 on
  feat/nature-brushes: Disc/Blob/Ridge/Clust shape row (Raise/Lower/
  Noise; Smudge/Flat stay round), per-stroke dice (ridge angle, blob
  lobes, cluster seed), all bounded by the disc. Proven headlessly
  (bounded, distinct, deterministic); user approved in-app.
- [x] **Procedural map menu** (L): biome-specific Perlin noise with
  erosion passes as its own menu, generating heightmap + colormap from
  scratch (seeded, deterministic). Acceptance: one click yields a
  plausible natural map without any input files. Shipped 2026-10-12 on
  feat/proc-menu: Make tab (Theme dropdown, Seed+Dice, Size, Scale/
  Octaves/Erosion/Sea sliders, Generate, one-press Undo); recipe table
  for all 28 biomes (ridged/warp/terrace/dunes/cone/islands/channels);
  droplet hydraulic erosion + talus finish (0→60 changes ~97% of px);
  seeded deterministic colours. Proven headlessly (byte-identical,
  archetype/range/sea/erosion asserts); user approved in-app.
- [ ] **Image editing tools** (L): lasso/box/circle selection with
  copy/paste/cut (float, move, stamp down) on both paint layers —
  Height grid plus both colour sources (File colormap and generated
  Biome layer), with Replace/Add/Subtract/Intersect modes and
  feather control (lossless guarantee applies to the feather=0 path).
  Acceptance: a region can be selected, moved and stamped losslessly
  on the Height grid, the File colormap, and the Biome layer.
- [ ] **Biome canvas helpers** (M, low priority): translucent heightmap
  overlay on the Biome-layer canvas with a transparency slider (view-only,
  never touches either grid; 0% = pure biome colours, 100% = heightmap),
  plus canvas zoom for detail painting on large layers (strokes land on
  the right pixels, overlay + brush ring track the zoom). Acceptance:
  hand-painting biomes against landforms by eye is practical at 4033px.
- [x] **Biome terrain logic** (L, spec: `heightmap2bls/BIOME_LOGIC.md`):
  curvature (ridge/valley), aspect, flatness, moisture flow, snowline
  with slope shedding, shorelines, five elevation bands, per-biome
  ridge/valley/flat/shore/snow companions. Shipped on
  feat/biome-logic (6 slices: Horn tiers/aspect, curvature character
  with map-relative norms, snowline+shed, shoreline ring, companions
  + flat/highland, moisture-lite). Proven headlessly per slice;
  user eye-tested Jungle/Canyon/Snowfield on the 4033 map
  ("all looking great").
- [x] **Async biome painting** (M): Auto-biome + Make-tab colour pass
  run on a worker thread (voxel-worker pattern: cancel flag, main-side
  texture commit, "painting…" status), never blocking the GUI.
  Shipped 2026-10-13 on feat/async-biome: buttons toggle to Cancel,
  Undo/Clear/Export/shortcut/preflight refuse while busy, stale
  commits discard, exit joins cleanly. Proven headlessly
  (byte-identical commit, cancel + stale discard); user eye-tested.
- [x] **Biome paint performance** (M): 4033 auto-biome took ~14.5s
  paint / ~18.5s wall (measured 2026-10-13, Jungle `paint`). Shipped
  2026-10-14 on feat/biome-perf, all byte-identical: `Paint_Times`
  breakdown + `paint --times`, precomputed pick thresholds, snowline
  early-out, fused stencil + clamp-free interior, row-chunk threading
  over the runtime core count. 4033 wall 16.3 → 6.6s (~60% off; now
  PNG/moisture-bound). Proven headlessly (`cmp` clean incl. race
  re-run); user eye-tested the trio twice in-app (LGTM). Follow-ups
  on feat/png-fast: forced-None PNG filter (png 3.1 → 1.8s, file
  45 → 35MB, pixels identical) + moisture PMAX 24 → 12 (user
  eye-tested, kept) — wall now ~4.4s (~73% off baseline).
- [x] **Biome quality parity** (M): bring all 28 biomes up to the
  Jungle/Canyon/Snowfield standard — hand-tuned role companions
  (ridge/valley/flat/shore/snow) + recipe review (arch, warp, amp,
  terraces) per biome, engine untouched. Each biome keeps its own
  identity (NOT homogenized toward the trio look) — parity means
  craft, not sameness. Shipped 2026-10-14 on feat/biome-parity:
  11 naturals + Mars/Ash/Lava rework + Fungal/Blood/Graveyard fixes,
  6 exotics verified as-is, recipes no-change. User eye-tested every
  touched biome in-app (final sweep LGTM).
- [x] **Exotic world-gen environments** (L): planets, gas giants,
  fantasy-style worlds — new biome entries each with a unique
  generation recipe (not just a repaint: e.g. banded gas-giant flow,
  floating-island fantasy, cratered moon). Acceptance: each new
  environment reads as its own world type in the 3D preview.
  Shipped 2026-10-14 on feat/exotic-worlds: 10 worlds (gas giant
  bands, cratered moon, coral atoll, mushroom, shattered, glass
  desert, storm, ember, crevasse, pillar forest — sky islands cut:
  true floating needs overhangs the column pipeline can't express;
  pillar forest swapped in as a top-surface-native replacement).
  User eye-tested all 10 in-app (LGTM).
- [ ] **Flora & rocks generator** (L): trees, rocks, foliage and
  similar structures built from default bricks only (new post-process
  step over already-generated maps, seeded + deterministic); default
  tree bricks as their own separate toggle, plus an on/off option in
  the biome world generator. Acceptance: a generated map gains trees
  and rocks placeable with the base game, toggleable per run. Note
  2026-10-13: first attempt (feat/flora, colonization trees) dropped
  per user verdict — looked spindly/buried; branch deleted. User is
  prototyping flora in a separate project first, then handing off the
  design details; revisit on handoff.
- [ ] **Cross-platform Linux/Windows builds** (M, low priority / later):
  full Windows compatibility (paths, fonts, native dialogs), with
  Windows binaries cross-compiled from Linux. Acceptance: same inputs
  give byte-identical `.bls` on both platforms, GUI smoke clean on
  Windows.
- [x] **Headless CLI API coverage** (M): every option drivable without
  the GUI (flags matching all Generate/pipeline settings), so non-visual
  tests can run through the CLI instead of temp harnesses. Shipped on
  feat/cli: `hm2bls/cli` package (`gen` file-to-bls with all pipeline
  flags, `make` procgen+paint+generate mirroring the Make tab,
  `paint` heightmap-to-PNG, `biomes` lister; factory defaults match the
  GUI, `--times` stage breakdown). Acceptance: CLI output byte-identical
  to direct `hm.generate` (proven headlessly), `make`/`paint`
  deterministic, usage errors exit 2, structure/CRLF checks pass.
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
- [ ] **End-user usage guide** (M): `README.md` walkthrough (install,
  pick files, Generate, paint, presets) with screenshots. Acceptance:
  a fresh user generates a save following only the doc.
- [ ] **CLI reference** (S): flags/examples/exit codes for
  `gen`/`make`/`paint`/`biomes` plus `--times` and `--settings`.
  Acceptance: every flag documented, matches `--help` output.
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
- [ ] **File-dialog auto-detect** (M): probe the session
  (`XDG_CURRENT_DESKTOP`, portal, `zenity`/`qarma`/`kdialog`, Win32
  `GetOpenFileName`) and use the system default with a graceful
  fallback chain, never telling the user to install anything.
  Acceptance: GNOME→GTK picker, KDE→KDE picker, Windows→native,
  no missing-tool error. Rewrites `gui/dialog.odin` + `AGENTS.md` §2.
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
