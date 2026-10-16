2026-10-14 (61): exotic world-gen environments (branch
  feat/exotic-worlds, merged to main): 10 new worlds (28–37: gas
  giant, cratered moon, coral atoll, mushroom, shattered, glass
  desert, storm, ember, crevasse, pillar forest) each reading its
  own type. New engine: seeded crater field + flow-band triangle
  field in procgen. Fixes from eye-tests: gas bands horizontal via
  band field, moon bowls deep/wide, atoll reef ring on slopes (flat
  sub-sea reads sand by shore override), pillar vegetated cliffs +
  forest shores, ember bright reorder (roll bell-bias: keep mid-cum
  entries dark), crevasse shores iced. UI: 38-row theme dropdown,
  folder-grouped biome picker (blue open / grey closed, scrollable,
  canvas reserve), Paint button → Editor. Proven: check clean,
  make reruns byte-identical, GUI builds + smokes clean, user
  eye-tested all 10 in-app (LGTM). Branch deleted; main clean.
