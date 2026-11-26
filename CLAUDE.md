# Commands

- Lint, test, build: `make lint`, `make test`, `make app`. Render UI to PNGs for a visual check: `make snapshot` (output in `build/snapshots`)

# Changelog

Log behaviour changes in CHANGELOG.md under [Unreleased], grouped by Added/Changed/Fixed/Removed.

- One line each, under 15 words. What changed, not how it was built.
- Skip trivia: wording, formatting, typos, no-behaviour refactors, test-only churn. Git history covers those.
- Write more than one line only if a future agent couldn't recover the reasoning from the code.
- Squash changes within the same day/version (do not add changes to changes).
- No version numbers; `make stamp-version` computes the CalVer at release.
- Truncate the oldest releases past 2000 lines.
