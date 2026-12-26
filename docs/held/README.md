# Held back from public releases

Guides and announcements for rules listed in `Sources/KeyPathRulesCore/HeldRules.swift`. Nothing here is
published or packaged. `Scripts/check-held-rules.py` stops a release if a public page names a held rule.

To release one, meet its conditions in [the release plan](../planning/keypath-1.7.md#held-back-from-the-public-release),
take it out of that list and put its texts back:

## Window Manager Shortcuts

Move [the guide](window-manager-shortcuts.md) to `guides/`, link it after Windows & App Shortcuts in `docs.md` and
`_includes/sidebar.html`, and add:

- **`CHANGELOG.md`**, under Added:

  > - **Window Manager Shortcuts.** If you use AeroSpace, OmniWM or Spaceman,
  >   Leader → Z now lists the shortcuts you have there while the app is running.
  >   Press a key to use one, and see the full shortcut beside it, so you learn them
  >   as you go. It's off until you turn it on, because KeyPath reads the app's
  >   settings file. It never changes it.

- **`guides/packs.md`**, after Window Snapping:

  > If you use AeroSpace, OmniWM or Spaceman, Leader then Z lists that app's own shortcuts while it is running.
  > KeyPath reads the app's settings file and never changes it.

- **`guides/layers.md`**, after Window Snapping in the table:

  > | **Window Manager Shortcuts** | Space + Z | AeroSpace's, OmniWM's or Spaceman's own shortcuts, while it's running |
