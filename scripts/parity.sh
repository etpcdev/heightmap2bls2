#!/usr/bin/env bash
# Cross-OS parity: generate a fixed map from shipped resources and hash it.
# Usage: scripts/parity.sh [cli-binary] [size]
# Run on each OS from a clean checkout of the SAME tag; the two hashes must
# match exactly (generation is deterministic: no timestamps or host info in
# the save). A mismatch stops the RC — it is a real bug, not noise.
# Runs on Linux and on Windows under Git Bash (MSYS2/UCRT64).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

CLI="${1:-hm2bls/hm2bls-cli}"
[ -x "$CLI" ] || CLI="$CLI.exe"
[ -x "$CLI" ] || { echo "FAIL: no CLI binary '$1' (build it first)"; exit 1; }
SIZE="${2:-128}"

TMPD="${TMPDIR:-/tmp}/opencode"
mkdir -p "$TMPD" || exit 1
OUT="$TMPD/parity.bls"

if ! "./$CLI" gen --hm hm2bls/resources/heightmap_gradient.png \
	--cm hm2bls/resources/canvas_1024.png \
	--cs hm2bls/resources/colorset_default.txt \
	--out "$OUT" --w "$SIZE" --l "$SIZE" > /dev/null 2>&1; then
	echo "FAIL: generation failed"
	exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
	HASH="$(sha256sum "$OUT" | awk '{print $1}')"
else
	HASH="$(shasum -a 256 "$OUT" | awk '{print $1}')"
fi

echo "cli:  $CLI ($("./$CLI" --version 2>/dev/null || echo ?))"
echo "map:  ${SIZE}x${SIZE} default preset from shipped resources"
echo "sha256: $HASH"
echo "compare this hash with the other OS's run of the same tag."
