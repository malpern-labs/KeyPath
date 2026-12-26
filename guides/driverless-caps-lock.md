---
layout: default
title: "Caps Lock in KeyPath"
description: "Caps Lock rules across keyboards, keyboard exceptions, and compatibility"
permalink: /guides/driverless-caps-lock/
---

# Caps Lock in KeyPath

Add a Caps Lock rule in **Rules**, such as Escape on tap and Hyper on hold.
KeyPath applies the same rule to every compatible connected keyboard by default.
There is no keyboard to choose before the rule works. A keyboard connected later
is set up automatically once all keys are released.

Open **Settings → Rules**, click **Caps Lock Remap**, then choose **Keyboard Options** in the pack window. The **Caps Lock rules** switch turns Caps Lock
rules on or off for every keyboard. To limit them to a single keyboard, choose
**Use on one keyboard only…** below the keyboard list and pick it from the menu.
**Use on All Keyboards** returns to the default. A one-keyboard choice lasts
until you restart your Mac. After a restart, KeyPath asks you to choose the
keyboard again.

```text
Caps Lock rules                                       [ on ]
On · all compatible keyboards
   Use on
   [x] cl80
   [x] Built-in keyboard
   Use on one keyboard only…
```

## Make an exception for one keyboard

Open **Settings → Status → Caps Lock remapping**. This opens the same keyboard options, even for custom rules. When more than one keyboard is
connected, each one has a checkbox. Clear a keyboard's checkbox to leave its
Caps Lock key alone. A keyboard you cleared keeps its checkbox even when it
is the only one connected, so you can always turn it back on.
Other keyboards continue using the rule. Turn it back on to resume. The
exception follows a keyboard reconnected at the same port, with the same
serial number when one is available. Moving it to another port makes it a new
keyboard for this preference.

This setting controls whether a keyboard's Caps Lock enters KeyPath's rule
engine. Different Caps actions on different keyboards are not yet available:
macOS does not include a dependable keyboard identity in the
event stream KeyPath uses for ordinary rules.

## Why a function key is involved

macOS toggles Caps Lock before KeyPath's keyboard event handler can
stop it. KeyPath changes physical Caps Lock to a spare function key **on each
keyboard**, then handles that key as the Caps Lock input to your rule:

```text
Physical Caps Lock → spare function key → your Caps Lock rule
```

KeyPath starts with F18 and can choose another key from F13–F20 when a rule,
another mapping, or a macOS shortcut uses it. The spare key is shared across
the participating keyboards. A physical press of that same function key cannot
be distinguished from remapped Caps Lock while Caps rules are running.

KeyPath saves each keyboard's original macOS mapping before changing it and
restores each mapping when the keyboard session ends. An unplugged keyboard's
mapping disappears with that device. A recovery record is retained if a
mapping cannot be restored safely.

## A keyboard could not be used

Settings names a keyboard whose Caps Lock setup is unavailable; rules on other
keyboards keep working. KeyPath does not replace an existing Caps Lock mapping
from **System Settings → Keyboard → Modifier Keys** or another app such as
Raycast. Remove that conflicting mapping if you want KeyPath to control Caps
Lock on that keyboard, then choose **Check Again**.

If KeyPath reports Caps Lock mapped to F20 and you use Raycast's Hyper Key,
check **Raycast → Settings → Keyboard → Hyper Key**. Set it to **None** or
choose a different trigger, then choose **Check Again** in KeyPath. The
keyboard mapping shows which key is in use. Raycast is one possible source.

Some keyboards expose several interfaces, including one labeled as a mouse for
N-key rollover. KeyPath covers every interface it can verify may send keys.
If it cannot determine the covered interfaces safely, that keyboard is left
uncovered rather than guessing. Virtual keyboards are not physical Caps Lock
targets.

KeyPath normally starts setting up a keyboard as soon as you plug it in, and
otherwise within a couple of seconds. It waits until no keys are held, and a Caps Lock
press in the first moment can still arrive before macOS finishes presenting the
device. If Caps Lock behaves normally then, release all keys and try again. If it
still doesn't, **Settings → Status → Caps Lock remapping** lists the keyboards that aren't covered.

In password fields, macOS protects what you type and your original keys work. KeyPath
shows **Paused by macOS** in the menu bar until you leave the field.

## Can a rule turn Caps Lock on?

Yes. A rule whose **output** is Caps Lock uses macOS's native lock state. That
is separate from remapping the physical Caps Lock **input** described above.
