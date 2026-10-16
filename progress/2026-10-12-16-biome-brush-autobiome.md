2026-10-12 (34): biome brush + auto-biome (branch feat/biome-brush,
  merged to main, dedb07f): Height/Colour tabs in the docked editor;
  28 real-RGB palettes (16 natural + 12 exotic: Mars, Burned, Ash,
  Alien jungle/desert, Fungal, Crystal, Lava, Toxic, Ice planet, Blood
  marsh, Graveyard) in `utils/biome.odin`, 2-column grid with tone dots;
  Scatter (weighted picks, strength = density) / Solid (dominant-tone
  lerp, strength = opacity) sharing Size/Str + wheel bindings;
  movement-only stamping, per-layer undo (Ctrl+Z targets the active
  tab), colour Export PNG, cm_override seam through generate +
  preview_compute + voxel worker (snapshot/clone/free), preview key
  gains cm_seq, Generate marks "(edited)" for either layer; new-colormap
  loads drop colour undo + free the old grid (fixed a leak); auto-biome
  themed on the selection (base + per-biome hi/st/lo companions),
  fixed-seed deterministic, one-undo revert, creates the grid when
  missing, status echoes the theme. Validated: check clean, build ok,
  headless (28/28 palettes resolve, weights sum 100, themed classify,
  RNG determinism, override gen + preview), GUI smokes clean, user
  tested in-app incl. Mars/Lava themed auto. Branch deleted; main
  clean. Next: colorset preview (P2) per user request.
