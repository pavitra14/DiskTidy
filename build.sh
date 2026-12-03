#!/bin/bash
# Builds DiskTidy and wraps it into DiskTidy.app (menu bar app, no Dock icon until its window opens).
# Also bundles the command line tool as DiskTidy.app/Contents/MacOS/disktidy-cli.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-0.2.0}"

# macOS 27's command line tools lack SwiftUI's macro plugin; build against an older SDK if one is installed.
if [ -z "${SDKROOT:-}" ] && [ ! -d /Applications/Xcode.app ]; then
  for sdk in /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk; do
    if [ -d "$sdk" ]; then export SDKROOT="$sdk"; break; fi
  done
fi
swift build -c release ${SWIFT_BUILD_FLAGS:-}
BIN="$(swift build -c release ${SWIFT_BUILD_FLAGS:-} --show-bin-path)"

APP="DiskTidy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/DiskTidy" "$APP/Contents/MacOS/DiskTidy"
cp "$BIN/disktidy-cli" "$APP/Contents/MacOS/disktidy-cli"
cp Branding/AppIcon.icns Branding/MenuBarIcon.png Resources/rules.json "$APP/Contents/Resources/"

printf '%s\n' \
'<?xml version="1.0" encoding="UTF-8"?>' \
'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
'<plist version="1.0"><dict>' \
'  <key>CFBundleIdentifier</key><string>dev.pavitra.DiskTidy</string>' \
'  <key>CFBundleName</key><string>DiskTidy</string>' \
'  <key>CFBundleExecutable</key><string>DiskTidy</string>' \
'  <key>CFBundleIconFile</key><string>AppIcon</string>' \
'  <key>CFBundlePackageType</key><string>APPL</string>' \
"  <key>CFBundleShortVersionString</key><string>$VERSION</string>" \
"  <key>CFBundleVersion</key><string>$VERSION</string>" \
'  <key>LSMinimumSystemVersion</key><string>15.0</string>' \
'  <key>LSUIElement</key><true/>' \
'  <key>CFBundleURLTypes</key><array><dict>' \
'    <key>CFBundleURLName</key><string>DiskTidy</string>' \
'    <key>CFBundleURLSchemes</key><array><string>disktidy</string></array>' \
'  </dict></array>' \
'  <key>NSAppleEventsUsageDescription</key><string>DiskTidy opens Terminal to run the cleanup commands you choose, and asks Finder to move items to the Trash.</string>' \
'</dict></plist>' > "$APP/Contents/Info.plist"

# Nested executables are signed before the bundle that contains them.
codesign --force --sign - "$APP/Contents/MacOS/disktidy-cli"
codesign --force --sign - "$APP"
echo "Built $(pwd)/$APP"
echo "Command line tool: $(pwd)/$APP/Contents/MacOS/disktidy-cli"
