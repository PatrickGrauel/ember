#!/bin/bash
# Builds build/Ember.app. Pass --install to also copy it to /Applications.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP="build/Ember.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/Ember" "$APP/Contents/MacOS/Ember"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# SwiftPM records macOS 13 as the SDK, and macOS then draws the popover the old way, without
# glass. Record the real SDK; the app still runs on macOS 13.
BIN="$APP/Contents/MacOS/Ember"
xcrun vtool -set-build-version macos 13.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace -output "$BIN" "$BIN" 2>/dev/null \
    || echo "Could not record the SDK; the glass look will be less clear."
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    rm -rf /Applications/Ember.app
    cp -R "$APP" /Applications/Ember.app
    echo "Installed /Applications/Ember.app"
fi
