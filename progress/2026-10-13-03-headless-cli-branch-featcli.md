2026-10-13 (54): headless CLI (branch feat/cli, merged to main):
  `hm2bls/cli` package (no raylib): gen/make/paint/biomes subcommands
  covering every Generate + Make-tab setting with GUI factory defaults.
  Non-visual tests now go through the CLI (`hm2bls-cli`, built via
  `odin build hm2bls/cli`) instead of temp harnesses; `--times` gives
  stage breakdowns for perf tuning. Validated: CLI gen byte-identical
  to direct hm.generate, make/paint deterministic, usage errors exit 2,
  structure/CRLF checks pass, GUI check/build unaffected. Branch
  deleted; main clean.
