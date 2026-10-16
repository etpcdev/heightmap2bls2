2026-10-10 (4): modTer brickcount + coherence pass. Surface-solid floating
  towers + gapfill replace full columns (250x250 -> ~70k not ~250k bricks).
  Selectable cell size 4/8/16/32/64 (cells resampled from pixels, world scale
  constant); Steep ramps for exact 2-step drops (8/16/32); ramp rules tightened
  to exact steps with flank backing. Corners SKIPPED with proof: open-shell
  pieces hole in every downward configuration. Gapfill defaults on. Validated:
  synthetic 2-step cliff gives exact steep bricks at the right cells/angles;
  default preset still byte-identical.
