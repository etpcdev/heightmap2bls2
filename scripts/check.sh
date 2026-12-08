#!/usr/bin/env bash
# Pre-commit / pre-PR gate part 1: type-check + forbidden-artifact scan.
# Usage: scripts/check.sh [--build]
# Exit non-zero on first failure. Run from anywhere; finds project root.
# Runs on Linux and on Windows under Git Bash (MSYS2/UCRT64).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

fail=0

if ! command -v odin >/dev/null 2>&1; then
	echo "FAIL: 'odin' not on PATH (Windows: export PATH=\"\$PATH:/c/odin\")"
	exit 1
fi

echo "== odin check hm2bls"
if ! odin check hm2bls 2>&1 | tail -5; then fail=1; fi

if [ "${1:-}" = "--build" ]; then
	echo "== odin build hm2bls (throwaway)"
	TMPD="${TMPDIR:-/tmp}/opencode"
	mkdir -p "$TMPD" || fail=1
	if ! odin build hm2bls -out:"$TMPD/check_bin" 2>&1 | tail -3; then fail=1; fi
	rm -f "$TMPD/check_bin" "$TMPD/check_bin.exe"
fi

echo "== forbidden artifacts in tracked tree"
BAD="$(git status --porcelain | grep -v '^??' | awk '{print $NF}' | grep -E 'eye_bin|smoke_|\.tmp_' || true)"
if [ -n "$BAD" ]; then
	echo "$BAD"
	echo "FAIL: build/scratch artifacts must never be committed"
	fail=1
fi

echo "== untracked (eyeball: all must be ignored binaries/scratch)"
git status --porcelain | grep '^??' || true

exit "$fail"
