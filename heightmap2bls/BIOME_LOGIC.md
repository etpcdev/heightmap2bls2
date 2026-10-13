# Biome terrain logic — milestone plan (after the zoned painter)

Goal: biomes that read the heightmap like a landscape reader — vegetation
follows valleys, rock caps ridges, snow sits on flats but sheds off
steeps, shores ring the water. Same template + different biome must give
different readings that all make sense.

Status: zoned painter + File/Biome split ship first (branch
feat/autobiome-zones). This file is the follow-up. Everything below is
deterministic (pure functions of the height grid + seed, byte-identical
reruns, like the current painter).

## 1. Per-pixel factors (all from the height grid + seed)

1. **Elevation bands (extend to five):** shoreline / lowland / highland /
   peaks / snowline. Peaks (rock) and snow (white) are different things.
2. **Slope tiers (refine to four):** gentle / moderate (scree) / steep
   (cliff) / extreme (bare). Today's single 0.12 threshold makes every
   slope either grass or cliff.
3. **Curvature (new, highest value):** Laplacian per cell. Convex =
   ridges/peaks (dry, exposed: rock, scree, snow). Concave =
   valleys/channels (sheltered, wet: lush, jungle, riverbank, swamp).
   Vegetation visibly following valleys is what kills the splat look.
4. **Flatness (new):** low slope AND low curvature. Mid-height flats =
   meadow/fields, low flats = marsh, high flats = alpine plateau/tundra.
5. **Aspect (new):** slope direction. Sun-facing slopes get warmer/drier
   variants, shaded slopes cooler/lusher ones. Subtle, cheap, big glance
   value.
6. **Moisture proxy (new):** a few downhill-flow passes (flow
   accumulation). High-drainage cells are wet (lush, swamp, riverbanks);
   ridge cells are dry (barren, scree). Plus distance-to-local-minimum
   for lakeshore rings.
7. **Snowline with slope logic (new):** above the line + flat/gentle =
   snow; above the line + steep = bare rock (snow sheds). Below-line
   peaks stay rock.
8. **Shorelines (new):** flat cells near the water table become sand /
   beach regardless of band — a coast ring, not a height cutoff.

## 2. Composition order (per pixel, first match wins)

1. Slope extremes (cliff / bare).
2. Snowline check (snow vs shed rock).
3. Shoreline (sand ring).
4. Moisture/valley vs ridge character (lush vs barren overlay).
5. Elevation band (base colour family).
6. Multi-scale patchiness (large forest/meadow mosaic + small speckle).
7. Border blends (already in the zoned painter; extend to new bounds).

## 3. Table change (utils/biome.odin)

Each of the 28 entries gains role companions beyond hi/st/lo:
**ridge, valley, flat, shore, snow.** Defaults keep every biome working
on day one (ridge→st, valley→lo, flat→base, shore→lo, snow→hi), then
hand-tune per user eye-test. Examples of intended end state:
- Jungle: lush valleys, thin rocky ridges.
- Canyon: barren almost everywhere except channel floors.
- Tundra: flat-plateau treatment, snow on flats.
- Beach: sand ring dominates, vegetation only inland.

## 4. Implementation steps

1. `utils/biome.odin`: curvature (Laplacian), aspect (gradient dir),
   flatness flag, flow-accumulation moisture (bounded passes,
   deterministic order), snowline helper, shoreline helper.
2. `Biome_Entry`: add ridge/valley/flat/shore/snow fields + defaults.
3. `biome_paint` v2: compose §2 order, keep signature
   (heights, w, h, base, seed, out) so both callers (Auto-biome, Make
   tab) upgrade for free.
4. Headless proofs (new harness, removed after):
   - determinism: same inputs byte-identical; seed changes output.
   - valley-vs-ridge contrast: concave cells measurably lusher than
     convex cells at the same height.
   - shoreline ring: sand companion forms a ring around below-sea areas.
   - snowline monotonicity: snow share rises with height on gentle
     slopes, falls to ~0 on steeps above the line.
   - slope-tier distribution sane (no single-tier dominance on test maps).
5. GUI smoke (background run + log scan), user eye-test on ONE heightmap
   × three biomes (Jungle, Canyon, Snowfield) — that comparison is the
   real acceptance.
6. Roadmap checkoff + AGENTS log + merge to main + rebuild + relaunch.

## 5. Non-goals

- No erosion coupling (paint-only; heights untouched).
- No new UI controls (theme picker + Auto-biome button stay as-is).
- No preset/version changes.
