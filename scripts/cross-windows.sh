#!/usr/bin/env bash
# Cross-compile the Windows binaries from Linux (GUI + CLI), one toolchain.
# Usage: scripts/cross-windows.sh [winsysroot]   (or set WINSYSROOT)
# Writes hm2bls/hm2bls.exe and hm2bls/hm2bls-cli.exe (both gitignored).
#
# One-time machine setup (outside the repo, see AGENTS.md section 2):
#   1. lld-link            Debian: apt install lld
#   2. SDK+CRT sysroot     xwin --accept-license splat --output ~/winsysroot \
#                               --use-winsysroot-style --preserve-ms-arch-notation
#   3. Windows vendor libs into the Odin install: extract vendor/raylib/windows/*
#      and vendor/stb/lib/*.lib from the matching odin-windows-amd64 release zip
#      (raylib 6.2 static lib + MSVC-built stb libs).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

SDK="${1:-${WINSYSROOT:-$HOME/winsysroot}}"
[ -d "$SDK" ] || {
	echo "FAIL: no winsysroot at '$SDK' (xwin splat --use-winsysroot-style; see AGENTS.md section 2)"
	exit 1
}
command -v odin >/dev/null 2>&1 || { echo "FAIL: 'odin' not on PATH"; exit 1; }
command -v lld-link >/dev/null 2>&1 || { echo "FAIL: 'lld-link' not found (Debian: apt install lld)"; exit 1; }

ODIN_ROOT="$(odin root)"
for f in vendor/raylib/windows/raylib.lib vendor/stb/lib/stb_image.lib \
	vendor/stb/lib/stb_image_write.lib vendor/stb/lib/stb_image_resize2.lib; do
	[ -f "$ODIN_ROOT/$f" ] || {
		echo "FAIL: missing $ODIN_ROOT/$f"
		echo "      stage the Windows Odin release zip's vendor libs (AGENTS.md section 2)"
		exit 1
	}
done

OUTDIR="${OUTDIR:-$ROOT/hm2bls}"
mkdir -p "$OUTDIR" || exit 1

build() {
	local pkg="$1" out="$2"
	echo "== $pkg -> $out"
	odin build "$pkg" -target:windows_amd64 -linker:lld \
		-windows-sdk-root:"$SDK" -out:"$out" || return 1
}

build hm2bls "$OUTDIR/hm2bls.exe" || exit 1
build hm2bls/cli "$OUTDIR/hm2bls-cli.exe" || exit 1

file "$OUTDIR/hm2bls.exe" "$OUTDIR/hm2bls-cli.exe"
ls -l "$OUTDIR/hm2bls.exe" "$OUTDIR/hm2bls-cli.exe"
echo "ok: cross-built Windows GUI + CLI (version $("$OUTDIR/hm2bls-cli.exe" --version 2>/dev/null || echo '? (run on Windows/wine)'))"
