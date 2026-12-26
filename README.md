# KeyPath

<div align="center">

  <a href="https://keypath-app.com">
    <img src="https://malpern.github.io/KeyPath/images/keypath-hero-nobg.png" alt="KeyPath — Keys that do more" width="520"/>
  </a>

  ### Keys that do more.

  Remap keys, launch apps, tile windows, and automate workflows — all without leaving the home row.

  <a href="https://keypath-app.com"><strong>keypath-app.com</strong></a> · <a href="https://github.com/malpern-labs/KeyPath/releases">Download</a> · <a href="https://malpern.github.io/KeyPath/docs">Docs</a> · <a href="https://github.com/malpern-labs/KeyPath/issues">Issues</a>

  [![macOS 27+](https://img.shields.io/badge/macOS-27%2B-blue.svg)](https://www.apple.com/macos/)
  [![Swift 6.4](https://img.shields.io/badge/Swift-6.4-orange.svg)](https://swift.org)
  [![License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

</div>

---

## What is KeyPath?

KeyPath is a native macOS app for customizing your keyboard. It's powered by [Kanata](https://github.com/jtroo/kanata), a cross-platform remapping engine — but you never need to touch a config file or the command line.

- **Record a remap in seconds** — click record, press input key, press output key, save. Done.
- **Changes apply instantly** — no restart, no logout, no manual service management.
- **Remap across apps while signed in.** Keep KeyPath open. Use the original keys at login, on the lock screen and whenever macOS enables Secure Input, such as in a protected password field.

---

## What you can do

| Capability | What it means for you |
|---|---|
| **Basic remapping** | Change what a key does. For example, tap Caps Lock for Escape on a compatible keyboard. |
| **Home row mods** | Tap A/S/D/F for letters, hold them for Ctrl/Alt/Cmd/Shift. Your fingers never leave home row. |
| **Tap-hold** | One key, two purposes. Tap Space for space, hold it for a layer switch. |
| **Tap-dance** | Different actions based on how many times you tap — single, double, triple. |
| **Layers** | Stack keyboard layouts like transparent sheets. Switch instantly between navigation, symbols, numbers, and more. |
| **Vim navigation** | HJKL as arrow keys. Navigate text, code, and apps without reaching for the arrow cluster. |
| **Macros** | Chain multiple keystrokes into a single key. Save-close-quit with one press. |
| **App launching** | Bind any key or chord to open apps, URLs, files, or scripts. |
| **Window tiling** | Snap windows to halves, quarters, or fullscreen — no mouse needed. |
| **[Leader shortcuts](https://malpern-labs.github.io/KeyPath/guides/sequences/)** | Build and practice a tree of shortcuts. Type Leader → E → C to copy with the Editing starter, or pause after E to see the next keys. |
| **Chords** | Press keys together to trigger an action. |

### Pre-built rules included

Don't want to build from scratch? KeyPath ships with ready-to-use rule collections:

- Caps Lock remap (Escape on tap, Hyper on hold)
- Home row mods
- Vim navigation layer
- Window snapping
- Quick launcher
- Symbol layer

Enable any of them with a single toggle.

---

## Works with your keyboard

Choose **Keymap → System** to follow your Mac’s input source. To [remap keys to Colemak or Dvorak in KeyPath](guides/alternative-layouts.md), use the **U.S.** input source in macOS so the layout is applied once.

**Keyboards:** MacBook built-in, 60%, 65%, 75%, TKL, full-size, Corne, Ferris Sweep, Kinesis Advantage.

KeyPath's live keyboard overlay shows your active mappings on a visual representation of your actual keyboard.

---

## Already using Kanata?

[Review your existing configuration](migration/kanata-users.md) before switching. Setup can link to your file and add an include for app-specific rules. Back up the original first. Some standalone features, including raw `cmd` actions, are unavailable in KeyPath.

---

## How it works

### Setup (once)

1. **Download** KeyPath from the [releases page](https://github.com/malpern-labs/KeyPath/releases) or [build from source](#build-from-source)
2. **Open KeyPath from Applications.** In Setup, choose **Open System Settings** and enable KeyPath in the privacy pane it opens.
3. **Start remapping** — create rules visually or enable pre-built collections

### Under the hood

KeyPath.app launches Kanata as a worker under your account. Only the app that started it can connect to its private local socket. Quitting KeyPath stops remapping. To start again when you sign in, enable **Launch at login** in **Settings → General → Startup**.

---

## Safety

- **Emergency stop** — Press **Ctrl + Space + Esc** to instantly disable all remappings
- **Works offline** — remapping needs no internet; see [PRIVACY.md](PRIVACY.md) for the optional network features
- **No uploaded telemetry** — diagnostic logs and optional Activity Insights stay on your Mac
- **No drivers or system services** — KeyPath runs in your user session, with no kernel extension, keyboard driver or root helper
- **Signed and notarized** — passes all macOS security checks

---

## Build from source

```bash
git clone https://github.com/malpern-labs/KeyPath.git
cd KeyPath
./build.sh                         # Full build: compile, sign, notarize, deploy
```

Shortcuts:
- `SKIP_NOTARIZE=1 ./build.sh` — skip notarization for faster local builds
- `./Scripts/quick-deploy.sh` — incremental rebuild (run `./build.sh` once first)

### Community builds (no Apple credentials needed)

```bash
swift build
swift test
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for full contributor setup.

---

## Requirements

- **macOS 27** or later
- **Apple Silicon (M-series) Mac** — Intel Macs are not supported

The Kanata engine is bundled. This driverless version does not install a Karabiner VirtualHID driver.

---

## Uninstall

Use **Settings → Repair/Remove → Uninstall KeyPath** to back up your settings to Downloads, remove your rules and preferences, and move the app to the Trash. See [uninstall options](guides/uninstall.md) for the CLI and permission reset.

---

## Documentation

- [Architecture overview](https://malpern.github.io/KeyPath/architecture/)
- [Tap-hold & tap-dance guide](docs/guides/tap-hold-tap-dance.md)
- [FAQ](docs/guides/faq.md)
- [Debugging guide](docs/troubleshooting/debugging-kanata.md)
- [Contributing](CONTRIBUTING.md)
- [Security policy](SECURITY.md)
- [Changelog](CHANGELOG.md)

---

## Acknowledgments

- [Kanata](https://github.com/jtroo/kanata) — the keyboard remapping engine that powers KeyPath
- [Karabiner-Elements](https://karabiner-elements.pqrs.org/) — architectural inspiration

---

<div align="center">
  <p>Made by <a href="https://github.com/malpern">Micah Alpern</a> for the macOS and mechanical keyboard communities.</p>
  <p>If KeyPath helps you, consider starring the repo.</p>
</div>
