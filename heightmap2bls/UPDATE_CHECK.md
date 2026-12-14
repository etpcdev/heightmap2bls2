# Opt-in update check

Design record for the once-per-launch release check (branch `scratch/update-check`).
User-facing docs live elsewhere (main agent owns README/docs); this file captures
the decisions, seams, and proofs so integration and review do not have to reverse
engineer them.

## Behaviour

- **Opt-in, off by default.** `Settings.update_check` is an `int` appended at the
  end of the struct: `0 = Unasked`, `1 = Enabled`, `2 = Disabled`. Unknown values
  map back to `Unasked`. `SETTINGS_VERSION` stays `1`.
- **First boot / upgrade / factory Reset prompts once.** On startup, if the mode
  is `Unasked`, a modal asks whether the app may check GitHub for a newer release
  on launch. It states that the only network information is GitHub seeing the
  caller's IP address and the `User-Agent: hm2bls2/<version>` header.
  - `Enable` persists `1` and starts the check immediately (still exactly one
    request this launch).
  - `No thanks` persists `2`.
  - `Esc` / click outside = `No thanks` (`2`). The prompt must never nag; the
    safe default is off.
- **Changing your mind:** Help (`F1`) has a new **Update** section with a
  toggle button (`Turn update check on/off`) that persists the new choice right
  away. Enabling there launches the check if this launch has not already made
  one. The same section shows the last result (up to date / no response /
  update available + version + release URL) and provides **Open page**
  (`rl.OpenURL`) and **Copy link** (`rl.SetClipboardText`).
- **Factory Reset returns to `Unasked`.** `reset_settings_keep_images` uses
  `apply_factory_defaults`, so Reset persists `0`; the consent prompt appears on
  the next launch. It is not re-opened in the current session.
- **Old config/preset files** have no `update_check` field and therefore load as
  `0 = Unasked`: upgrading intentionally asks once. Named presets also carry
  the mode; loading an old preset resets it to `Unasked` (next launch asks).
- **Exactly one check per launch when Enabled.** `App.upd_started` is per
  process; toggling off/on in Help cannot trigger a second request. Unasked and
  Disabled never call the fetch seam at all (zero requests; unit-tested).
- **Silent failure.** Offline, DNS, TLS, timeout, non-200, malformed JSON and a
  missing `tag_name` all produce no status change, no banner, no modal, and no
  retry. Failures are visible only as a neutral line in Help > Update after a
  check was attempted (`Last check: no response (failures stay silent).`).
- **Newer release is non-intrusive.** When a newer stable tag is found:
  - footer status becomes `update X.Y.Z available - see Help > Update`;
  - a 28 px strip appears over the bottom-right corner of the preview area:
    `Update X.Y.Z available | Open | Copy | x` (Open uses `rl.OpenURL`, Copy
    uses `rl.SetClipboardText`, `x` dismisses it for this session).
  - Help > Update shows the version, current build, full release URL, and
    Open/Copy buttons.
  - Nothing steals focus, opens a modal, or cancels/blocks Generate.
- **Pre-release tags are ignored** even though `/releases/latest` already
  excludes them. `draft: true` is also ignored.

## HTTP/TLS approach

`hm2bls/utils/http.odin` implements a minimal HTTPS GET using only Odin's
standard library:

- `core:net` TCP dial to port 443.
- `core:crypto/tls` `client_handshake` with `store = nil`, which verifies
  against the OS root store through `core:crypto/cert_store`
  (`/etc/ssl/certs` / `SSL_CERT_FILE` on Linux; Win32
  `CertGetCertificateChain` on Windows). No bundled CA file, no skip-verify.
- Request:
  ```
  GET /repos/etpcdev/heightmap2bls2/releases/latest HTTP/1.1
  Host: api.github.com
  User-Agent: hm2bls2/<app_version()>
  Accept: application/vnd.github+json
  Accept-Encoding: identity
  Connection: close
  ```
- `SO_RCVTIMEO` / `SO_SNDTIMEO` are set to 5 s on the TCP socket before the
  handshake, plus a 5 s wall-clock deadline around the read loop. DNS/connect
  remain OS calls; they run on the worker thread so the UI never waits.
- Bounded read (2 MiB raw), single response, no redirect following (non-200 is
  silent), `Content-Length` and `Transfer-Encoding: chunked` supported, no
  compression (identity requested). `http_parse_response` / `http_dechunk` are
  pure and unit-tested with fixtures.
