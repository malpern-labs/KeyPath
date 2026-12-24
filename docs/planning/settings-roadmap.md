# Where KeyPath settings belong

December 13, 2026 · Decisions for [1.6](keypath-1.5.2-and-1.6.md) and [1.7](mapper-1.7.md)

General owns app preferences and shared permissions. Rules owns keyboard behaviors. Mapper edits assignments. Status explains a failure and takes the user to the same control that fixes it. Repair/Remove owns recovery. Use a short summary and a named button opening one native sheet for optional detail. Keep implementation details such as F18 in help or diagnostics. Keep the current rule data and use direct upgrades.

## 1.6 · Consolidate controls and remove obsolete switches

| Feature | Decision and acceptance |
| --- | --- |
| Caps Lock rules | Remove the General section. Offer keyboard options from Caps Lock Remap and a Status recovery route for custom mappings. Keep compatibility and keyboard scope visible when relevant. Verify a custom mapping can be recovered without enabling the pack. |
| Caps Word | Give it a searchable Rules entry with a trigger summary and Options… Use the same settings from Caps Lock Remap. Both Shift keys can work independently of the Caps Lock tap. Keep timeout, hyphen conversion and cursor indicator in the sheet. Verify tap restoration, Backup conflicts and preservation of the hold action through relaunch. |
| QMK keyboard search | Offer search in keyboard selection. A failed lookup must leave local keyboards usable. |
| Shortcut list and app exclusions | General controls the layer display and hint delay. Rules owns Leader and its paths. Manage exclusions in Keyboard Appearance. Verify pending hints and visible overlays disappear on app switches. See [Leader shortcuts and hints](keypath-1.5.2-and-1.6.md#leader-shortcuts-and-hints) for planned work. |
| Global hotkeys | Make the existing on/off preference reachable in release builds with all three shortcuts named. Turning shortcuts off must leave remapping running and menu commands usable. |
| Scripts and links | Provide release access to disable execution, forget approvals while disabled, inspect history and revoke link access. Keep execution off by default and preserve confirmation. |
| Simulator and virtual keys | Remove the public engine switch. Keep inspection and isolated test overrides. |
| Listen-only event tap and Uninstall for Testing | Retire obsolete switches. Keep destructive testing in disposable guests. |
| Accessibility Test Mode | Keep developer-only for lab automation. Exclude it from release settings. |

## 1.7 · Improve editing and guidance

1. Add reassignment and conflict checks for the three global shortcuts, including reset and a reliable menu fallback.
2. Put Learning Tips in context. Explain one relevant action, offer Until Learned and allow a reset. Verify the tip does not interrupt recording or return after dismissal.
3. Reconcile Quick Launcher script approvals with the shared controls. Show what is approved, support individual revocation and retain review history. A changed script must ask again.
4. Use [the Mapper verification plan](mapper-1.7-testing.md) to establish recording parity before retiring the separate Input Capture Experiment. Preserve the two-box editor and select the added behavior row immediately.
5. Retire broad AI Config Generation controls. Keep narrowly scoped, opt-in repair only if a reviewable change can be shown, with a way to delete stored keys. Retire generic plugin management while Insights is the only concrete use.

## Research without a release commitment

- **Keyboard attribution** stays off by default. Investigate simultaneous devices, app plus keyboard restrictions and reconnects under ADR 048. A logging experiment alone cannot justify enabling scoped routing.
- **Auto Shift** stays experimental until physical timing, symbol layouts and interaction with ordinary Shift are predictable.
- **Insights** stays experimental until an opt-in local aggregate answers a useful question, such as which hold timing needs adjustment. Exclude typed content and provide reset.

For every promotion, verify a signed release configuration with the debug panel absent, keyboard navigation, cancellation, restart and recovery. Record evidence and outstanding risks in the release plan.
