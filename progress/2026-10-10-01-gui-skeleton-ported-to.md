2026-10-10: GUI skeleton ported to dev-2026-09 grammar (`odin check` clean, build
  589 KB). Full conversion pipeline implemented in `hm2bls/utils/`: `colorset.odin`
  (§6, DIV-skip + per-line /255), `colormap.odin` (§7, cached nearest-RGBA),
  `heights.odin` (§8.5-7), `bricks.odin` (hardcoded default/miniterrain presets),
  `bls_writer.odin` (§4-5, CRLF, 64-line palette, centre-formula positions),
  `pipeline.odin` (§8, gapfill + footprint-correct optimize + 1M-pixel guard).
  `Generate` button wired. Validated headlessly at 64×64: header/desc/64 colours/
  `Linecount`/field counts/CRLF all pass, merged 2×2 bricks tile-aligned,
  byte-identical re-runs. Remaining GUI nice-to-haves (§12): brick-count estimate,
  mapped-colour preview tab.
