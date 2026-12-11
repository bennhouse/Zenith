#!/bin/zsh
# Builds Zenith with SwiftPM, assembles build/Zenith.app (sky catalogues in Contents/Resources/Data),
# signs it ad hoc, installs it in /Applications (replacing the copy there) and launches it.
#   scripts/build-app.sh               build, sign, install
#   NO_INSTALL=1 scripts/build-app.sh  only build/Zenith.app
#
# Icon: swift "Selfmade Utilities/IconKit/Reeder/make-icon-dark.swift" moon.stars.fill 228 out.png 0.6
#       -> IconKit/Reeder/make-icns.sh out.png Resources/AppIcon.icns
# Data: scripts/make-data.py rebuilds Resources/Data from HYG, OpenNGC and Stellarium.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product ZenithApp
APP="build/Zenith.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ZenithApp "$APP/Contents/MacOS/Zenith"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
ditto Resources/Data "$APP/Contents/Resources/Data"
codesign --force --sign - --identifier "local.zenith.Zenith" "$APP"
codesign --verify --strict "$APP"

if [[ "${NO_INSTALL:-0}" != "1" ]]; then
    osascript -e 'tell application id "local.zenith.Zenith" to quit' 2>/dev/null || true
    for _ in {1..50}; do pgrep -qf "/Applications/Zenith.app/Contents/MacOS/Zenith" || break; sleep 0.1; done
    rm -rf "/Applications/Zenith.app"
    ditto "$APP" "/Applications/Zenith.app"
    open "/Applications/Zenith.app"
fi
