# Release candidates (two VMs, one repo)

Two native build machines: a Linux VM and a Windows VM. Tags are the
single source of truth — both VMs build the **same tag**, never "main at
some moment". Binaries never enter the repo (gitignored); they attach to
a GitHub release. No cross-compiling: each OS builds natively.

## Prerequisites (once per machine)

- Same Odin nightly on both VMs (`odin version` must match — toolchain
  drift has broken the build before). Record both strings in every RC.
- `gh` authenticated (`gh auth login`).
- Windows: Git Bash (ships with Git for Windows) + MSVC Build Tools
  (provides `link.exe`; Odin finds it via `vswhere`).
- Clean checkout: release builds come from a fresh `git checkout <tag>`
  so no local edits sneak into the binaries.

## Cut an RC

All commands run from the repo root. `X.Y.Z` is the version in `VERSION`.

**0. Version bump (before tagging, via PR to `main`).**
Edit the `VERSION` file, merge, then confirm it stamps correctly:

```bash
git checkout main && git pull
cat VERSION   # must read X.Y.Z
```

**1. Tag and push (either VM).**

```bash
git tag vX.Y.Z-rcN && git push origin vX.Y.Z-rcN
```

**2. Build on EACH VM from the tag.**

```bash
git fetch origin && git checkout vX.Y.Z-rcN
export PATH="$PATH:/c/odin"   # Windows only (odin location)
odin check hm2bls
```

Linux:

```bash
odin build hm2bls -out:hm2bls-X.Y.Z-linux
odin build hm2bls/cli -out:hm2bls-cli-X.Y.Z-linux
```

Windows (Git Bash):

```bash
odin build hm2bls -out:hm2bls-X.Y.Z-windows.exe
odin build hm2bls/cli -out:hm2bls-cli-X.Y.Z-windows.exe
```

**3. Parity (each VM).** Hashes must match exactly — generation is
deterministic (no timestamps or host info in the save). A mismatch stops
the RC: it is a real bug, not noise.

```bash
bash scripts/parity.sh hm2bls/hm2bls-cli-X.Y.Z-linux    # or -windows.exe
```

**4. Smoke + structure (each VM).**

```bash
bash scripts/savecheck.sh /tmp/opencode/parity.bls
bash scripts/smoke.sh hm2bls-X.Y.Z-linux 8              # or -windows.exe
```

`smoke.sh` needs GL: headless/VM consoles without it fail correctly-red.
Mesa llvmpipe (`opengl32.dll` beside the exe, testing only) is an
accepted stand-in — note it in the release notes.

**5. Publish the RC (either VM).**

```bash
gh release create vX.Y.Z-rcN hm2bls-X.Y.Z-* hm2bls-cli-X.Y.Z-* \
  --title "vX.Y.Z-rcN" --notes "…"
```

Notes template (fill every field):

```text
Odin:   <linux `odin version`> / <windows `odin version`>
Parity: <sha256, identical on both — paste once, state both>
Smoke:  <Linux: pass/fail + GL> / <Windows: pass/fail + GL/llvmpipe>
GUI:    <eye-test verdict, verbatim, or "not yet">
Known issues: <…>
```

**6. Test, then promote or iterate.**

- Pass → the RC binaries **become** the release: tag `vX.Y.Z` at the
  identical commit (never rebuild for "final") and
  `gh release edit vX.Y.Z-rcN --draft=false`, or retitle.
- Fail → fix on a branch, merge to `main`, cut `rcN+1`.

## Asking the agent

On either VM, a single instruction suffices — the agent knows this file:

> "Cut rc1 for 0.1.0" — tags, builds, parity, smoke, draft release.
> "Check parity for v0.1.0-rc1" — build-at-tag + `parity.sh` only.
> "Promote v0.1.0-rc1 to final" — retag + undraft, no rebuild.

The agent never merges PRs and never force-pushes tags. Merging release
PRs and accepting a final release are human calls.
