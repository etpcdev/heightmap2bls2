# Output extras: non-collidable decor, report card, thumbnail

Three optional, default-off output features added on `feat/output-extras`.
With all three off, generated `.bls` bytes are identical to the previous
output (verified against an `origin/feat/wave2` build on gen + make cases).

## 1. Non-collidable decor layer

- CLI: `--no-collide-flora` (enable), `--collide-flora` (disable; default).
- GUI: Flora tab checkbox **"No-collide decor (walk through)"**.
- Settings: `no_collide_flora` (bool, default false).
- Mechanism: `Generate_Params.no_collide_flora` -> `Flora_Ctx.no_collide` ->
  `flora_write_brick(..., no_collide_all)` forces the brick-line
  `collision` field to `0` for every flora/decor brick (and reeds). Terrain
  bricks never take this path and stay `collision 1`. Bricks that were
  already no-collide (small plants) stay no-collide; the option turns the
  rest of the flora layer walk-through.
- Savecheck-compatible: only the existing last flag of the 12-field brick
  line changes (`1` -> `0`); line shape/count/CRLF unchanged.

## 2. Generation report card (debug output)

- CLI: `--report` (JSON), `--report-html` (HTML), `--no-report` /
  `--no-report-html`, `--report-path PATH` (base path; a `.json`/`.html`
  suffix pins that file and the sibling gets the other extension; blank =
  `<save>.report.json` / `<save>.report.html`).
- GUI: **Help > Debug** (F1) section — checkboxes **"Report card (JSON
  next to save)"** and **"Report card (HTML)"**, plus **Report path** text
  box (blank = next to save). Report controls are intentionally not on the
  main settings panel: they are debug outputs.
- Settings: `report_json`, `report_html`, `report_path` (persisted and
  round-tripped; old settings files without them load off / blank).
- Contents (derived from the exact emitted brick text, the same bytes written
  into the save):
  - `file_size_bytes` (stat of the written `.bls`),
  - `bricks_total` (equals `Linecount`),
  - `bricks` split into terrain / flora (river reeds are included in flora;
    `bricks_hydro` appears when hydro is active with reeds/river/lake counts),
  - `bricks_by_colour` (only non-zero slots; sums to `bricks_total`),
  - `height_histogram` (`bin_plates = 10`, min/max brick centre height in
    plates, counts array; sums to `bricks_total`),
  - `biome_theme` + `biome_coverage` (each brick assigned to the altitude-
    zone biome `lo/base/hi` of the cell under its (x,y) centre for the
    active theme; sums to `bricks_total`),
  - `grid` width/height and `timings_seconds` load/mapping/emit/write/total
    (timings captured even when `--times` is not requested).
- HTML is a standalone dark-theme page with the same numbers in tables.

## 3. Auto thumbnail

- CLI: `--thumbnail` / `--no-thumbnail` (default off).
- GUI: checkbox **"Auto thumbnail (.png next to save)"** (main panel).
- Settings: `thumbnail`.
- Path: save extension replaced with `.png` (`map.bls` -> `map.png`).
- Image: RGBA 8-bit PNG rendered from the final height grid + mapped colour
  slots with a simple NW relief shade; downsampled proportionally with
  nearest cell-centre sampling so the long edge is at most 256 px. No
  timestamps or metadata; the same grid produces byte-identical PNG bytes
  across reruns. Uses the same `save_image_png` path as `hm2bls-cli paint`.

## Known gaps / notes

- Report biome coverage is the theme's altitude-zone classification
  (`biome_zone` lo/base/hi) rather than a recount of the colour painter's
  full noise/steep/shore rules; it is deterministic and brick-count exact.
- Thumbnail shading is a simple 4-neighbour height gradient, not the baked
  hillshade/slope-tint colour post-process; it does not include flora
  geometry.
- Non-collide applies to flora and river reeds; terrain bricks stay solid.
- All options are default-off; no changes were made to ROADMAP.md,
  AGENTS.md, README.md, docs/ or scripts/.
