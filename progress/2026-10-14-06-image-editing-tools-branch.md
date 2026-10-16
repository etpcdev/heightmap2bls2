2026-10-14 (62): image editing tools (branch feat/image-tools, PR
  open): box/ellipse/lasso selection with Replace/Add/Sub/Inter modes,
  cut (to black) / copy / paste-at-cursor / stamp, Move tool (V),
  marching-ants overlay, Photoshop-style keys, Feather that expands
  outward with live re-bake of the pending float. Built plan-first via
  4 parallel subagents in worktrees (core, height, colour, UI) with
  serial integration; contract in select.odin. Proven: check clean,
  headless suites green (lossless copy-move-stamp, cut determinism,
  lasso reference match, feather expansion/regrowth), GUI smokes clean.
  Merge tool tried (average, additive, soft-edge variants) and dropped
  per user verdict. Eye-test verdict: user deems selection behavior
  still wrong but ordered iteration stopped ("leave it, its fine") —
  polish deferred, roadmap item left open. Scratch branches/worktrees
  deleted; harness files removed.
