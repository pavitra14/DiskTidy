# Contributing to DiskTidy

Thanks for helping. DiskTidy is a small, local-only Mac app, and most contributions are one of three things: a new cleanup rule, a bug fix, or a new view. The design is in [docs/DESIGN.md](docs/DESIGN.md).

## Adding a cleanup rule (no Swift needed)

Cleanups live in [`Resources/rules.json`](Resources/rules.json). To add one:

1. Add an entry. The schema is in [docs/RULES.md](docs/RULES.md).
2. Check it:

   ```bash
   swift run disktidy-cli rules lint
   ```

3. Open a pull request. Say which tool or app it's for and how you confirmed the paths and the command are right.

**Rules of the road**

- A rule *suggests*. `command` is shown to the user and never executed by the scanner.
- Be honest about risk: `safe` means it regenerates by itself with no loss, `review` means look first, `careful` means it can delete something the user wants.
- Prefer the tool's own command (`npm cache clean`, `brew cleanup`) over `rm -rf`.
- Only built-in rules can opt in to **auto-clean**, and only if they're `safe`. That's a bigger decision, so explain it in the PR.

You can also keep private rules in `~/Library/Application Support/DiskTidy/rules.d/*.json`. They can suggest but can never auto-clean.

## Building and testing

You need macOS 15+ and the Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh            # builds DiskTidy.app and the bundled disktidy-cli
./install.sh          # builds, then installs into /Applications and opens it
./scripts/test.sh     # runs the test suite
```

`scripts/test.sh` adds the extra flags Swift Testing needs when only the Command Line Tools are installed. With full Xcode, plain `swift test` works too.

To see the UI without opening the app, render every screen to PNG from sample data:

```bash
swift build && .build/debug/DiskTidy --render-previews /tmp/previews
```

## Ground rules for code

- **Anything that deletes or moves files goes through `SafetyPolicy`** (`Sources/DiskTidyCore/Safety.swift`). Never call `removeItem` or `trashItem` directly from a view or scanner.
- **No network calls, no telemetry.** This is a feature.
- **Never report a zero you couldn't verify.** If a folder can't be read, say so (see `SkippedPath`).
- Core code takes an `Env` (home folder, clock) instead of reading the real machine, so tests run against temp folders. Write a test with the change.
- Keep SwiftUI view bodies small. Large expressions can make the Swift type-checker crawl.

## Pull requests

- Keep them focused. One rule, one fix, or one view.
- Describe what you ran and what you saw.
- CI must pass (build and tests).

## Reporting problems

Open an issue with your macOS version and what you expected. For anything that could delete the wrong thing, please read [SECURITY.md](SECURITY.md) first.
