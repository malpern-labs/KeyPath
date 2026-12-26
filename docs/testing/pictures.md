# Seeing a screen without a Mac

The picture tests photograph KeyPath's real SwiftUI and AppKit screens, so they only run on macOS. The **Pictures** job runs them on GitHub's Mac and hands back every screen that differs from its reference.

## Get the pictures

1. Add the `pictures` label to the PR, or open **Actions → Pictures → Run workflow** and choose the branch. A filter such as `HardViewSnapshotTests` renders only part of the set.
2. Open the run and download the `pictures` artifact. `after/` has the new pictures and `before/` the references they replace. A brand-new picture has no `before`.

To run it again after a push, remove the label and add it back. The job gates nothing: changed pictures are a result, not a failure. It fails only when the tests did not finish, or a test failed without leaving a picture.

## Update the references

`after/` has the same folders as `Tests/KeyPathSnapshotTests/__Snapshots__`. Look at each picture, then copy over only the ones your change was meant to alter.

GitHub's Mac may draw slightly differently from the Macs that made the references. A picture you did not mean to change is a difference between machines or a real regression: compare `before` and `after`, and never copy the whole folder to make it quiet. The release still runs these tests on the releasing Mac with `Scripts/release-picture-tests.sh`.

## Pictures that already differ

The first run, on 2026-12-26 with no interface changes, matched 80 of 88 tests. These ten pictures differed and are not regressions in your PR:

- **Out of date or tied to one Mac (4):** `full-window-rules-tab`, `install-overlay-base`, `overlay-base-hjkl-letters` and `overlay-with-taphold-idle`. The references show symbols instead of key names, and an older status label. Some were last recorded in June.
- **Drawn differently on GitHub's Mac (6):** the three `metal-` frames, both `tour-page-3` pictures (no glow around the keys) and `settings-on-screen-tab` (a wider Auto segment). Record these on a real Mac only.
