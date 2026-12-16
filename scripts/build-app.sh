#!/bin/bash
# Builds "Cyberduck Swift.app" from the Swift package and signs it ad hoc.
# Usage: scripts/build-app.sh [debug|release]   (default: release)
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
APP="build/Cyberduck Swift.app"

swift build -c "$CONFIG" --product Cyberduck
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Cyberduck"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Cyberduck"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f ../cyberduck-application.icns ]; then
    cp ../cyberduck-application.icns "$APP/Contents/Resources/AppIcon.icns"
fi
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"
