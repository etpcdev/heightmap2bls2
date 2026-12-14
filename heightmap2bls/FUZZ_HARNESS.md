# Fuzz / property harness (`hm2bls-cli fuzz`)

Design note for `hm2bls/cli/fuzz.odin`. Roadmap P3 Batch B: random
settings/grids must produce a valid `.bls` or a clean error, never a crash
or malformed line.

## Usage

```
hm2bls-cli fuzz [--iters N] [--seed S] [--size N] [--skip K] [--flags N] [--keep] [--verbose]
```

- `--iters N` — main random cases (default 3000).
- `--seed S` — base seed (default 1). Iteration `i` derives an independent
  case seed from `(seed, skip + i)`, so a failure reproduces with
  `fuzz --seed <base> --skip <iter> --iters 1`.
- `--size N` — maximum map dimension, 1..128 (default 48). Larger sizes make
  each case slower; the default keeps 3000 cases under ~10 s.
- `--skip K` — start iteration (repro).
- `--flags N` — CLI flag-parser fuzz cases (0 = auto: `min(150, max(20, iters/20))`).
- `--keep` — keep the temp dir (`<tmp>/hm2bls_fuzz_<seed>_<skip>`) for inspection.
- `--verbose` — print every case plus its run time and pipeline status.

Exit code 0 = every case passed, 1 = at least one failure, 2 = usage/temp-dir
error. The temp dir (under `$TMPDIR`, else `/tmp/opencode`, else `/tmp`) is
removed at the end unless `--keep`. Each case writes `last_case.txt` before
running, so a hard crash still names its seed/settings; failing saves are
copied to `fail_<iter>.bls` before cleanup.

## What is randomized

- **Presets**: default / mini / minitall / layered / full.
- **Sizes**: tiny/odd table (1x1, 1x2, 2x1, 3x1, 5x7, 17x13, 33x31, ...) and
  uniform random 1..max_size; colormaps sometimes differ from the heightmap.
- **Heightmaps**: constant, gradient, random, stripes, extreme 0/max,
  checker; 25% written as 16-bit grayscale PNGs (`save_image_png16`).
- **Colormaps**: 1..6 colour palettes, alpha variety, per-pixel noise,
  two-colour extremes.
- **Coloursets**: valid 1..64 entries (float / 0-255 int / mixed, DIV headers,
  blank lines); malformed: empty, DIV-only, 65 colours, garbage text, NaN/Inf,
  negative/out-of-range, 3-field lines, binary garbage, missing file.
- **Settings**: max_z (0..120, plus absurd 1e9..2e9), step (1/2/3/5/15 plus
  0/negative/huge), ground / gapfill / optimize / owner / wedges, flora +
  density, ModTer cell size + granularity (valid set plus invalid values) and
  smoothing 0..20 (plus out of range), random print names, block IDs.
- **Malformed paths**: missing / directory / garbage / empty heightmap,
  colormap, colourset and output paths; output nested in missing dirs,
  output path is a directory, empty output path.
- **Invalid settings mutations**: negative and oversized target dims,
  out-of-domain ModTer knobs, out-of-range flora density/biome, print names
  with spaces/quotes/newlines/control bytes.
- **Make path**: procgen + paint + generate with random recipe/size/seed/
  erosion/sea plus the same generation opts.
- **CLI flags**: random token streams through `parse_gen_flags` (valid toggles,
  flag/value pairs, unknown flags, missing values) plus malformed settings
  JSON through `load_settings_ref` / `setup_opts`.

## What is asserted per case

1. **No crash**: any panic aborts the process; `last_case.txt` identifies it.
2. **Success**: the `.bls` passes `validate_bls` (stricter than
   `scripts/savecheck.sh`):
   - exact header, description count + lines, 64 palette lines with finite
     0..1 values, `Linecount B`;
   - brick count == B and >= 1, exact `+-OWNER <int>` parity with the owner
     setting;
   - CRLF-only endings with a trailing CRLF;
   - strict 12-token brick line (empty print = token 6 empty), fixed-decimal
     `x/y` (2 dp, non-negative) and `z` (1 dp), finite, angle 0..3,
     baseplate 0, colour 0..63, fx range and ray/collision/render 0/1, no
     quote/control bytes in fields.
3. **Failure**: non-empty error status, no partial output file left behind.
4. **Cleanup**: outputs removed and confirmed gone; temp dir removable.
5. **Determinism**: every 32nd valid case is rerun and must be byte-identical.
6. **Validator self-test**: a minimal good save must pass and 12 corrupted
   variants (missing/extra OWNER, NaN/out-of-range palette, short brick,
   space/quote print, colour/angle range, LF-only, bad header) must fail.

Valid cases must succeed; malformed paths must fail; malformed coloursets and
out-of-domain settings may do either as long as the output is valid (or the
error clean).

## Bugs this harness found (fixed in `utils/`)

1. Negative / mixed-sign target dims panicked in `load_image_rgba`
   (`make([]u8, negative)`) and oversized target dims allocated before the
   `MAX_PIXELS` guard.
2. ModTer print names containing spaces/quotes/control bytes produced
   malformed brick lines (or a corrupted print field).
3. Coloursets with NaN/Inf or negative channels emitted `NaN`/negative palette
   values into the save.
4. `flora_water` allocated an O(height-span) histogram, panicking on temp
   allocation failure with absurd `Max height` + flora enabled.
