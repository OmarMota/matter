# Development

Set up Matter for local development and run it from source.

## Prerequisites

- macOS 13.0+
- Xcode 15.0+
- Command Line Tools: `xcode-select --install`

## Clone the repository

```bash
git clone https://github.com/duongductrong/Matter.git
cd Matter
```

## Open in Xcode

```bash
open Matter.xcodeproj
```

Build and run with `Cmd+R`.

## Build from the terminal

```bash
xcodebuild -project Matter.xcodeproj \
  -scheme Matter \
  -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" \
  build
```

Output: `~/Library/Developer/Xcode/DerivedData/Matter-*/Build/Products/Debug/Matter.app`

## Run the local debug app

```bash
./scripts/build_and_run.sh
```

The script builds the Debug app at
`.build/xcode-derived-data/Build/Products/Debug/Matter Debug.app`. This local
build uses app name `Matter Debug` and bundle ID `com.omarmootamri.matter.debug`
so macOS Privacy permissions stay separate from the published `Matter` app.
The helper targets the host architecture explicitly to avoid Xcode's multiple-
destination warning; set `DESTINATION` to override it when needed.

Reset local Debug permissions with:

```bash
tccutil reset ScreenCapture com.omarmootamri.matter.debug
tccutil reset Microphone com.omarmootamri.matter.debug
tccutil reset Accessibility com.omarmootamri.matter.debug
```

If System Settings still shows the old `Matter` label for the debug bundle,
quit System Settings, run the reset commands above, launch `Matter Debug` again,
then grant permissions from the fresh prompt/list entry.

## Run tests

Unit tests live in `MatterTests/`, a peer folder of `Matter/`. Keep XCTest files
there so they belong to the `MatterTests` target instead of the app target.

```bash
xcodebuild test \
  -project Matter.xcodeproj \
  -scheme Matter \
  -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)"
```

The shared `Matter` scheme uses `Matter.xctestplan`, which includes the
`MatterTests` target for command-line runs and Xcode editor gutter test runs.

Tests that require real macOS privacy permissions or hardware devices are kept
out of the default flow. To run the real microphone smoke test locally, grant
Microphone access first, then run:

```bash
MATTER_RUN_MICROPHONE_INTEGRATION=1 xcodebuild test -project Matter.xcodeproj -scheme Matter -configuration Debug -only-testing:MatterTests/MicrophoneAudioCapturerTests/testMicrophoneAudioCapturerStartStopRealMicrophoneIntegration
```

## Render SwiftUI components to a PNG

`PermissionRowSnapshotRenderTests` renders the real `PermissionRow` states through
`ImageRenderer` and writes `/tmp/matter-permission-rows.png`. It is useful for checking
layout of an onboarding component without launching the app (handy when a debug instance is
already running and a second one would contend for global shortcuts).

Note `xcodebuild` does not forward shell environment variables to the test process — the
`TEST_RUNNER_` prefix is required:

```bash
TEST_RUNNER_MATTER_RENDER_PERMISSION_ROWS=1 xcodebuild test -project Matter.xcodeproj -scheme Matter -configuration Debug -only-testing:MatterTests/PermissionRowSnapshotRenderTests
```

It is skipped without that variable, and it asserts nothing — it is a visual-inspection
tool, not a regression test. Colors are not faithful: `ImageRenderer` does not resolve the
dynamic `NSColor`s in `VSDesignSystem.Colors` to their dark-appearance values, so treat the
output as a geometry and layout check only.

## Related docs

- For archive, export, and DMG packaging commands, see [BUILD.md](BUILD.md).
- For release and appcast workflow, see [RELEASES.md](RELEASES.md).
