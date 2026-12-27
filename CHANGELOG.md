# Changelog

Notable changes to Pasteup are recorded here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

<!--
Keep entries very short. Describe the feature or user-visible behavior, not the implementation.
Add upcoming changes under Unreleased. Group entries under Added, Changed, Deprecated,
Removed, Fixed, or Security; omit empty categories. List newest versions first.
Normally bump the version with make bump-patch, make bump-minor, or make bump-major.
These scripts move Unreleased entries into a new version section dated YYYY-MM-DD,
leaving Unreleased empty. Add release/compare links when publishing a release.
The existing versions have no published releases or tags yet; do not invent release dates or links.
-->

## Unreleased

### Changed

- Only the first History clip affects the clipboard; changes in Saved no longer do.
- Clearing the history also empties the clipboard.
- Pasting from Saved also puts the clip first in History and highlights it.

### Fixed

- Crash at launch when the stored history size was below 1. An invalid size now becomes the default, 50.
- Clips that couldn't be pasted could show up after the history was shortened at launch.
- Rich text could show up twice in History after a restart.
- A clip copied just before opening the picker wasn't highlighted yet.
- Crash when deleting a clip while the list can't be saved. An error shows and the clip stays.

## 0.2.1 - 2026-11-01

### Added

- This changelog.
- Automatic changelog version update when bumping the version.

## 0.2.0

### Added

- Drag to reorder History and Saved clips; order survives restarts.
- Drag outside the picker to delete or unsave a clip.

### Changed

- The clipboard follows the new first clip after reordering or deleting.

## 0.1.0

### Added

- Clipboard history, saved clips, filtering, and keyboard-driven pasting.
