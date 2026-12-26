# Seeing a screen without a Mac

The picture tests photograph KeyPath's real SwiftUI and AppKit screens, so they only run on macOS. The **Pictures** job runs them on GitHub's Mac and hands back every screen that differs from its reference.

## Get the pictures

1. Add the `pictures` label to the PR, or open **Actions → Pictures → Run workflow** and choose the branch. A filter such as `HardViewSnapshotTests` renders only part of the set.
2. Open the run and download the `pictures` artifact. `after/` has the new pictures and `before/` the references they replace. A brand-new picture has no `before`.

To run it again after a push, remove the label and add it back. The job gates nothing: changed pictures are a result, not a failure. It fails only when the tests did not finish, or a test failed without leaving a picture.

## Update the references

`after/` has the same folders as `Tests/KeyPathSnapshotTests/__Snapshots__`. Look at each picture, then copy over only the ones your change was meant to alter.

GitHub's Mac may draw slightly differently from the Macs that made the references. A picture you did not mean to change is a difference between machines or a real regression: compare `before` and `after`, and never copy the whole folder to make it quiet. The release still runs these tests on the releasing Mac with `Scripts/release-picture-tests.sh`.
