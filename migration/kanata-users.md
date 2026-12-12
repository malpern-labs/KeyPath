---
layout: default
title: "Tips for Existing Kanata Users"
description: "Check compatibility and link an existing Kanata configuration"
theme: parchment
header_image: header-kanata-users.jpg
permalink: /migration/kanata-users/
---


You can keep editing a Kanata configuration in your text editor. Before switching, make a backup and check whether your rules work in KeyPath. The setup wizard can link to your original file and modify it.

## What changes when you switch

KeyPath.app starts its own Kanata worker under your account. It uses a private local socket for communication. You don’t need a TCP port, a root service or a keyboard driver. Avoid running standalone Kanata and KeyPath on the same keyboard at the same time.

Keep KeyPath open for remapping. **Settings → General → Startup → Launch at login** starts it after you sign in. Use the original keys at login, on the lock screen and when entering passwords. Remapping pauses while Secure Input is active.

## Link your configuration

1. Back up the main file and any files it includes. To keep the original untouched, work with a separate copy.
2. Open KeyPath from Applications. You can reopen Setup with **File → Set Up KeyPath…**. Setup looks for a running Kanata process and common configuration files such as `~/.config/kanata/kanata.kbd`.
3. Check the file path before choosing **Use This Config**. Use **Choose Different** to select another file, or **Choose Config File** if Setup found none.
4. Follow Setup’s instructions to stop any other Kanata instance. Choose **Open System Settings** when prompted and turn on **KeyPath** in the [privacy pane shown by Setup]({{ '/guides/installation-wizard/' | relative_url }}).

KeyPath links `~/.config/keypath/keypath.kbd` to the selected file. If the file lacks the following line, KeyPath backs it up and adds the line at the top of the **selected file**.

```lisp
(include keypath-apps.kbd)
```

KeyPath generates `~/.config/keypath/keypath-apps.kbd` for app-specific rules. Keep your own edits in the main file or your own includes. Changes to this generated file can be replaced.

## Check compatibility

- **Device filters.** KeyPath’s session worker rejects `macos-dev-names-include` and `macos-dev-names-exclude`. If a rule must be limited to one device, keep using your existing setup until you have a suitable replacement. Removing a filter could apply a rule to another keyboard.
- **Commands.** The bundled engine does not run raw Kanata `(cmd ...)` actions. KeyPath handles [action messages]({{ '/guides/action-uri/' | relative_url }}) such as `push-msg` in the app. [Script execution]({{ '/guides/script-execution/' | relative_url }}) is off by default.
- **Visual editing.** Handwritten rules may have no equivalent in the editor. If KeyPath cannot reproduce your configuration, it refuses to overwrite it when saving global rules. Keep editing the file directly or make a backup before converting it.
- **Keyboard layouts.** Kanata key names describe physical positions. **Keymap → System** follows your Mac’s input source. **QWERTY** shows fixed U.S. labels. Both remove KeyPath’s layout remaps. Other keymaps generate base-layer mappings, so use the **U.S.** input source in macOS to avoid applying a layout twice.

## Test your configuration

Check your configuration with the bundled [command-line tool]({{ '/guides/cli/' | relative_url }}).

```bash
/Applications/KeyPath.app/Contents/MacOS/keypath-cli config check
```

If validation fails, review the reported error and make sure relative includes still resolve. If remapping won’t start, check **Settings → Status** and use **File → Set Up KeyPath…**. Review `~/Library/Logs/KeyPath/keypath-debug.log` locally if needed. Logs can contain key names.

Once KeyPath reports **Ready**, try a mapping in a blank TextEdit document. Test a tap, a hold and any custom layers you depend on. If you return to standalone Kanata, quit KeyPath first and restore your backup so your original configuration can run independently.

---

## Next Steps

- **[Shortcuts Without Reaching]({{ '/guides/home-row-mods/' | relative_url }})** — KeyPath's opposite-hand activation, fast typing protection, and per-finger timing make HRM more reliable
- **[What You Can Build]({{ '/guides/use-cases/' | relative_url }})** — Concrete examples: Hyper key launcher, window tiling, Vim everywhere
- **[Launching Apps]({{ '/guides/action-uri/' | relative_url }})** — Launch apps, open URLs, and tile windows from your Kanata config
- **[Window Management]({{ '/guides/window-management/' | relative_url }})** — App-specific keymaps that switch automatically
- **[One Key, Multiple Actions]({{ '/guides/tap-hold/' | relative_url }})** — All four tap-hold variants explained
- **[Alternative Layouts]({{ '/guides/alternative-layouts/' | relative_url }})** — Colemak, Dvorak, and other keymaps
- **[Keyboard Layouts]({{ '/guides/keyboard-layouts/' | relative_url }})** — Physical keyboard support

## Architecture details

- [How the app talks to the worker](https://github.com/malpern-labs/KeyPath/blob/master/docs/adr/adr-046-session-engine-control-channel.md)
- [App-specific keymaps](https://github.com/malpern-labs/KeyPath/blob/master/docs/adr/adr-027-app-specific-keymaps.md)

## Getting Help

- **[GitHub Issues](https://github.com/malpern-labs/KeyPath/issues)** — Report bugs or ask questions
- **[Privacy & Permissions]({{ '/guides/privacy/' | relative_url }})** — What KeyPath accesses and why
- **[Kanata documentation](https://github.com/jtroo/kanata/blob/main/docs/config.adoc)** — Full Kanata config reference ↗
- **[Kanata GitHub](https://github.com/jtroo/kanata)** — Kanata source code and discussions ↗
- **[Back to Docs](https://malpern.github.io/KeyPath/docs)**
