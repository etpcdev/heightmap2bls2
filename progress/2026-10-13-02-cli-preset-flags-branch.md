2026-10-13 (55): CLI preset flags (branch feat/cli-settings,
  merged to main): `--settings` loads a GUI Settings JSON (preset NAME
  via the shared presets dir, or direct path) as the flag base, explicit
  flags winning via two-pass parse; `--save-settings` writes final opts
  back (GUI-compatible JSON). Caught own segfault first: `delete` on a
  temp-allocator arg slice. Validated: save→load round-trip byte-identical,
  flag-over-preset precedence, named-preset resolution, bad-load exit 2,
  make parity, GUI check clean. Branch deleted; main clean.
