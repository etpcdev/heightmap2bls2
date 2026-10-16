2026-10-14 (feat/flora, PR): flora options out of the left
  panel into a fourth Paint editor tab. Left toggles-to-footer block now
  diff-identical to main (content 660/730/704px vs 780px view, zero
  scroll; the flora rows added net +74px, layered 730->804px overflowed
  24px behind Generate). New Flora tab (same 84px/88-pitch buttons):
  enable checkbox, Density paint_slider_row 1..100, Biome readout from
  the Make theme, live Flora ~N/-- estimate (stale = off/unknown/busy/
  key-moved) + warn-colour heavy line past FLORA_WARN_BRICKS, two-line
  dim help. Wiring untouched (settings, pv_key, generate_bls). Validated:
  check clean, CLI + host-GUI builds ok, make --flora --theme 2 --seed
  1234 --z 120 byte-identical (67671 bricks). No headless/smoke mode in
  repo (manual smoke refs only); layout verified at code level, no
  display proof.
