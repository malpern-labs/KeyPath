---
layout: default
title: FAQ
description: Frequently asked questions about KeyPath
---

# Frequently Asked Questions

## General

### What macOS version is required?

macOS 27 on an Apple Silicon (M-series) Mac. KeyPath 1.0.1 was the last version for earlier systems. Intel Macs are not supported.

### Do I need an internet connection?

No. KeyPath works completely offline. The only exception is the optional AI config generation feature, which requires an `ANTHROPIC_API_KEY` environment variable if you want to use it.

### Is KeyPath free and open source?

Yes! KeyPath is open source under the MIT License. You can view the source code, contribute, and use it freely.

## Installation & Setup

### Does KeyPath install a driver, helper or background service?

No. Remapping runs inside your signed-in session, started by KeyPath.app, so keep KeyPath open. Version 1.0.1 installed a driver and a helper; see [Move from KeyPath 1.0.1](../../guides/upgrading-from-1-0-1.md).

## Usage

### Do my remaps work in password fields?

No. macOS protects password fields with Secure Input, which stops apps like KeyPath from seeing or changing what you type. Your original keys work there, and remapping comes back by itself when you leave the field. The same applies at login and on the lock screen.

If you use an alternative layout such as Colemak through KeyPath, password fields use your Mac's own layout. To have the layout there too, choose it in **System Settings → Keyboard → Input Sources** and set KeyPath's keymap to **System**.

KeyPath shows a short note beside a password field the first three times, or every time if KeyPath provides your layout. To always see it, turn on **Settings → On Screen → Always explain password fields**.

### Why does KeyPath say "Paused by macOS"?

An app is using Secure Input. Usually it is a password field, and the pause ends when you leave it. If it lasts more than about ten seconds elsewhere, KeyPath names the app when macOS reports it.

- **Terminal or iTerm2:** turn off **Secure Keyboard Entry** in the app's menu to use your remaps there.
- **Another app:** finish or close its password prompt. If the pause stays, quit and reopen that app.

### Why not use a driver so remaps work everywhere?

A keyboard driver can remap password fields, but it needs administrator access, extra approvals in System Settings and a background service with deep access to your keyboard. KeyPath chose the simpler setup with one permission.

### How do I uninstall KeyPath?

Open **Settings → Repair/Remove → Uninstall KeyPath…**, then choose **Back Up and Uninstall**. See [Uninstall KeyPath](../../guides/uninstall.md).

### Can I edit the config file directly?

Yes! KeyPath preserves your custom configuration. If you edit `~/.config/keypath/keypath.kbd` directly, KeyPath will detect changes and hot-reload them.

**Note:** Sections marked with `;; === KEYPATH MANAGED ===` may be overwritten when you save from the UI. Your custom sections are always preserved.

## Configuration

### How do I migrate from standalone Kanata?

See the [Migration Guide](/migration/kanata-users) for complete instructions. The quick path:

1. Copy your config to `~/.config/keypath/keypath.kbd`
2. Add `(include keypath-apps.kbd)` at the top
3. Run KeyPath's setup wizard

### Can I use symlinks for my config?

Yes, but with caution. KeyPath generates `keypath-apps.kbd` in `~/.config/keypath/`. If your symlink points elsewhere, the include may fail. It's safer to copy your config or use KeyPath's migration wizard.

### Does KeyPath use a network port?

No. KeyPath talks to its Kanata engine over a private connection (a Unix-domain
socket) that only the KeyPath app can open. Earlier builds used `localhost:37001`;
that port is gone. To script KeyPath, use `keypath://` links or the `keypath`
command-line tool.

## Troubleshooting

### Keys aren't remapping

1. **Check the menu bar.** "Paused by macOS" means an app is protecting what you type; see above.
2. **Open Settings → Status.** It says whether remapping is running and offers **Fix it** when something is wrong.
3. **Check the permission.** KeyPath must be on in Device Control and Data Access (Accessibility before macOS 27). Then quit and reopen KeyPath.
4. **Read the log:** `tail -f ~/Library/Logs/KeyPath/keypath-debug.log`

