---
layout: default
title: "Uninstall KeyPath"
description: "Back up your rules and remove KeyPath for a fresh reinstall"
permalink: /guides/uninstall/
---

# Uninstall KeyPath

These steps apply to the session-runtime build. For the system service and helper installed by **KeyPath 1.0.1**, see [Move from KeyPath 1.0.1 to the new runtime]({{ '/guides/upgrading-from-1-0-1/' | relative_url }}).

Open **Settings → Repair/Remove → Uninstall KeyPath…**, then choose **Back Up and Uninstall**.

KeyPath stops remapping and restores keyboard mappings it owns. It saves your rules,
preferences, and app data in a private **KeyPath-Uninstall-Backup-…** folder in
**Downloads**, removes the active settings and caches, moves the app to Trash, and
quits. Keep the backup if you may want your rules later; `README.txt` identifies the
original locations and `preferences.plist` contains your saved preferences.

Reinstalling starts with fresh KeyPath settings. macOS permission grants remain,
so previously approved permission steps may already be complete.

If backup or keyboard cleanup fails, nothing is removed. If a later removal step
fails, the dialog identifies the backup folder and explains the failure.

A configuration folder that is itself a symbolic link is backed up and detached;
its original target is preserved. If a parent folder such as `~/.config` is linked,
uninstall refuses to delete through it. Move KeyPath's settings to a local folder
before retrying.

Dragging the app to Trash in Finder keeps your settings. Use the Settings action
when you want a fresh reinstall.

## Older command-line link

If you installed the CLI with an earlier KeyPath version, check
`ls -l /usr/local/bin/keypath-cli`. If it is a symbolic link to the old
KeyPath app, you can remove that link with `sudo rm /usr/local/bin/keypath-cli`.

## From the command line

`keypath-cli uninstall` does the same thing. On its own it only shows what it would do;
add `--yes` to uninstall. Add `--reset-permissions` to also clear KeyPath's
privacy permission entries, so a reinstall asks for the remapping
permission again.

```bash
keypath-cli uninstall                        # show the plan; changes nothing
keypath-cli uninstall --yes                  # back up and uninstall
keypath-cli uninstall --yes --reset-permissions
```

With `--yes`, KeyPath still shows a dialog and does nothing until you click
**Uninstall**. Cancel, or no answer within about a minute and a half, leaves
everything as it was, including the permission entries. With
`--reset-permissions`, KeyPath clears the permission entries right after you
confirm and before it removes itself, because macOS can no longer find the app
once it is in the Trash. If the uninstall then fails, KeyPath stays installed
and asks for its permissions again.
