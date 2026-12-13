# Changelog

All notable changes to this project will be documented in this file.

The format is based on Keep a Changelog, and this project follows Semantic
Versioning once public release tags are established.

## [Unreleased]

## [1.5.2]

### Changed

- Window Snapping keeps **More shortcuts** beside the preview, even when a
  permission warning is visible. Open it to see display, Space and undo shortcuts.
- Offline Help now uses guides for the exact app version.

### Fixed

- Reimporting Karabiner-Elements rules keeps unrelated shortcuts for the
  same app. KeyPath reports conflicts before saving the imported app mappings.
- Gallery Undo stays in sync when you switch packs quickly.
- Setup waits for permission checks to finish before advancing.
- Configuration backups include rules. You can open older configuration-only
  backups for manual recovery.
- Karabiner import skips rules that would lose a required modifier or switch
  it to the other side of the keyboard. This includes tap-hold rules and
  chords with required modifiers. If you re-import a configuration, review
  skipped rules for shortcuts that previously used the wrong key.

## [1.5.1]

### Added

- Caps Word capitalizes one word and then turns itself off. Set it as the
  Caps Lock tap action or turn on the option to press both Shift keys. You can
  also show a small indicator beside the text cursor in supported editors.

### Changed

- Gallery previews show which bindings a pack will install. When bindings
  overlap, you can keep an existing shortcut and skip the incoming binding.
  Switching between Home Row Arrows and Home Row Mods takes one confirmation.
- New choices for built-in rules appear automatically. Changes that need a
  decision can be reviewed on the affected rule.

### Fixed

- The live keyboard overlay returns to the correct layer when you release a
  layer key or use up a one-shot layer.
- If a Gallery pack switch fails, KeyPath restores the previous pack and
  settings so your existing shortcuts still work.
- Setup distinguishes a missing macOS permission from a case that needs a
  restart. You can sign out of macOS while the Setup window is open.
- Changing rules while Caps Lock Remap is enabled for all keyboards no longer
  leaves remapping stopped.

## [1.5.0] - 2026-12-03

A new engine. KeyPath now runs entirely as you, with no privileged helper,
background daemon or virtual keyboard driver, and needs one permission.

### Requirements

- macOS 27 or later on Apple Silicon. Macs on macOS 15 or 26 should stay on 1.0.1.

### Changed

- Remapping runs in a process KeyPath starts in your own session. The
  privileged helper, the launch daemon and the Karabiner virtual keyboard
  driver from 1.0.x are gone, and installing KeyPath no longer asks for an
  administrator password or a driver approval.
- Setup asks for one permission to remap keys. The pane name varies by macOS
  build, even within 27.3. You may see "Device Control and Data Access" or
  "System & App Protection Override". Use the pane that Setup opens. KeyPath
  no longer asks for Input Monitoring or Full Disk Access.
- Moving from 1.0.1: the old helper and services are not removed
  automatically. Follow [Moving from KeyPath 1.0.1](https://malpern.github.io/KeyPath/guides/upgrading-from-1-0-1/)
  once; your rules are kept.

### Added

- Mapper: a key can switch to a layer only while it is held, held-layer
  targets appear as named actions, and assignments can be swapped, copied and
  pasted from the Edit menu.
- Overlay: keys show the legend of the current layer's trigger, held layers
  are announced in every overlay mode, keys with several actions show a hover
  card without opening Mapper, and Hyper has its own four-point symbol.
- Japanese translation of the interface, reviewed end to end.
- Links that open KeyPath (`keypath://`) now ask before running an action
  that changes something, and refuse actions KeyPath does not know.

### Fixed

- Dictation apps that start on a held modifier, such as Aqua Voice holding
  Control and Shift, no longer stop at once while KeyPath is running.
- The guided tour keeps its controls in view in short windows.
- Caps Lock conflicts are attributed to the rule that causes them.


## [1.0.0] - 2026-06-13

First stable public release.

### Security

- The bundled Kanata engine is compiled without the `cmd` feature: the root
  daemon physically cannot execute shell commands regardless of config
  contents — a stronger guarantee than the previous opt-in toggle. Hand-written
  `(cmd …)` actions now fail validation with a clear message; use the
  consent-gated **Script Execution** actions (which run as the user, not root)
  instead.

### Added

- 22 ready-to-use rule packs (Home Row Mods, Caps Lock remapping, Vim & Neovim
  navigation, Quick Launcher, Window Snapping, Auto Shift, Numpad/Symbol/Function
  layers, and more), each installable in one click from the Gallery with a live
  preview.
- Live keyboard overlay showing per-layer key behavior in real time, including
  tap-hold and chord behavior.
- The Mapper: visual remap builder for tap/hold/shift/combo behaviors, multi-tap,
  app-specific overrides, system actions, app launches, and layer jumps.
- QMK (`keymap.c`) and Karabiner (`karabiner.json`) import. QMK import is
  comprehensive; Karabiner import covers simple key-to-key remaps.
- Mapper/overlay support for optional per-key shifted output customization:
  `Shift + key` can send a separate output from the tap/default output for
  global keystroke mappings.
- Release-governance docs: `SECURITY.md`, `CODE_OF_CONDUCT.md`, and this
  changelog.

### Changed

- Shifted-output editing is intentionally constrained to global keystroke
  mappings and is disabled for app-specific mappings, system actions, URLs, and
  advanced hold/combo/tap-dance behaviors.

### Known limitations

- Home Row Layer Toggles in "Toggle" mode assume the layers they point at are
  also enabled; if not, those keys no-op on hold (the rest of the keyboard is
  unaffected).
- Karabiner import covers simple remaps only — tap-hold, layer/variable, and
  device/app-conditional rules are not translated yet and are skipped with a
  summary.
- Changing the Leader key is done in the Rules tab; the CLI and hand-edited
  config files don't yet propagate Leader-key changes.

## [0.0.0-internal]

### Notes

- Pre-public-release baseline. Historical internal changes prior to OSS launch
  are tracked in git history and project documentation.
