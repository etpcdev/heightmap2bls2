2026-10-12 (19): vertical wall slits (merged to main, 2a1d4f1): user screenshot showed green slits between tall Full columns.
  Root cause: gapfill counted full-step bands from the surface, but
  fractional tops are shorter, so columns bottomed out above low neighbours
  whenever drop remainder exceeded top-piece height. Fix: Full gapfill moved
  after top selection, counts from each column's actual piece bottom
  (reduces to classic formula for full-height tops; layered/default paths
  untouched). Also fixed `modter_corner_avail` ignoring the variant: it
  allowed 4x CC/CD 1/2h, which ship nowhere (RampsPack 1/2h stops at
  CornerB) — unplantable bricks. Verified with new seal checker (wall seal
  over 8-neighbourhood, overlaps, backing, ramp toes, uiName-vs-Server.cs):
  S1 regression test fails pre-fix (4 slits) passes post-fix; 250x250 Full
  8x: 74614 bricks, 0 defects, deterministic; 4x/16x clean; GUI smoke clean.
