#!/usr/bin/env bash
# GUI smoke: run the built binary briefly, scan its log for errors.
# Usage: scripts/smoke.sh [binary] [seconds]
# Exit 0 on a clean run, 1 on errors. A timeout kill (exit 124) after a
# clean log counts as success — the window just stayed open.
# Always kills by exact name: never `pkill -f` (matches your own shell).
set -u
BIN="${1:-eye_bin}"
SECS="${2:-45}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
[ -x "$BIN" ] || { echo "FAIL: no executable $BIN (build it first: odin build hm2bls -out:<name>)"; exit 1; }

# pkill matches the process name: strip a Windows .exe suffix for the
# match but keep BIN (with suffix) for execution. Missing pkill (plain
# Windows shells) is tolerated; the timeout kill still closes the app.
case "$BIN" in
	*.exe) PNAME="$(basename "$BIN" .exe)" ;;
	*)     PNAME="$(basename "$BIN")" ;;
esac
pkill -x "$PNAME" 2>/dev/null
sleep 1
TMPD="${TMPDIR:-/tmp}/opencode"
mkdir -p "$TMPD" || exit 1
LOG="$(mktemp "$TMPD/smoke_XXXX.log")"
timeout "$SECS" "./$BIN" >"$LOG" 2>&1
code=$?
tail -2 "$LOG"
if grep -iE 'segfault|SIGSEGV|SIGILL|SIGABRT|panic|glew|glfw error|raylib.*error' "$LOG"; then
	echo "FAIL: error signatures in smoke log ($LOG kept)"
	exit 1
fi
if [ "$code" = 124 ]; then
	echo "ok: smoke ran ${SECS}s with a clean log (timeout-closed, $LOG kept)"
	exit 0
fi
if [ "$code" = 0 ] && grep -q "Window closed successfully" "$LOG"; then
	echo "ok: smoke window closed clean ($LOG kept)"
	exit 0
fi
echo "FAIL: unexpected exit $code ($LOG kept)"
exit 1
