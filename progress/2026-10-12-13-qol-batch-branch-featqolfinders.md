2026-10-12 (31): QoL batch (branch feat/qol-finders, merged to main,
  f6028c4): shipped resources (1x250 black->white heightmap_gradient.png,
  white1x1.png, colorset_default.txt copied from the example set,
  user-supplied icon.png as the window icon via SetWindowIcon) with new
  defaults pointing at them (out hm2bls/out/map.bls, kept under gitignore).
  Clickable 2D previews (hit-test opens the file dialog; manual rows
  untouched) with purpose titles ("Heightmap (terrain heights)" etc.,
  paths dropped from captions as redundant). Inline Root buttons on the
  Colorset/Output rows: one folder dialog anchors
  config/server/colorSet.txt or saves/map.bls via filepath.join (native
  separators; graceful status on Windows with no zenity/kdialog).
  Hardened along the way: saves-root OOB crash fixed (2-elem rel indexed
  at 2), root picks validated before accept (colorset must parse,
  saves needs saves/ + config/; messages echo the picked folder after a
  navigation slip sent base/ through), status line orange/green +
  truncated to the panel. Colormap autofit needed no change (already
  force-fits). Validated: default-chain headless gen (4096 bricks),
  GUI smoke on every iteration, user tested in app.
