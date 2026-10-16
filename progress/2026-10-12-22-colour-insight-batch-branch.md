2026-10-12 (39): colour insight batch (branch feat/colour-insight,
  merged to main, 786d6d0): grouped colorset parser (DIV columns,
  mirrors flat loader, proven headlessly 5 groups/36 slots); palette
  overlay bottom-left of the 3D viewport (Pal toggle default on, empty
  groups skipped, too-small pane hides it); coverage + top-3 dominants
  from the worker mapping (2-colour map → 2 slots, correct borders);
  raw twin mesh prebuilt in the worker with own buffers (no double-free,
  instant Raw swap, mapped fallback); twin VAOs confirmed side by side
  in smoke logs. Validated: check clean, build ok, headless groups +
  coverage + raw + sum invariant, GUI smokes clean, user approved all
  three in-app. Branch deleted; main clean.
