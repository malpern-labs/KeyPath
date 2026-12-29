---
name: keypath-cli
description: >
  Configure KeyPath keyboard remapping via keypath-cli. Use when the user
  wants to remap keys, add shortcuts, configure tap-hold or home row mods,
  install/uninstall packs, manage layers, import from Karabiner, or reload
  the KeyPath configuration. Triggers on: remap key, keyboard shortcut, tap-hold,
  home row mods, caps lock remap, key mapping, layer, pack install, Kanata,
  keypath CLI, keyboard configuration.
metadata:
  author: KeyPath Team
  version: "1.0"
---

Use the `keypath-cli` command to manage keyboard remapping. Always prefer the CLI over
editing config files directly.

## Output Mode

- Always pass `--json` when you need to parse the result
- When piped (non-TTY), output is JSON automatically
- Use `--quiet` to suppress stderr decoration (spinners, progress)
- Use `--dry-run` to preview a change first. A command that can't preview refuses it and changes nothing
- Use the app-bundled CLI or the app-installed `~/.local/bin/keypath-cli` link
  so config validation/simulation resolve the installed app's runtime payload.

## Command Reference

### Runtime: status, start, stop, restart

The running KeyPath app owns the driverless runtime; these commands ask it over a
same-user socket (`~/Library/Application Support/KeyPath/control/runtime.sock`).
Branch on the exit code, not the prose: `0` done/running, `1` not running or the
operation failed (see `failure` / `lastError` in `--json`), `6` the app is not
running or did not answer. `start` and `restart` launch the app if needed;
`stop` succeeds when the app is not running. Each waits for the app to finish.

```bash
keypath-cli status --json               # {state, workerPID, failure, lastError, layer, appPID, appVersion}
keypath-cli start --json                # also: keypath-cli service start
keypath-cli stop --json
keypath-cli restart --json --timeout 60
open keypath://runtime/restart      # same operation from Shortcuts/Raycast/Hammerspoon (no result)
```

### Setup, health and uninstall

```bash
keypath-cli doctor --json               # {ready, issues:[{title, category, fix, needsUser, settingsURL}],
                                    #  admission:[{severity, subject, title, explanation, fixes}], state, ...}
keypath-cli setup --json --no-open      # repair + start; report what needs the user without opening Settings
keypath-cli setup --wait 300            # opens each needed Settings pane once and polls until granted
keypath-cli uninstall --json            # plan only, exit 2, nothing changed
keypath-cli uninstall --yes [--reset-permissions]
```

Exit codes for doctor/setup: `0` ready, `7` a permission needs the user (only a
person can grant TCC; tell Micah which switch, do not retry in a loop), `1` other,
`6` app unreachable (`doctor` does not launch it, `setup` does). Never run
`uninstall --yes` without the user's explicit go-ahead: it removes their KeyPath
data (after backing it up to ~/Downloads) and moves the app to the Trash. It also
waits for the person to click **Uninstall** in KeyPath's dialog; if they cancel or
don't answer within 100 seconds it exits 1 with nothing changed. Ask them to watch
for the dialog rather than retrying.

### Configuration Reload & Logs

```bash
keypath-cli service reload              # Reload config without restart
keypath-cli service logs --lines 50      # Read current app logs
```

### Rules (Custom Key Remaps)
```bash
keypath-cli rule list --json            # List all custom rules
keypath-cli rule add <input> --action key=<output>  # Simple remap
keypath-cli rule add <input> --action key=<tap> --behavior tap-hold --hold <hold> --timeout 200  # Tap-hold
keypath-cli rule remove <input> --apply # Remove and reload
keypath-cli rule enable <input> --apply # Enable a disabled rule
keypath-cli rule disable <input>        # Disable without removing
keypath-cli rule show <input> --json    # Show rule details
keypath-cli rule ensure <input> <output> [--hold <hold>] --apply  # Idempotent: create or no-op
keypath-cli rule ensure --from-file rules.json --apply  # Batch: ensure multiple rules atomically
```

### Batch Ensure (Preferred for Agents)
Create a JSON file with an array of rule specs, then apply all at once:
```json
[
  {"input": "caps", "output": "esc"},
  {"input": "a", "output": "a", "hold": "lctl", "timeout": 200},
  {"input": "s", "output": "s", "hold": "lalt", "timeout": 200}
]
```
```bash
keypath-cli rule ensure --from-file rules.json --apply --json
```

`rule ensure` updates the base assignment in place, keeps Shift and device overrides, and re-enables a disabled rule. It refuses a hold action, Hyper or Meh with a Shift override or a shortcut that would change on reload. Other layers keep their mappings. If an enabled pack, app-specific mapping or Leader Key owns the key, `rule ensure` reports a conflict and leaves the rules unchanged. This also applies to `--dry-run`. With `--from-file`, one conflict prevents the entire batch from being saved. Choose a different key or turn off the conflicting mapping before retrying. Batch results describe each edit in order. If a key ends up as it started, all its entries report unchanged.

When a key has multiple assignments, `rule show`, `enable`, `disable` and `remove` select the base assignment first. For ordinary tap-hold rules, --tap-timeout sets the tap-repress window and leaves the hold threshold unchanged. Opposite-hand modes use it for the hold threshold. Batch entries without a timeout use 200 ms. The minimum timeout is 1 ms. Only single keys support a separate hold action. Retrying `rule ensure --apply` requests a reload even if the saved mapping already matches. If a previous save was interrupted, run `keypath-cli config apply` to finish recovery before retrying the edit.