### Setup won't finish

1. Quit other keyboard remappers, such as Karabiner-Elements or a separate Kanata.
2. Check KeyPath's permission in System Settings.
3. Choose **File → Set Up KeyPath…** again.

### Emergency stop

If your keyboard becomes unresponsive, press **Ctrl + Space + Esc** simultaneously. This immediately disables all remappings and restores normal keyboard functionality.

## Development

### How do I build KeyPath from source?

```bash
git clone {{ site.github_url }}.git
cd KeyPath
./build.sh
```

The build script builds, signs, notarizes, deploys to `~/Applications`, and restarts the app.

**For incremental local iteration (fast):** `./Scripts/quick-deploy.sh` (run `./build.sh` once first)
**For local iteration with full signing but no notarization:** `SKIP_NOTARIZE=1 ./build.sh`

### How do I run tests?

```bash
swift test
```

### How do I contribute?

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Run tests and ensure code quality
5. Submit a pull request

See [CONTRIBUTING.md]({{ site.github_url }}/blob/main/CONTRIBUTING.md) for detailed guidelines.

## Architecture

### Why doesn't KeyPath parse config files?

KeyPath follows [ADR-023](/adr/adr-023-no-config-parsing): Kanata is the source of truth. Parsing would create a shadow implementation that can drift. Instead, KeyPath asks the running engine and the simulator to understand config state.

### How does the two-file model work?

KeyPath uses `keypath.kbd` (user-owned) and `keypath-apps.kbd` (KeyPath-generated). Your config includes the generated file to access app-specific virtual keys. See [ADR-027](/adr/adr-027-app-specific-keymaps) for details.

### What is the InstallerEngine?

The `InstallerEngine` is a unified façade for all install/repair/uninstall operations. It's the single entry point for system modifications. See [ADR-015](/adr/adr-015-installer-engine) for details.

## AI Config Generation

### Do I need an API key to use KeyPath?

No! KeyPath works without an API key for simple single-key remaps. AI is only needed for complex mappings like sequences, chords, and macros.

### How much does AI generation cost?

Each complex mapping costs approximately $0.01-0.03. Simple mappings are always free (no API call). These are estimates—check your [Anthropic dashboard](https://console.anthropic.com/) for exact charges.

### Is my API key secure?

Yes. Your API key is stored securely in the macOS Keychain using `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. It's never sent anywhere except to Anthropic's API.

### Can I track my AI usage?

Yes! Go to Settings → General → AI Config Generation → "View Usage History" to see estimated costs and token usage.

### What if I don't have an API key?

KeyPath will:
- ✅ Work for simple single-key remaps
- ⚠️ Use basic generation for complex mappings (may not work for all cases)
- ❌ Not be able to generate advanced sequences, chords, or macros

### How do I get an API key?

1. Go to [console.anthropic.com/settings/keys](https://console.anthropic.com/settings/keys)
2. Create an account if needed
3. Generate a new API key (starts with `sk-ant-`)
4. Add it in Settings → General → AI Config Generation

For full details, see the [AI Config Generation guide](/guides/ai-config-generation).

## Security & Privacy

### Does KeyPath collect data?

No. KeyPath works completely offline and collects no telemetry or user data. The only external communication is with Anthropic's API (if you've enabled AI config generation).

### What permissions does KeyPath need?

- **Device Control and Data Access** (called **Accessibility** before macOS 27) - to read key presses and send remapped keys

That is the only privacy permission KeyPath needs on macOS 27.

### Does KeyPath need Full Disk Access?

No. KeyPath no longer requests Full Disk Access, reads macOS permission databases, or imports browser history. Permission checks use the app and runtime's reported access. You can still add launcher URLs manually and use existing shortcuts.

### Is KeyPath notarized?

Yes. Official releases are notarized by Apple, ensuring they work with macOS security features.

## Still Have Questions?

- [GitHub Issues]({{ site.github_url }}/issues) - Report bugs or ask questions
- [Discussions]({{ site.github_url }}/discussions) - Community discussions
- [Debugging Guide](/guides/debugging) - Advanced troubleshooting
