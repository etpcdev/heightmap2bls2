2026-10-11 (15): modTerFull phase 1 (merged to main, 0bfbccb):
  new ModTerFull preset beside renamed ModTerLayered (frozen); quarter-step
  surfaces (halves at 4x) with pieces hanging below the surface + one-step
  grounding lift; full fractional/steep piece table (byte-exact uiNames,
  4x halves only, 64x no steep); autotile pass 1 (flat/ramp/steep/wedge
  candidates on exact unit drops, strict uniform wedge toes) + pass 2 ramp
  landing/flank refine (no-cascade); wedge backing carried over (never
  below ground by construction); unrepresentable drops (5-7 quarters, no
  steep piece, concave corners) fall back to cubes. Validated headless
  (fractional staircase incl. steep, sub-step wedge + backing, flat
  fractional cubes, 4x halves, real map: 1658 Q1 + 404 Q2 + 109 Q3 cubes,
  252 Q1 ramps, 237 Q1 wedges, 0 overlaps, deterministic) + layered
  regression bit-identical in behavior (4096 cubes + 72 wedges) + GUI
  smoke + user confirmed ramps in game. Branch deleted; main clean.
  Next: phase 2 (Corners A-D) spec.
