---
layout: default
title: "Command Line"
description: "Control KeyPath from Terminal with the keypath CLI"
theme: parchment
header_image: header-cli.jpg
permalink: /guides/cli/
---

# Command Line

KeyPath includes a CLI tool (`keypath-cli`) for managing your keyboard from Terminal. Opening KeyPath.app remains the primary way to launch KeyPath; the CLI is a separate terminal entry point.

For DMG installs, open KeyPath and choose **File > Install Command Line Tool**. It adds `keypath-cli` to `~/.local/bin`, your own folder, so no administrator password is needed.

If your terminal can't find `keypath-cli` afterwards, add `~/.local/bin` to your PATH. Put this line in `~/.zshrc`, then open a new Terminal window:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

The command points at the signed CLI inside `/Applications/KeyPath.app`, so configuration validation and simulation use the same bundled engine as the app. Uninstalling KeyPath removes the command too.

Versions before November 2026 installed the command at `/usr/local/bin/keypath-cli`. To remove that older copy, run `sudo rm /usr/local/bin/keypath-cli`.

You can also run the bundled CLI directly:

```bash
/Applications/KeyPath.app/Contents/MacOS/keypath-cli config check
```

All commands support `--json` for machine-readable output, making them easy to use in scripts, Shortcuts, and automation tools.

---

## Quick reference

### Remapping on and off

These ask the running KeyPath app, which owns remapping, so the answer is the app's own view.

```bash
keypath-cli status                    # Is remapping running? Also shows the current layer
keypath-cli start                     # Start remapping (opens KeyPath in the background if needed)
keypath-cli stop                      # Stop remapping; KeyPath keeps running
keypath-cli restart                   # Stop and start again
keypath-cli status --json             # The same, for scripts
```

`start`, `stop` and `restart` wait until KeyPath has finished before they return. The same commands also live under `keypath-cli service` (`keypath-cli service status`, and so on).

| Exit code | Meaning |
|-----------|---------|
| `0` | Done, or remapping is running |
| `1` | Remapping is not running, or KeyPath could not do what you asked (the output says why) |
| `6` | KeyPath isn't running, or didn't answer in time (try a longer `--timeout`) |

`keypath-cli stop` succeeds when KeyPath isn't running, since remapping is already off.

### Setup and health

```bash
keypath-cli doctor                    # Check permissions, remapping and config, with the fix for each problem
keypath-cli setup                     # Repair, ask for missing permissions, then start remapping
keypath-cli setup --no-open           # Just report what's needed; don't open System Settings
keypath-cli uninstall                 # Show what uninstalling would do (add --yes to do it)
```

You must enable KeyPath yourself in the macOS privacy pane shown by [Setup]({{ '/guides/installation-wizard/' | relative_url }}). When it is off, `keypath-cli setup` opens that pane in System Settings and waits up to five minutes (`--wait`) for you to switch KeyPath on, then finishes. `keypath-cli repair` is the same command.

| Exit code | `doctor` and `setup` |
|-----------|----------------------|
| `0` | Ready and remapping |
| `7` | A macOS permission still needs you |
| `1` | Another problem (the output says what) |
| `6` | KeyPath couldn't be reached (`doctor` doesn't open the app; `setup` does) |

`keypath-cli uninstall` exits `2` without `--yes`, with nothing changed. With `--yes`, KeyPath still asks on screen before it removes anything. See [Uninstall KeyPath]({{ '/guides/uninstall/' | relative_url }}).

### Configuration reload and logs

```bash
keypath-cli logs                      # Show recent app logs
keypath-cli service reload            # Hot-reload config without restart
```

### Layers

```bash
keypath-cli layer list                # List all layers
keypath-cli layer current             # Show the active layer
keypath-cli layer switch nav          # Switch to a layer
keypath-cli layer create window       # Create a new layer
keypath-cli layer rename nav arrow    # Rename a layer
keypath-cli layer delete window       # Delete a layer and its rules
```

### Key remapping

