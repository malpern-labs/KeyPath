# A Corne and a MacBook sharing one KeyPath setup

**Research proposal for [Mapper](mapper-1.7.md).** A Corne user should be able to browse the layers they programmed into their keyboard, then add a Mac shortcut that works only on the Corne. The MacBook keyboard keeps its existing behavior throughout. Neither step requires flashing the keyboard.

## Browse a saved keymap

Evaluate this read-only view independently of per-keyboard rules. Use one known Corne layout and a matching QMK keymap with Base, Symbols and Navigation layers. Import the keymap as data. Check key counts and positions, including both thumb clusters. Try a mismatched layout and verify that KeyPath explains the mismatch and retains the previous import.

Let the user choose a layer in a **Firmware reference** picker. Show the source filename and layer names. Distinguish transparent keys, which inherit their action from another layer, from expressions KeyPath cannot interpret. Label tap and hold actions explicitly so they are easy to distinguish from legends for other layers.

A Corne can switch layers without telling macOS. The picker shows what the saved keymap says about the selected layer. Show the live KeyPath layer separately. Switching, replacing or deleting the reference must leave live mappings unchanged.

## Test a shortcut on one keyboard

Keep keyboard scope experimental. First collect [real-world attribution data](https://github.com/malpern-labs/KeyPath/issues/1646) and evaluate the matching and fallback behavior in [ADR-048](../adr/adr-048-opt-in-per-keyboard-rules.md). The following walkthrough is for a prototype that can identify the source keyboard.

1. Record the existing output of the same keycode on both keyboards in one app. Choose a key the Corne sends to macOS. A firmware-only layer switch cannot serve as the trigger.
2. Associate the reference with the selected Corne. Reconnect it and verify the association returns. If two boards look identical, keep the rule inactive until the user can identify one reliably.
3. Open Mapper from the overlay. Assign a navigation shortcut with **This Corne only** selected. Confirm that the mapping took effect before reporting success. Press the key once on each keyboard. Expect one shortcut on the Corne and the original output on the MacBook.
4. Hold a modifier on one keyboard and type on the other, then reverse keyboards. Overlap presses of the same key on both boards. Disconnect the Corne mid-hold. Check for stuck modifiers, lost releases and shortcuts firing on the wrong keyboard. Use the default mapping whenever the source is uncertain.
5. Reconnect and relaunch KeyPath. Repeat the single-key check. Turn off per-keyboard rules and verify the default output on both keyboards.
6. Turn the feature back on with Input Monitoring denied. Also test revoking access while the rule is active. Verify the default output on both keyboards in each case.
7. Restore access. Verify the shortcut still works only on the Corne. Remove the rule in Mapper and compare both outputs with the baseline.

Record the signed build, keyboard model, connection type, keymap fixture and outcome of each step. Observe whether a Corne user can complete the walkthrough unaided.
