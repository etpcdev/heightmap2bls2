2026-10-12 (43): smudge optimize (branch feat/smudge-opt, merged
  to main, cae8b14): separable two-pass box blur with analytic
  counts (identical box incl. image-edge shrink, heap buffers),
  byte-identical output proven headlessly (0 diff bytes incl. border
  dab), ~10x faster (r=200: 95→10ms, r=500: 587→64ms/dab). Dual-kawase
  prototyped on the branch (5-tap down / 8-tap up pyramid, toggle
  default-on, v2 presets with v1 compat) and fully reverted per user
  verdict (4x slower than the box, no feel win; one-time last.json
  fallback to defaults). Validated: check clean, build ok, GUI smoke
  clean, user approved the box in-app. Branch deleted; main clean.
