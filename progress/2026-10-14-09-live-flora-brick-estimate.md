2026-10-14 (feat/flora, PR): live flora brick estimate
  in the preview. `flora_estimate` (utils/flora.odin) runs the REAL
  biome_scatter (same biome/seed/density/cache/terrain-fit via shared
  Flora_Scatter setup, shared brick writer + line measurer) over exact
  full-res heights (shared finalize_heights, heights.odin — preview and
  generate now use one height math): whole map when small, else a
  deterministic 3x3 grid of 128-stud windows (+32 apron, per-window
  seeds) extrapolated by area, cancel-checked between windows; flora
  line bytes averaged over sampled bricks via brick_line_ex. Slope
  masks: exact Layered census; Full reuses the autotile pass-1+CA
  selection via new shared modter_full_topkinds (bricks.odin), which
  the pipeline now calls too (9-case make outputs byte-identical).
  Preview gains est_flora/flora_line_bytes (0 when flora off);
  job struct + pv_key carry flora/density/biome/seed; estimate line
  shows terrain+flora total with "top T · fill F · back B · flora L"
  split; brick colour/warn read the total + a flora>150k warning;
  MAX_BRICKS preflight stays terrain-only. Measured deviations from
  the first plan (with evidence): preview-grid upsampling
  overestimated +43% (small flora fits on 0-1 plate tolerances the
  downsampled grid cannot resolve) while exact heights hit +0.0%, so
  the estimate rebuilds heights from source; nil Full mask
  overestimated +41%, pass-1 mask lands -9.5% whole-map (refine
  downgrades); margin 16->32 fixed large-tree border clipping
  (d5 -42%->-8%). Accuracy (250x250, seed 1234, z 120): default
  themes 2/3/31/36/29 d100 all +0.0%; layered cell-8 theme-2 d10
  +11.6%; full cell-8 theme-3 d100/d25/d5 -19.9%/-17.6%/-8.2% — all
  9 within ±20%. Estimate cost (real scatter, 50-130us/candidate):
  134ms-2.1s across cases, so the 150ms target holds only for sparse
  biomes (async worker + cancel keep the GUI interactive).
  Validated: check clean (+cli), CLI + host-GUI builds ok, 9/9
  flora makes byte-identical pre/post refactor, flora-off preview
  values identical to main, no-flora make byte-identical to main
   (worktree cmp, removed after), determinism PASS everywhere.
   Big test outputs deleted; binaries removed.
