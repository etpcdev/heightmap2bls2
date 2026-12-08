#!/usr/bin/env bash
# Cross-compile the Windows binaries from Linux (GUI + CLI), one toolchain.
# Usage: scripts/cross-windows.sh [winsysroot]   (or set WINSYSROOT)
# Writes hm2bls/hm2bls.exe and hm2bls/hm2bls-cli.exe (both gitignored).
# Both are self-contained: no VCRUNTIME/ucrt DLLs, no raylib DLL — only
# OS-shipped DLLs (kernel32, user32, gdi32, shell32, comdlg32, ole32, winmm,
# bcrypt, ntdll).
#
# One-time machine setup (outside the repo, see AGENTS.md section 2):
#   1. lld-link            Debian: apt install lld
#   2. SDK+CRT sysroot     xwin --accept-license splat --output ~/winsysroot \
#                               --use-winsysroot-style --preserve-ms-arch-notation
#   3. Windows vendor libs into the Odin install: extract vendor/raylib/windows/*,
#      vendor/zlib/libz.lib and vendor/stb/lib/*.lib from the matching
#      odin-windows-amd64 release zip, then run scripts/build-raylib-win.sh so
#      raylib is the static-CRT (/MT) build.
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
for f in vendor/raylib/windows/raylib.lib vendor/zlib/libz.lib \
	vendor/stb/lib/stb_image.lib vendor/stb/lib/stb_image_write.lib \
	vendor/stb/lib/stb_image_resize2.lib; do
	[ -f "$ODIN_ROOT/$f" ] || {
		echo "FAIL: missing $ODIN_ROOT/$f"
		echo "      stage the Windows Odin release zip's vendor libs (AGENTS.md section 2)"
		exit 1
	}
done

# The GUI links the static CRT explicitly: Odin passes /NODEFAULTLIB:libcmt
# but raylib (/MT) needs the CRT objects that Odin's runtime does not provide.
# A libcmt built as /MD leaves __declspec(dllimport) CRT symbols behind.
if grep -aq 'DEFAULTLIB:"MSVCRT"' "$ODIN_ROOT/vendor/raylib/windows/raylib.lib"; then
	echo "FAIL: raylib.lib is a /MD build (imports VCRUNTIME140.dll)"
	echo "      run scripts/build-raylib-win.sh first"
	exit 1
fi
LIBM="$(ls "$SDK"/VC/Tools/MSVC/*/lib/x64/libcmt.lib 2>/dev/null | head -1)"
[ -f "$LIBM" ] || { echo "FAIL: libcmt.lib not found in the winsysroot"; exit 1; }
# Odin splits -extra-linker-flags on spaces, so the sysroot path (which
# contains "Windows Kits") cannot be passed directly: link via a space-free dir.
LINKDIR="${XDG_CACHE_HOME:-$HOME/.cache}/hm2bls-cross-libs"
mkdir -p "$LINKDIR" || exit 1
ln -sf "$LIBM" "$LINKDIR/libcmt.lib"

OUTDIR="${OUTDIR:-$ROOT/hm2bls}"
mkdir -p "$OUTDIR" || exit 1

build() {
	local pkg="$1" out="$2"
	shift 2
	echo "== $pkg -> $out"
	odin build "$pkg" -target:windows_amd64 -linker:lld \
		-windows-sdk-root:"$SDK" "$@" -out:"$out" || return 1
}

build hm2bls/cli "$OUTDIR/hm2bls-cli.exe" || exit 1
build hm2bls "$OUTDIR/hm2bls.exe" \
	-extra-linker-flags:"$LINKDIR/libcmt.lib" || exit 1

if command -v objdump >/dev/null 2>&1; then
	BAD="$(objdump -p "$OUTDIR/hm2bls.exe" | grep -iE 'DLL Name:.*(VCRUNTIME|ucrt|raylib|MSVCP)' || true)"
	if [ -n "$BAD" ]; then
		echo "FAIL: GUI still imports a non-OS DLL:"
		echo "$BAD"
		exit 1
	fi
	echo "ok: GUI imports only OS DLLs (single self-contained exe)"
fi
file "$OUTDIR/hm2bls.exe" "$OUTDIR/hm2bls-cli.exe"
ls -l "$OUTDIR/hm2bls.exe" "$OUTDIR/hm2bls-cli.exe"
