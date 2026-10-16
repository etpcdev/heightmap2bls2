2026-10-11 (11): slider controls for Width/Length/Max height/Step
  (merged to main, 153aa2e): new `slider_int` / `slider_num_row` widgets
  (drag + int_box override, thumb clamps for display); Auto checkbox per
  W/L/Z row (auto = value 0, restores last manual, defaults 250/250/300,
  also the new startup values); ranges W/L 16-1000, Z 10-1000, Step 1-30;
  BL_ID stays a plain box. Validated: check clean, build ok, headless
  Default (2848 bricks) + ModTer-8x (4096) gens pass header/64-colours/
  Linecount/12-fields/CRLF/determinism/zero-overlap checks, GUI runs
  1200x900 with no errors, user tested sliders in-app. Branch deleted;
  main clean.
