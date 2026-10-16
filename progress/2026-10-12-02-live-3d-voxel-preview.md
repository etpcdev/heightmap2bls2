2026-10-12 (20): live 3D voxel preview + save-size readout (branch
  feat/voxel-preview, merged to main, 7b76327): right side keeps the heightmap/colormap
  pair on top with a 3D pane below. New `utils/preview.odin` recomputes a
  capped (128x128) height/colour grid with the real pipeline math
  (resize_z/clamp/ground/Full lift/colours) but no gapfill/autotile, so
  slopes show as steps; param edits set a key + 0.25 s cooldown instead of
  rebuilding per frame. New `gui/preview3d.odin` builds one merged
  vertex-coloured mesh (tops + step sides + edge skirts, MemAlloc'd so
  UnloadModel frees it) with orbit/wheel/pan camera, scissored to the pane.
  Size readout: live "~N bricks / ~X MiB" (preview stacks scaled to full
  res x measured sample line + exact header math) in the pane header, exact
  "name / X MiB (N bricks)" via os.stat after Generate. Validated: preview
  proc headless (Full 250x250 est 71460 vs actual 74614, ~4%; Default
  native-grid capped, est sane), format_bytes/hdr/line spot checks, ASan
  GUI run silent incl. forced-rebuild loop (~40 UnloadModel cycles),
  normal GUI smoke clean. Fixed own crash first: delete() on string-literal
  defaults (free of static memory) — fields now start empty with "--"
  fallbacks.
