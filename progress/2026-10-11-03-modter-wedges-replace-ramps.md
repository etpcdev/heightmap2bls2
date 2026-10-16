2026-10-11 (13): modTer wedges replace ramps (merged to main, 6428f77):
  layered cubes everywhere, `Nx Wedge` caps on convex outer corners only
  (pure single-pass rule + real in-bounds drop required; map corners always
  cubes); ramp/steep/corner code deleted. Angle table verified in game:
  face looks down -x-y at angle 0, clockwise convention (first cut had
  angles 1/3 swapped, fixed per screenshot check). Drive-by fix:
  native-size loads no longer resampled (stbir blurred 1:1, corrupted
  heights/colours). Validated headless (L-plateau / notch / calib
  synthetics, real-map 72 wedges, 0 overlaps, deterministic, GUI smoke
  clean) + user confirmed wedges in game. Branch deleted; main clean.
