2026-10-12 (23): 3D far-plane clipping (branch feat/voxel-preview, merged to main, 7b76327): large-cell maps (64x preview spans ~4096 units) were cut off
  in the distance — stock perspective far is 1000 units with no setter.
  `voxel_draw` now installs a custom projection (`rl.MatrixPerspective`
  via rlgl Get/SetMatrixProjection, restored before EndScissorMode) with
  far = dist*4 + span*2 (span stored as `pv_span` at upload) and adaptive
  near. Verified via temp screenshot harness at 64x Full: span 4096, dist
  4505, terrain bbox fills the pane, no cutoff.
