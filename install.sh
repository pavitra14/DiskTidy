#!/bin/bash
# Builds DiskTidy, installs it into /Applications (replacing any older copy) and opens it.
# Run it again any time to update: git pull && ./install.sh
set -euo pipefail
cd "$(dirname "$0")"

DEST="${DEST:-/Applications}"

./build.sh

# Quit a running copy so its files can be replaced.
if pgrep -x DiskTidy >/dev/null; then
  osascript -e 'tell application id "dev.pavitra.DiskTidy" to quit' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x DiskTidy >/dev/null || break
    sleep 0.5
  done
  pkill -x DiskTidy 2>/dev/null || true
fi

rm -rf "$DEST/DiskTidy.app"
mv DiskTidy.app "$DEST/DiskTidy.app"

echo "Installed $DEST/DiskTidy.app"
echo "Command line tool: $DEST/DiskTidy.app/Contents/MacOS/disktidy-cli"
open "$DEST/DiskTidy.app"
