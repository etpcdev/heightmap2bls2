#!/usr/bin/env bash
# Verify the cross-built Windows exes on the Linux host (wine + Xvfb).
# Usage: scripts/check-win-wine.sh [cli.exe] [gui.exe]
# Exit 0 only when: CLI runs, its save is byte-identical to the known Linux
# hash, savecheck passes, and the GUI runs a clean headless smoke.
# Needs: scripts/cross-windows.sh output, wine (Debian: wine64), Xvfb.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

CLI="${1:-hm2bls/hm2bls-cli.exe}"
GUI="${2:-hm2bls/hm2bls.exe}"
# Same fixed generation as scripts/parity.sh; this hash is the Linux build's.
EXPECT_SHA="1cb4e87b455eb70a1fab8085db9f77718981ed22913078caf897a5d3f990d298"

WINE="${WINE:-}"
if [ -z "$WINE" ]; then
	for w in wine64 wine; do
		if p="$(command -v "$w" 2>/dev/null)"; then WINE="$p"; break; fi
	done
fi
[ -n "$WINE" ] || WINE="/usr/lib/wine/wine64"   # Debian ships no shim
[ -x "$WINE" ] || { echo "FAIL: no wine at '$WINE' (Debian: apt install wine64)"; exit 1; }
command -v Xvfb >/dev/null 2>&1 || { echo "FAIL: no Xvfb (Debian: apt install xvfb)"; exit 1; }
for f in "$CLI" "$GUI"; do [ -f "$f" ] || { echo "FAIL: missing $f (run scripts/cross-windows.sh)"; exit 1; }; done

TMPD="${TMPDIR:-/tmp}/opencode"
mkdir -p "$TMPD" || exit 1
fail=0
say() { if [ "$2" = 0 ]; then echo "ok: $1"; else echo "FAIL: $1"; fail=1; fi; }

# wine maps the filesystem root to Z:, so pass Windows-shaped absolute paths.
zwin() { printf 'Z:%s' "$(printf '%s' "$1" | tr '/' '\\')"; }

echo "== CLI --version"
"$WINE" "$CLI" --version 2>&1 | tr -d '\r' | tail -1

echo "== CLI generate (wine)"
RES="$ROOT/hm2bls/resources"
OUT="$TMPD/parity_win.bls"
rm -f "$OUT"
WINEDEBUG=-all "$WINE" "$CLI" gen \
	--hm "$(zwin "$RES/heightmap_gradient.png")" \
	--cm "$(zwin "$RES/canvas_1024.png")" \
	--cs "$(zwin "$RES/colorset_default.txt")" \
	--out "$(zwin "$OUT")" --w 128 --l 128 2>&1 | tr -d '\r' | tail -1
[ -f "$OUT" ]; say "wine CLI wrote $OUT" "$?"

SHA="$(sha256sum "$OUT" 2>/dev/null | awk '{print $1}')"
[ "$SHA" = "$EXPECT_SHA" ]; say "sha256 == Linux build" "$?"
[ "$SHA" = "$EXPECT_SHA" ] || echo "     got: ${SHA:-<none>} want: $EXPECT_SHA"

echo "== savecheck (wine output)"
bash scripts/savecheck.sh "$OUT" >"$TMPD/savecheck_win.log" 2>&1
say "savecheck all checks" "$?"
echo "     ok lines: $(grep -c '^ok:' "$TMPD/savecheck_win.log")"

echo "== GUI smoke (wine + Xvfb)"
DISP="${SMOKE_DISPLAY:-}"
if [ -z "$DISP" ]; then
	for n in 99 100 101 102 103; do
		[ -e "/tmp/.X11-unix/X$n" ] || { DISP=":$n"; break; }
	done
fi
[ -n "$DISP" ] || { echo "FAIL: no free X display in :99-:103"; exit 1; }
Xvfb "$DISP" -screen 0 1280x900x24 >"$TMPD/xvfb.log" 2>&1 &
XPID=$!
sleep 2
LOG="$TMPD/gui_wine.log"
DISPLAY="$DISP" WINEDEBUG=-all timeout 30 "$WINE" "$GUI" >"$LOG" 2>&1
code=$?
kill "$XPID" 2>/dev/null
wait "$XPID" 2>/dev/null
[ "$code" = 124 ] || [ "$code" = 0 ]; say "GUI ran (exit $code; 124 = still up at timeout)" "$?"
BAD="$(grep -iE 'segfault|SIGSEGV|SIGILL|panic|raylib.*error|glfw error' "$LOG" || true)"
[ -z "$BAD" ]; say "no error signatures in GUI log" "$?"
[ -n "$BAD" ] && echo "$BAD" | head -3

echo
if [ "$fail" = 0 ]; then
	echo "ok: cross-built Windows binaries verified under wine (logs in $TMPD)"
else
	echo "FAIL: see above"
fi
exit "$fail"
