2026-10-12 (37): estimate breakdown (branch feat/estimate-breakdown,
  merged to main, f0700c4): third 3D-header line "top T · fill F ·
  back B" (dimmer, viewport shifted 40→58), parts sum to ~N by
  construction; shared modter_layered_wedges census in bricks.odin
  (trigger is scale-free, transfers exactly to capped grids), pipeline
  refactored to call it (20-config A/B byte-identical on a wedge map);
  preview keeps per-column stacks, backing counts unstacked wedge
  columns on Layered, 0 on classic (exact), absorbed into fill on Full
  (documented); classic totals bit-identical to before. Validated:
  check clean, build ok, headless 20/20 sum + back==0 classic +
  fill==0 gapfill-off + census tracks gapfill (40→26), GUI smokes
  clean incl. 4033 map, user verified in-app. Branch deleted; main
  clean.
