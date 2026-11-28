<p align="center">
  <img src="Branding/icon.png" alt="DiskTidy icon" width="128" height="128">
</p>

<h1 align="center">DiskTidy</h1>

<p align="center">
  Weekly disk cleanup suggestions for your Mac's menu bar.<br>
  Local only · Open source · MIT
</p>

A small macOS menu bar app that scans your disk once a week and suggests the exact commands to free up space. It never deletes anything on its own: you read the command, then copy it or run it in Terminal yourself.

Everything runs locally. There are no network calls, no analytics and no accounts.

## What it finds

| Category | Examples |
|---|---|
| Caches and logs | `~/Library/Caches`, `~/Library/Logs`, Trash |
| Developer tools | Xcode DerivedData, iOS DeviceSupport, old simulators, Homebrew, npm, Yarn, pnpm, pip, Gradle, CocoaPods, Cargo, Docker |
| Stale project folders | `node_modules`, Python venvs, Rust `target`, SwiftPM `.build`, `.next` in projects untouched for 60+ days |
| Unused apps | Apps not opened for 90+ days, plus the data they left in `~/Library` |
| Downloads | Old `.dmg`/`.pkg` installers, files untouched for 60+ days, files over 500 MB |
| Other | iPhone/iPad backups, Time Machine local snapshots |

On top of that, a **Biggest folders** tab (run on demand) lists the largest folders in your home folder, `~/Library` and Application Support, so you can spot things the built-in list doesn't know about.

## How it helps

- **Weekly schedule.** It re-scans on launch if the last scan is over 7 days old, then checks hourly. A notification appears only if at least 2 GB can be reclaimed or your disk is under 15% free.
- **Ranked suggestions.** Items are scored by size, safety and growth. The top three safe items are tagged *Recommended*.
- **Risk labels.** *Safe* items regenerate automatically, *Review* items need a look first, and *Careful* items (Docker volumes, device backups) can delete data you want.
- **Growth tracking.** Shows what grew since the last scan, plus a free-space trend chart.
- **Snooze or hide.** Every suggestion has a menu to snooze it for 30 days or never suggest it again.
- **Reversible where possible.** App and Downloads cleanups move items to the Trash instead of deleting them.
- **Run all safe.** One button gathers every *Safe* command, shows you the list, and opens it in Terminal after you confirm.

## Requirements

- macOS 14 (Sonoma) or newer
- Xcode Command Line Tools (Swift 5.9 or newer). The full Xcode app is not needed.

## Build and install

1. Install the command line tools if you don't have them:

   ```bash
   xcode-select --install
   ```

2. Clone and build:

   ```bash
   git clone https://github.com/pavitra14/DiskTidy.git
   cd DiskTidy
   ./build.sh
   ```

   This compiles a release build with SwiftPM, wraps it into `DiskTidy.app` (a menu bar app with no Dock icon) and ad-hoc signs it.

3. Run it, or move it to Applications:

   ```bash
   open DiskTidy.app
   # optional
   mv DiskTidy.app /Applications/
   ```

   Click the drive icon in the menu bar. Tick **Launch at login** so the weekly check keeps running.

Because you build it yourself, macOS Gatekeeper won't block it. If you copy a built `.app` to another Mac, you'll need to right-click it and choose Open the first time, since it isn't notarized.

## Permissions

macOS may ask for:

- **Files in Downloads** (or Documents/Desktop for the folders tab) when it measures them.
- **Automation of Terminal**, the first time you press *Run in Terminal*.
- **Notifications**, for the weekly summary.

The Trash and iPhone backups can read as empty until you grant DiskTidy Full Disk Access in System Settings → Privacy & Security.

## Command line

The binary can scan without opening the UI:

```bash
./DiskTidy.app/Contents/MacOS/DiskTidy --scan      # print suggestions and exit
./DiskTidy.app/Contents/MacOS/DiskTidy --folders   # print the biggest folders and exit
```

## Configuration

Thresholds live in [`Extras.swift`](Sources/DiskTidy/Extras.swift). Two can be overridden with environment variables, which is handy together with `--scan`:

```bash
DISKTIDY_APP_DAYS=30 ./DiskTidy.app/Contents/MacOS/DiskTidy --scan       # unused-app cutoff (default 90)
DISKTIDY_PROJECT_DAYS=30 ./DiskTidy.app/Contents/MacOS/DiskTidy --scan   # stale-project cutoff (default 60)
```

- To add or change what gets scanned, edit [`Rules.swift`](Sources/DiskTidy/Rules.swift). Each rule is a set of paths plus the command that clears them.
- Project search folders (`~/code`, `~/Developer`, `~/Projects`, and a few more) are listed in [`Projects.swift`](Sources/DiskTidy/Projects.swift). Documents and Desktop are left out on purpose to avoid macOS privacy prompts.

## Safety notes

- Read each command before you run it. Several use `rm -rf`.
- "Run all safe" runs every *Safe* command, including deleting `node_modules` in stale projects. It shows you the full list and asks first.
- Removing an app also permanently deletes its data in `~/Library`. The app itself goes to the Trash and can be restored; that data can't.
- Time Machine local snapshots are freed by macOS on its own when space runs low. Delete them only if you need space right now.
- Docker's size is the whole data folder, not just what `docker system prune` would free.

## Project layout

```
Sources/DiskTidy/
  DiskTidyApp.swift   app entry point and CLI flags
  AppModel.swift      scheduling, history, snooze, notifications
  ContentView.swift   menu bar UI
  Rules.swift         known disk hogs and their commands
  Scanner.swift       sizing with du, scan orchestration
  Extras.swift        unused apps, Downloads
  Projects.swift      stale project folders, leftovers, Time Machine, biggest folders
build.sh              builds and bundles DiskTidy.app
Branding/             app icon and menu bar glyph (SVG sources), .icns/PNGs, social preview, render.swift
```

The icon is drawn as a vector in [`Branding/icon.svg`](Branding/icon.svg). To re-render the PNGs and social preview after editing it, see [`Branding/render.swift`](Branding/render.swift).

## License

[MIT](LICENSE)