- **Why not `vendor:curl`:** the Windows libcurl static libs/sources are not
  staged in this Odin install (`vendor/curl/lib/` is empty, `curl.odin` expects
  `lib/libcurl.lib`, brotli, zstd, nghttp2), and a DLL/libcurl dependency would
  violate the single self-contained exe rule. The stdlib TLS client adds only
  OS-shipped Windows DLLs (`WS2_32.dll`, `CRYPT32.dll`, `DNSAPI.dll` via net/cert_store).

## Files

- `hm2bls/utils/semver.odin` — strict `[v]N[.N[.N]]` parse + compare; stable
  outranks prerelease; invalid input leaves "not newer" defensively.
- `hm2bls/utils/http.odin` — TLS GET, response/chunk parsing.
- `hm2bls/utils/update.odin` — URL/UA, `Update_Mode`, gated fetch seam
  (`Update_Fetch` so tests count calls), JSON parse, outcome ownership.
- `hm2bls/utils/update_test.odin` — 6 unit tests (`odin test hm2bls/utils`).
- `hm2bls/utils/presets.odin` — `Settings.update_check` appended.
- `hm2bls/gui/update.odin` — worker, polling, consent modal, result banner,
  Help > Update section draw + click.
- `hm2bls/gui/help.odin` — Update section entry/wiring.
- `hm2bls/gui/gui.odin` — small hooks: App fields, settings conversion, factory
  default, startup launch, poll, modal input/draw priority, Esc/F1/Tab guards,
  banner draw, worker shutdown.

## Proofs run

- `odin check hm2bls`
- `odin test hm2bls/utils` — semver cases (`1.0.10 > 1.0.9`, `v` prefix, equal,
  older, prerelease ignored, invalid), JSON tag/URL parse, prerelease/draft
  guard, gating fake-fetch call count (0 for Unasked/Disabled, 1 for Enabled),
  once-per-launch predicate, offline/404/timeout silent outcomes, HTTP
  Content-Length/chunked/non-200/truncated parsing, User-Agent string.
- Live probe against `https://api.github.com/repos/etpcdev/heightmap2bls2/releases/latest`
  (Linux, real network): parsed `tag_name v0.1.0`, equal to current `0.1.0`,
  no false "newer". A temporary `VERSION=0.0.1` build advertised `0.1.0`
  (banner, status, Help URL) and `VERSION` was restored before commit.
- GUI under private Xvfb (`:117`/`:118`): first-boot prompt screenshot, Enable
  persists `update_check: 1`, outside click/Esc-equivalent persists `2`, Help
  Update section shows live "Up to date (0.1.0)" and toggle persists `2`,
  temporary older-version build showed the banner + Help URL.
- Windows: `scripts/cross-windows.sh` builds both exes and the self-contained
  check passes (OS DLLs only); `SMOKE_DISPLAY=:119 scripts/check-win-wine.sh`
  prints all `ok:` (CLI version, parity hash, savecheck 7/7, GUI smoke).

## Known gaps / notes for integration

- **CLI import graph:** `hm2bls/utils` now includes `http.odin`/`update.odin`, so
  the Windows CLI's import table gains `WS2_32.dll`/`ole32.dll`/`SHELL32.dll`
  (still OS DLLs, still single exe). If AGENTS §2's "CLI only
  kernel32/bcrypt/ntdll" must stay literal, move the HTTP/update code into a
  separate package imported only by the GUI and its tests.
- **CLI settings round-trip:** `opts_to_settings` leaves `update_check` at 0, so
  `hm2bls-cli --save-settings` writes `"update_check": 0` (Unasked). If the CLI
  should preserve an existing mode, add it to `Gen_Opts` / the conversion.
- **Windows live network was not exercised under wine** (only build + wine
  smoke/parity). The TLS path relies on `cert_store` Win32 chain verification;
  a real-Windows launch with Enable is the remaining runtime check.
- **DNS/connect timeout** is bounded only by the OS resolver/socket behaviour;
  the 5 s timeouts cover handshake/read/write and the request runs off the UI
  thread, so even a slow DNS lookup cannot freeze the app (exit joins the
  worker, so a pathological resolver could delay quit).
- `App` saves `last.json` on toggle/consent via the existing `preset_save_last`;
  no separate config file was introduced.
