2026-10-12 (24): 3D framing follow-ups (branch feat/voxel-preview, merged to main, 7b76327): (a) auto-fit had no margin (span*1.1 bled edge to edge at
  64x) — now span*1.6 / maxh*2+span*0.6; (b) the map rendered shifted
  with dead space right: glViewport stays full-window under BeginMode3D,
  so the target landed at the window centre, not the pane — now
  `rlgl.Viewport` is set to the pane (GL bottom-up coords) around the 3D
  block and restored after; (c) that same change blanked ALL 2D drawing:
  the projection "restore" captured state AFTER BeginMode3D, reinstalling
  perspective into the 2D path — now captured before. Verified via
  screenshot: panel + 2D previews + centred 64x map with margin.
