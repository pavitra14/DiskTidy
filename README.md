<p align="center">
  <img src="Branding/icon.png" alt="DiskTidy icon" width="128" height="128">
</p>

<h1 align="center">DiskTidy</h1>

<p align="center">
  See where your Mac's space went, and what to do about it.<br>
  A menu bar app that finds what's safe to clear, lets you explore every folder by size,<br>
  and checks in weekly. Local only · Open source · MIT
</p>

<p align="center">
  <img src="docs/screenshots/cleanup-dark.png" alt="DiskTidy's Cleanup screen" width="860">
</p>

OmniDiskSweeper and DaisyDisk tell you *where* your space is. DiskTidy does that too, and also tells you *what to do about it*: ranked suggestions with the exact command, a weekly check, and a record of what's growing. Nothing leaves your Mac, and nothing is deleted without your click.

## What it does

**Cleanup.** Finds things that are safe or worth clearing, ranked by size, safety and growth.

- **39 built-in rules**: caches and logs, Xcode, Homebrew, npm, pnpm, Yarn, pip, uv, Conda, Gradle, Maven, Go, Cargo, CocoaPods, JetBrains, VS Code, Docker, Ollama, Hugging Face, LM Studio, Android emulators and more. Each is labelled **Safe**, **Review** or **Careful**.
- **Unused apps**, with the data they keep in `~/Library`. Moved to the Trash, so you can put them back.
- **Leftovers from apps you already removed**, matched strictly and always sent to the Trash.
- **Stale project folders**: `node_modules`, virtualenvs, Rust `target`, SwiftPM `.build` and `.next` in projects you haven't touched for 60 days.
- **Downloads**: old installers, untouched files, very large files.
- Copy a command, run it in Terminal, or move the listed items to the Trash from inside the app, with Undo.

**Explorer and Treemap.** Measure your home folder, the whole disk, or any folder or drive. Browse by size, drill down, reveal in Finder, move to the Trash. The Treemap draws the same data as proportional tiles.

**Large files.** The biggest files from your last scan, filtered by size, age and type.

**Duplicates.** Finds identical files in the folders you choose. Keep one and Trash the rest, or (advanced) replace the copies with APFS clones so both names keep working and the space is freed.

**Changes.** Which folders grew or shrank since the last scan, so you find out what's filling your disk before it's full.

**System Data.** What usually fills the catch-all bucket in macOS storage settings, and a plain statement of what can't be measured.

**Weekly, in the background.** Re-scans once the interval has passed and notifies you only when there's something worth your time. Optional **auto-clean** runs a short list of built-in, safe cleanups you pick yourself.

<p align="center">
  <img src="docs/screenshots/explorer-dark.png" alt="Explorer" width="420">
  <img src="docs/screenshots/treemap-dark.png" alt="Treemap" width="420">
</p>
<p align="center">
  <img src="docs/screenshots/duplicates-light.png" alt="Duplicates" width="420">
  <img src="docs/screenshots/systemData-dark.png" alt="System Data" width="420">
</p>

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

## Honest numbers

- Sizes are **allocated** size (what the disk really uses), hard links are counted once, and symlinks are never followed.
- APFS clones are counted at full size, exactly as `du` does, so duplicate savings read "up to".
- Folders macOS protects are **skipped and reported**, never shown as empty ("52 folders weren't scanned").
- Comparing two scans never reports fake growth: only scans of the same kind are compared, and a folder skipped in either is left out.

## Requirements

- macOS 15 (Sequoia) or newer
- Xcode Command Line Tools (Swift 5.9+). The full Xcode app is not needed.

## Build and install

```bash
xcode-select --install     # if you don't have the command line tools
git clone https://github.com/pavitra14/DiskTidy.git
cd DiskTidy
./build.sh
open DiskTidy.app
```

`build.sh` compiles a release build, wraps it into `DiskTidy.app` (menu bar only, no Dock icon until you open its window), bundles the command line tool, and ad-hoc signs it. Move it to `/Applications` if you like, and switch on **Settings → Open DiskTidy at login**.

Because you build it yourself, Gatekeeper won't block it. If you copy a built `.app` to another Mac you'll need to right-click it and choose Open the first time, because it isn't notarized.

## Permissions

macOS may ask for:

- **Folders** (Downloads, Documents, Desktop) when you measure or search them. The weekly background scan avoids Desktop and Documents so it never prompts unattended.
- **Automation** (Terminal, Finder) the first time you use *Run in Terminal* or trash an app.
- **Notifications**, for the weekly summary.
- **Full Disk Access** (optional) to include Mail, Messages and other apps' containers. Without it they're skipped and reported.

An ad-hoc-signed app's permission is tied to its exact build, so **if you rebuild, macOS may ask for Full Disk Access again.**

## Command line

The same engine, for terminals and scripts. It's bundled at `DiskTidy.app/Contents/MacOS/disktidy-cli`, or run it from source with `swift run disktidy-cli`.

```bash
disktidy-cli scan                    # ranked cleanup suggestions
disktidy-cli explore home --top 15   # measure and list the biggest folders (saves the scan)
disktidy-cli large --min 500         # largest files from the last scan
disktidy-cli diff                    # what grew between the last two scans
disktidy-cli dupes ~/Downloads       # find duplicate files
disktidy-cli autoclean               # dry run; add --yes --rules npm,pip to really run
disktidy-cli system                  # what fills "System Data"
disktidy-cli rules lint              # validate rules.json
```

Every command accepts `--json`. Nothing is deleted except by `autoclean --yes`.

**Shortcuts and automation.** `disktidy://scan` runs a scan and `disktidy://open/explorer` (or `cleanup`, `treemap`, `duplicates`, `changes`, `systemdata`, `settings`) opens that screen. Use them from Shortcuts' *Open URLs* action, or call the CLI with *Run Shell Script*.

## Add your own rules

Cleanups are data, not code: [`Resources/rules.json`](Resources/rules.json). Drop a `.json` file in `~/Library/Application Support/DiskTidy/rules.d/` to add your own, or open a pull request to add one for everyone. See [docs/RULES.md](docs/RULES.md). Rules you add can suggest but can never run commands or auto-clean.

## Safety

- Everything that moves or deletes files passes through **one safety check** that resolves real paths and refuses system locations, your home and its top-level folders, credentials, cloud-synced data and Apple's own apps.
- Deletions go to the **Trash** with Undo, and are logged in `~/Library/Application Support/DiskTidy/logs`.
- **Auto-clean is off by default**, runs only built-in safe rules you tick, uses structured actions rather than shell strings, and never follows symlinks.
- No network calls, no telemetry, no accounts.
- Read each command before you run it: several use `rm -rf`.

Details: [docs/DESIGN.md](docs/DESIGN.md) · reporting a problem: [SECURITY.md](SECURITY.md).

## Development

```bash
./scripts/test.sh                                    # test suite
swift build && .build/debug/DiskTidy --render-previews /tmp/previews   # draw every screen to PNG
```

```
Sources/DiskTidyCore/   scanning, index, safety, rules, duplicates, treemap (no UI)
Sources/DiskTidy/       the SwiftUI app: menu bar popover and main window
Sources/DiskTidyCLI/    disktidy-cli
Resources/rules.json    the built-in cleanup rules
Branding/               icons and social preview
docs/                   design and rules documentation
```

See [CONTRIBUTING.md](CONTRIBUTING.md). Code signing, notarization and automatic updates are not set up yet; they're tracked separately.

## License

[MIT](LICENSE)
