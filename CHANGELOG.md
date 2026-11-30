# Changelog

<!-- AI agents: add entries under the ## [Unreleased] header. Do NOT add version numbers or dates; `make stamp-version` adds them at release. Do NOT duplicate headings. The ## Known Bugs section must always stay pinned above ## [Unreleased]. Group entries under ### Added, ### Changed, ### Fixed, or ### Removed. Log only changes a reader would care about - new capability, changed or breaking behaviour, removals, real fixes. Skip cosmetic and housekeeping edits (wording, formatting, typos, refactors with no behaviour change, test-only churn); git history covers those. Combine or update items refined within the same session. Keep each entry to one terse line saying what changed - aim under 15 words. Write more only when the change is genuinely complex and the reasoning cannot be recovered from the code or git history. If the file exceeds 2000 lines, truncate the oldest releases. -->

## Known Bugs

## [Unreleased]

### Added

- Right-click a preset to have it set each time LinkBar launches
- A preset is highlighted while the camera holds all of its settings
- `make install` restarts LinkBar if it was running
- Right-click the menu bar icon to open LinkBar with the camera off until the preview is clicked
- Preview sets the camera to 1080p 60 fps when no other app is using it
- `linkctl format` shows or sets the camera's video format

### Changed

- Presets no longer save or set audio; audio saved in existing presets is ignored
- Cmd+Q in the popover quits LinkBar

### Fixed

- Opening the preview no longer drops the camera's frame rate to 25 fps

## [2026.11.7] - 2026-11-27

### Added

- Right-click a preset to update it to the current settings
- Preview shows the resolution and frame rate the camera is sending

### Changed

- Closing the popover releases its views and camera preview, lowering idle CPU and memory

### Fixed

- Preview takes the shape of the camera's video instead of cropping it to widescreen
- Browsers such as Brave can change the camera's resolution again after the preview has been open

## [2026.11.5] - 2026-11-27

### Added

- Preview opens in its own resizable window that remembers its size
- Reset button on the image page puts image settings back to defaults

### Changed

- "Let the Mac set microphone volume" is no longer experimental

### Removed

- Auto framing speed and "mute microphone in privacy mode", which had no effect on the 2C Pro
