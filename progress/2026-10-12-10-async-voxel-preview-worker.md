2026-10-12 (29): async voxel preview worker (branch
  feat/async-voxel-worker, merged to main, 0a550ec): GUI hung on
  every setting change (preview rebuild did stb loads + colour mapping
  + mesh build synchronously). Split voxel_upload into worker-side
  voxel_build_buffers (pure CPU: preview_compute + MemAlloc-filled
  vertex arrays, no GL calls) and main-side voxel_commit (UploadMesh +
  model swap + camera framing). Voxel_Job carries cloned param
  snapshots one way, grid + buffers back; default init_context gives
  the worker the heap allocator + a fresh auto-cleaned temp allocator.
  Max one worker (pv_busy gate); finish commits whatever lands (even
  stale, so buffers never leak) and relaunches when the key moved on;
  app_free joins + commits while GL is alive; 3D pane shows
  "rebuilding preview…" while busy. Validated: headless worker test on
  a real thread (32x32, 15246 verts), full-app run clean, ASan run with
  zero errors in our code (only system dbus exit-leaks), user confirms
  the hang is gone.
