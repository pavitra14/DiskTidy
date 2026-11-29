# DiskTidy design

Status: living document. Scope is everything except code signing, notarization, Sparkle updates and the Homebrew cask, which are tracked separately.

## 1. Goals and non-goals

**Goal.** One local, open-source Mac app that answers both questions disk tools split between them:
*where is my space going* (OmniDiskSweeper, DaisyDisk) and *what should I do about it* (the cleanup suggestions).

**Principles**

1. **Local only.** No network calls, no telemetry, no accounts.
2. **Never surprising.** Nothing is deleted without an explicit click. Everything destructive goes through one safety gate, prefers the Trash, and is logged and undoable where possible.
3. **Honest numbers.** Sizes are allocated size, hard links are counted once, and anything we can't measure or can't read is reported as such, never as a silent zero. Savings that depend on APFS clones say "up to".
4. **Contributor friendly.** Cleanups are data (`rules.json`), not code.
5. **Modern, minimal, rich.** Calm surfaces and one accent colour, with depth from materials, motion and detail rather than chrome.

**Non-goals.** Memory cleaners, malware scanning, "optimize" buttons, deleting Photos or Messages data, telemetry, a privileged helper (needs Developer ID), Mac App Store distribution (needs a sandbox, which breaks the product).

## 2. Architecture

```
Package
├─ DiskTidyCore      library: everything testable, no SwiftUI
├─ DiskTidy          SwiftUI app: menu bar popover + main window
├─ DiskTidyCLI       executable "disktidy-cli": scan/diff/large/dupes/autoclean/rules
└─ DiskTidyCoreTests Swift Testing suite
```

`disktidy-cli` is named that way because `disktidy` and `DiskTidy` collide on a case-insensitive filesystem.

Requires macOS 15 (the main window uses `defaultLaunchBehavior(.suppressed)` so the app stays a pure menu bar item until you open it).

Every Core function takes an `Env` (home folder, clock, log folder, installed-app lookup) so tests run against temp folders and a fake clock instead of the real machine.

### Core modules

