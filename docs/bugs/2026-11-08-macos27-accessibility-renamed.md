# macOS 27 renamed Accessibility; KeyPath still said "Accessibility"

**Date:** 2026-11-08
**Status:** Fixed

## Symptom

On macOS 27.3 the setup page's fallback button read "Add KeyPath to
Accessibility", but it opened a pane called "Device Control and Data Access".
Many other messages (recording, keyboard capture, the wizard's status rows,
diagnostics, errors, the About window) also said "Accessibility".

## Cause

macOS 27 renamed the pane. Its own string table
(`SecurityPrivacyExtension.appex`, key `ACCESSIBILITY`) now reads "Device Control
and Data Access". `LISTEN_EVENT` still reads "Input Monitoring". KeyPath already
had `AccessibilityPermissionPresentation`, which switches the name on macOS 27, but
about 45 user-facing strings bypassed it.

## Fix

Those strings now take the name from
`AccessibilityPermissionPresentation.current.name`. Not changed: TCC service names,
enum raw values, the canonical `"Accessibility"` keys that
`displayName(for:)` maps, VoiceOver labels, and kindaVim's own "Accessibility"
mode.

## Related: a switch that is on but does not count

On the Air, the switch for KeyPath was on and KeyPath still read as denied. The
`com.keypath.KeyPath` row in the system TCC database had a code requirement for
an **Apple Development** signed build, and the installed app is **Developer ID**
signed. LaunchServices knew 46 copies of KeyPath (Trash, old snapshots), and
System Settings had attached the grant to one of them. Switching a row off and on
keeps its code requirement; only removing it with − and adding it again replaces
it. The fallback card now says so. To check a machine:

```bash
sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
  "select hex(csreq) from access where service='kTCCServiceAccessibility' and client='com.keypath.KeyPath'" \
  | xxd -r -p > /tmp/r && csreq -r /tmp/r -t
```

## macOS 27.3 build differences

The English `ACCESSIBILITY` entry reads “Device Control and Data Access” on
`26C5035r` and “System & App Protection Override” on `26C5056a`. Use the build
number when recording results. Checking the string table verifies the name
KeyPath reads. Verify the pane separately by choosing **Open System Settings**
in Setup and comparing its title with the instruction in KeyPath.

macOS 27.3 beta 3 (`26C5056a`, checked in a lab guest) splits the pane in two,
as Apple announced on 2026-11-16. The same `ACCESSIBILITY` key now reads
"System & App Protection Override", and a new key `ACCESSIBILITY_APPS` reads
"Accessibility". KeyPath's hard-coded "Device Control and Data Access" would name
a pane that no longer exists.

`AccessibilityPermissionPresentation.current` now reads the name for
`ACCESSIBILITY` from that string table at run time, in the language KeyPath's
interface uses, and falls back to the built-in name when the table or key is
missing.

**Verified 2026-12-02** in a lab guest on 27.3 beta 3 (`26C5056a`), current
master: KeyPath's "Open Settings" link (`Privacy_Accessibility`) opens "System &
App Protection Override", the grant lands there (shown as "Control your entire
Mac and all apps"), the pane still has the + button, and KeyPath then runs and
remaps (tap Caps Lock closed an open menu as Escape, pressed on a real keyboard).
The new separate "Accessibility" list is not involved.

Lab note: Parallels' simulated Caps Lock (`prlctl send-key-event`, key 66 or
scan code 58) toggles Caps Lock in the guest instead of reaching KeyPath as a
tap, so it cannot test Caps Lock rules. On 27.3, permission grants made in a
template also do not carry into its clones.
