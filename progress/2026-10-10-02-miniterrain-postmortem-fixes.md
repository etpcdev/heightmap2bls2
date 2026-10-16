2026-10-10 (2): Miniterrain post-mortem + fixes. The old model (1 px = 1 stud for
  every preset) placed 4-stud bricks on a 0.5-unit pitch -> 11,904 overlapping
  volume pairs per 64x64 map, which is why Blockland only planted ~7% of mini
  bricks. Corrected model: 1 pixel = 1 CELL = 1 small brick; cell pitch = half
  the small brick's stud footprint (1x1 -> 0.5, 4x4 -> 2.0). Optimize now merges
  (large/small)^2 cells via `merge_ratio` (2x2 for all shipped presets; the
  reference's hardcoded 2x2 merge was accidentally correct for its own files).
  New `Brick_Preset` enum: Default / Mini / Mini_Tall (terrainTall.json, 90-plate
  bricks). `+-OWNER` now opt-in (checkbox, default off): real saves prove
  ownerless bricks load as public, and there is NO file-level BLID field in the
  format. GUI: preset radio row, owner checkbox, native dialog (zenity/kdialog),
  Ctrl+V paste, per-frame temp reset. Revalidated: 0 overlaps, pitches 0.5/2.0,
  Linecount exact on all presets.
