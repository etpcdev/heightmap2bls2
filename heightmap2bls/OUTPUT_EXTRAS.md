# Output extras: non-collidable decor, signs, report card, thumbnail

Four optional, default-off output features added on `feat/output-extras`.
With all four off, generated `.bls` bytes are identical to the previous
output (verified against an `origin/feat/wave2` build on gen + make cases).

## 1. Non-collidable decor layer

- CLI: `--no-collide-flora` (enable), `--collide-flora` (disable; default).
- GUI: Flora tab checkbox **"No-collide decor (walk through)"**.
- Settings: `no_collide_flora` (bool, default false).
- Mechanism: `Generate_Params.no_collide_flora` -> `Flora_Ctx.no_collide` ->
  `flora_write_brick(..., no_collide_all)` forces the brick-line
  `collision` field to `0` for every flora/decor brick (and for signpost
  decor bricks when signs are on). Terrain bricks never take this path and
  stay `collision 1`. Bricks that were already no-collide (small plants)
  stay no-collide; the option turns the rest of the flora layer
  walk-through.
- Savecheck-compatible: only the existing last flag of the 12-field brick
  line changes (`1` -> `0`); line shape/count/CRLF unchanged.

## 2. Print-text signs

- CLI: `--signs` / `--no-signs` (default off), `--sign-print NAME`
  (default `Letters/A`), `--sign-count N` (default 3, 1..64), and
  `--sign-at X,Y` (chosen source-image pixel location; places exactly one
  sign and overrides landmark picking).
- GUI: checkbox **"Signs (print signposts at peaks)"** plus **Sign print**
  text box and **Sign count** numeric field.
- Settings: `signs`, `sign_print`, `sign_count` (old files load off /
  empty token mapped to `Letters/A` / count 0 mapped to 3).
- Bricks: each sign is a default-catalogue `1x1x5` post (15 plates) with a
  `1x1 Print` board (3 plates) directly on top. The board's `print` field is
  the chosen token (e.g. `Letters/A`, `Letters/-space`, or any Blockland
  print texture name), so Blockland renders the print texture on the print
  brick. No add-on brick is required.
  - Text/print selection: one sign board carries one print token. The token
    is the `--sign-print` / GUI **Sign print** value (default `Letters/A`).
    Use `--sign-print Letters/-space` for a blank board, or any custom
    print name (validated: one token, no whitespace/quote/control bytes).
    Multi-character signs are multiple signposts (one token per board).
- Placement is deterministic and surface-clean:
  - Landmark mode picks strict local height maxima (8-neighbour compare,
    map edge counts as lower), sorted by height descending then row/col,
    greedily separated by `max(1, min(w,h)/8)` cells, relaxing spacing and
    falling back to the highest usable cells on flat maps until `sign_count`
    signs are placed.
  - Chosen mode maps source-image pixel `(X,Y)` to the generation cell
    (divided by the Full granularity scale when applicable) and applies the
    same game X mirror as the height grid. Out-of-range coordinates or a
    non-token print name fail generation with a clear error.
  - Sloped cells (Layered wedges / Full non-cube pieces) are skipped.
  - The 1x1 post is snapped to the valid Blockland brick grid inside its
    cell (for even cell widths it sits one stud left of centre, still fully
    inside the cell); its bottom is exactly the cell's terrain top surface
    (classic/Layered: `heights + shape_z`; Full: `heights`). Board bottom is
    exactly post top. No floating, no terrain intersection.
  - Plans are computed before flora; when flora is also enabled the sign
    footprint (post + board stud/plate boxes) is seeded into flora's
    occupancy so plants do not grow through a signpost.
  - Sign bricks reuse the cell's mapped colour slot (always a valid
    colorset index). With the non-collide toggle on, sign bricks also emit
    `collision 0`.

## 3. Generation report card

- CLI: `--report` (JSON), `--report-html` (HTML), `--no-report` /
  `--no-report-html`, `--report-path PATH` (base path; a `.json`/`.html`
  suffix pins that file and the sibling gets the other extension; blank =
  `<save>.report.json` / `<save>.report.html`).
- GUI: checkboxes **"Report card (JSON next to save)"** and **"Report card
  (HTML)"**, plus **Report path** text box (blank = next to save).
- Settings: `report_json`, `report_html`, `report_path`.
- Contents (derived from the exact emitted brick text, the same bytes written
  into the save):
  - `file_size_bytes` (stat of the written `.bls`),
  - `bricks_total` (equals `Linecount`),
  - `bricks` split into terrain / flora / signs,
  - `bricks_by_colour` (only non-zero slots; sums to `bricks_total`),
  - `height_histogram` (`bin_plates = 10`, min/max brick centre height in
    plates, counts array; sums to `bricks_total`),
  - `biome_theme` + `biome_coverage` (each brick assigned to the altitude-
    zone biome `lo/base/hi` of the cell under its (x,y) centre for the
    active theme; sums to `bricks_total`),
  - `grid` width/height and `timings_seconds` load/mapping/emit/write/total
    (timings captured even when `--times` is not requested).
- HTML is a standalone dark-theme page with the same numbers in tables.

## 4. Auto thumbnail

- CLI: `--thumbnail` / `--no-thumbnail` (default off).
- GUI: checkbox **"Auto thumbnail (.png next to save)"**.
- Settings: `thumbnail`.
- Path: save extension replaced with `.png` (`map.bls` -> `map.png`).
- Image: RGBA 8-bit PNG rendered from the final height grid + mapped colour
  slots with a simple NW relief shade; downsampled proportionally with
  nearest cell-centre sampling so the long edge is at most 256 px. No
  timestamps or metadata; the same grid produces byte-identical PNG bytes
  across reruns. Uses the same `save_image_png` path as `hm2bls-cli paint`.

## Known gaps / notes

- Signs use default bricks (`1x1x5`, `1x1 Print`); they are not filtered by
  flora habitat/terrain slope beyond skipping sloped cells, and a sign's
  board shows one texture token per sign (multi-letter text = multiple
  signs).
- Report biome coverage is the theme's altitude-zone classification
  (`biome_zone` lo/base/hi) rather than a recount of the colour painter's
  full noise/steep/shore rules; it is deterministic and brick-count exact.
- Thumbnail shading is a simple 4-neighbour height gradient, not the baked
  hillshade/slope-tint colour post-process; it does not include flora/sign
  geometry.
- Non-collide applies to flora and signpost decor; terrain bricks stay solid.
- All four options are default-off; no changes were made to ROADMAP.md,
  AGENTS.md, README.md, docs/ or scripts/.
