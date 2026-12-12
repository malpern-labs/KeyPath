---
layout: default
title: "Setting Up KeyPath"
description: "Allow KeyPath to remap keys while signed in and test your first mapping"
theme: parchment
header_image: header-installation.jpg
permalink: /getting-started/installation/
---


# Setting Up KeyPath

KeyPath runs while you’re signed in. The app starts Kanata under your account to apply your rules. Quitting KeyPath stops remapping. Setup needs one permission and installs no keyboard driver or system service.

> This guide is for **session-runtime builds on macOS 27 or later**. If your download is **KeyPath 1.0.1**, use the [1.0.1 setup guide](https://github.com/malpern-labs/KeyPath/blob/v1.0.1/getting-started/installation.md). If you already installed 1.0.1 and are switching to a session-runtime build, [remove the old keyboard service first]({{ '/guides/upgrading-from-1-0-1/' | relative_url }}).

---

## What You'll Get

Once setup is complete, KeyPath gives you:

- **Remapping across apps** — tap Caps Lock for Escape and hold it for Hyper on a compatible keyboard
- **App launching** — Hold one key + press a letter to open any app instantly
- **Window tiling** — Snap windows to halves, thirds, or corners with a key combo
- **Home row shortcuts** — Your modifier keys live under your fingertips, not in the corner

![Screenshot — The KeyPath overlay with rules panel]({{ '/images/help/full-window-rules-tab.png' | relative_url }})

Want to see what's possible before you start? Check out [What You Can Build]({{ '/guides/use-cases/' | relative_url }}).

---

## Before You Start

- **macOS 27 or later** is required
- **An Apple Silicon (M-series) Mac** is required; Intel Macs are not supported
- If you run **Karabiner-Elements** or another keyboard remapper, quit it first

> ⚠️ **Watch out:** Two remappers working on the same keys interfere with each other. Quit the other one before continuing. You can always switch back later — see [From Karabiner-Elements]({{ '/migration/karabiner-users/' | relative_url }}).

---

## Step 1: Put KeyPath in Applications

1. Open the downloaded disk image and drag **KeyPath** to **Applications**.
2. Open KeyPath from Applications and choose **Get Started**.

> ⚠️ **Watch out:** If you opened KeyPath from Downloads or straight from the disk image, move it to Applications and reopen it **before** granting access. macOS ties the permission to the app's location.

---

## Step 2: Allow KeyPath to remap keys

Choose **Open System Settings** in Setup. Under **Privacy & Security**, turn on **KeyPath** in the pane that opens. Only KeyPath needs access. macOS may ask you to confirm with your password or Touch ID.

This permission lets KeyPath read key presses and send remapped keys. The English pane name varies by macOS build. You may see **Device Control and Data Access** or **System & App Protection Override**. Follow the name shown in Setup. If you also see a separate **Accessibility** list, leave it unchanged.

![KeyPath enabled in Device Control and Data Access]({{ '/images/help/screenshot-accessibility-settings.png' | relative_url }})

The other apps in this example are lab tools. Leave your other apps’ settings as they are.

KeyPath does not ask for Input Monitoring or Full Disk Access. Later, if you add an action that controls another app (for example an AppleScript action), macOS may ask once for Automation permission for that app.

---

## Step 3: Return to KeyPath

Switch back to KeyPath. It checks that it can actually read and send keys, then starts remapping on its own. There is no separate "start" step.

The keyboard tour then walks you through your first mapping. It can set up Caps Lock to act as Escape on a quick tap and as a Hyper key when held — see [Caps Lock and F18]({{ '/guides/driverless-caps-lock/' | relative_url }}) for details.

---

## Verify It's Working

Look for **Ready** in the overlay header. Open a blank TextEdit document and try a key you mapped in the tour. Check the result in TextEdit even if the overlay looks correct.

![Ready in the KeyPath overlay header]({{ '/images/help/install-overlay-health-green.png' | relative_url }})

If the letters differ, choose **Keymap → System** in the overlay settings to [follow your Mac’s input source]({{ '/guides/alternative-layouts/' | relative_url }}). If you choose an alternative layout such as Colemak in KeyPath, switch macOS to **U.S.** to avoid remapping twice.

---

## Keep It Running After Login (Optional)

Turn on **Launch at login** in **Settings → General → Startup**. If macOS needs approval, KeyPath offers **Open Login Items**.

This starts KeyPath after you sign in. It does not remap the login screen.

---

## Where Remapping Doesn't Apply

Use the original keys at login, on the lock screen and when entering passwords. Remapping pauses while macOS Secure Input is active, including in protected password fields. Leave the protected field and release any held keys, then test again in TextEdit.

---

## If Something Went Wrong

| Problem | Fix |
|---------|-----|
| The toggle is on but setup still shows a warning | Choose **Restart KeyPath** if offered, or quit and reopen the app. |
| KeyPath doesn't appear in the privacy pane | Make sure KeyPath is in Applications and was opened from there, then run setup again. |
| Remapping doesn't start | Choose **File → Set Up KeyPath…**. Setup shows what is missing and offers recovery steps. |
| Keys behave strangely with another remapper installed | Quit Karabiner-Elements or the other remapper, then run setup again. |
| Permission granted but a key isn't remapped | Check that the rule is turned on, and that you aren't in a password field. |

> 💡 **Tip:** You can re-run setup any time from **File → Set Up KeyPath…** or from KeyPath's menu-bar menu. It only shows what still needs attention.

---

## Updating and Removing

- **Update:** KeyPath checks for updates once a day and installs them when you quit. Choose **Check for Updates…** in the KeyPath menu to check now, or change this in **Settings → General → Updates**. Your rules are stored separately and are kept.
- **Remove:** see [Uninstall KeyPath]({{ '/guides/uninstall/' | relative_url }}) to back up your rules and remove the session-runtime build.

---

## What's Next

You're set up! Here are the best places to go from here:

- [Keyboard Concepts]({{ '/guides/concepts/' | relative_url }}) — Layers, tap-hold, and the ideas behind modern keyboard customization
- [What You Can Build]({{ '/guides/use-cases/' | relative_url }}) — Real examples: app launching, window tiling, Vim-style navigation
- [Shortcuts Without Reaching]({{ '/guides/home-row-mods/' | relative_url }}) — Turn your home row into modifier keys so you never leave home position
- [Privacy & Permissions]({{ '/guides/privacy/' | relative_url }}) — Exactly what KeyPath accesses and why

---

## Resources

- [Apple: Allow Accessibility apps to access your Mac](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac) ↗
- **[Back to Docs](https://malpern.github.io/KeyPath/docs)**
