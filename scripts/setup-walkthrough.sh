#!/bin/zsh
# Rehearse an update on a stand-in Mac, without touching the real one.
#
# Builds <dir>/home with:
#   Applications/Matter.app                 the previous release, from a dist zip
#   Library/Application Support/Matter      a copy-on-write clone of the real data
#                                           (APFS: no extra space, the originals
#                                           are never written)
#   settings.plist                          a copy of Matter's preferences
# then runs MatterSetupWalkthroughTests against it: the new build is dragged
# over the old one, setup reopens, a package is removed. The test fails if any
# file the user made changes. Screens and numbers land in <dir>/out.
#
# Usage: scripts/setup-walkthrough.sh <dir> [previous-release.zip]
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIR=${1:?usage: setup-walkthrough.sh <dir> [previous-release.zip]}
ZIP=${2:-$(ls -t "$ROOT"/dist/Matter-*.zip | head -1)}
REAL="$HOME/Library/Application Support/Matter"
VIDEO_PRODUCER=${MATTER_VIDEO_PRODUCER:-$ROOT/../Video_Producer}

rm -rf "$DIR/home" "$DIR/out" "$DIR/unzipped"
mkdir -p "$DIR/home/Applications" "$DIR/home/Library/Application Support" "$DIR/unzipped" "$DIR/out"
ditto -x -k "$ZIP" "$DIR/unzipped"
mv "$(find "$DIR/unzipped" -maxdepth 2 -name Matter.app | head -1)" "$DIR/home/Applications/Matter.app"
rm -rf "$DIR/unzipped"
cp -Rc "$REAL" "$DIR/home/Library/Application Support/Matter"
defaults export com.omarmootamri.matter "$DIR/home/settings.plist"
echo "Stand-in: $(defaults read "$DIR/home/Applications/Matter.app/Contents/Info" CFBundleShortVersionString) in Applications, $(du -sh "$DIR/home/Library/Application Support/Matter" | cut -f1) of cloned data"

cd "$ROOT"
TEST_RUNNER_MATTER_WALKTHROUGH_DIR="$DIR" TEST_RUNNER_MATTER_WALKTHROUGH_VIDEO_PRODUCER="$VIDEO_PRODUCER" \
  xcodebuild -project Matter.xcodeproj -scheme Matter -configuration Debug \
  -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  test -only-testing:MatterTests/MatterSetupWalkthroughTests 2>&1 | grep -E "error:|XCTAssert|Test case|TEST (SUCCEEDED|FAILED)" || true
ls "$DIR/out" | wc -l | xargs echo "frames and results in $DIR/out:"
