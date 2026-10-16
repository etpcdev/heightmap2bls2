2026-10-12 (35): JSON presets + session restore (branch feat/presets,
  merged to main, dac405e): `utils/presets.odin` (Settings struct,
  pretty JSON via core:encoding/json, sanitize/no-traversal names,
  recursive mkdir, sorted list minus reserved last, version-checked
  load); GUI preset strip in the preview header (dropdown + name box +
  Save/Del/Reset, wraps to two rows when the editor is docked);
  dropdown lists Default + saved, auto-loads on select, modal to
  presses (fixed a click-through that opened file dialogs under menu
  entries), Esc closes first; Reset restores factory defaults
  (extracted to apply_factory_defaults, shared with new_app);
  last.json autosaved on Generate + exit, silently restored on launch;
  presets/ gitignored. Validated: check clean, build ok, headless
  round-trip (all fields, sanitize, corrupt/missing fail clean,
  sorted list, delete), GUI smokes clean, user tested Save + dropdown
  select in-app. Branch deleted; main clean.
