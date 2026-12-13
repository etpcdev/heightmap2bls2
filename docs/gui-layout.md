# GUI layout (raylib, as built)

Moved out of AGENTS.md §12 on 2026-12-07. Read when working on panel
layout; the rules for changing the GUI live in AGENTS.md.

Single resizable window (opens 1200×936, clamped to fit the monitor;
min 640×480, 960 wide with the paint editor docked — docking grows the
current width by the editor column instead of resetting it):

- **Left panel — inputs:** file rows for [heightmap, colourmap, colours, output] each =
  text field + `...` button (NATIVE dialog) + Root shortcut where applicable.
  Brick preset radios (Default / Mini / MiniTall / ModTer Layered / ModTer Full),
  modTer cell/wedge/print controls, BL_ID, Width/Length/Max-height sliders with
  Auto + int-box override, Step, checkboxes: ground / gapfill / optimize / owner.
  **Generate** button, brick-count estimate + size, stage timings, status line.
  Preset strip above the previews: dropdown (modal, Default + saved), name box,
  Save/Del/Reset (Reset keeps loaded images).
- **Right — previews:** heightmap + colourmap slots on top (click to change,
  per-slot Reset restores the shipped default), live 3D voxel pane below
  (orbit/wheel/pan, Shade/Raw/Pal toggles, estimate + breakdown + terrain-stats
  header lines, palette overlay, cancellable worker rebuilds).
- **Paint editor column (docks right):** Height/Colour tabs sharing Size/Str
  rows; Height tools Raise/Lower/Smudge/Noise (brushes to 3000px, wheel sizes,
  stroke undo, PNG export); Colour palettes (28) with Scatter/Solid + auto-biome.
  Height and both Colour canvases share a Zoom row (`-` / `+` / Fit / %)
  with shift+wheel zoom at the cursor and middle-drag pan; the Colour
  canvases add a Hmap overlay slider (view only).
- Shortcuts: Ctrl+G generate, Ctrl+O heightmap picker, Ctrl+Z/Y paint undo/redo,
  Esc closes dropdown, else undocks the editor (never quits).