```bash
keypath-cli rule add caps esc --apply           # Remap a key and start using it
keypath-cli unmap caps                          # Remove a mapping

keypath-cli rule add caps esc                   # Save a rule; `config apply` starts it
keypath-cli rule add --layer nav h left         # Layer-specific rule
keypath-cli rule add caps --tap esc --hold lctl # Tap-hold rule
keypath-cli rule ensure caps esc                # Idempotent add
keypath-cli rule list                           # List all rules
keypath-cli rule show caps                      # Show a rule's details
keypath-cli rule enable caps                    # Enable a rule
keypath-cli rule disable caps                   # Disable a rule
keypath-cli rule remove caps                    # Remove a rule
```

`keypath-cli remap` is a shorter way to write `rule add`. It stops with an error in KeyPath 1.6.0 and earlier, so use `rule add` there.

Use `rule ensure` to update a base-layer assignment in place. It keeps the rule’s ID, notes, Shift output and device overrides, and re-enables the rule if needed. When two names refer to the same key, an exact user-authored match comes first, even if disabled. Other owners still participate in conflict checks. For example, if Home Row Arrows owns F, `rule ensure f z --dry-run` and `rule ensure f z` both refuse the change. Turn off the conflicting mapping or choose another key.

- `rule show`, `enable`, `disable` and `remove` look on Base first. If Base has no match, the first matching layer is used. Removing one rule keeps the other layers intact. Change a pack’s bindings through the pack.
- `rule add --dry-run` and `rule ensure --dry-run` check the proposed edit without saving or reloading. A conflict in a batch leaves every entry unwritten. Results follow the input order. If a key ends up as it started, all its entries report unchanged.
- A chord uses each key once. For example, `rule remove "a a b"` refuses to remove the saved `a b` chord, even when a repeated key uses an alias.
- Keep a Shift override on a simple key. A hold behavior, Hyper or Meh would hide or invalidate it. Merging a Shift override into a tap-hold rule fails in both preview and save. Only single keys can have a separate hold action. For ordinary tap-hold rules, `--tap-timeout` sets the tap-repress window. Opposite-hand modes use it for the hold threshold. The default is 200 ms and the minimum is 1 ms.
- Quote a key name that includes a space. Both `rule add f13 "left shift"` and `rule ensure f13 "left shift"` assign one modifier key. A JSON keystroke named `left shift` has the same effect.
- `config apply` and its preview refuse to replace a handwritten keyboard file that KeyPath cannot reproduce. If another editor changes a rule or include before reload, check the files and retry.
- `rule remove --apply` and `rule disable --apply` check that KeyPath can safely regenerate the keyboard file before editing your rules. If several rules are broken, remove or disable them without `--apply` to repair the saved rules first. Back up any handwritten configuration before converting it.
- If another program edits the configuration during validation, inspect the new rules and retry. An explicit `rule ensure --apply` retries a failed reload even when the saved mapping already matches. If a previous save was interrupted, run `keypath-cli config apply` to finish recovery first.

### Collections

```bash
keypath-cli collection list           # List all rule collections
keypath-cli collection show "My Rules"  # Show collection details
keypath-cli collection create "Gaming"  # Create a new collection
keypath-cli collection enable "Gaming"  # Enable a collection
keypath-cli collection disable "Gaming" # Disable a collection
keypath-cli collection rename "Gaming" "FPS"  # Rename
keypath-cli collection reorder "Gaming" --position 0  # Move to top
keypath-cli collection duplicate "My Rules"   # Duplicate
keypath-cli collection delete "Gaming"        # Delete
```

### Packs

```bash
keypath-cli pack list                 # List available packs
keypath-cli pack show vim-navigation  # Show pack details
keypath-cli pack install vim-navigation  # Install a pack
keypath-cli pack uninstall vim-navigation  # Uninstall
# If asked about customized settings, keep them without a dialog
keypath-cli pack install quick-launcher --keep-settings --apply
keypath-cli pack configure home-row-mods --setting holdTimeout=180 --apply  # Change a setting
```

Pack installs proceed automatically only when they do not require a choice
about existing rules or packs. If an install needs review, the CLI leaves the
configuration unchanged and directs you to review the proposed changes in
KeyPath's Packs gallery.

### Configuration

