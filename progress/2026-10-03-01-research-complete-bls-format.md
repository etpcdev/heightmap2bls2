2026-10-03: Research complete (BLS format verified against `example/default_saves/`).
  Basic raylib GUI skeleton written: `hm2bls/gui/widgets.odin` (button/checkbox/
  text_box/int_box immediate-mode widgets), `hm2bls/gui/gui.odin` (App state, layout,
  image previews), `hm2bls/main.odin` (entry point). Status: mid-syntax-port to the
  local Odin dev-2026-09 grammar; next: get `odin check hm2bls` clean, then
  `odin build`, then wire the conversion pipeline (colourset parsing, colour mapping,
  brick emission, .bls writer).
