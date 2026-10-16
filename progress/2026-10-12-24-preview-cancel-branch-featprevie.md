2026-10-12 (42): preview cancel (branch feat/preview-cancel, merged
  to main, 809d72b): atomic cancel flag on Voxel_Job (sync.atomic
  store on key change while busy, poll at 3 preview_compute phases +
  pre-mesh/pre-twin, buffers + key freed on abort, silent discard in
  voxel_finish, abort-before-join in app_free). Validated: check clean,
  build ok, headless pre-cancelled/mid-flight aborts + nil control,
  GUI smoke clean, user approved in-app. Branch deleted; main clean.