| Module | Responsibility |
|---|---|
| `Rules` | Load/validate `rules.json` and user rules, expand `~` and globs, nested-path de-duplication |
| `Shell` | argv-only process runner with a deadline (a hung Docker daemon can't hang a scan), local-only environment |
| `Probes` | Built-in named measurements for tools (Docker reclaimable size). JSON can reference a probe by name but can never supply a command to run at scan time |
| `DiskWalker` | `fts(3)` tree walk behind a `TreeScanner` protocol |
| `Index` | SQLite store of scans, folder sizes and the largest files |
| `Differ` | Folder growth between two scans |
| `Safety` | `SafetyPolicy` (the single gate) and `Trasher` (Trash + action log + undo) |
| `Scanners` | Apps (unused and orphaned leftovers), Downloads, stale projects, Time Machine, volumes, System Data, Full Disk Access |
| `Duplicates` | Size → partial hash → full hash; keep-one-Trash-the-rest; clone replace |
| `Treemap` | Squarified layout (pure function) |
| `AutoClean` | Opt-in, built-in rules only, structured actions, dry run, log |

## 3. Rules as data

`Resources/rules.json`, with extra rules loaded from `~/Library/Application Support/DiskTidy/rules.d/*.json`.

```json
{
  "version": 1,
  "rules": [{
    "id": "npm",
    "title": "npm cache",
    "detail": "Downloaded packages in ~/.npm.",
    "category": "devtools",
    "risk": "safe",
    "paths": ["~/.npm/_cacache"],
    "command": "npm cache clean --force",
    "minBytes": 104857600,
    "probe": "docker-reclaimable",
    "autoClean": { "kind": "deleteContents", "paths": ["~/.npm/_cacache"] }
  }]
}
```

- `paths` may contain `~` and `*` globs. Sizes are summed. A rule's size excludes any other rule's paths nested inside it (so `~/Library/Caches` doesn't double-count Homebrew).
- `probe` replaces path sizing with a named built-in measurement, if the tool is installed.
- `autoClean` is honoured **only for built-in rules**. Rules from `rules.d` are suggestion-only, which means a dropped-in JSON file can never cause code execution or deletion. Auto-clean actions are structured (`deleteContents` with paths, or `run` with an argv array), never shell strings.
- Validation (`disktidy-cli rules lint`, plus a unit test) checks unique ids, known risk and category values, safe paths and the autoClean scope.

## 4. Scan engine

**Engine: `fts(3)`**, one `stat` per entry.

- Size is `st_blocks * 512` (allocated, not logical).
- Hard links are counted once, via a `(st_dev, st_ino)` set consulted only when `st_nlink > 1`.
- `FTS_PHYSICAL` (never follow symlinks) and `FTS_XDEV` (never cross volumes).
- "Entire disk" scans `/System/Volumes/Data` directly, because `FTS_XDEV` from `/` stops at the firmlinks.
- The root's top-level children are walked in parallel; the hard-link set is lock-protected.
- Post-order accumulation: a stack of directory totals, one per `fts_level`.
- Output: folder totals, a bounded top-500 largest-files heap, counts, and a list of skipped folders with the reason.

Known limits, surfaced in the UI: APFS clones are counted at full size by both this engine and `du`; sizes can't see purgeable space or local snapshots.

**Behind `protocol TreeScanner`** so a faster engine can replace `fts` later without touching callers.

**Scope policy.**

| Scan | Walks | Prompts |
|---|---|---|
| Weekly background scan | Rule paths, project roots, Downloads, `/Applications` | None beyond Downloads |
| Explorer scan (user clicks) | Home folder (default), a chosen volume, or the entire disk | May prompt for Desktop, Documents, Downloads |

Without Full Disk Access, protected subtrees (`~/Library/{Mail,Messages,Safari,Containers,Group Containers,Calendars}`) are skipped and counted: "N folders not scanned (no access)". Never a silent zero.

**Full Disk Access.** Detected by trying to open `/Library/Application Support/com.apple.TCC/TCC.db`. The UI shows a banner with a deep link to the setting. An ad-hoc-signed app's grant is tied to its code hash, so each rebuild can drop it. This is documented in the README.

## 5. Index (SQLite)

System `sqlite3`, WAL, one transaction per scan, prepared statements, `PRAGMA user_version`, last 8 scans kept per root.

```sql
scans(id, root, started, finished, total_bytes, file_count, skipped_count, variant, fda)
dirs (scan_id, path, parent, bytes, files, PRIMARY KEY(scan_id, path)) WITHOUT ROWID
files(scan_id, path, bytes, mtime, PRIMARY KEY(scan_id, path))       -- top N only
INDEX dirs_parent(scan_id, parent)
```

`variant` is `full` (an explorer scan) or `background` (the weekly scan, which skips Desktop and Documents so it never triggers a privacy prompt). **The diff only compares scans of the same variant**, ignores anything skipped in either scan, and subtracts a skipped folder's contribution from the folders above it, so granting Full Disk Access between two scans never looks like gigabytes of growth.

Only folders of 1 MB or more are stored (smaller ones are still counted in their parents). The explorer lists a folder's files by live enumeration (cheap for one folder) and shows folder sizes from the index. The same index powers the explorer, the treemap, the large-files view and the "what changed" diff.

## 6. Safety model

Every destructive action (Explorer Trash, duplicate removal, auto-clean, orphan cleanup, Downloads cleanup) calls `SafetyPolicy.check(url)` first. It:

- resolves the real path and rejects symlinks that escape the allowed area;
- rejects `/`, `/System`, `/Library`, `/usr`, `/bin`, `/private`, `/Users`, any volume root, the home folder, `~/Library`, `~/Desktop`, `~/Documents`, `~/Downloads`, `~/Movies`, `~/Music`, `~/Pictures`, `/Applications`, and the scan root itself;
- rejects paths with fewer than three components and any `..` component;
- only allows paths under the home folder, `/Applications`, or a root the user explicitly picked.

`Trasher` moves items to the Trash (`FileManager.trashItem`), appends a JSON line to `~/Library/Application Support/DiskTidy/logs/actions.log` (not under `~/Library/Logs`, which the "User logs" cleanup would empty), and keeps `(original, trashed)` pairs so the UI can offer Undo.

**Auto-clean** is off by default, built-in rules only, structured actions only, supports `--dry-run`, and logs every action.

**Orphaned leftovers** (data of apps that are already gone) match only folder names shaped like bundle IDs, exclude `com.apple.*` and Group Containers, treat any installed app whose id is a prefix of the candidate (or vice versa) as installed, and are always Review, moved to the Trash, never deleted.

**Duplicates.** Group by size, then a hash of the first and last 64 KB, then a full SHA-256. The primary action is keep one and Trash the rest. Clone replacement is under Advanced: skip hard-linked files, re-hash both immediately before acting, clone to a temp name beside the file, copy the replaced file's metadata, atomically rename over it.

## 7. Experience design

**Two surfaces**

1. **Menu bar popover** (compact, 340 pt). Disk ring, the "reclaimable" number, the top three suggestions with one-click Copy/Run, and "Open DiskTidy".
2. **Main window** with a sidebar. *Cleanup · Explorer · Treemap · Large files · Duplicates · Changes · System Data · Settings.*

**Look**

- **One accent, flat.** Deep teal for filled buttons (white text on it passes 4.5:1), an adaptive teal for menus, switches and links (brighter on dark backgrounds, deeper on light). The teal-to-indigo gradient lives only in the app icon. No gradients, no violet, no glass in the interface.
- **System controls.** Native bordered and prominent buttons, pickers, steppers, switches and checkboxes. Nothing custom pretends to be a control.
- **The signature is the storage bar.** One horizontal bar for the whole disk: what's in use, what you can clear (one segment per suggestion) and what's free. Hovering a suggestion lights its slice. It is the headline's companion, not a decoration.
- **Typography does the hierarchy.** SF at its default design (no rounded variant), tabular numerals for sizes, one headline sentence ("12.5 GB can be cleared safely") instead of a metric card. Sentence case everywhere; no tracked capitals, no eyebrows.
- **Lists, not cards.** Suggestions are grouped rows with hairline dividers ("Start here", "More to review"). Risk is one coloured word, not a capsule; "Recommended" is a group, not a tag. A boxed container is used only for genuinely separate sets (Settings groups, Changes).
- **Plain icons.** Monochrome SF Symbols, one weight, no tinted tiles. The sidebar shows the real app icon.
- **No decoration standing in for content.** No rings, no sparklines in headers. The free-space chart lives on Changes with labelled axes.
- **Copy.** Sentences, not dot-joined strings. Risk labels are explained in a popover and tooltips.
- **Motion.** One authored moment (the headline number counting), quick ease-out for expanding rows, a toast with Undo. Nothing bounces.
- Full light and dark support, VoiceOver labels on controls, hover and keyboard states on every interactive row.

**Activation policy.** The app is an accessory (no Dock icon) until the main window opens; it then becomes a regular app (menus, ⌘ shortcuts, text-field editing work) and returns to accessory when the window closes.

**Automation.** `disktidy://scan` and `disktidy://open/<section>` URL schemes, plus `disktidy-cli … --json`, so Shortcuts can drive it with "Open URLs" and "Run Shell Script". Native App Intents need Xcode's metadata processor and are out of scope for a Command Line Tools build.

## 8. Testing and verification

- **Swift Testing** (XCTest isn't available with Command Line Tools alone). `scripts/test.sh` adds the framework and rpath flags only when `xcode-select -p` points at Command Line Tools; CI runs plain `swift test`.
- Tests run against temp folders with an injected `Env`: walker vs `du` (hard link, sparse file, clone), safety denylist and symlink escape, rule lint, treemap geometry, differ, index round trip, duplicates (identical, same size different content, hard links), orphan matching, Downloads and project age logic, auto-clean path safety.
- **Headless rendering.** `DiskTidy --render-previews <dir>` hosts each view in an offscreen `NSWindow` and writes PNGs from fixture data (no Screen Recording permission needed). Used to inspect the UI and to produce README screenshots.
- **Bundle check.** Copy the built `.app` somewhere else, delete `.build`, run the CLI scan: `rules.json` must still load.
- **CI** (`.github/workflows/ci.yml`): build, test, bundle on a macOS runner. Unverified until pushed.

## 9. Phases

| Phase | Contents | Gate |
|---|---|---|
| 0 | Core/App/CLI split, `Env` injection, test harness | builds, tests run |
| 1 | Rules as data and 20+ new rules, orphans, large files, FDA banner, tests, CI, contributor files | tests green, `rules lint` clean |
| 2 | `fts` walker, SQLite index, explorer, diff, safety gate and Trash/undo | walker matches `du`, safety tests |
| 3 | Treemap, duplicates, volumes, System Data | previews inspected |
| 4 | Opt-in auto-clean, URL scheme and CLI JSON, settings, polish | dry-run verified |

An advisor review is held at the end of phases 0–1, 2, 3–4, and before wrapping up.

## 10. Risks

- **Privacy prompts and ad-hoc signing:** prompts appear during user-initiated scans; grants may reset on rebuild. Mitigation: skip + count, document.
- **Performance at scale is unmeasured:** this machine holds about 12 GB. The walker is designed for large trees but not benchmarked on millions of files here.
- **Subprocess hangs:** every tool call has a timeout and is terminated, then killed, at the deadline.
- **Unattended prompts:** background scans never read protected folders (other apps' containers, Mail) without Full Disk Access; they are reported as skipped instead.
- **CI SDK skew:** runners may have an older SDK than the development machine. Avoid newest-only APIs.
- **Deletion bugs** are the worst failure mode: one gate, heavy tests, Trash first.
