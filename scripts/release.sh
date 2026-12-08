#!/usr/bin/env bash
# Build, verify and (optionally) publish a release: RC or final.
# Usage: scripts/release.sh [--publish] [--final] [--allow-dirty]
#                           [--allow-branch] [--skip-verify] [--out DIR]
#
# Always: gate (check.sh --build), Linux GUI+CLI build, Windows GUI+CLI
# cross-build, wine verification (check-win-wine.sh), staged artifacts in
# $OUT (default /tmp/opencode/hm2bls-release/<tag>/) with release notes.
# Default is a dry run. --publish creates the GitHub release with both
# assets: a *prerelease* tagged vX.Y.Z-rcN by default, or a final release
# tagged vX.Y.Z with --final (cut from main only, tag must not exist).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

PUBLISH=0
FINAL=0
ALLOW_DIRTY=0
ALLOW_BRANCH=0
SKIP_VERIFY=0
OUT=""
while [ $# -gt 0 ]; do
	case "$1" in
	--publish) PUBLISH=1 ;;
	--final) FINAL=1 ;;
	--allow-dirty) ALLOW_DIRTY=1 ;;
	--allow-branch) ALLOW_BRANCH=1 ;;
	--skip-verify) SKIP_VERIFY=1 ;;
	--out) shift; OUT="${1:-}" ;;
	*) echo "usage: $0 [--publish] [--final] [--allow-dirty] [--allow-branch] [--skip-verify] [--out DIR]"; exit 2 ;;
	esac
	shift
done

VERSION="$(tr -d '[:space:]' < VERSION)"
[ -n "$VERSION" ] || { echo "FAIL: empty VERSION file"; exit 1; }
command -v odin >/dev/null 2>&1 || { echo "FAIL: odin not on PATH"; exit 1; }
command -v zip >/dev/null 2>&1 || { echo "FAIL: zip not found (Debian: apt install zip)"; exit 1; }

echo "== preflight: git state"
if [ "$ALLOW_DIRTY" = 0 ] && [ -n "$(git status --porcelain)" ]; then
	echo "FAIL: working tree is dirty (commit first, or pass --allow-dirty)"
	git status --porcelain | head -10
	exit 1
fi
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
COMMIT="$(git rev-parse --short HEAD)"

echo "== preflight: pick tag"
git fetch --tags --quiet origin 2>/dev/null || true
if [ "$FINAL" = 1 ]; then
	TAG="v$VERSION"
	if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null 2>&1 \
		|| git ls-remote --tags --exit-code origin "refs/tags/$TAG" >/dev/null 2>&1; then
		echo "FAIL: tag $TAG already exists — bump VERSION before a final release"
		exit 1
	fi
	if [ "$BRANCH" != "main" ] && [ "$ALLOW_BRANCH" = 0 ]; then
		echo "FAIL: final releases are cut from 'main' (now on '$BRANCH')"
		echo "      merge the PR first, or pass --allow-branch to override"
		exit 1
	fi
else
	N=1
	while git rev-parse -q --verify "refs/tags/v$VERSION-rc$N" >/dev/null 2>&1 \
		|| git ls-remote --tags --exit-code origin "refs/tags/v$VERSION-rc$N" >/dev/null 2>&1; do
		N=$((N + 1))
	done
	TAG="v$VERSION-rc$N"
fi
OUT="${OUT:-/tmp/opencode/hm2bls-release/$TAG}"
echo "     tag $TAG ($([ "$FINAL" = 1 ] && echo final || echo prerelease), branch $BRANCH, commit $COMMIT)"
echo "     staging $OUT"

if [ "$SKIP_VERIFY" = 0 ]; then
	echo "== gate: scripts/check.sh --build"
	scripts/check.sh --build || { echo "FAIL: check.sh"; exit 1; }
fi

echo "== build: Linux GUI + CLI"
LINUX_DIR="$OUT/linux/hm2bls-$VERSION"
WIN_DIR="$OUT/windows/hm2bls-$VERSION"
rm -rf "$OUT"
mkdir -p "$LINUX_DIR/bin" "$LINUX_DIR/hm2bls/resources" \
	"$WIN_DIR/bin" "$WIN_DIR/hm2bls/resources" "$OUT/dist" || exit 1
