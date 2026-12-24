---
layout: default
title: "Installation Wizard"
description: "What to expect when setting up KeyPath for the first time"
theme: parchment
header_image: header-installation-wizard.jpg
permalink: /guides/installation-wizard/
---

# Set up KeyPath

To remap keys across apps, keep KeyPath open while you’re signed in. KeyPath starts Kanata under your account and stops remapping when you quit. Setup needs one permission and installs no keyboard driver or system service.

## First launch

1. Open the downloaded disk image and drag **KeyPath** to **Applications**.
2. Open KeyPath from Applications and choose **Get Started**.
3. Choose **Open System Settings**. Turn on **KeyPath** in the privacy pane that opens. macOS may ask for your password.
4. Return to KeyPath. Remapping starts automatically, then the keyboard tour walks you through your first mapping.

The permission lets KeyPath read and send key presses. Under **Privacy & Security**, look for the name shown in Setup. Depending on your macOS build it may be **Device Control and Data Access** or **System & App Protection Override**. If you also see a separate **Accessibility** list, leave it unchanged.

If Setup offers **Restart KeyPath**, use it to apply the change.

If you opened the app from Downloads or the disk image, move it to Applications
and reopen it before granting access. If startup fails, KeyPath shows recovery
instructions.

## Caps Lock can do two jobs

The tour can set up Escape on a quick Caps Lock tap and Hyper when held, then
help you make a shortcut. KeyPath prepares a compatible keyboard automatically.
If it cannot, review **Settings → Status → Caps Lock remapping** and choose **Check Again** if available.
See [Caps Lock and F18]({{ '/guides/driverless-caps-lock/' | relative_url }})
for compatibility, the F18 reservation, and recovery details.

## Keep mappings available after login

Enable **Launch at login** in **Settings → General → Startup**. It is optional.
If macOS needs approval, KeyPath offers **Open Login Items**. This starts KeyPath
after you sign in.

## Run setup again

Choose **File → Set Up KeyPath…**, or use the setup action in KeyPath’s menu-bar
menu. Setup helps with missing permissions or a runtime that has not started.

## Updates and removal

KeyPath checks for updates once a day and installs them when you quit; choose
**Check for Updates…** to check now. Your rules are stored separately and are
kept. After an update, **What’s New** appears only when KeyPath has notes for
that exact version. It stays out of the way on first launch.

Use **Settings → Repair/Remove → Uninstall KeyPath** to back up your settings
to Downloads, remove your rules and preferences, disable launch at login, and
move the app to the Trash. Reinstalling after this starts onboarding again.
Moving only the app to the Trash leaves your rules and preferences behind.
This build does not remove older system services or a driver installed by another
app. Keep any Karabiner-Elements driver used by Karabiner-Elements.

## When remapping is unavailable

Use the original keys on the login and lock screens and when entering passwords. Secure Input can pause remapping, for example in a protected password field. Leave the field, release held keys and try a mapped key in a blank TextEdit document.

See [Privacy and permissions]({{ '/guides/privacy/' | relative_url }}) for more.
