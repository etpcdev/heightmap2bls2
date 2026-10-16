2026-10-12 (32): exe-relative resources + preset labels (branch
  feat/exe-relative-res, merged to main, 57ff3ae): launching from any
  CWD broke all defaults (paths were CWD-relative). new_app now resolves
  the project root from os.args[0] (exe dir, else its parent — binary may
  sit beside AGENTS.md or in hm2bls/) and builds absolute resource paths;
  proven from / and hm2bls/. Preview clicks moved above the empty-slot
  early return (dead slots still open the picker). Root buttons relabelled
  BL Root (wider). Preset rows got real label bands (Default + 4n8 over
  Mini/MiniTall, ModTer line; in-gap labels overlapped at 16px font —
  measured, then banded with 4px clear, funded by slimmer Generate/timer).
  Load failures stamp loaded=path (no more per-frame stb error spam).
  Validated: multi-CWD launches, GUI smoke, user confirmed in app.
