# Changelog

All notable changes to DiskTidy. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/). Each release's user-facing notes are in [docs/release-notes](docs/release-notes).

## [0.3.0] - 2026-12-03

Developer-focused release: DiskTidy now understands projects, toolchains and Docker, not just caches.

### Added
- **Projects view.** Every repository and build-output folder under your code folders, with source, build output and git history shown separately. Tick build output and move it to the Trash, with Undo.
- **Build output per project.** One suggestion per idle project instead of one per folder. Covers `node_modules`, Python venvs and `.tox`, Rust and Maven `target`, SwiftPM `.build`, Gradle `build` and `.gradle`, Flutter and Dart, CocoaPods `Pods`, Terraform `.terraform`, Composer `vendor`, Elixir `_build`, .NET `obj` and `bin`, Zig, and `.next`, `.nuxt`, `.turbo`, `.svelte-kit`, `.angular` and similar. Generic names like `build`, `vendor` and `bin` count only when a manifest next to them proves which tool made them.
- **Old toolchains.** Unused versions in nvm, fnm, Volta, pyenv, rbenv, asdf, mise, SDKMan and rustup; other Xcode apps than the selected one; and simulator runtimes older than the newest per platform. Your default and anything a project pins (`.nvmrc`, `.python-version`, `rust-toolchain`, `.tool-versions`) are kept.
- **Docker in detail.** Unused images, build cache, stopped containers, unused volumes (marked Careful) and Docker Desktop's disk-file slack are separate rows instead of one lump.
- **Git.** Repositories where `git gc` would help, and idle repositories with nothing uncommitted, no stashes and every commit on a remote branch (Careful; DiskTidy never fetches).
- **35 new cleanup rules** (72 in total): Terraform, Bazel, ccache, sccache, Playwright, Puppeteer, Cypress, Electron, Carthage, SwiftPM, Xcode Previews, Composer, Hex, Poetry, Deno, Cargo git, Cursor, Windsurf, Zed, Unity, Minikube, Vagrant, Colima, Lima, Podman, OrbStack, PyTorch, Whisper, and Claude and Codex session history.
- **Rebuild cost.** Rules and suggestions say whether clearing something comes back in seconds, minutes or slowly.
- **In-use warnings.** A row says when the tool that uses it (Xcode, Homebrew, cargo…) is running, and auto-clean skips that rule meanwhile.
- **Project files.** A `.disktidy.json` at a project's root can list its own regenerable folders. It is treated as untrusted: relative paths inside the project only, no symlink escapes, never `.git`, no commands, always shown as Review.
- **Command line:** `projects`, `check --min-free 20GB` (non-zero exit when low), `clean --rule … --older-than 30d`, `clean --projects --idle-days N` and `log`. Both `clean` forms are dry runs unless you pass `--yes`.
- **Growth alerts.** A developer folder that grows 2 GB or more between scans triggers a notification on its own.
- **Removal log** records how to get each removed item back (for example "Reinstall with npm install").
- Rule fields `rebuild`, `probeOnly` and `inUseBy`; rule lint now rejects the same folder in two rules.

### Changed
- Idle-project detection also looks at recent edits at the top of a project and in `src`, `Sources`, `app`, `lib` and test folders, so uncommitted work keeps a project fresh.
- The single Docker rule is now unused images (id `docker` kept); when Docker isn't running it still falls back to the size of Docker Desktop's data.
- Project suggestions use the id `proj-<project path>` instead of one id per folder, so earlier snoozes on them don't carry over.
- Sizes of zero read "0 bytes" instead of "Zero KB".

### Removed
- The `nvm` and `rustup` rules, replaced by the version-aware toolchain suggestions (earlier snoozes on them don't carry over).

### Internal
- `git` runs with `GIT_OPTIONAL_LOCKS=0` and no credential prompts, and only when a real git is installed (never the macOS stub that opens the developer-tools installer).
- 36 new tests (154 in total).
- Release process: `scripts/release-local.sh` builds, tags, publishes and bumps the Homebrew cask from your own machine.

## [0.2.3] - 2026-12-03

### Fixed
- The menu bar popover was clipped and didn't scroll or grow with its content.
- Building on macOS 27 with only the command line tools: `build.sh` now falls back to an older SDK, because the new one lacks SwiftUI's macro plugin.

## [0.2.0] - [0.2.2] - 2026-11-30

### Added
- Prebuilt universal app attached to each GitHub release by a release workflow, with build attestation, and a Homebrew cask in `pavitra14/homebrew-tap`.
- `scripts/release.sh` and `docs/RELEASING.md`.
- `SWIFT_BUILD_FLAGS` support in `build.sh`.

### Changed
- README and docs: Homebrew install first, a note on why the app isn't notarized yet, how cask bumps work.

[0.3.0]: https://github.com/pavitra14/DiskTidy/compare/v0.2.3...v0.3.0
[0.2.3]: https://github.com/pavitra14/DiskTidy/compare/v0.2.2...v0.2.3
