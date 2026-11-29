## What this changes

<!-- One rule, one fix, or one view, in a sentence or two. -->

## How I checked it

<!-- What you ran and what you saw. For a new rule: how you confirmed the paths and command. -->

- [ ] `./scripts/test.sh` passes
- [ ] `swift run disktidy-cli rules lint` is clean (if you touched rules)
- [ ] Anything that deletes or moves files goes through `SafetyPolicy`
- [ ] I added or updated a test
