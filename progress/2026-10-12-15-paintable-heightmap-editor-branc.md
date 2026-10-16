2026-10-12 (33): paintable heightmap editor (branch feat/paint-editor,
  merged to main, 87a7e33): docked editor column right of the preview
  area (window widens to fit, X/Esc undocks); tools Raise/Lower/Smudge/
  Noise with ring cursor, Size/Str slider+int-box rows, wheel = size,
  ctrl+wheel = strength, movement-only stamping (no hold-still buildup),
  stroke-coalesced undo/redo (Ctrl+Z/Y, depth scaled by image size),
  Export PNG (Save-As, source untouched), dirty-rect texture uploads;
  edits feed Generate + voxel worker via the hm_override seam (status
  marks "(edited)"); defaults now black canvas_1024.png + white1024.png
  (exe-relative); 3D preview gains baked face shading + Shade toggle.
  Validated: check clean, build ok, headless gens (incl. override-seam
  differential 4254 vs 4096 bricks), GUI smokes clean, user tested
  in-app incl. smudge/noise feel. Branch deleted; main clean.
  Next: biome brush on a fresh branch.
