# scripts/ — repeatable commands only (third-time rule, AGENTS.md §13.11)

One line per script. Read this before retyping any multi-step command.
Paths are relative to the project root; most live here, stragglers elsewhere.

| script    | path                  | does                                              |
|-----------|-----------------------|---------------------------------------------------|
| check.sh  | scripts/check.sh      | odin check + forbidden-artifact scan (`--build`)  |
| savecheck | scripts/savecheck.sh  | .bls structure per AGENTS.md §4                   |
| smoke.sh  | scripts/smoke.sh      | run GUI binary, scan log for errors               |
| runlog.sh | scripts/runlog.sh     | run CMD to LOGFILE, keep the true exit code       |
| parity.sh | scripts/parity.sh     | cross-OS check: fixed gen from shipped resources + sha256 |
| cross-windows.sh | scripts/cross-windows.sh | cross-compile Windows GUI+CLI from Linux (`-windows-sdk-root`) |
| build-raylib-win.sh | scripts/build-raylib-win.sh | static-CRT (/MT) raylib 6.2 `.lib` for the cross-built GUI |
| check-win-wine.sh | scripts/check-win-wine.sh | wine+Xvfb gate: CLI version/parity hash/savecheck + GUI smoke |
| release.sh | scripts/release.sh | build+verify+package a release (dry run; `--publish`; `--final` for vX.Y.Z) |
