2026-10-14 (feat/flora, PR): flora density control. Re-vendored
  asset2bls at 6fbc368 (density param + 6 new asset kinds); Generate_Params/
  Flora_Ctx carry flora_density (callers clamp to [0.01,1]), Settings/CLI/GUI
  use percent 1..100 (factory 100, old files map 0->100); CLI
  --flora-density 1..100; GUI slider under the Flora checkbox; flora-skip
  branch removed (always write, warn when flora>150k or total>MAX_BRICKS).
  Validated: check clean, CLI ok, flora-off identical, full-size density
  sweep + bls_check(0)/determinism/monotonic/structural OK (see report).
