#!/bin/bash
# Builds DiskTidy and wraps it into DiskTidy.app (menu bar only, no Dock icon).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/DiskTidy"

APP="DiskTidy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DiskTidy"
cp Branding/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Branding/MenuBarIcon.png "$APP/Contents/Resources/MenuBarIcon.png"

printf '%s\n' \
'<?xml version="1.0" encoding="UTF-8"?>' \
'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
'<plist version="1.0"><dict>' \
'  <key>CFBundleIdentifier</key><string>dev.pavitra.DiskTidy</string>' \
'  <key>CFBundleName</key><string>DiskTidy</string>' \
'  <key>CFBundleExecutable</key><string>DiskTidy</string>' \
'  <key>CFBundleIconFile</key><string>AppIcon</string>' \
'  <key>CFBundlePackageType</key><string>APPL</string>' \
'  <key>CFBundleShortVersionString</key><string>1.0</string>' \
'  <key>CFBundleVersion</key><string>1</string>' \
'  <key>LSMinimumSystemVersion</key><string>14.0</string>' \
'  <key>LSUIElement</key><true/>' \
'  <key>NSAppleEventsUsageDescription</key><string>DiskTidy opens Terminal to run the cleanup commands you choose.</string>' \
'</dict></plist>' > "$APP/Contents/Info.plist"

codesign --force --sign - "$APP"
echo "Built $(pwd)/$APP"
