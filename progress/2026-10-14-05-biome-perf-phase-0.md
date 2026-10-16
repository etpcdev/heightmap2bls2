2026-10-14 (57): biome perf Phase 0 (branch feat/biome-perf,
  unmerged): permanent `Paint_Times` sink on `biome_paint` (trailing
  `times` param, default nil — old call sites untouched) + `paint
  --times` breakdown (norms/moisture/main/png/wall; `make --times`
  gains the paint split). Measured: 1024² norms 0.01 / moisture 0.06
  / main 0.65 / png 0.08 (wall 0.80s); 4033² Jungle norms 0.11 /
  moisture 2.1 / main 10.9 / png 3.1 (wall 16.2s). Verdict: the main
  loop is ~67% — moisture is not the prime suspect after all; Phase 1
  (stencil fusion, interior fast path, pick thresholds, snow/shore
  early-outs) attacks the loop. Validated: check clean, CLI + GUI
  builds ok, 1024² + 4033² deterministic (`cmp` byte-identical),
  GUI smoke clean. No output change (timing-only).
