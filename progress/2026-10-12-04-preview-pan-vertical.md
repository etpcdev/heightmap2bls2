2026-10-12 (22): preview pan + vertical scale (branch feat/voxel-preview, merged to main, 7b76327): right-drag vertical panning was inverted vs grab-the-world —
  flipped the sign of the d.y terms (horizontal untouched, was fine).
  Vertical world scale is now height * step / 3 via `voxel_y` (mesh tops,
  sides and camera framing all use it) instead of the true 0.2 plate pitch,
  which rendered wide maps nearly flat. Validated: check clean, GUI smoke
  silent.
