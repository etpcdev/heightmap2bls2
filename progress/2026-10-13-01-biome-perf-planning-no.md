2026-10-13 (56): biome perf planning (no code): costed the
  `biome_paint` loop from source for the next branch. Prime suspect is
  moisture (2017² grid × 24 passes ≈ 97M cell visits at 4033²);
  per-pixel load is Horn + Laplacian + ring-TPI + two 3-octave fbm
  streams + roll hash + atan2/cos + shore ring. Plan agreed: Phase 0
  profile (temp breakdown norms/moisture/main/PNG on 1024² + 4033²),
  Phase 1 byte-identical (interior fast path, stencil fusion,
  precomputed pick thresholds, snow/shore early-outs), Phase 2
  output-changing only with user sign-off (sun dot-product, half-res
  fields, fewer octaves/passes, wider stride), Phase 3 optional row
  threading (moisture stays single-threaded). Reference: 4033² Jungle
  `paint` ≈ 14.5s paint / 18.5s wall.
