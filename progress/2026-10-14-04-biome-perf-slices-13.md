2026-10-14 (58): biome perf Slices 1–3 (branch feat/biome-perf,
  merged to main): all byte-identical, no quality compromise. Slice 1:
  precomputed pick thresholds + snowline early-out below SNOW_MIN
  (0.76). Slice 2: fused Horn/Laplacian/TPI stencil (17 reads vs 23,
  same float-op order) + clamp-free interior path. Slice 3: row-chunk
  threading over `os.get_processor_core_count()` (runtime count, never
  fixed; inline fallback; moisture + norms stay single-threaded).
  4033² Jungle wall 16.3 → 6.6s (~60% off; main 10.9 → 1.2s, now
  PNG/moisture-bound). Validated: check + CLI + GUI builds clean,
  4033 ×3 / 1024 / white ×3 / gradient ×3 / make-128 `cmp` clean
  (incl. repeat-run race check), GUI smokes clean, user eye-tested
  the trio twice in-app (LGTM). Branch deleted; main clean.
