# Contributing

Thanks for wanting to help. Short version: **branch → build → prove → PR →
human merges.** This page covers what a person needs; the exhaustive rules
(and the reasons behind them) live in [`AGENTS.md`](AGENTS.md).

If you use an AI/LLM agent on this repo, point it at `AGENTS.md` first. It is
written for that purpose and contains the full constraints and testing
contract. Humans are welcome to read it too.

---

## Set up

- **Odin** `dev-2026-12-nightly:709b1cf` (the syntax differs from older Odin;
  see the style notes below).
- **Linux**: the GUI needs X11/GL **development** packages to link
  (`libx11-dev libgl-dev libxrandr-dev …`).
- **Windows**: the standard Odin + MSVC toolchain install. Cross-compiling
  the Windows binaries from Linux is documented in `AGENTS.md` §2 and wrapped
  by `scripts/cross-windows.sh`.

```sh
odin check hm2bls                          # fast type check
odin build hm2bls -out:hm2bls/hm2bls       # GUI
odin build hm2bls/cli -out:hm2bls/hm2bls-cli
./hm2bls/hm2bls                            # run from anywhere
```

Binaries built this way are gitignored; never commit them.

---

## How the code is organised

| path | role |
|---|---|
| `hm2bls/utils/` | all conversion logic: pipeline, BLS writer, colourset, colour mapping, heights, bricks, biomes, presets. **No GUI dependencies** — this is what the CLI and the headless tests exercise. |
| `hm2bls/gui/` | raylib shell: widgets, panels, paint editor, preview worker, native dialogs, fonts. |
| `hm2bls/cli/` | headless driver (`gen`, `make`, `paint`, `biomes`); mirrors the GUI settings. |
| `hm2bls/asset2bls/` | procedural flora/props built from bricks. |
| `scripts/` | repeatable commands, indexed in `scripts/README.md`. |
| `docs/` | `cli.md`, `gui-layout.md`. |
| `brickpacks/` | Blockland add-ons the non-default presets need (also shipped in releases). |
| `testdata/` | two tiny real saves used as format ground truth. |

---

## The rules that actually matter

1. **Odin only.** Vendor packages from the Odin SDK are fine; no new
   third-party dependencies, no Python/Node runtime.
2. **Keep `utils/` GUI-free.** New conversion behaviour goes there and is
   testable through `hm2bls-cli`, not only by clicking.
3. **A `.bls` must load in game.** Invariants: exact header line, description
   count, exactly 64 palette lines, one `Linecount N`, 12 fields after the
   `"` in every brick line, **CRLF** endings. `scripts/savecheck.sh <file>`
   checks all of them — run it on any output you touch.
4. **Determinism.** Same inputs → byte-identical output. The 128×128 parity
   map is the regression anchor:
   ```sh
   scripts/parity.sh hm2bls/hm2bls-cli 128   # expect 1cb4e87b…
   ```
   A mismatch is a real bug, not noise. Deliberate output changes are called
   out in the PR and this hash is updated with proof.
5. **Coordinates.** Image columns run **opposite** world +X (that is why the
   generator mirrors the grid once). Read `AGENTS.md` §5 before touching
   positions, wedges or angles.
6. **Prove it.** Every fix needs a reproducible check — a CLI run, a hash, a
   savecheck, or an in-game screenshot for visual work. Prefer invariants
   (determinism, byte equality, savecheck) over hand-picked expected values.
7. **Scripts for repeats.** The third time you type a command, put it in
   `scripts/` and add a line to `scripts/README.md`.
8. **Docs move with the code.** Behaviour/convention changes update
   `AGENTS.md`; shipped work also updates the `ROADMAP.md` line in the same
   commit.

### Odin syntax quick hits (this toolchain)

- Boolean operators are `!`, `&&`, `||` — `not`/`and`/`or` are gone.
- Constants: `NAME :: value` (no type, no `=`); no `const` keyword.
- One declarator per line with trailing commas: `a: int,` / `b: string,`.
- Struct fields have no defaults — set them in the constructor.
- Composite literals: `rl.Image{...}`, positional for C structs.
- `odin check hm2bls` after every slice; `odin build` for the real thing.

---

## Workflow

- `main` must always build and generate valid saves.
- Work on a short-lived branch: `feat/<name>`, `fix/<name>`, `chore/<name>`.
  Sync before branching, rebase rather than merge `main` into your branch.
- Open a **PR** with the template (`What`, `Proofs`, `Regressions`). PRs are
  merged by a human — don't self-merge, and don't force-push `main`.
- If a PR is stacked on another branch, say so in the body; bases that merge
  out from under a stacked PR cause missing commits, so merge bottom-up and
  retarget explicitly.
- Commit messages: one line summary in the imperative, a body explaining the
  why and the proof. Never commit a red tree.

### Before you open the PR

```sh
scripts/check.sh --build                 # type check + build + artifact scan
scripts/savecheck.sh <generated.bls>     # on every affected output
scripts/smoke.sh <gui-binary> 45         # for GUI changes
```

Windows-affecting changes should also pass:

```sh
scripts/build-raylib-win.sh              # once per Odin install
scripts/cross-windows.sh                 # Windows GUI + CLI (static exe)
scripts/check-win-wine.sh                # parity hash, savecheck, GUI smoke
```

Releases are cut with `scripts/release.sh` (dry run by default,
`--publish` to upload, `--final` for a non-prerelease). See `AGENTS.md` §17.

---

## Reporting issues

Open a GitHub issue with:

- version (the GUI title bar or `hm2bls-cli --version`), platform, and branch/commit if relevant,
- what you did, what you expected, what happened,
- the generated `.bls` and the input images when shareable (they make orientation/
  colour bugs reproducible),
- the console log lines around the failure.

Thanks!
