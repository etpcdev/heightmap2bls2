2026-10-13 (53): biome terrain logic (branch feat/biome-logic,
  merged to main, 7ff900f): painter v2 in 6 slices — Horn slope tiers +
  aspect warmth + scree blend; curvature character (Laplacian + ring
  TPI, map-relative norms via strided prepass after absolute scales
  went blind on the 4033 map); snowline with relative shed; shoreline
  ring (percentile sea, tier-gated, MAXH ceiling); role companions
  (ridge/valley/flat/shore/snow, trio hand-tuned) + flat treatment +
  highland dry-shift; moisture-lite (half-res downhill relaxation).
  Drive-bys: Cancel buttons go red while busy; roadmap gains "Biome
  paint performance" (4033 auto-biome ~10s+). Validated: check clean,
  build ok, headless proofs per slice (determinism, byte-exact paths,
  trio 59-75% distinct), GUI smokes clean, user eye-tested all three
  showcase biomes ("all looking great"). Branch deleted; main clean.
