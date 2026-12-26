# Changing any rule stopped remapping while a Caps Lock rule was on

**Date:** 2026-12-24
**Area:** session runtime, all-keyboards Caps Lock
**Affected:** 1.5.2 and 1.6 builds before this fix

## Symptom

With Caps Lock Remap on, turning on Home Row Mods failed with "Failed to load
configuration: engine is not running". Trying again saved the rule, but
remapping stayed off with "Remapping could not start: Quit and reopen KeyPath to
recover." Ordinary typing kept working.

```
06:49:17.042  configuration saved (Home Row Mods on)
06:49:17.638  [SessionWorker] Finishing: state=failed reason=managed-caps-profile-changed
06:49:18.288  Reload error: engine is not running      -> the change is rolled back
06:49:20.637  Restarting session: Caps Lock profile changed
06:49:24.034  configuration saved again (second try)
06:49:25.450  [SessionWorker] Finishing: state=failed reason=managed-caps-profile-changed
06:49:28.302  Terminal failure: managed-caps-profile-changed
```

## Cause

The worker compares the configuration file with the one it was admitted with.
A profile needs a new session only if it no longer runs as managed Caps Lock
under the reserved key. The single-keyboard check re-admits a changed file and
keeps the session when it still fits. The all-keyboards check, the default since
292078950, retired the session on any changed digest.

The replacement worker usually hid this. It showed when the check ran between
the save and the reload, so the save was rolled back, or when another save
landed while the replacement was starting. Startup treated that second case as
final.

## Fix

- Both modes use `SessionRuntimeWorker.profileCheck`. The session stays up and
  adopts the new digest unless the profile no longer fits the reserved key.
- A startup that ends because the configuration changed underneath it is
  retried, at most three times until a session becomes ready.
