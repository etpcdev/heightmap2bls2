2026-10-12 (38): terrain stats batch (branch feat/terrain-stats,
  merged to main, 173e5a0): Preview gains hist[16]/hmin/hmax/hmean/
  steep_pct/steep_drop computed on the final preview-grid heights;
  steep census mirrors the gapfill trigger incl. modTer diagonals
  (column-level exactness proven: 92/92 on a single-step cliff);
  4th 3D-header line with 16-bar sparkline (flat = one bar) +
  "h min-max · mean · steep %>drop", viewport shifted 58→76.
  Validated: check clean, build ok, headless flat/cliff invariants +
  binsum + correspondence, GUI smokes clean, user verified both items
  in-app. Branch deleted; main clean.
