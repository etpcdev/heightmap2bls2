2026-10-14 (59): paint I/O + moisture follow-ups (branch
  feat/png-fast, merged to main): PNG exports force filter None +
  level 1 via declared stb globals (no vendor change, same both
  platforms) — 4033 png 3.1 → 1.8s AND file 45 → 35MB; pixels proven
  identical (level-8 vs fast PNGs gen byte-identical saves, rerun
  deterministic). Moisture PMAX 24 → 12 (output-changing, kept on
  user eye-test: "looks fine, a lot faster") — moisture 2.1 → 1.2s.
  4033 wall now ~4.4s (~73% off the 16.3s baseline). Branch deleted;
  main clean.
