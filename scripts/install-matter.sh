#!/bin/zsh
# Build Matter (Release) signed with the local Apple Development identity and
# install it to /Applications/Matter.app. A stable signature keeps macOS
# permissions (Screen Recording, Desktop folder, …) across reinstalls.
#
# Swift's optimizer currently hangs on this target (SILPerformanceInliner),
# so the Swift code is built at -Onone; MLX/C++ dependencies stay optimized.
#
# MATTER_PERSONAL compiles the tools meant for this Mac only (Download Video);
# package-friends.sh builds without it.
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DD=$(mktemp -d)/dd
trap 'rm -rf "$(dirname "$DD")"' EXIT
IDENTITY=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: .*\)"/\1/p' | head -1)
TEAM=$(security find-certificate -c "$IDENTITY" -p | openssl x509 -noout -subject | sed -n 's/.*OU=\([A-Z0-9]*\).*/\1/p')
[ -n "$IDENTITY" ] || { echo "No Apple Development signing identity found"; exit 1; }

echo "Building Matter (Release) signed by $IDENTITY…"
xcodebuild -project "$ROOT/Matter.xcodeproj" -scheme Matter -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DD" \
  SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=incremental \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_IDENTITY="$IDENTITY" \
  PROVISIONING_PROFILE_SPECIFIER= SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) MATTER_PERSONAL' \
  build -quiet

APP="$DD/Build/Products/Release/Matter.app"
codesign --verify --deep --strict "$APP"
osascript -e 'quit app id "com.omarmootamri.matter"' 2>/dev/null || true
sleep 2
rm -rf /Applications/Matter.app
ditto "$APP" /Applications/Matter.app
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
$LSR -u "$APP" 2>/dev/null || true
# A changed icon only shows once the bundle looks new to Launch Services.
touch /Applications/Matter.app
$LSR -f /Applications/Matter.app
# Debug builds from Xcode register a "Matter Debug" app; keep it out of Open With.
for debug in ~/Library/Developer/Xcode/DerivedData/Matter-*/Build/Products/Debug/"Matter Debug.app"(N); do
  $LSR -u "$debug" 2>/dev/null || true
done
open /Applications/Matter.app
echo "Installed /Applications/Matter.app ($(defaults read /Applications/Matter.app/Contents/Info CFBundleShortVersionString))"