```bash
keypath-cli config show               # Print the generated .kbd config
keypath-cli config path               # Print the config file path
keypath-cli config check              # Validate config with kanata --check
keypath-cli config apply              # Regenerate config and reload
```

### Import / Export

```bash
keypath-cli import karabiner ~/karabiner.json --apply   # Import from Karabiner and start using it
keypath-cli import collection rules.json        # Import a collection
keypath-cli export all                          # Export all collections
keypath-cli export collection "My Rules"        # Export one collection
```

### System

```bash
keypath-cli system inspect                    # Read local permission/configuration diagnostics
```

`system inspect` reads diagnostics from the CLI process and asks the running app
whether remapping is running. `keypath-cli doctor` runs the whole check inside the
app, so it sees the permissions and remapping the app actually has; prefer it. Its `Rules:` section (`admission` in `--json`) lists
what the admission engine says about the rules now on: a block (`✗`, a key this
backend can't send, Caps Lock held by another app), a choice (`!`, a key two
rules both map), or something KeyPath resolves by itself (`•`, the Caps Lock
intermediate moving to a free key).

### Simulation

```bash
keypath-cli simulate "caps h"         # Simulate a key sequence
```

---

## JSON output

Every command supports `--json` for machine-readable output:

```bash
keypath-cli config check --json
keypath-cli layer current --json
keypath-cli rule list --json
keypath-cli layer list --json
```

This makes the CLI a first-class integration point for scripts, Shortcuts, Hammerspoon, and any other automation tool.

### Scripting examples

Get the current layer in a script:

```bash
LAYER=$(keypath-cli layer current)
echo "Active layer: $LAYER"
```

Conditional logic based on layer:

```bash
LAYER=$(keypath-cli layer current)
case "$LAYER" in
    nav)    echo "Navigation mode" ;;
    window) echo "Window management mode" ;;
    base)   echo "Default mode" ;;
esac
```

### AppleScript

Use the CLI from AppleScript to query KeyPath state:

```applescript
-- Get the current layer
set currentLayer to do shell script "$HOME/.local/bin/keypath-cli layer current"

-- Conditional logic based on layer
if currentLayer is "nav" then
    display notification "Navigation layer active" with title "KeyPath"
end if

```

Send actions to KeyPath from AppleScript:

```applescript
-- Launch an app through KeyPath
do shell script "open 'keypath://launch/Obsidian'"

-- Switch layers
do shell script "$HOME/.local/bin/keypath-cli layer switch nav"
```

### Hammerspoon

Use the CLI alongside the [KeyPath.spoon]({{ '/guides/hammerspoon/' | relative_url }}):

```lua
-- Query current layer via CLI (synchronous)
local layer = hs.execute(os.getenv("HOME") .. "/.local/bin/keypath-cli layer current"):gsub("%s+$", "")

-- Get all layers as JSON
local output = hs.execute(os.getenv("HOME") .. "/.local/bin/keypath-cli layer list --json")
local layers = hs.json.decode(output)
```

For reactive layer-change events, use the Spoon's `onLayerChange` callback instead of polling the CLI.

---

## Shell completions

Install tab completions for your shell:

```bash
keypath-cli completions install        # Auto-detect shell
```

Or generate completions manually:

```bash
keypath-cli completions zsh > ~/.zsh/completions/_keypath
keypath-cli completions bash > /etc/bash_completion.d/keypath
keypath-cli completions fish > ~/.config/fish/completions/keypath.fish
```

---

## Help

```bash
keypath-cli --help                     # Top-level help
keypath-cli rule --help                # Help for a subcommand group
keypath-cli help-topics examples       # Curated workflow examples
keypath-cli help-topics examples rule  # Examples for a specific topic
keypath-cli help-topics schemas        # JSON schema discovery
```

---

## Related guides

- **[Siri & Shortcuts]({{ '/guides/siri-and-shortcuts/' | relative_url }})** — Voice control and Shortcuts automations
- **[Hammerspoon]({{ '/guides/hammerspoon/' | relative_url }})** — Layer-aware desktop automation
- **[Action URI Reference]({{ '/guides/action-uri-reference/' | relative_url }})** — Deep link reference for `keypath://` URIs
