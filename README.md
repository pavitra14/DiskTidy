<p align="center">
  <img src="Branding/icon.png" alt="DiskTidy icon" width="112" height="112">
</p>

<h1 align="center">DiskTidy</h1>

<p align="center">
  <strong>See where your Mac's space went. Then clear what's safe.</strong><br>
  A free, open-source menu bar app. Local only: no account, no analytics, no network calls.
</p>

<p align="center">
  <a href="https://github.com/pavitra14/DiskTidy/actions/workflows/ci.yml"><img src="https://github.com/pavitra14/DiskTidy/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-0f766e" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/license-MIT-0f766e" alt="MIT license">
</p>

<p align="center">
  <a href="https://pavitra14.github.io/DiskTidy/"><strong>Website</strong></a> &nbsp;&nbsp;
  <a href="#install"><strong>Install</strong></a> &nbsp;&nbsp;
  <a href="https://pavitra.dev/blog/building-disktidy"><strong>Why I built it</strong></a> &nbsp;&nbsp;
  <a href="docs/DESIGN.md"><strong>How it works</strong></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/cleanup-dark.png">
    <img src="site/assets/cleanup-light.jpg" alt="DiskTidy's Cleanup screen: a storage bar for the whole disk and a ranked list of things you can clear, each labelled Safe, Review or Careful." width="860">
  </picture>
</p>

## Why it exists

Disk tools usually do half the job. OmniDiskSweeper and DaisyDisk show you *where* the space went, and then leave you to work out what's safe to delete. DiskTidy does both: a fast map of every folder, and a ranked list of things you can clear, each with the exact command and an honest label for how risky it is.

It never deletes anything on its own. You read the command, then copy it, run it in Terminal, or move the listed files to the Trash, with Undo.

## What you get

- **A ranked answer.** 72 known space hogs, from Xcode and Homebrew caches to Docker (images, build cache, volumes and the VM disk separately), Ollama models, stale `node_modules`, old installers and apps you never open. Each is labelled **Safe** (rebuilds by itself), **Review** (look first) or **Careful** (can delete something you want).
- **Every folder, by size.** Measure your home folder, the whole disk or any drive. A 21 GB home folder took 1.4 seconds on my Mac. Drill down, reveal in Finder, and see the same scan as a treemap.
- **What's growing.** DiskTidy compares scans over time and shows which folders grew, so you find out before the disk is full.
- **Copies and big files.** Find duplicates and keep one, or replace the extras with APFS clones so every name keeps working. Browse the largest files by size, age and type.
- **A weekly check-in.** It runs from the menu bar and speaks up only when there's a lot to clear or the disk is getting full. Optional auto-clean is off by default.
- **Built for developers.** A **Projects** view shows what each repository costs (source, build output, git history). Idle projects' build output (`node_modules`, Rust `target`, Gradle `build`, Pods, `.terraform`, `.next` and more) is offered per project, with how long it takes to get back. Old Xcode versions, simulator runtimes and Node/Python/Ruby/Rust versions are listed, keeping your default and anything a project pins. Repositories that need `git gc`, or are idle and fully pushed, are flagged. A project can list its own folders in a `.disktidy.json` ([details](docs/RULES.md#project-files)).
- **Scriptable.** A command line tool with `--json`, a `disktidy://` URL scheme for Shortcuts, and cleanups defined as plain JSON that anyone can add to.

<p align="center">
  <img src="docs/screenshots/explorer-dark.png" alt="The Explorer" width="420">
  <img src="docs/screenshots/treemap-dark.png" alt="The treemap" width="420">
</p>
<p align="center">
  <img src="docs/screenshots/changes-dark.png" alt="What grew since the last scan" width="420">
  <img src="docs/screenshots/duplicates-light.png" alt="Duplicate files" width="420">
</p>

Screenshots show sample data.

## Install

```bash
brew install --cask pavitra14/tap/disktidy
```

DiskTidy lands in Applications, so Spotlight and Launchpad find it, and `disktidy-cli` goes on your PATH. It needs **macOS 15 or later** and runs on Apple Silicon and Intel. You don't need Xcode. Open it and it appears in your menu bar. Click it, then press **Scan now**.

| To | Run |
|---|---|
| Start at login | Turn on **Open DiskTidy at login** in Settings |
| Update it | `brew upgrade --cask disktidy` |
| Remove it | `brew uninstall --cask --zap disktidy` |

**About the trust.** DiskTidy isn't signed with an Apple Developer ID or notarized yet, because that needs Apple's paid developer account ($99 a year) and I don't have one. So the Homebrew cask clears macOS's download quarantine flag from `DiskTidy.app`, and Gatekeeper's first-launch check doesn't run for it. You're trusting this repository instead of Apple's scan. Homebrew checks the download's sha256 first, and the zip is built from the tagged source by GitHub Actions: `gh attestation verify DiskTidy-<version>.zip --repo pavitra14/DiskTidy` proves it. [Details](https://github.com/pavitra14/homebrew-tap#security).

### Build it from source

```bash
git clone https://github.com/pavitra14/DiskTidy.git
cd DiskTidy && ./install.sh
```

