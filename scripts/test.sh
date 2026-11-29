#!/bin/bash
# Runs the test suite. With only the Command Line Tools installed, Swift Testing needs a couple of
# extra framework/rpath flags; with full Xcode a plain `swift test` is enough.
set -euo pipefail
cd "$(dirname "$0")/.."

if xcode-select -p | grep -q CommandLineTools; then
  F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
  L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
  exec swift test -Xswiftc -F"$F" -Xlinker -F"$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@"
else
  exec swift test "$@"
fi
