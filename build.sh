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
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    rm -rf /Applications/Ember.app
    cp -R "$APP" /Applications/Ember.app
    echo "Installed /Applications/Ember.app"
fi
