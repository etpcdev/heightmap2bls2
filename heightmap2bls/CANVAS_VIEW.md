# Canvas view (zoom / pan / heightmap overlay)

Design note for the editor canvases: the Height tab terrain canvas
(`paint_canvas`), the Colour tab File grid (`biome_canvas`, brush-painted)
and the Colour tab Biome layer (`bm_canvas`, view + selection ops).

Code: `hm2bls/utils/canvas_view.odin` (pure mapping) and
`hm2bls/gui/canvas.odin` (App binding, controls, overlay drawing).

## Model

One `Canvas_View { zoom, pan_x, pan_y }` per canvas, held in `App`
(`cv_hm`, `cv_cm`, `cv_bm`). `zoom = 1` is the letterboxed fit (the
`preview_fit` behaviour); `pan` is a screen-pixel offset from that centred
position. The mapping is still one uniform scale plus an origin:

```
screen = origin + image_px * scale          scale = fit_scale * zoom
origin = pane.xy + (pane.size - img.size * scale) / 2 + pan
```

`canvas_view_clamped` keeps the image in the pane: a zoomed axis stays
fully covering (pan limited to one image-size minus the pane), an axis that
still fits stays centred. So at zoom 1 pan is always 0, and at any zoom
every pane pixel still names an image pixel (no dead screen area once the
image covers the pane).

`canvas_view_zoom_at` re-pins the image point under a screen point when the
zoom changes (cursor-anchored zoom), then clamps.

## Invariant (the one that matters)

Every canvas consumer resolves its mapping through the *same* fit helper
for the *same* view, in the same frame:

| consumer | call |
|---|---|
| painter (texture, overlay border) | `canvas_begin` + `canvas_fit` |
| stroke handlers (`paint_handle`, `biome_handle`) | `canvas_px_at` |
| selection drag (`sel_canvas_handle`, `sel_track_cursor`) | `canvas_px_at` |
| brush ring (`*_cursor_overlay`) | `canvas_px_at` + `canvas_fit` |
| selection overlay / float ghost (`sel_overlay`) | `canvas_fit` |

`canvas_begin` normalises + clamps the view and records the rect; it is the
first thing each painter does. Adding a new canvas consumer means using
these helpers — never `preview_fit` (that stays for the non-zoomable
preview slots in `draw_preview`).

## Input

- wheel = brush size, ctrl+wheel = strength / alt+wheel = Flat altitude
  (unchanged, owned by the stroke handlers);
- **shift+wheel = zoom at the cursor** (owned by `canvas_nav_handle`, which
  runs *before* the painter so a notch lands on the frame it draws);
- **middle-drag = pan**;
- `[-] [+] Fit` + percentage readout above the canvas (`canvas_zoom_row`);
  the buttons anchor on the cursor when it hovers the canvas, else the pane
  centre, and use the previous frame's rect (the row is laid out above the
  canvas).

Zoom/pan are session-local: never in `hm.Settings`/presets, never affect
generation. They reset to fit when the grid they view is replaced
(`load_texture`, a biome commit with a different size).

## Heightmap overlay

`canvas_height_overlay` draws `app.hm_tex` (the loaded heightmap texture,
which follows edits) stretched onto the colour grid's fitted rect — the
same full-cover resize Generate applies to both images — tinted white with
alpha from `App.hm_overlay` (0..100, slider row "Hmap", default 35).
Rendered inside the canvas scissor, under the selection overlay and the
brush ring (the ring gets a dark halo so it stays readable). VIEW ONLY: no
grid is read or written, so `paint_seq`/`cm_seq` are untouched and Generate
output is byte-identical.

Known limitation: the overlay is the height texture as loaded. Greyscale
heightmaps are exactly the grey relief; a colour image loaded as a heightmap
shows its colours (only the R channel is the actual height).

## Verification

- `odin check hm2bls`, GUI build, `scripts/check.sh --build`.
- Temporary `.tmp_canvas_proof` harness (deleted): round-trips
  screen→pixel→screen at zoom 1/2/4/8/24 and at pan limits, cell-interior
  samples, letterbox vs full-coverage cases, scale == fit*zoom,
  cursor-anchored zoom pinned except when the clamp bites, zoom-back-to-fit
  re-centres, zero-value view, degenerate sizes.
- `scripts/parity.sh` hash unchanged (generation output untouched).
