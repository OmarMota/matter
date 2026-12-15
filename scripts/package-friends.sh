#!/bin/zsh
# Build a Matter zip to share with testers, without an Apple Developer
# account: Release, Apple Silicon, signed with the "Matter Self-Signed"
# identity when it exists (stable signature, so testers keep their
# permissions across updates — create it once with create-signing-cert.sh),
# otherwise ad hoc. Not notarized: testers open it with "Open Anyway"
# (see scripts/friends/LEGGIMI.txt, shipped inside the zip).
#
# Output: dist/Matter-<version>-<yyyymmdd>.zip
#
# Swift's optimizer currently hangs on this target (SILPerformanceInliner),
# so the Swift code is built at -Onone, as in install-matter.sh.
#
# Personal tools (MATTER_PERSONAL, e.g. Download Video) are left out: the
# build doesn't set the flag, and the binary is checked for them below.
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DD=$(mktemp -d)/dd
STAGE=$(mktemp -d)/Matter
trap 'rm -rf "$(dirname "$DD")" "$(dirname "$STAGE")"' EXIT

IDENTITY=${MATTER_SIGN_IDENTITY:-}
if [ -z "$IDENTITY" ] && security find-identity -v -p codesigning | grep -q '"Matter Self-Signed"'; then
  IDENTITY="Matter Self-Signed"
fi
IDENTITY=${IDENTITY:--}
echo "Building Matter (Release, arm64), signing with: ${IDENTITY/#-/ad hoc}"

# Hardened runtime only matters for notarization; without a Developer ID it
# would just add library-validation failure modes.
xcodebuild -project "$ROOT/Matter.xcodeproj" -scheme Matter -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DD" \
  SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=incremental \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" DEVELOPMENT_TEAM= \
  PROVISIONING_PROFILE_SPECIFIER= ENABLE_HARDENED_RUNTIME=NO \
  OTHER_CODE_SIGN_FLAGS="--timestamp=none" \
  build -quiet

APP="$DD/Build/Products/Release/Matter.app"
codesign --verify --deep --strict "$APP"
if grep -rqa -e "yt-dlp" -e "VideoDownloader" "$APP"; then
  echo "error: the build contains Download Video, a personal tool — not packaging it" >&2
  exit 1
fi
VERSION=$(defaults read "$APP/Contents/Info" CFBundleShortVersionString)

mkdir -p "$STAGE" "$ROOT/dist"
ditto "$APP" "$STAGE/Matter.app"
cp "$ROOT/scripts/friends/LEGGIMI.txt" "$STAGE/LEGGIMI.txt"
ZIP="$ROOT/dist/Matter-$VERSION-$(date +%Y%m%d).zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$STAGE" "$ZIP"

echo "Created $ZIP ($(du -h "$ZIP" | cut -f1))"
codesign -dv "$STAGE/Matter.app" 2>&1 | grep -E '^(Identifier|Signature|Authority)=' || true
