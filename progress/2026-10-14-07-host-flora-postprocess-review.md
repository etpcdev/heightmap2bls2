2026-10-14 (feat/flora, PR): host flora post-process review.
  Kept the surface-violations status tweak (reports 0 on valid output).
  Fixed brick_line_ex to write uiName/print as Latin-1 (was UTF-8, so
  45° ramp bricks went unknown in bls_check); ASCII output unchanged.
  VENDORED.md copy command no longer deletes itself. Validated: check
  clean, CLI builds (branch+main), flora-off byte-identical, 4x3
  flora matrix struct/overlap(0)/surface(0)/determinism OK (see report).
