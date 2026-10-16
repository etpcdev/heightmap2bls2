2026-10-16 (fix/docs-verify-gates, PR): workflow rules written up in
  AGENTS.md from the retrospective: fixed pre-PR gate (§17 items 1–4,
  eye-test verdict verbatim in PROGRESS + PR body), PR regressions
  section with explicit user approval for anything red/unverified
  (full-coverage suite deliberately not required, §13 item 10),
  repro-before-fix (§13 item 8), proof-assert discipline (§13 item 9),
  pre-commit gate (log-to-file + `$?`, no eye_bin/smoke_*/.tmp_*
  artifacts), contract timing alongside shape (§17), `pkill -x`
  trap (§15). Validated: docs-only, `odin check` unaffected.
