# scripts/ — repeatable commands only (third-time rule, AGENTS.md §13.11)

One line per script. Read this before retyping any multi-step command.
Paths are relative to the project root; most live here, stragglers elsewhere.

| script | does |
|---|---|
| `check.sh` | `odin check` + forbidden-artifact scan (`--build` also builds) |
| `savecheck.sh` | `.bls` structure per AGENTS.md §4 |
| `smoke.sh` | run the GUI binary briefly, scan the log for errors |
| `runlog.sh` | run CMD to LOGFILE, keep the true exit code |
| `parity.sh` | cross-OS check: fixed `gen` from shipped resources + sha256 |
| `cross-windows.sh` | cross-compile the Windows GUI+CLI from Linux |
| `build-raylib-win.sh` | static-CRT (`/MT`) raylib 6.2 lib for the cross-built GUI |
| `check-win-wine.sh` | wine+Xvfb gate: CLI version/parity hash/savecheck + GUI smoke |
| `release.sh` | build+verify+package a release (dry run; `--publish`; `--final`) |
