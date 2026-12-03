#!/bin/bash
# Cuts a release entirely from this Mac, without GitHub Actions: builds a universal app, zips it,
# tags, publishes the GitHub release with docs/release-notes/v<version>.md, then points the Homebrew
# cask at it by committing to a fresh clone of the tap.
#
#   ./scripts/release-local.sh 0.3.0
#
# Needs: gh (logged in as a maintainer) and a SwiftUI-capable toolchain (full Xcode, or the command
# line tools plus an older SDK, which build.sh picks up).
# The zip has no build attestation: that only exists for builds made by GitHub Actions.
# See docs/RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release-local.sh <version, e.g. 0.3.0>}"
VERSION="${VERSION#v}"
TAG="v$VERSION"
REPO="pavitra14/DiskTidy"
TAP="pavitra14/homebrew-tap"
NOTES="docs/release-notes/$TAG.md"
ZIP="DiskTidy-$VERSION.zip"

[ "$(git branch --show-current)" = main ] || { echo "Switch to main first."; exit 1; }
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo "Commit or stash your changes first."; exit 1; }
[ -f "$NOTES" ] || { echo "Write $NOTES first."; exit 1; }
grep -q "^## \[$VERSION\]" CHANGELOG.md || { echo "CHANGELOG.md has no section for $VERSION."; exit 1; }
git fetch -q origin main --tags
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "Push main first: origin/main is not at HEAD."; exit 1; }
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && { echo "$TAG already exists."; exit 1; }

echo "Building $VERSION (universal)"
VERSION="$VERSION" SWIFT_BUILD_FLAGS="--arch arm64 --arch x86_64" ./build.sh >/dev/null
APP=DiskTidy.app
for exe in DiskTidy disktidy-cli; do
  archs="$(lipo -archs "$APP/Contents/MacOS/$exe")"
  case "$archs" in *arm64*x86_64*|*x86_64*arm64*) ;; *) echo "$exe is not universal ($archs)"; exit 1 ;; esac
done
codesign --verify --deep --strict "$APP"
"$APP/Contents/MacOS/disktidy-cli" rules lint
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "$VERSION" ] || { echo "Bundle version mismatch."; exit 1; }

ditto -c -k --keepParent "$APP" "$ZIP"
shasum -a 256 "$ZIP" | tee "$ZIP.sha256"
SHA="$(awk '{print $1}' "$ZIP.sha256")"

echo "Tagging and publishing $TAG"
git tag -a "$TAG" -m "DiskTidy $VERSION"
git push -q origin "$TAG"
gh release create "$TAG" "$ZIP" "$ZIP.sha256" --repo "$REPO" --title "DiskTidy $VERSION" --notes-file "$NOTES" --verify-tag

echo "Bumping the Homebrew cask"
WORK="$(mktemp -d)"
gh repo clone "$TAP" "$WORK/tap" -- -q
sed -i '' -E -e "s/^  version \".*\"$/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"$/  sha256 \"$SHA\"/" "$WORK/tap/Casks/disktidy.rb"
git -C "$WORK/tap" commit -qam "disktidy $VERSION"
git -C "$WORK/tap" push -q
rm -rf "$WORK"

# The published asset must be the file we hashed (and that the cask now points at).
PUBLISHED="$(gh release download "$TAG" --repo "$REPO" -p "$ZIP" -O - | shasum -a 256 | awk '{print $1}')"
[ "$PUBLISHED" = "$SHA" ] || { echo "PUBLISHED ZIP DOES NOT MATCH ($PUBLISHED vs $SHA)"; exit 1; }
rm -f "$ZIP" "$ZIP.sha256"
echo "Released $TAG. Try it: brew update && brew upgrade --cask disktidy"