`install.sh` builds the app, copies it to `/Applications` and opens it. `./build.sh` builds it and leaves `DiskTidy.app` in the repo folder. An app you build yourself isn't quarantined, so there's nothing to bypass.

You need **macOS 15 or later**. On macOS 26 and earlier, Apple's command line tools (`xcode-select --install`) are enough. On macOS 27, SwiftUI's macros aren't in the command line tools, so `swift build` fails on any SwiftUI app. Use the full Xcode app instead (I couldn't test that here), or use the Homebrew install above.

**Good to know**

- **Full Disk Access is optional.** Without it, Mail, Messages and other apps' data are skipped and reported, never counted as empty. macOS ties that permission to the exact build, so each update may ask again.
- **macOS asks for permission only when you use a feature:** to control Terminal (Run in Terminal), Finder (trashing a root-owned app), and to send notifications.

## Questions

**Will it delete my files?** Not by itself. It suggests; you decide. Anything it removes for you goes to the Trash first, and the app offers Undo. Every removal passes one safety check that refuses system folders, your home folder, credentials, cloud-synced data and Apple's own apps.

**Does it phone home?** No. There are no network calls, no accounts and no analytics. The website has none either.

**Why macOS 15?** The main window stays hidden at launch so DiskTidy is purely a menu bar item until you open it, which needs an API from macOS 15.

**Why do some folders say "needs Full Disk Access"?** macOS protects Mail, Messages and other apps' containers. DiskTidy tells you they were skipped instead of showing a misleading zero.

**Can I trust the numbers?** Sizes are allocated size (what the disk really uses), hard links count once, and symlinks are never followed. APFS clones are counted at full size, exactly as `du` does, so duplicate savings read "up to". Two scans are only compared if they're the same kind, so granting access never looks like growth.

## Command line

The same engine, for terminals and scripts. With Homebrew it's already on your PATH as `disktidy-cli`. It's also bundled inside the app at `/Applications/DiskTidy.app/Contents/MacOS/disktidy-cli` (or `DiskTidy.app/Contents/MacOS/disktidy-cli` in the folder you built it in), or run it from source with `swift run disktidy-cli`. The examples below call it `disktidy-cli`.

```bash
disktidy-cli scan                    # ranked cleanup suggestions
disktidy-cli explore home --top 15   # measure and list the biggest folders (saves the scan)
disktidy-cli large --min 500         # largest files from the last scan
disktidy-cli diff                    # what grew between the last two scans
disktidy-cli dupes ~/Downloads       # find duplicate files
disktidy-cli autoclean               # dry run; add --yes --rules npm,pip to really run
disktidy-cli system                  # what fills "System Data"
disktidy-cli projects                # repositories and build output, with sizes
disktidy-cli check --min-free 20GB   # exit 1 if free space is low (scripts, CI)
disktidy-cli clean --rule xcode-derived --older-than 30d   # dry run; add --yes
disktidy-cli clean --projects --idle-days 90               # idle projects' build output; add --yes
disktidy-cli log                     # what was removed, and how to get it back
disktidy-cli rules lint              # validate rules.json
```

Every command accepts `--json`. Nothing is deleted except by `autoclean --yes`. `disktidy://scan` and `disktidy://open/explorer` (or `cleanup`, `treemap`, `duplicates`, `changes`, `systemdata`, `settings`) work from Shortcuts' *Open URLs* action.

## Add your own cleanups

Cleanups are data, not code: [`Resources/rules.json`](Resources/rules.json). Drop a `.json` file in `~/Library/Application Support/DiskTidy/rules.d/` to add your own, or open a pull request to add one for everyone. See [docs/RULES.md](docs/RULES.md). Rules you add can suggest but can never run commands or auto-clean.

## Keyboard

| Keys | Does |
|---|---|
| ↑ ↓ | Move through the suggestions |
| → ← | Open or close the highlighted suggestion |
| Return or Space | Open or close it |
| Esc | Let go of the list |
| ⌘R | Scan now |
| ⌘. | Cancel a scan or a duplicate search (nothing partial is ever saved or shown) |
| ⌘F | Filter large files |
| ⌘↑ | Up one folder in the Explorer |
| ⌘⌫ | Move the selected Explorer items to the Trash |

## Under the hood

Swift and SwiftUI, built with SwiftPM. A multi-threaded `fts(3)` walker feeds a SQLite index, which powers the Explorer, the treemap, large files and the diff. Core logic lives in a library with over a hundred tests that run against temp folders and a fake clock, including one against a real second volume. The design, the safety model and the reasoning behind them are in [docs/DESIGN.md](docs/DESIGN.md).

```bash
./scripts/test.sh                                                          # test suite
swift build && .build/debug/DiskTidy --render-previews /tmp/previews      # draw every screen to PNG
```

```
Sources/DiskTidyCore/   scanning, index, safety, rules, duplicates, treemap (no UI)
Sources/DiskTidy/       the SwiftUI app: menu bar popover and main window
Sources/DiskTidyCLI/    disktidy-cli
Resources/rules.json    the built-in cleanup rules
site/                   the website
docs/                   design and rules documentation
```

Code signing, notarization and automatic updates aren't set up yet. See [CONTRIBUTING.md](CONTRIBUTING.md) to help.

## License

[MIT](LICENSE)
