2026-10-12 (28): corner-seam hunt (branch feat/corner-seams, merged
  to main, ac5b586): user screenshot shows white triangular slits at
  slope corners; user confirms print-unrelated (geometry holes). Ruled
  out: plantability (all uiNames ship), volumes (seal 0 defects, incl.
  user's 64x map), shape table (0 mismatches all packs), topology
  variants (decoder sweep: identical every size/class). Landed:
  open-face chain-breaking passes (Full CA/wedge + layered wedge,
  monotone single-pass) as insurance — census proves facing open pairs
  occur ZERO times at 4/8/16/32/64 Full and Layered, so dormant.
  RESOLVED (branch feat/corner-edge-gapfill, merged to main, eec13d1):
  user clarified: vertical slits beside HIGHER neighbours of corner
  pieces — tall neighbours must fill to the corner PIECE BOTTOM, not
  just its surface (corner tops are partial-footprint, so stopping at
  the surface leaves a slit alongside the corner body). Fix: Full
  shape-aware gapfill targets top_pbottom (piece bottom) instead of
  heights (surface) whenever the lower neighbour's top is any corner
  (CA/CB/CC/CD); cubes/ramps/wedges keep the surface target,
  Layered/Default untouched. Tops selected before gapfill, so only
  filler cubes added: 64x 62574->63206, 8x 74614->80085, Linecount
  exact, deterministic. User confirmed sealed in game.