Returns `{created, updated, unchanged}` counts plus per-rule actions. Only one config
regeneration at the end (not N times).

### Rule Mutations — Canonical Workflow
After any rule change, apply and verify:
```bash
keypath-cli rule add caps --action key=esc --on-conflict replace
keypath-cli config apply --json         # Returns changeset with all active rules/collections
keypath-cli config check --json         # Verify the generated config is valid
```

Config validity and reload success do not prove live session readiness; inspect
that in KeyPath.app.

### Collections (Built-in Rule Sets)
```bash
keypath-cli collection list --json      # List all collections with enabled status
keypath-cli collection enable <name>    # Enable a collection
keypath-cli collection disable <name>   # Disable a collection
keypath-cli collection show <name> --json
```

### Packs (Gallery Packs)
```bash
keypath-cli pack list --json            # All packs with install status
keypath-cli pack show <slug> --json     # Pack details, bindings, dependencies
keypath-cli pack install <slug> --apply # Install and reload
keypath-cli pack options <slug> --json   # Every option: name, value now, choices
keypath-cli pack install <slug> --setting tap=esc --setting hold=hyper --apply  # With options
keypath-cli pack uninstall <slug> --apply
keypath-cli pack configure <slug> --setting timing.holdDelay=250 --apply  # Change options of an installed pack
# One key's choice: --setting modifierAssignments.a=lctl    Longer values: --setting mappings=@file.json
# A clash or a missing requirement changes nothing and exits 4, naming it:
#   --on-conflict replace turns off what it clashes with; --enable-required turns on what it needs
```

Pack names use slugs: `vim-navigation`, `home-row-mods`, `caps-lock-to-escape`, etc.

### App settings
```bash
keypath-cli settings list --json         # On-screen keyboard, hints, sounds, updates…: value now, choices
keypath-cli settings get overlay-opacity
keypath-cli settings set overlay-opacity=80 key-labels=words   # Checked one by one; stops at the first refusal
```
Settings need KeyPath.app running (exit 6 if it isn't). `scripts` can be turned off here, but only a person can turn it on.

### Layers
```bash
keypath-cli layer list --json           # List defined layers
keypath-cli layer create <name>         # Create a new layer
keypath-cli layer switch <name>         # Switch active layer
keypath-cli layer delete <name>
```

### Config Management
```bash
keypath-cli config show                 # Show current config file
keypath-cli config path                 # Print config file path
keypath-cli config check --json         # Validate config (returns configPath, configBytes, error details)
keypath-cli config apply --json         # Regenerate + reload (returns changeset with active rules/collections)
```

### System Management
```bash
keypath-cli system inspect --json             # Read CLI-local permission/configuration diagnostics
```

Inspection does not observe the running app's retained worker/report and cannot
qualify its runtime health. System install/repair/uninstall commands are absent;
open KeyPath.app for setup/removal guidance. File > Install Command Line Tool
still installs the CLI shim and is a separate operation.

### Import/Export
```bash
keypath-cli export all --json           # Export all collections
keypath-cli export collection <name> --json
keypath-cli import collection < file.json
keypath-cli import karabiner < karabiner.json  # Migrate from Karabiner-Elements
```

### Discovery
```bash
keypath-cli help-topics schemas         # List all action types and behaviors
keypath-cli help-topics examples        # Common usage examples per noun
keypath-cli completions values pack     # List completable pack slugs
keypath-cli completions values collection  # List collection names
keypath-cli completions values rule     # List rule input keys
keypath-cli completions values layer    # List layer names
```

## Conflict Resolution

Use `--on-conflict` for declarative handling:
- `fail` (default) — error if rule exists
- `replace` — overwrite existing rule
- `skip` — no-op if rule exists
- `merge` — merge compatible behaviors

For idempotent operations, use `--on-conflict replace`.

## Error Handling

Exit codes:
| Code | Meaning |
|------|---------|
| 0 | Success |
| 2 | Usage error (bad arguments) |
| 3 | Validation error |
| 4 | Conflict |
| 5 | Not found |
| 6 | Service unreachable |
| 7 | Permission blocked |
| 8 | Kanata config invalid |

When an error includes a `hint` field, it contains a runnable command to fix the issue.

## Important Rules

- After any mutation, run `keypath-cli config apply --json` and `keypath-cli config check --json`; use KeyPath.app for live session readiness
- Use `--dry-run` before destructive operations
- Use `--on-conflict replace` for idempotent updates
- Never use `keypath-cli service logs --follow` — it blocks indefinitely
- Pack-managed collections cannot be toggled independently — uninstall the pack first
- The `simulate` command requires the bundled `kanata-simulator` binary — skip if not installed
- Use `keypath-cli simulate a b --json` for simple tap sequences
- Use `keypath-cli simulate --raw 'd:f t:100 d:j t:50 u:j t:50 u:f' --json` for overlapping press/release timelines such as Home Row Mods opposite-hand QA
- Use `keypath-cli simulate --sim-file ./scenario.sim --json` for reusable raw simulator scripts
