#!/usr/bin/env bash
# Build raylib 6.2 as a static-CRT (MSVC /MT) COFF library for Windows.
# Needed because the raylib.lib shipped in the Odin Windows release is /MD
# (it imports VCRUNTIME140.dll), while our GUI must be one self-contained exe.
# Installs to <odin root>/vendor/raylib/windows/raylib.lib.
#
# Usage: scripts/build-raylib-win.sh [winsysroot]   (or set WINSYSROOT)
# Needs: clang-cl, llvm-lib (Debian: clang, llvm), and an xwin winsysroot
# (see scripts/cross-windows.sh / AGENTS.md section 2).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

RAYLIB_VERSION="6.2"
RAYLIB_SHA256="df7a13129b1bec9e73a6962efff170beba310ee6eab8f94cd000b7316b4db5ee"
RAYLIB_URL="https://github.com/raysan5/raylib/archive/refs/tags/$RAYLIB_VERSION.tar.gz"

SDK="${1:-${WINSYSROOT:-$HOME/winsysroot}}"
[ -d "$SDK" ] || { echo "FAIL: no winsysroot at '$SDK' (AGENTS.md section 2)"; exit 1; }

CLANG_CL="${CLANG_CL:-}"
if [ -z "$CLANG_CL" ]; then
	for c in clang-cl clang-cl-19 clang-cl-18 clang-cl-17; do
		command -v "$c" >/dev/null 2>&1 && { CLANG_CL="$c"; break; }
	done
fi
[ -n "$CLANG_CL" ] || { echo "FAIL: clang-cl not found (Debian: apt install clang)"; exit 1; }
LLVM_LIB="${LLVM_LIB:-}"
if [ -z "$LLVM_LIB" ]; then
	for p in llvm-lib /usr/lib/llvm-*/bin/llvm-lib; do
		command -v "$p" >/dev/null 2>&1 && { LLVM_LIB="$p"; break; }
	done
fi
[ -n "$LLVM_LIB" ] || { echo "FAIL: llvm-lib not found (Debian: apt install llvm)"; exit 1; }

case "$SDK" in
*/Windows\ Kits/*|*\ *) echo "note: sysroot contains spaces; flags are quoted" ;;
esac
MSVC_DIR="$(ls -d "$SDK"/VC/Tools/MSVC/*/include 2>/dev/null | head -1)"
KITS_INC="$(ls -d "$SDK"/"Windows Kits"/10/Include/* 2>/dev/null | head -1)"
[ -d "$MSVC_DIR" ] && [ -d "$KITS_INC" ] || { echo "FAIL: $SDK is not a winsysroot-style splat"; exit 1; }

CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/hm2bls-raylib"
mkdir -p "$CACHE" || exit 1
TGZ="$CACHE/raylib-$RAYLIB_VERSION.tar.gz"
if [ ! -f "$TGZ" ]; then
	echo "== downloading raylib $RAYLIB_VERSION"
	curl -fsSL -o "$TGZ" "$RAYLIB_URL" || { echo "FAIL: download failed"; exit 1; }
fi
echo "$RAYLIB_SHA256  $TGZ" | sha256sum -c - >/dev/null || { echo "FAIL: raylib tarball checksum mismatch"; exit 1; }

WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT
tar xzf "$TGZ" -C "$WORK" || exit 1
SRC="$WORK/raylib-$RAYLIB_VERSION/src"
[ -d "$SRC" ] || { echo "FAIL: unexpected tarball layout"; exit 1; }

mkdir -p "$WORK/obj"
for f in rcore rshapes rtextures rtext rmodels raudio rglfw; do
	echo "== $f"
	"$CLANG_CL" --target=x86_64-pc-windows-msvc /c /O2 /MT /W0 \
		/D_CRT_SECURE_NO_WARNINGS /DPLATFORM_DESKTOP /DGRAPHICS_API_OPENGL_33 \
		/DSTBIR_NO_SIMD \
		"/I$MSVC_DIR" "/I$KITS_INC/ucrt" "/I$KITS_INC/um" "/I$KITS_INC/shared" \
		"/I$SRC" "/I$SRC/external/glfw/include" \
		/Fo"$WORK/obj/" "$SRC/$f.c" || exit 1
done
"$LLVM_LIB" /out:"$WORK/raylib.lib" "$WORK"/obj/*.obj || exit 1

ODIN_ROOT="$(odin root 2>/dev/null)" || { echo "FAIL: odin not on PATH"; exit 1; }
ODIN_ROOT="${ODIN_ROOT%/}"
DEST="$ODIN_ROOT/vendor/raylib/windows/raylib.lib"
if cp "$WORK/raylib.lib" "$DEST" 2>/dev/null; then
	echo "ok: installed $DEST"
else
	echo "FAIL: cannot write $DEST"
	echo "     run: sudo cp '$WORK/raylib.lib' '$DEST'"
	exit 1
fi
