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
  colourmap), colour FX checkboxes (CIELAB perceptual, blue-noise dither;
  baked hillshade/slope tint were removed in Wave 3), LOD + Budget rows,
  Brick preset radios (Default / Mini / MiniTall / ModTer Layered / ModTer
  Full), ModTer cell/wedge/print controls (Full shows Granularity + Smooth),
  BL_ID, Width/Length/Max-height sliders with Auto + int-box override, Step,
  **Water level** row (Auto checkbox + 0..100 % slider/number; drives the 3D
  Water plane, flora gates and lake auto-level), checkboxes: ground / gapfill
  / optimize / owner / flora (+ density, no-collide decor) / rivers (+
  strength/width) / lakes (+ level/percentile) / auto thumbnail. Every
  control has a hover tooltip (shortcut in the text where one exists); popup
  menus swallow clicks aimed behind them.
  **Generate** is async: green when ready, grey when preflight fails, red
  Cancel while running; the same button re-arms for an overwrite confirmation.
  Brick-count estimate + size, stage timings, status line.
  Preset strip above the previews: dropdown (modal, Default + saved), name box,
  Save/Del/Reset (Del and Reset need a second press; Reset keeps loaded images).
- **Right — previews:** heightmap + colourmap slots on top (click to change,
  per-slot Reset restores the shipped default and needs a second press), live
  3D voxel pane below (orbit/wheel/pan, Shade/Raw/Pal/Water toggles,
  estimate + breakdown + terrain-stats header lines, palette overlay,
  cancellable worker rebuilds). The Water toggle draws a translucent plane at
  the resolved water level (view only). Precise Crop mode switches the pane
  to an exact-region preview with X/Y/W/H fields and a `PRECISE CROP` border
  tag; default preview unchanged when off.
- **Paint editor column (docks right):** Height / Colour / Make / Flora /
  Caves / History tabs, each with a tooltip; selection tools (Rect/Ellipse/
  Lasso, copy/cut/paste, float move, feather, Replace/Add/Sub/Intersect)
  shared by Height and Colour.
  - **Height:** Raise/Lower/Smudge/Noise/Flat brushes (to 3000px, wheel
    sizes, stroke undo, PNG export), Mirror, image brush, brush stamps,
    Height curve editor, Save-as-stamp / Stamps library modal.
  - **Colour:** 28 biome palettes with Scatter/Solid + auto-biome, secondary
    blend theme + Band % slider, Gen colorset row and preview/editor modal,
    Solve-from-map, theme Ramp editor, Zoom row, Hmap overlay slider; a `.bls`
    save can be picked as a colourset.
  - **Make:** procedural generator (theme, seed/Dice, size, full 2-column
    grid of 15 masks, scale, octaves, erosion + flow-age, Sea, shared Water
    level row, Generate/Cancel, Undo, hints). Sea shapes the terrain; the
    Water level setting is preserved, not overwritten.
  - **Flora:** trees and rocks with density slider (water-aware habitat
    rules).
  - **Caves:** ModTer Full only (session-local, not stored in presets):
    Enable + heightmap-aware **Auto caves** (Count/Depth/Seed) + one regular
    tube brush (Radius/Height) in a **3D viewport editor** (orbit/pan/zoom,
    click terrain to add a point, click/drag a point, Shift-drag vertical,
    X/Y/Z axis handles, Delete/Clear, Undo/Redo). Dragging a point elastically
    smooths neighbouring points along the cave. No Portal/Ring tool picker.
  - **History:** labelled undo timeline with click-to-jump exact state
    restore; jumps are themselves undoable.
  Both Colour canvases zoom (`-` / `+` / Fit / %), shift+wheel at the cursor
  and middle-drag pan; the Hmap slider is view only.
- **Modals:** Help (F1, sections incl. Add-ons, Update and Debug), colourset
  editor, ramp editor, height curve, stamp library, update consent/banner —
  all input-blocking with tooltips on their controls. **Help -> Debug** hosts
  the generation report-card toggles (JSON/HTML + report path), keeping them
  off the main panel. Print-text signs were removed.
- **Numeric fields:** click places a caret at the clicked digit; arrows,
  Home/End, Delete, Enter/Esc and Up/Down (step) edit it. Tab/Shift+Tab walk
  the fields, the focused field has an amber ring.
- **Update prompt:** first boot asks once whether to check GitHub releases
  (Help → Update changes the choice; optional notice banner). Off = no
  network request.
- **Shortcuts:** Ctrl+G generate, Ctrl+O heightmap picker, Ctrl+Z/Y paint
  undo/redo (History jump first when present), F1 Help, Ctrl+X/C/V/D/A +
  Enter selections. Esc closes the topmost thing: Help, modal, focused box,
  dropdown/menu, else the editor (never quits).
