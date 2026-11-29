# Security policy

DiskTidy can move files to the Trash and, if you opt in, run a short list of built-in cleanups. A bug that deletes or exposes the wrong thing is a security bug.

## What counts

- A way to make DiskTidy move, delete or overwrite something outside what it was asked to (a path-handling or symlink problem, a rule that escapes its folder, a way around the safety checks).
- A way for a rules file, a folder name or a filename to run code or trigger auto-clean.
- Anything that sends data off your Mac. DiskTidy makes no network calls.

## Reporting

Please **don't** open a public issue for these. Use GitHub's private vulnerability reporting on this repository (Security tab → Report a vulnerability). Include your macOS version, what you did and what happened.

I'll acknowledge reports as soon as I can, and credit you in the fix unless you'd rather not be named.

## The safety model, briefly

- Everything destructive passes through one check (`SafetyPolicy`) that resolves real paths and refuses system locations, your home and top-level folders, credentials, cloud-synced data and Apple's apps.
- Deletions go to the Trash by default, are logged in `~/Library/Application Support/DiskTidy/logs`, and can be undone.
- Auto-clean is off by default, runs built-in safe rules only, uses structured actions rather than shell strings, and never follows symlinks.
- Rules you add yourself can suggest but can never run anything.

The full design is in [docs/DESIGN.md](docs/DESIGN.md).
