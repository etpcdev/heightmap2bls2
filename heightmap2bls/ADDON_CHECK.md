# Add-on dependency check (P3)

Status: implemented on `scratch/addon-check` (advisory check, no pipeline
changes). Code: `hm2bls/utils/addons.odin` (pure check + root derivation),
`hm2bls/cli/addoncheck.odin` (CLI + fake-root selftest),
`hm2bls/gui/addons.odin` (cached App report + Help > Add-ons renderer),
call sites in `gui/gui.odin`, `gui/generate.odin`, `gui/help.odin`.

## Goal / acceptance

Read the Blockland `Add-Ons/` folder and warn when the chosen brick preset's
pack is missing. Acceptance: **Mini without its pack warns before Generate;
nothing changes when the pack is present.**

The check is a warning, not a gate:

* `preflight()` / `can_generate()` are unchanged — Generate still runs and
  writes the save (bricks will simply be missing in game until the pack is
  enabled).
* When the Blockland root is unknown the app stays completely silent (the
  factory Colorset/Output paths are not inside a game folder).
* The Default preset needs no add-on and never warns.

## Preset → add-on mapping

| Preset | Required packs (release zips) | Accepted Add-Ons entries (case-insensitive, folder or `.zip`) |
|---|---|---|
| Default | none | — |
| Mini | `Brick_4n8brickH.zip` | `Brick_4n8brickH` |
| MiniTall | `Brick_4n8brickT.zip` | `Brick_4n8brickT` |
| ModTer Layered / Full | `Brick_ModTer_BasicPack.zip`, `Brick_ModTer_RampsPack.zip`, `Brick_ModTer_4xPack.zip` | each canonical `Brick_ModTer_*Pack`, plus no-`Brick_` alternates `ModTer_BasicPack`, `ModTer_RampsPack`, `ModTer_4xPack` |

All mapping lives in one table in `utils/addons.odin`
(`preset_addon_defs`).

**ModTer built-in:** current Blockland ships ModTer built-in (README preset
table). Blockland's shipped base-game content lives under `<root>/base/`, so
a root containing a `base/` directory (case-insensitive) satisfies the whole
ModTer family without any Add-Ons entry. Mini/MiniTall are never built-in
and always inspect `Add-Ons/`.

## Root discovery

The app already knows the Blockland root through the two paths BL Root fills
in (no new Settings field, old presets stay compatible):

* Colorset: `<root>/config/server/colorSet.txt` → root is three levels up;
* Output: `<root>/saves/<name>.bls` → root is two levels up.

`blockland_root_from_paths` tries both, tolerates mixed-case folder names
and both path separators, requires the derived root directory to actually
exist, and prefers the candidate that contains an `Add-Ons/` folder when the
two point at different existing roots. Anything else is unknown
(`root_known = false`) and the check is quiet.

## Detection rules

* `Add-Ons/` itself is found case-insensitively under the root (and its real
  case-preserving name is shown in Help/CLI).
* Inside `Add-Ons/`, a directory entry or regular `.zip` file matches when
  its stem equals an accepted name with `strings.equal_fold`. Other files
  (`.txt`, `.blp`, etc.) are ignored.
* A root derived from the app paths but without `Add-Ons/` is reported as
  `Add-Ons folder missing` (still a warning, not a block).
* No zip contents are opened; presence is what the game's loader needs and
  what we can prove from filenames/folders alone. Disabled-but-present add-on
  zips therefore count as present (see Gaps).

## GUI integration

* `App.addon` caches `hm.Addon_Report`; `addon_refresh` rebuilds it only when
  `preset|cs_path|out_path` changes (no per-frame filesystem scan), and frees
  it in `app_free`.
* **Before Generate:**
  * amber `add-on missing: ...` line directly under the preset buttons
    (visible where the pack is chosen);
  * same warning through `first_run_hint` in the setup-hint row under the
    file rows;
  * Help gains an **Add-ons** section with the rules plus live status for the
    current preset: root, Add-Ons folder, per-pack `present (entry)` /
    `MISSING` / `built-in`, and the warning line.
* **Generate press:** still succeeds; `Gen_Job` snapshots the warning and
  `gen_finish` puts it first in the amber status line
  (`add-on missing: ... - <normal status>`).
* When the pack is present/built-in/root unknown, none of the warning UI is
  drawn and layout/status are byte-for-byte the old behaviour.

## CLI

`hm2bls-cli addoncheck [--root DIR | --cs FILE --out FILE] [--preset NAME]`
prints the report (preset, required packs, root, Add-Ons folder, each pack
state) and exits:

* `0` no warning (packs present, built-in, Default, or unknown root);
* `1` missing-pack / missing-Add-Ons warning;
* `2` usage error.

`--selftest` builds temp fake roots and runs the acceptance matrix without
touching the pipeline.

## Proofs (2026-12-14)

* `odin check hm2bls` / `odin build hm2bls` / `odin build hm2bls/cli` clean.
* `hm2bls-cli addoncheck --selftest`: **PASSED (36 checks)** covering:
  Default quiet; Mini missing warns; Mini zip present quiet; folder form +
  mixed case; `.txt` ignored; `.ZIP` uppercase extension; MiniTall case;
  ModTer all three mixed-case folder/zip/alias with lower-case `add-ons/`;
  ModTer partial names missing zip; `base/` built-in quiet for ModTer but
  Mini still warns; built-in without Add-Ons; unknown root quiet; root
  derived from mixed-case `Config/Server/colorSet.txt` and `Saves/map.bls`;
  output-only derivation; non-game paths and missing root dir stay unknown.
* Manual CLI cases on `/tmp/opencode` fake roots confirmed exit codes 0/1 and
  report text (absent/present/built-in/Default).
* No-output-change proof: fixed 128×128 `gen` from shipped resources still
  hashes `1cb4e87b455eb70a1fab8085db9f77718981ed22913078caf897a5d3f990d298`
  (same as `scripts/check-win-wine.sh` expected Linux hash); `savecheck.sh`
  passes 7/7. Pipeline/generate code was not modified.
* GUI smoke (`scripts/smoke.sh hm2bls/hm2bls-gui 8`) clean; private Xvfb
  runs with fake last-session settings produced screenshots for:
  Mini missing pack (amber hint + scrolled preset warning + amber status
  after a successful Generate that still wrote `map.bls`), Help > Add-ons
  showing `MISSING`, and pack present (no warning, layout unchanged).
  Interaction used slow mousedown/mouseup because raylib buttons trigger on
  release.

## Known gaps / non-goals

* No `Add-Ons/cache.db` (or other enabled-state) parsing: a present `.zip`
  or extracted folder counts as installed even if disabled in game.
* Built-in ModTer is inferred from `<root>/base/` (the shipped Blockland
  base content folder), not by inspecting brick datablocks inside the game.
* Zip contents are not validated (corrupt/empty zip with the right name
  still counts as present).
* Root resolution only knows the two BL Root-derived path shapes; a custom
  colorset/output outside `config/server/` or `saves/` is treated as unknown
  (quiet) rather than guessed.
