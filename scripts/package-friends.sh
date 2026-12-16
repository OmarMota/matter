#!/bin/zsh
# Build Matter to share with testers, without an Apple Developer account:
# Release, Apple Silicon, signed with the "Matter Self-Signed" identity.
# That identity is what keeps macOS permissions (Screen Recording, Accessibility,
# Microphone) across updates: an ad hoc signature is the binary's own hash, so
# macOS takes every build for a new app and asks again. The build stops if the
# identity is missing (create it once with create-signing-cert.sh; a backup can
# be imported with `security import`). MATTER_ALLOW_ADHOC=1 builds ad hoc anyway.
# Not notarized: testers open it with "Open Anyway" (scripts/friends/LEGGIMI.txt,
# shipped inside the zip).
#
# Output: dist/Matter-<version>-<yyyymmdd>.zip and dist/Matter.dmg (the one the
# README's download button points to, through the latest GitHub release).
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
# The self-signed certificate needn't be trusted on this Mac to sign: look for it without -v.
if [ -z "$IDENTITY" ] && security find-identity -p codesigning | grep -q '"Matter Self-Signed"'; then
  IDENTITY="Matter Self-Signed"
fi
if [ -z "$IDENTITY" ] && [ "${MATTER_ALLOW_ADHOC:-}" != 1 ]; then
  echo "error: no \"Matter Self-Signed\" identity: testers would have to grant every permission again." >&2
  echo "       Create it with scripts/create-signing-cert.sh, or set MATTER_ALLOW_ADHOC=1." >&2
  exit 1
fi
echo "Building Matter (Release, arm64), signing with: ${IDENTITY:-ad hoc}"

# Hardened runtime only matters for notarization; without a Developer ID it
# would just add library-validation failure modes.
xcodebuild -project "$ROOT/Matter.xcodeproj" -scheme Matter -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DD" \
  SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=incremental \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  PROVISIONING_PROFILE_SPECIFIER= ENABLE_HARDENED_RUNTIME=NO \
  OTHER_CODE_SIGN_FLAGS="--timestamp=none" \
  build -quiet

APP="$DD/Build/Products/Release/Matter.app"
# Xcode signs ad hoc (it won't use a certificate this Mac doesn't trust); the
# identity goes on afterwards, nested code first, keeping the entitlements.
if [ -n "$IDENTITY" ]; then
  codesign --force --deep --sign "$IDENTITY" --timestamp=none \
    --preserve-metadata=entitlements,flags "$APP"
  if codesign -d -r- "$APP" 2>&1 | grep -q cdhash; then
    echo "error: the designated requirement is still a cdhash; permissions would not carry over" >&2
    exit 1
  fi
fi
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

# The DMG: the app and a link to Applications, to drag it across.
DMG_STAGE=$(mktemp -d)
ditto "$APP" "$DMG_STAGE/Matter.app"
ln -s /Applications "$DMG_STAGE/Applications"
rm -f "$ROOT/dist/Matter.dmg"
hdiutil create -quiet -volname Matter -srcfolder "$DMG_STAGE" -fs HFS+ -format UDZO "$ROOT/dist/Matter.dmg"
rm -rf "$DMG_STAGE"
echo "Created $ROOT/dist/Matter.dmg ($(du -h "$ROOT/dist/Matter.dmg" | cut -f1))"
codesign -dv "$STAGE/Matter.app" 2>&1 | grep -E '^(Identifier|Signature|Authority)=' || true
codesign -d -r- "$STAGE/Matter.app" 2>&1 | grep designated || true
