#!/bin/bash
# Cuts a release: tags the current main, waits for the Release workflow to publish the zip,
# then runs the Homebrew tap's "Bump DiskTidy" workflow so `brew install` gets the new version.
#
#   ./scripts/release.sh 0.3.0
#
# Needs the GitHub CLI (`gh`), logged in as a maintainer. See docs/RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version, e.g. 0.3.0>}"
VERSION="${VERSION#v}"
TAG="v$VERSION"
REPO="pavitra14/DiskTidy"
TAP="pavitra14/homebrew-tap"

[ "$(git branch --show-current)" = main ] || { echo "Switch to main first."; exit 1; }
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo "Commit or stash your changes first."; exit 1; }
git fetch -q origin main --tags
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "main is not in sync with origin/main."; exit 1; }
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && { echo "$TAG already exists."; exit 1; }

echo "Tagging $TAG"
git tag -a "$TAG" -m "DiskTidy $VERSION"
git push -q origin "$TAG"

echo "Waiting for the Release workflow"
sleep 10
RUN="$(gh run list --repo "$REPO" --workflow=release.yml --branch "$TAG" --limit 1 --json databaseId --jq '.[0].databaseId')"
gh run watch "$RUN" --repo "$REPO" --exit-status >/dev/null
gh release view "$TAG" --repo "$REPO" --json assets --jq '.assets[].name'

echo "Bumping the Homebrew cask"
gh workflow run bump.yml --repo "$TAP"
sleep 10
RUN="$(gh run list --repo "$TAP" --workflow=bump.yml --limit 1 --json databaseId --jq '.[0].databaseId')"
gh run watch "$RUN" --repo "$TAP" --exit-status >/dev/null

echo "Released $TAG. Try it: brew update && brew upgrade --cask disktidy"
