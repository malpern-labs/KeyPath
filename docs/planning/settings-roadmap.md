# Where KeyPath settings belong

December 13, 2026 · Decisions for [1.6](keypath-1.5.2-and-1.6.md) and [1.7](mapper-1.7.md)

General owns app preferences and shared permissions. Rules owns keyboard behaviors. Mapper edits assignments. Status explains a failure and takes the user to the same control that fixes it. Repair/Remove owns recovery. Use a short summary and a named button opening one native sheet for optional detail. Keep implementation details such as F18 in help or diagnostics. Keep the current rule data and use direct upgrades.

## 1.6 · Consolidate controls and remove obsolete switches

| Feature | Decision and acceptance |
| --- | --- |
| Caps Lock rules | Remove the General section. Offer keyboard options from Caps Lock Remap and a Status recovery route for custom mappings. Keep compatibility and keyboard scope visible when relevant. Verify a custom mapping can be recovered without enabling the pack. |
| Caps Word | Give it a searchable Rules entry with a trigger summary and Options… Use the same settings from Caps Lock Remap. Both Shift keys can work independently of the Caps Lock tap. Keep timeout, hyphen conversion and cursor indicator in the sheet. Verify tap restoration, Backup conflicts and preservation of the hold action through relaunch. |
| QMK keyboard search | Offer search in keyboard selection. A failed lookup must leave local keyboards usable. |
| Shortcut list and app exclusions | On Screen controls the layer display, hint delay and exclusions. Rules owns the Leader paths. Verify pending hints and visible overlays disappear on app switches. See [Leader shortcuts and hints](keypath-1.5.2-and-1.6.md#leader-shortcuts-and-hints) for planned work. |
| Global hotkeys | Make the existing on/off preference reachable in release builds with all three shortcuts named. Turning shortcuts off must leave remapping running and menu commands usable. |
| Scripts and links | Provide release access to disable execution, forget approvals while disabled, inspect history and revoke link access. Keep execution off by default and preserve confirmation. |
| Simulator and virtual keys | Remove the public engine switch. Keep inspection and isolated test overrides. |
| Listen-only event tap and Uninstall for Testing | Retire obsolete switches. Keep destructive testing in disposable guests. |
| Accessibility Test Mode | Keep developer-only for lab automation. Exclude it from release settings. |

## 1.7 · Improve editing and guidance

The [1.7 release plan](keypath-1.7.md) sets the order and what can be cut.

1. **Built:** the three global shortcuts can be changed, removed and reset under On Screen → More…, with a warning when macOS, a rule or another app already uses the keys. macOS delivers them to KeyPath alone, so the app in front no longer gets them too. The View menu keeps all three commands. The inspector moved from ⌥⌘D, which hides the Dock, to ⌥⌘I.
2. **Moved to [1.8.4](1.8.4.md).** Put Learning Tips in context. Explain one relevant action, offer Until Learned and allow a reset. Verify the tip does not interrupt recording or return after dismissal.
3. **Built:** Scripts & Links lists every script that runs without asking, marks one that changed or is gone, and can stop allowing one or all. The log of what ran stays. A changed script asks again, and allowing it ends the approval of its earlier contents.
4. **Built:** the Input Capture Experiment is gone. It existed only in debug builds and saved nothing. [What it showed that the Mapper doesn't](mapper-1.7-testing.md): dropping an app or file onto the capture area.
5. **Built:** AI Config Generation is gone. Nothing used the key it asked for. It showed only in debug builds, so no public user has a saved key. Still open: retire generic plugin management while Insights is the only concrete use.

### Move Leader Key and the advanced tools out of General

Added December 24, 2026. Do both in one release, so settings move once. 1.6 splits the overlay settings into an On Screen tab. Once these two groups also leave, General holds only startup and updates. It needs no redesign of its own.

![Mockup of the Leader Key options in Rules, left, and the Advanced tab, right](settings-1.7-leader-advanced.png)

**Leader Key moves to Rules.** It changes how keys behave, and Rules is where people set up Leader shortcuts.

- Replace the **While held** / **One key** control with two pictures. Each shows the Leader key and the keys that work with it. Name the Leader key the person chose, not always Space.
- Put **Leader hold delay** under the pictures and keep Short, Medium, Long and Custom.
- When releasing Leader starts a sequence, Navigation always works while held. Explain that in place of the pictures, as General does today.
- Keep saving each change together with its generated configuration, and restore the old choice if that fails.

**Repair/Remove becomes Advanced.** Use one plain list: Simulator, Scripts & Links, Virtual Keys, Logs & Diagnostics and Backups. Uninstall goes last, in its own group.

- Rows open the same sheets and windows as today. No option is removed.
- Uninstall must stay easy to find without searching.
- This tab still owns recovery. Status keeps fixing problems in place and links here only when it can't.

**Acceptance**

- Saved Leader choices survive the update with an identical generated configuration.
- Existing links, menu commands, the command palette and `keypath://settings/repair` still open the right place. `keypath://settings/logs` opens Advanced.
- Both pictures work with the keyboard and VoiceOver, in light and dark.
- The [General settings](../../guides/general-settings.md), [Leader key](../../guides/leader-key.md) and [tap-hold](../../guides/tap-hold.md) guides name the new locations when the release ships.

## Research without a release commitment

- **Keyboard attribution** stays off by default. Investigate simultaneous devices, app plus keyboard restrictions and reconnects under ADR 048. A logging experiment alone cannot justify enabling scoped routing.
- **Auto Shift** stays experimental until physical timing, symbol layouts and interaction with ordinary Shift are predictable.
- **Insights** stays experimental until an opt-in local aggregate answers a useful question, such as which hold timing needs adjustment. Exclude typed content and provide reset.

For every promotion, verify a signed release configuration with the debug panel absent, keyboard navigation, cancellation, restart and recovery. Record evidence and outstanding risks in the release plan.
