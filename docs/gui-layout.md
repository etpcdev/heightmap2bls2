# GUI layout (raylib, as built)

Moved out of AGENTS.md §12 on 2026-12-07. Read when working on panel
layout; the rules for changing the GUI live in AGENTS.md.

Single resizable window (opens 1200×936, clamped to fit the monitor;
min 640×480, 960 wide with the paint editor docked — docking grows the
current width by the editor column instead of resetting it):

- **Left panel — inputs:** file rows for [heightmap, colourmap, colours, output] each =
  text field + `...` button (NATIVE dialog) + Root shortcut where applicable.
  Missing files/roots get a named first-run hint under the rows.
  Colour source File / Auto-biome / Auto-material (auto modes need no
  colourmap), colour FX checkboxes (perceptual, dither, hillshade, slope tint),
  LOD + Budget rows, Brick preset radios (Default / Mini / MiniTall / ModTer
  Layered / ModTer Full), ModTer cell/wedge/print controls (Full shows
  Granularity + Smooth rows), BL_ID, Width/Length/Max-height sliders with Auto
  + int-box override, Step, checkboxes: ground / gapfill / optimize / owner.
  **Generate** is async: green when ready, grey when preflight fails, red
  Cancel while running; the same button re-arms for an overwrite confirmation.
  Brick-count estimate + size, stage timings, status line.
  Preset strip above the previews: dropdown (modal, Default + saved), name box,
  Save/Del/Reset (Del and Reset need a second press; Reset keeps loaded images).
- **Right — previews:** heightmap + colourmap slots on top (click to change,
  per-slot Reset restores the shipped default and needs a second press), live
  3D voxel pane below (orbit/wheel/pan, Shade/Raw/Pal toggles, estimate +
  breakdown + terrain-stats header lines, palette overlay, cancellable worker
  rebuilds).
- **Paint editor column (docks right):** Height/Colour/Make/Flora tabs.
  Height and Colour share Size/Str rows and the selection tools
  (Rect/Ellipse/Lasso, copy/cut/paste, float move, feather,
  Replace/Add/Sub/Intersect); Height tools are Raise/Lower/Smudge/Noise/Flat
  (brushes to 3000px, wheel sizes, stroke undo, PNG export); Colour has the
  28 biome palettes with Scatter/Solid + auto-biome, the Gen colorset row and
  its preview/editor modal, Solve-from-map and the theme Ramp editor, the Zoom
  row and the Hmap overlay slider; Make is the procedural generator with
  continental masks and flow-erosion Age; Flora scatters trees and rocks with a
  density slider. Height also has Mirror, image brush, brush stamps and the
  Curve editor; a .bls save can be picked as a colourset.
  Both Colour canvases zoom (`-` / `+` / Fit / %), shift+wheel at the cursor
  and middle-drag pan; the Hmap slider is view only.
- **Numeric fields:** click places a caret at the clicked digit; arrows,
  Home/End, Delete, Enter/Esc and Up/Down (step) edit it. Tab/Shift+Tab walk
  the fields, the focused field has an amber ring.
- **Update prompt:** first boot asks once whether to check GitHub releases
  (Help → Update changes the choice; optional notice banner).
- **Shortcuts:** Ctrl+G generate, Ctrl+O heightmap picker, Ctrl+Z/Y paint
  undo/redo, F1 Help, Ctrl+X/C/V/D/A + Enter selections. Esc closes the
  topmost thing: Help, focused box, dropdown, else the editor (never quits).
