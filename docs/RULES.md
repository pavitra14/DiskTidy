# Writing rules

A rule teaches DiskTidy about one known disk hog and the command that clears it. Rules are plain JSON.

- Built in: [`Resources/rules.json`](../Resources/rules.json)
- Yours: any `*.json` in `~/Library/Application Support/DiskTidy/rules.d/` (open it from **Settings → Open your rules folder**)

```json
{
  "version": 1,
  "rules": [
    {
      "id": "npm",
      "title": "npm cache",
      "detail": "Downloaded packages in ~/.npm.",
      "category": "devtools",
      "risk": "safe",
      "paths": ["~/.npm/_cacache"],
      "command": "npm cache clean --force",
      "minBytes": 104857600,
      "estimated": false,
      "probe": "brew-cleanup",
      "autoClean": { "kind": "run", "argv": ["npm", "cache", "clean", "--force"] }
    }
  ]
}
```

## Fields

| Field | Required | Meaning |
|---|---|---|
| `id` | yes | Unique, lowercase kebab-case (`my-tool-cache`). Also what snoozes are keyed by, so don't rename it. |
| `title` | yes | Short name shown in the list. |
| `detail` | yes | One or two sentences: what it is and what happens if it's removed. |
| `category` | yes | `system`, `devtools`, `ai`, `apps`, `downloads`, `projects`, `backups` or `other`. |
| `risk` | yes | `safe`: regenerates by itself, no loss. `review`: look first. `careful`: can delete data you want. |
| `paths` | yes | Folders or files to measure. Start with `~/` or `/`. `*` and `?` globs work. Sizes are added together. |
| `command` | yes | What the user copies or runs in Terminal. Shown, never executed by the scanner. |
| `minBytes` | no | Don't suggest it below this size. Default 100 MB. |
| `estimated` | no | `true` if the path size is an upper bound of what the command frees. The UI shows "≤". |
| `probe` | built-in only | Name of a built-in measurement that replaces path sizing when the tool is installed: `docker-reclaimable`, `brew-cleanup`, `docker-images`, `docker-containers`, `docker-volumes`, `docker-build-cache`, `docker-disk-slack`. |
| `probeOnly` | built-in only | With a `probe`: show the rule only when the probe returns a size. `paths` may then be empty. |
| `rebuild` | no | How hard it is to get back: `fast` (seconds), `minutes`, `slow`. Shown on the suggestion. |
| `inUseBy` | no | Executable names (`Xcode`) that mean the tool is running. The row says so and auto-clean skips the rule meanwhile. |
| `autoClean` | built-in only | An opt-in unattended action. Requires `risk: safe`. See below. |

`~/Library/Caches` contains other rules' folders (Homebrew, pip…). That's fine: a rule's size automatically excludes any other rule's paths nested inside it.

## What your own rules can't do

Rules loaded from `rules.d` can suggest, nothing more. Their `probe` and `autoClean` fields are ignored, so a file dropped in there can never run a command or delete anything on its own.

## Auto-clean (built-in rules only)

`autoClean` is a structured action, never a shell string:

```json
{ "kind": "deleteContents", "paths": ["~/Library/Developer/Xcode/DerivedData"] }
{ "kind": "run", "argv": ["npm", "cache", "clean", "--force"] }
```

- `deleteContents` empties the listed folders (they stay). Every entry goes through the safety policy and symlinks are removed as links, never followed. Its `paths` must be a subset of the rule's `paths`.
- `run` executes the program directly with those arguments, with a time limit.
- Only `safe` rules qualify. The user must switch auto-clean on and tick each rule in Settings.

## Check your work

```bash
swift run disktidy-cli rules lint                 # validate rules.json
swift run disktidy-cli rules lint path/to/my.json # validate another file
swift run disktidy-cli scan                       # see it appear
```

The lint catches duplicate or badly formed ids, the same path in two rules (it would be counted twice), relative or `..` paths, unknown probes, and auto-clean on non-safe rules.

## Project files

A project can say which of its own folders are regenerable with a `.disktidy.json` at its root:

```json
{ "version": 1, "artifacts": [ { "path": "dist", "label": "Bundler output", "hint": "npm run build", "rebuild": "minutes" } ] }
```

A cloned repository is untrusted, so this file can only describe folders inside its own project. Paths must be relative, with no `..` or wildcards, can't be `.git`, and can't resolve outside the project through a symlink. The file can't carry commands or auto-clean, is ignored if it's a symlink or over 64 KB, and what it declares is always shown as **Review** with its source. Entries that are refused are listed in the Projects view.
