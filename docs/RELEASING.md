# Releasing DiskTidy

For maintainers. DiskTidy isn't signed or notarized yet, so a release is an ad-hoc signed, universal zip on GitHub, installed through a Homebrew cask in [pavitra14/homebrew-tap](https://github.com/pavitra14/homebrew-tap). You need the GitHub CLI (`gh`) logged in as a maintainer.

## Cut a release

```bash
./scripts/release.sh 0.3.0
```

It checks you're on an up-to-date `main` with a clean tree, tags `v0.3.0`, waits for the Release workflow, then runs the tap's bump workflow. The same steps by hand:

```bash
git tag -a v0.3.0 -m "DiskTidy 0.3.0" && git push origin v0.3.0       # starts the Release workflow
gh run watch --repo pavitra14/DiskTidy                                 # pick the Release run
gh workflow run bump.yml --repo pavitra14/homebrew-tap                 # point the cask at it
```

What the Release workflow (`.github/workflows/release.yml`) does on a `v*` tag: builds a universal app on a runner with full Xcode (the SwiftUI macros need it), checks the bundle, zips it as `DiskTidy-<version>.zip`, attests the build, and publishes the zip and its `.sha256` to the GitHub release.

The bump workflow (`Bump DiskTidy` in the tap) is manual on purpose, so it doesn't spend Actions minutes on a timer. It checks the zip's checksum and attestation, then updates `version` and `sha256` in `Casks/disktidy.rb`.

To test the build without publishing, run the Release workflow from a branch: `gh workflow run release.yml --repo pavitra14/DiskTidy`. Without a tag it builds and checks but skips the release.

## Release from your own Mac (no GitHub Actions)

```bash
# 1. Add a "## [0.3.1] - date" section to CHANGELOG.md and write docs/release-notes/v0.3.1.md
# 2. Commit and push to main
./scripts/release-local.sh 0.3.1
```

It builds a universal app with `build.sh`, checks both architectures, the signature and the rules lint, zips it, tags `v0.3.1`, publishes the GitHub release with the notes file and the zip's `.sha256`, and commits the new `version` and `sha256` to `Casks/disktidy.rb` in the tap. It then downloads the published zip and checks its hash. It needs a toolchain that can build SwiftUI: full Xcode, or the command line tools plus an older SDK (`build.sh` finds one).

A local build has **no build attestation**, so `gh attestation verify` fails for it; say so in the release notes and verify with the `.sha256` file. The cask's comment about attestation applies to releases built by Actions.

## Verify a release

```bash
gh release download v0.3.0 --repo pavitra14/DiskTidy -p "DiskTidy-0.3.0.zip*"
shasum -a 256 DiskTidy-0.3.0.zip && cat DiskTidy-0.3.0.zip.sha256     # the two must match
gh attestation verify DiskTidy-0.3.0.zip --repo pavitra14/DiskTidy   # it was built by this repo's CI
```

## Try the cask without touching /Applications

```bash
brew update
brew install --cask --appdir="$(mktemp -d)" pavitra14/tap/disktidy
brew uninstall --cask pavitra14/tap/disktidy
```

## Fix a bad release

Keep tags immutable once users may have them. Ship a new version instead of moving a tag. If a tag never produced a release, you can delete it:

```bash
git push origin --delete v0.2.1 && git tag -d v0.2.1
```

## When there's an Apple Developer account

Sign with a Developer ID, notarize and staple the zip in `release.yml`, then delete the `postflight` quarantine step in the tap's cask and the "About the trust" text in the README, site and blog post.
