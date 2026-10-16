2026-10-12 (21): empty 3D viewport (branch feat/voxel-preview, merged to main, 7b76327):
  user saw no voxels; screenshot probe showed the pane + labels but zero
  terrain pixels despite a 254k-vert model. Two bugs in `gui/preview3d`:
  (a) hand-filled Mesh was never UploadMesh'd (GenMesh* uploads
  internally, manual meshes do not; vaoId stayed 0 so DrawModel bound
  nothing) — now explicit `rl.UploadMesh` before LoadModelFromMesh;
  (b) both X side-wall quads were wound backwards (cross-product check),
  culled from outside — reordered. Verified via screenshot harness (temp,
  since removed): terrain pixels present, camera framing correct.