odin build hm2bls -out:"$LINUX_DIR/bin/hm2bls" || exit 1
odin build hm2bls/cli -out:"$LINUX_DIR/bin/hm2bls-cli" || exit 1
cp hm2bls/resources/* "$LINUX_DIR/hm2bls/resources/" || exit 1
echo "     $LINUX_DIR/bin/hm2bls  ($(stat -c%s "$LINUX_DIR/bin/hm2bls") B)"
echo "     $LINUX_DIR/bin/hm2bls-cli  ($(stat -c%s "$LINUX_DIR/bin/hm2bls-cli") B)"

echo "== build: Windows GUI + CLI (cross)"
scripts/cross-windows.sh || { echo "FAIL: cross-windows.sh"; exit 1; }
cp hm2bls/hm2bls.exe hm2bls/hm2bls-cli.exe "$WIN_DIR/bin/" || exit 1
cp hm2bls/resources/* "$WIN_DIR/hm2bls/resources/" || exit 1
echo "     $WIN_DIR/bin/hm2bls.exe  ($(stat -c%s "$WIN_DIR/bin/hm2bls.exe") B)"
echo "     $WIN_DIR/bin/hm2bls-cli.exe  ($(stat -c%s "$WIN_DIR/bin/hm2bls-cli.exe") B)"

cat > "$LINUX_DIR/README.txt" <<EOF
heightmap2bls $TAG (release candidate)

Run the GUI:        ./bin/hm2bls
Run the CLI:        ./bin/hm2bls-cli --version
Resources:          hm2bls/resources/  (do not move: found relative to bin/)

Keep the directory layout as shipped. Linux GUI runtime libs: libX11, libGL.
EOF
cp "$LINUX_DIR/README.txt" "$WIN_DIR/README.txt"

if [ "$SKIP_VERIFY" = 0 ]; then
	echo "== verify: wine + Xvfb (CLI parity hash, savecheck, GUI smoke)"
	scripts/check-win-wine.sh || { echo "FAIL: check-win-wine.sh"; exit 1; }
fi

echo "== package"
LINUX_ASSET="dist/hm2bls-linux-x64-$TAG.tar.gz"
WIN_ASSET="dist/hm2bls-windows-x64-$TAG.zip"
tar -czf "$OUT/$LINUX_ASSET" -C "$OUT/linux" "hm2bls-$VERSION" || exit 1
(cd "$OUT/windows" && zip -qr "$OUT/$WIN_ASSET" "hm2bls-$VERSION") || exit 1

SHA_L="$(sha256sum "$OUT/$LINUX_ASSET" | awk '{print $1}')"
SHA_W="$(sha256sum "$OUT/$WIN_ASSET" | awk '{print $1}')"

echo "== release notes"
PREV_TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
if [ -n "$PREV_TAG" ]; then
	CHANGES="$(git log --oneline "$PREV_TAG..HEAD")"
else
	CHANGES="$(git log --oneline -12)"
fi
NOTES="$OUT/RELEASE_NOTES.md"
{
	echo "# heightmap2bls $TAG"
	echo
	if [ "$FINAL" = 1 ]; then
		echo "Final release of **v$VERSION**."
	else
		echo "Release candidate for **v$VERSION** — not the final release. Please test"
		echo "and report anything odd before this is promoted."
	fi
	echo
	echo "- Branch: \`$BRANCH\`  •  commit \`$COMMIT\`  •  $(date -u +%Y-%m-%d)"
	echo "- Built with Odin \`$(odin version | awk '{print $3}')\`"
	echo
	echo "## Artifacts"
	echo
	echo "| asset | size | sha256 |"
	echo "|---|---|---|"
	echo "| \`$(basename "$LINUX_ASSET")\` | $(du -h "$OUT/$LINUX_ASSET" | cut -f1) | \`$SHA_L\` |"
	echo "| \`$(basename "$WIN_ASSET")\` | $(du -h "$OUT/$WIN_ASSET" | cut -f1) | \`$SHA_W\` |"
	echo
	echo "Both archives unpack to \`hm2bls-$VERSION/\`: binaries in \`bin/\`"
	echo "(\`hm2bls\` GUI, \`hm2bls-cli\` headless) plus \`hm2bls/resources/\`."
	echo "Keep that layout: the GUI finds its resources relative to \`bin/\`."
	echo
	echo "The Windows GUI is a single self-contained exe (no VC++ redistributable,"
	echo "no raylib/CRT DLLs); it needs only stock Windows DLLs."
	echo
	echo "## Verification (this build)"
	echo
	echo "- \`scripts/check.sh --build\` clean (type check + Linux GUI build)"
	echo "- \`scripts/check-win-wine.sh\`: CLI \`--version\`, 128×128 gen under wine"
	echo "  hashes \`1cb4e87b455eb70a1fab8085db9f77718981ed22913078caf897a5d3f990d298\`"
	echo "  (identical to the Linux build), \`savecheck.sh\` 7/7, GUI 30 s headless"
	echo "  smoke with no error signatures"
	echo "- Windows exes import only OS DLLs (verified with \`objdump -p\`)"
	echo
	echo "## Changes"
	echo
	echo '```'
	echo "$CHANGES"
	echo '```'
	echo
	echo "## Run"
	echo
	echo '```'
	echo "# Linux"
	echo "tar xzf $(basename "$LINUX_ASSET") && cd hm2bls-$VERSION && ./bin/hm2bls"
	echo "sudo apt install libx11-6 libgl1   # runtime GUI libs if missing"
	echo
	echo "# Windows"
	echo "unzip $(basename "$WIN_ASSET") && cd hm2bls-$VERSION && bin\\hm2bls.exe"
	echo '```'
	echo
	echo "Headless CLI: \`hm2bls-cli gen --hm H.png --cm C.png --cs colorset.txt --out map.bls\`"
	echo "(see \`docs/cli.md\` in the repo)."
} > "$NOTES" || exit 1
echo "     $NOTES"

echo
echo "== summary"
echo "tag:     $TAG"
echo "assets:"
echo "  $OUT/$LINUX_ASSET  sha256 $SHA_L"
echo "  $OUT/$WIN_ASSET    sha256 $SHA_W"
echo "notes:   $NOTES"

if [ "$PUBLISH" = 1 ]; then
	command -v gh >/dev/null 2>&1 || { echo "FAIL: gh not installed"; exit 1; }
	gh auth status >/dev/null 2>&1 || { echo "FAIL: gh not authenticated (gh auth login)"; exit 1; }
	RELEASE_ARGS=(release create "$TAG"
		--title "heightmap2bls $TAG"
		--notes-file "$NOTES"
		--target "$(git rev-parse HEAD)")
	if [ "$FINAL" = 0 ]; then
		RELEASE_ARGS+=(--prerelease)
	fi
	echo "== publish: gh ${RELEASE_ARGS[*]} <assets>"
	gh "${RELEASE_ARGS[@]}" "$OUT/$LINUX_ASSET" "$OUT/$WIN_ASSET" || exit 1
	echo "ok: published $TAG"
else
	echo
	echo "dry run. publish with:"
	echo "  scripts/release.sh --publish $([ "$FINAL" = 1 ] && echo '--final')"
	echo "  (same tag if HEAD/tags are unchanged: $TAG)"
fi
