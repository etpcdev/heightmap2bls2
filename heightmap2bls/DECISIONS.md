# Decision log — heightmap2bls

Open choices awaiting a call, and settled calls worth remembering.
This is NOT the roadmap (`ROADMAP.md` tracks features): this file
tracks decisions. One bullet per question; on verdict, move it to
Settled with the date and the call. Format per entry: date, question,
options (recommended first), spec/file pointer.

## Open (waiting on user)

- (none)

## Settled

- 2026-12-14 Biome transition blend criterion: altitude band centred on the
  map's own mid-height range, width as percent of that range (secondary
  theme above, primary below). Smoothstep weight, continuous RGB mix of both
  themed painter outputs; off at width 0. (spec: `heightmap2bls/BIOME_BLEND.md`)
- 2026-12-13 Colorset sampling source: painted pixels first (the
  current biome/colour grid); theme table only as a fallback when there
  is no colour grid. (spec: `heightmap2bls/COLORSET_GEN.md`)
- 2026-12-13 Colorset overwrite policy: always Save-As through the
  native dialog, never silently overwrite the current file.
  (spec: `heightmap2bls/COLORSET_GEN.md`)
