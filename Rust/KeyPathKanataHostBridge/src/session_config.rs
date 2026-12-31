use kanata_keyberon::action::{
    switch::{BooleanOperator, BreakOrFallthrough, Case, OpCode},
    Action, ReleasableState, SequenceEvent,
};
use kanata_keyberon::key_code::KeyCode;
use kanata_parser::cfg::Cfg;
use kanata_parser::custom_action::{CustomAction, SequenceInputMode, UnmodMods};
use kanata_parser::keys::{OsCode, PageCode};

fn key_supported(key: KeyCode, usages: &[u32]) -> bool {
    oscode_supported(key.into(), usages)
}

/// Consumer-page (0x0C) usages the session worker posts as macOS
/// system-defined media events (docs/architecture/driverless-media-keys.md
/// §Recommendation): volume up/down/mute, brightness up/down, play/pause,
/// next/previous, fast-forward/rewind. Fixed by the worker's code, not by the
/// host's keyboard map, so it is a constant here rather than a parameter.
pub(crate) const CONSUMER_OUTPUT_CODES: [u32; 10] =
    [0xE9, 0xEA, 0xE2, 0x6F, 0x70, 0xCD, 0xB5, 0xB6, 0xB3, 0xB4];

/// The one output rule: keyboard page (7) and in the host's key map, or one
/// of the consumer-page media keys the worker can post. Everything else (Fn,
/// other consumer usages) is refused.
fn oscode_supported(code: OsCode, usages: &[u32]) -> bool {
    PageCode::try_from(code).is_ok_and(|pc| {
        (pc.page == 7 && usages.contains(&pc.code))
            || (pc.page == 0x0C && CONSUMER_OUTPUT_CODES.contains(&pc.code))
    })
}

/// The physical inputs the session can capture: keyboard-page keys in the
/// host's map, and the consumer-page media keys the worker reads from macOS
/// system-defined events (phase 6, part 2) — the same table as outputs.
fn physical_input_supported(pc: PageCode, usages: &[u32]) -> bool {
    (pc.page == 7 && usages.contains(&pc.code))
        || (pc.page == 0x0C && CONSUMER_OUTPUT_CODES.contains(&pc.code))
}

/// Outputs the session can emit: the host's key map plus native Caps Lock,
/// which SessionCapsLockOutput posts independently of physical Caps capture.
fn session_output_usages(usages: &[u32]) -> Vec<u32> {
    let mut output_usages = usages.to_vec();
    if !output_usages.contains(&57) {
        output_usages.push(57);
    }
    output_usages
}

/// Whether the session can emit the Kanata key `name` as an output, under the
/// same rule `supported` applies. `None` when Kanata does not know the name.
pub(crate) fn output_key_name_supported(name: &str, usages: &[u32]) -> Option<bool> {
    let code = kanata_parser::keys::str_to_oscode(name)?;
    Some(oscode_supported(code, &session_output_usages(usages)))
}

fn custom_supported(action: &CustomAction) -> bool {
    matches!(
        action,
        CustomAction::PushMessage(_)
            | CustomAction::FakeKey { .. }
            | CustomAction::FakeKeyOnRelease { .. }
            | CustomAction::FakeKeyOnIdle(_)
            | CustomAction::FakeKeyOnPhysicalIdle(_)
            | CustomAction::FakeKeyHoldForDuration(_)
            | CustomAction::Delay(_)
            | CustomAction::DelayOnRelease(_)
            | CustomAction::ReverseReleaseOrder
            | CustomAction::CancelMacroOnRelease
            | CustomAction::CancelMacroOnNextPress(_)
            | CustomAction::SequenceCancel
            // Hidden suppression consumes the path. A match taps a virtual
            // action checked below like every other virtual row. Other modes
            // can replay keys or synthesize backspaces on their own.
            | CustomAction::SequenceLeader(_, SequenceInputMode::HiddenSuppressed)
            // Caps Word only adds lsft to keys that already pass through the
            // engine; it emits nothing outside the session key map.
            | CustomAction::CapsWord(_)
    )
}

/// Whether `condition` is exactly `(input virtual KEY)` for one of these keys.
fn is_virtual_input(condition: &[OpCode], virtual_inputs: &[u16]) -> bool {
    virtual_inputs.iter().any(|index| {
        let (op, coord) = OpCode::new_active_input((kanata_parser::cfg::FAKE_KEY_ROW, *index));
        *condition == [op, coord]
    })
}

fn action_supported(
    action: &Action<'_, &CustomAction>,
    input: OsCode,
    usages: &[u32],
    virtual_inputs: &[u16],
    reserved: Option<OsCode>,
) -> bool {
    match action {
        Action::NoOp
        | Action::Layer(_)
        | Action::DefaultLayer(_)
        | Action::CancelSequences
        | Action::OneShotIgnoreEventsTicks(_) => true,
        // Src and transparency can resolve using a replay/virtual coordinate,
        // and Repeat can replay such an action at a different coordinate. A
        // managed profile cannot prove these safe from the defining input alone.
        Action::Trans | Action::Src | Action::Repeat => reserved.is_none(),
        // Releasing a layer changes keyberon state only. Release-key remains
        // unavailable; it has different emitted-key ownership semantics.
        Action::ReleaseState(ReleasableState::Layer(_)) => true,
        Action::KeyCode(KeyCode::ErrorUndefined) => true, // Parser's unused-slot sentinel.
        Action::KeyCode(key) => {
            let output = OsCode::from(*key);
            reserved != Some(output) && (key_supported(*key, usages) || output == input)
        }
        Action::MultipleKeyCodes(keys) => keys.iter().all(|key| key_supported(*key, usages)),
        Action::MultipleActions(actions) => actions
            .iter()
            .all(|a| action_supported(a, input, usages, virtual_inputs, reserved)),
        Action::HoldTap(ht) => [&ht.hold, &ht.tap, &ht.timeout_action]
            .iter()
            .all(|a| action_supported(a, input, usages, virtual_inputs, reserved)),
        Action::OneShot(os) => action_supported(os.action, input, usages, virtual_inputs, reserved),
        Action::TapDance(td) => td
            .actions
            .iter()
            .all(|a| action_supported(a, input, usages, virtual_inputs, reserved)),
        Action::Chords(chords) => chords
            .chords
            .iter()
            .all(|(_, a)| action_supported(a, input, usages, virtual_inputs, reserved)),
        Action::Fork(fork) => {
            action_supported(&fork.left, input, usages, virtual_inputs, reserved)
                && action_supported(&fork.right, input, usages, virtual_inputs, reserved)
        }
        Action::Switch(switch) => {
            // AppConfigGenerator emits one active virtual-input predicate per
            // case, followed by an unconditional fallback. These conditions
            // observe layout state only; callbacks/commands and device-history
            // conditions remain outside this deliberately narrow profile.
            switch.init_fn.is_none()
                && switch.callbacks.is_empty()
                && switch.cases.iter().all(|(condition, branch, _)| {
                    let generated_condition =
                        condition.is_empty() || is_virtual_input(condition, virtual_inputs);
                    generated_condition
                        && action_supported(branch, input, usages, virtual_inputs, reserved)
                })
        }
        Action::Custom(custom) => custom_supported(custom),
        Action::Sequence { events } | Action::RepeatableSequence { events } => {
            events.iter().all(|e| match e {
                SequenceEvent::Press(key)
                | SequenceEvent::Release(key)
                | SequenceEvent::Tap(key) => key_supported(*key, usages),
                SequenceEvent::Custom(custom) => custom_supported(custom),
                SequenceEvent::NoOp | SequenceEvent::Delay { .. } | SequenceEvent::Complete => true,
                _ => false,
            })
        }
        // New/unsupported action variants stay unavailable until their output
        // semantics are implemented and exercised with physical keys.
        _ => false,
    }
}

/// Modifiers that make left Command plus a key a different shortcut. Shift is
/// absent on purpose: it passes through to the output.
const OTHER_SHORTCUT_MODIFIERS: [OsCode; 5] = [
    OsCode::KEY_RIGHTMETA,
    OsCode::KEY_LEFTCTRL,
    OsCode::KEY_RIGHTCTRL,
    OsCode::KEY_LEFTALT,
    OsCode::KEY_RIGHTALT,
];

/// What the parser produces for
/// `(and (input real lmet) (not (input real rmet) (input real lctl)
///  (input real rctl) (input real lalt) (input real ralt)))`.
fn left_command_only_condition() -> Vec<OpCode> {
    // Row 0 is the parser's `(input real ...)` row.
    let input = |key: OsCode| {
        let (op, coord) = OpCode::new_active_input((0, u16::from(key)));
        [op, coord]
    };
    let end = 2 * (2 + OTHER_SHORTCUT_MODIFIERS.len()) as u16;
    let mut ops = vec![OpCode::new_bool(BooleanOperator::And, end)];
    ops.extend(input(OsCode::KEY_LEFTMETA));
    ops.push(OpCode::new_bool(BooleanOperator::Not, end));
    ops.extend(OTHER_SHORTCUT_MODIFIERS.into_iter().flat_map(input));
    ops
}

/// The imported "left Command + key" trigger, in the only form admitted:
/// `(switch (<left Command only>) (unmod-consume (lmet) KEY) break () FALLBACK break)`.
/// Returns the output key and the fallback action.
fn left_command_trigger<'a>(
    action: &Action<'a, &'a CustomAction>,
) -> Option<(KeyCode, &'a Action<'a, &'a CustomAction>)> {
    let Action::Switch(switch) = action else {
        return None;
    };
    let [(
        condition,
        Action::Custom(CustomAction::UnmodConsume { keys: [key], mods }),
        BreakOrFallthrough::Break,
    ), ([], fallback, BreakOrFallthrough::Break)] = switch.cases
    else {
        return None;
    };
    (switch.init_fn.is_none()
        && switch.callbacks.is_empty()
        && *mods == UnmodMods::LMet
        && *condition == left_command_only_condition().as_slice())
    .then_some((*key, *fallback))
}

/// The choice between an app's rule and the key's normal rule, when the normal rule is the
/// trigger: `(switch ((input virtual APP)) APP_RULE break ... () TRIGGER break)`.
/// Returns the app cases and the trigger. The conditions are not checked here.
#[allow(clippy::type_complexity)]
fn trigger_behind_app_rules<'a>(
    action: &Action<'a, &'a CustomAction>,
) -> Option<(
    &'a [Case<'a, &'a CustomAction>],
    &'a Action<'a, &'a CustomAction>,
)> {
    let Action::Switch(switch) = action else {
        return None;
    };
    let (([], normal, BreakOrFallthrough::Break), apps) = switch.cases.split_last()? else {
        return None;
    };
    (switch.init_fn.is_none()
        && switch.callbacks.is_empty()
        && left_command_trigger(normal).is_some())
    .then_some((apps, *normal))
}

fn holds_left_command_trigger(action: &Action<'_, &CustomAction>) -> bool {
    left_command_trigger(action).is_some() || trigger_behind_app_rules(action).is_some()
}

/// `None` when `action` is not the trigger; otherwise whether this session
/// can run it. It must sit directly on a physical non-modifier key, and the
/// engine must see every modifier its condition reads: an unmapped Control
/// would let Command-Control-A fire the trigger.
fn left_command_trigger_supported(
    cfg: &Cfg,
    action: &Action<'_, &CustomAction>,
    input: OsCode,
    usages: &[u32],
    virtual_inputs: &[u16],
    reserved: Option<OsCode>,
) -> Option<bool> {
    if let Some((apps, trigger)) = trigger_behind_app_rules(action) {
        let apps_supported = apps.iter().all(|(condition, rule, end)| {
            matches!(end, BreakOrFallthrough::Break)
                && is_virtual_input(condition, virtual_inputs)
                && action_supported(rule, input, usages, virtual_inputs, reserved)
        });
        return Some(
            apps_supported
                && left_command_trigger_supported(
                    cfg,
                    trigger,
                    input,
                    usages,
                    virtual_inputs,
                    reserved,
                )?,
        );
    }
    let (key, fallback) = left_command_trigger(action)?;
    let output = OsCode::from(key);
    Some(
        input != OsCode::KEY_RESERVED
            && !input.is_modifier()
            && !output.is_modifier()
            && reserved != Some(output)
            && key_supported(key, usages)
            && cfg.mapped_keys.contains(&OsCode::KEY_LEFTMETA)
            && OTHER_SHORTCUT_MODIFIERS
                .iter()
                .all(|modifier| cfg.mapped_keys.contains(modifier))
            && action_supported(fallback, input, usages, virtual_inputs, reserved),
    )
}

/// Leave implicitly mapped identity modifiers on macOS's native event path.
/// A stateful layout can observe a modifier even when it does not remap it.
#[cfg(any(feature = "passthru-output-spike", test))]
pub(crate) fn preserve_native_modifiers(cfg: &mut Cfg) {
    use kanata_parser::cfg::Overrides;

    let layout = cfg.layout.b();
    let [layer] = layout.layers else {
        return;
    };
    if !cfg.options.process_unmapped_keys
        || cfg.options.block_unmapped_keys
        || cfg.options.sequence_always_on
        || cfg.options.start_alias.is_some()
        || cfg.options.mouse_movement_key.is_some()
        || !cfg.sequences.is_empty()
        || cfg.layout.b().chords_v2.is_some()
        || cfg.overrides != Overrides::new(&[])
        || !cfg.zippy_configs.is_empty()
        || cfg.input_devices.is_some()
        || !cfg.fake_keys.is_empty()
    {
        return;
    }

    // In a single stateless layer, transparency resolves at the same
    // physical position in the parser's source fallback.
    let physical = &layer[0];
    let resolved = |position| match physical[position] {
        Action::Trans => layout.src_keys[position],
        action => action,
    };
    if !(0..physical.len())
        .all(|position| matches!(resolved(position), Action::KeyCode(_) | Action::NoOp))
    {
        return;
    }

    cfg.mapped_keys.retain(|input| {
        if !input.is_modifier() || cfg.source_keys.contains(input) {
            return true;
        }
        let position = *input as usize;
        let identity = Action::KeyCode(KeyCode::from(*input));
        // If another key emits the same modifier, keep both presses in the
        // engine so it continues to arbitrate their shared output state.
        resolved(position) != identity
            || (0..physical.len()).any(|index| index != position && resolved(index) == identity)
    });
}

/// Whether the engine-handled keyboard modifier `input` is one every layer
/// emits as itself. The worker then lets its hardware event through while the
/// engine is idle and drops the engine's replay, so a held-shortcut watcher
/// with taps at both the HID and session points sees one press, not two
/// (Aqua Voice). The engine still receives the press.
#[cfg(any(feature = "passthru-output-spike", test))]
pub(crate) fn is_identity_modifier(
    layout: &kanata_parser::cfg::KanataLayout,
    overrides: &kanata_parser::cfg::Overrides,
    input: OsCode,
) -> bool {
    use kanata_parser::cfg::Overrides;

    let layout = layout.b();
    // Overrides rewrite output modifiers; chords can consume a modifier.
    if !input.is_modifier() || *overrides != Overrides::new(&[]) || layout.chords_v2.is_some() {
        return false;
    }
    // The left Command trigger releases and restores Command around its
    // output. That only works if the engine's modifier events are the ones
    // posted, so no modifier takes the native route in such a config.
    if layout.layers.iter().any(|layer| {
        layer[0]
            .iter()
            .any(|action| holds_left_command_trigger(action))
    }) {
        return false;
    }
    let position = input as usize;
    let identity = Action::KeyCode(KeyCode::from(input));
    let base = match layout.layers.first().map(|layer| layer[0][position]) {
        Some(Action::Trans) => layout.src_keys[position],
        Some(action) => action,
        None => return false,
    };
    base == identity
        && layout.layers.iter().skip(1).all(|layer| {
            let action = layer[0][position];
            action == Action::Trans || action == identity
        })
}

pub(crate) fn supported(cfg: &Cfg, usages: &[u32]) -> bool {
    use kanata_parser::cfg::Overrides;
    if cfg.input_devices.is_some()
        || cfg.options.macos_opts.macos_dev_names_include.is_some()
        || cfg.options.macos_opts.macos_dev_names_exclude.is_some()
        || cfg.overrides != Overrides::new(&[])
        || !cfg.zippy_configs.is_empty()
        || cfg.options.start_alias.is_some()
    {
        return false;
    }

    // Native Caps output is handled by SessionCapsLockOutput independently
    // of physical Caps capture. Never add it to the input eligibility set.
    let output_usages = session_output_usages(usages);
    let virtual_inputs: Vec<u16> = cfg.fake_keys.values().map(|index| *index as u16).collect();
    // Chords v2 store actions outside the layer tree. Check captured inputs
    // and recursively validate their separately stored output actions.
    if let Some(chords) = cfg.layout.b().chords_v2.as_ref() {
        for entry in chords.chords().mapping.values() {
            for chord in &entry.chords {
                if !chord.participating_keys.iter().all(|raw| {
                    OsCode::try_from(usize::from(*raw)).ok().is_some_and(|key| {
                        cfg.mapped_keys.contains(&key)
                            && PageCode::try_from(key)
                                .is_ok_and(|pc| physical_input_supported(pc, usages))
                    })
                }) || !action_supported(
                    chord.action,
                    OsCode::KEY_RESERVED,
                    &output_usages,
                    &virtual_inputs,
                    None,
                ) {
                    return false;
                }
            }
        }
    }
    cfg.layout.b().layers.iter().all(|layer| layer.iter().enumerate().all(|(row, actions)| {
        actions.iter().enumerate().all(|(position, action)| {
            // Only physical rows have an unchanged-input exemption. A virtual
            // index is not an OsCode even when their numeric values coincide.
            let input = if row == 0 {
                OsCode::try_from(position).unwrap_or(OsCode::KEY_RESERVED)
            } else {
                OsCode::KEY_RESERVED
            };
            if row == 0 && cfg.mapped_keys.contains(&input) {
                let physical_supported = PageCode::try_from(input)
                    .is_ok_and(|pc| physical_input_supported(pc, usages));
                if !physical_supported {
                    // Unknown physical inputs and Caps Lock can only pass
                    // through unchanged; session capture cannot remap them.
                    let allowed = matches!(action, Action::KeyCode(key) if OsCode::from(*key) == input)
                        || matches!(action, Action::Trans | Action::Src | Action::KeyCode(KeyCode::ErrorUndefined))
                        || (input == OsCode::KEY_RESERVED && matches!(action, Action::NoOp));
                    return allowed;
                }
            }
            if row == 0 {
                if let Some(supported) = left_command_trigger_supported(
                    cfg, action, input, &output_usages, &virtual_inputs, None,
                ) {
                    return supported;
                }
            }
            action_supported(action, input, &output_usages, &virtual_inputs, None)
        })
    }))
}

/// The managed-Caps intermediate keys (F13-F20) by keyboard-page usage. The
/// event tap cannot see F21-F24, so they are never an intermediate.
pub(crate) fn intermediate_key(usage: u32) -> Option<OsCode> {
    Some(match usage {
        104 => OsCode::KEY_F13,
        105 => OsCode::KEY_F14,
        106 => OsCode::KEY_F15,
        107 => OsCode::KEY_F16,
        108 => OsCode::KEY_F17,
        109 => OsCode::KEY_F18,
        110 => OsCode::KEY_F19,
        111 => OsCode::KEY_F20,
        _ => return None,
    })
}

/// Explicit managed-Caps admission with F18 as the intermediate.
#[cfg(test)]
pub(crate) fn supported_with_managed_caps(cfg: &Cfg, output_usages: &[u32]) -> bool {
    supported_with_managed_caps_reserving(cfg, output_usages, 109)
}

/// Explicit managed-Caps admission. The HID/CG transport owns logical Caps input
/// separately from the emitted key map; adding HID 57 to that map is never safe.
/// `reserved_usage` is the intermediate Caps travels as; the profile may
/// neither read nor emit it.
pub(crate) fn supported_with_managed_caps_reserving(
    cfg: &Cfg,
    output_usages: &[u32],
    reserved_usage: u32,
) -> bool {
    use kanata_parser::cfg::Overrides;
    let Some(reserved) = intermediate_key(reserved_usage) else {
        return false;
    };

    if cfg.input_devices.is_some()
        || cfg.options.macos_opts.macos_dev_names_include.is_some()
        || cfg.options.macos_opts.macos_dev_names_exclude.is_some()
        || cfg.overrides != Overrides::new(&[])
        || !cfg.zippy_configs.is_empty()
        || cfg.options.start_alias.is_some()
        || !cfg.source_keys.contains(&OsCode::KEY_CAPSLOCK)
        || cfg.source_keys.contains(&reserved)
    {
        return false;
    }
    let usages: Vec<u32> = output_usages
        .iter()
        .copied()
        .filter(|usage| *usage != reserved_usage)
        .collect();
    let mut usages = usages;
    if !usages.contains(&57) {
        usages.push(57);
    }
    let virtual_inputs: Vec<u16> = cfg.fake_keys.values().map(|index| *index as u16).collect();
    // Chords v2 live outside the layer action tree. Validate both the physical
    // participant inputs and each separately stored chord action before launch.
    if let Some(chords) = cfg.layout.b().chords_v2.as_ref() {
        for entry in chords.chords().mapping.values() {
            for chord in &entry.chords {
                if !chord.participating_keys.iter().all(|raw| {
                    OsCode::try_from(usize::from(*raw)).ok().is_some_and(|key| {
                        cfg.mapped_keys.contains(&key)
                            && (key == OsCode::KEY_CAPSLOCK
                                || PageCode::try_from(key)
                                    .is_ok_and(|pc| physical_input_supported(pc, &usages)))
                    })
                }) || !action_supported(
                    chord.action,
                    OsCode::KEY_RESERVED,
                    &usages,
                    &virtual_inputs,
                    Some(reserved),
                ) {
                    return false;
                }
            }
        }
    }
    cfg.layout.b().layers.iter().all(|layer| {
        layer.iter().enumerate().all(|(row, actions)| {
            actions.iter().enumerate().all(|(position, action)| {
                let input = if row == 0 {
                    OsCode::try_from(position).unwrap_or(OsCode::KEY_RESERVED)
                } else {
                    OsCode::KEY_RESERVED
                };
                // Kanata generates identity/transparent slots outside mapped
                // physical input. They cannot be processed by captured input;
                // repeat is refused globally, so cannot replay them either.
                if row == 0
                    && !cfg.source_keys.contains(&input)
                    && (matches!(action, Action::KeyCode(key) if OsCode::from(*key) == input)
                        || matches!(action, Action::Trans))
                {
                    return true;
                }
                if row == 0
                    && cfg.mapped_keys.contains(&input)
                    && input != OsCode::KEY_CAPSLOCK
                    && !PageCode::try_from(input)
                        .is_ok_and(|pc| physical_input_supported(pc, &usages))
                {
                    return matches!(action, Action::KeyCode(key) if OsCode::from(*key) == input)
                        || matches!(action, Action::KeyCode(KeyCode::ErrorUndefined))
                        || (input == OsCode::KEY_RESERVED && matches!(action, Action::NoOp));
                }
                if row == 0 {
                    if let Some(supported) = left_command_trigger_supported(
                        cfg,
                        action,
                        input,
                        &usages,
                        &virtual_inputs,
                        Some(reserved),
                    ) {
                        return supported;
                    }
                }
                action_supported(action, input, &usages, &virtual_inputs, Some(reserved))
            })
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Keyboard-page usages the Swift host passes (SessionKeyMap minus Caps):
    /// letters, F1, F12, Home, Delete Forward. Enough to pin the rule.
    const HOST: &[u32] = &[4, 58, 69, 74, 76];

    #[test]
    fn sequences_require_hidden_suppression_and_supported_virtual_outputs() {
        for (mode, destination, ordinary, caps) in [
            ("hidden-suppressed", "b", true, true),
            ("hidden-suppressed", "f18", true, false),
            ("hidden-suppressed", "calc", false, false),
            ("hidden-delay-type", "b", false, false),
            ("visible-backspaced", "b", false, false),
        ] {
            let text = format!(
                "(defsrc a)(deflayer base (sequence 500 {mode}))\
                 (defvirtualkeys target {destination})(defseq target (a b))"
            );
            let cfg = kanata_parser::cfg::new_from_str(&text, Default::default()).unwrap();
            let usages = &[4, 5, 109];
            assert_eq!(supported(&cfg, usages), ordinary, "{text}");
            let with_caps = text.replace(
                "(defsrc a)(deflayer base",
                "(defsrc caps a)(deflayer base esc",
            );
            assert_eq!(managed(&with_caps), caps, "{with_caps}");
        }
    }

    #[test]
    fn function_key_collection_keeps_native_modifiers() {
        let source =
            include_str!("../../../Tests/KeyPathTests/Integration/GoldenConfigs/default.kbd");
        let mut cfg = kanata_parser::cfg::new_from_str(source, Default::default()).unwrap();
        let original = cfg.mapped_keys.clone();
        assert!(original.contains(&OsCode::KEY_LEFTCTRL));
        assert!(original.contains(&OsCode::KEY_LEFTSHIFT));

        preserve_native_modifiers(&mut cfg);

        assert!(!cfg.mapped_keys.iter().any(|key| key.is_modifier()));
        assert_eq!(
            cfg.mapped_keys,
            original
                .into_iter()
                .filter(|key| !key.is_modifier())
                .collect()
        );
    }

    #[test]
    fn identity_modifiers_are_the_ones_no_layer_changes() {
        const LCTL: u8 = 1 << 0;
        const LSFT: u8 = 1 << 1;
        for (source, includes, excludes) in [
            // A multi-layer config with holds that never names the modifiers.
            (
                "(defsrc f a)(deflayer base (tap-hold 200 200 f (layer-while-held nav)) a)(deflayer nav b c)",
                LCTL | LSFT,
                0,
            ),
            // Remapped in one layer only.
            ("(defsrc lctl a)(deflayer base _ a)(deflayer nav b a)", LSFT, LCTL),
            // Named, but left as itself in every layer.
            ("(defsrc lctl)(deflayer base lctl)(deflayer nav _)", LCTL | LSFT, 0),
            // Held behaviour on the modifier itself.
            ("(defsrc lsft)(deflayer base (tap-hold 200 200 a lsft))", LCTL, LSFT),
            // Overrides can rewrite output modifiers, so nothing qualifies.
            ("(defsrc a)(deflayer base a)(defoverrides (lsft a) (b))", 0, LCTL | LSFT),
        ] {
            let source = format!("(defcfg process-unmapped-keys yes){source}");
            let cfg = kanata_parser::cfg::new_from_str(&source, Default::default()).unwrap();
            let mask = [OsCode::KEY_LEFTCTRL, OsCode::KEY_LEFTSHIFT]
                .iter()
                .enumerate()
                .filter(|(_, input)| {
                    cfg.mapped_keys.contains(*input)
                        && is_identity_modifier(&cfg.layout, &cfg.overrides, **input)
                })
                .fold(0u8, |mask, (bit, _)| mask | 1 << bit);
            assert_eq!(mask & includes, includes, "{source}: {mask:#010b}");
            assert_eq!(mask & excludes, 0, "{source}: {mask:#010b}");
        }
    }

    #[test]
    fn native_modifier_policy_preserves_engine_dependencies() {
        for (source, expected_control, expected_shift) in [
            ("(defsrc lctl)(deflayer base a)", true, false),
            ("(defsrc a)(deflayer base lctl)", true, false),
            (
                "(defsrc a)(deflayer base (tap-hold-press 200 200 a b))",
                true,
                true,
            ),
            ("(defsrc a)(deflayer base a)(deflayer nav b)", true, true),
        ] {
            let source = format!("(defcfg process-unmapped-keys yes){source}");
            let mut cfg = kanata_parser::cfg::new_from_str(&source, Default::default()).unwrap();

            preserve_native_modifiers(&mut cfg);

            assert_eq!(
                cfg.mapped_keys.contains(&OsCode::KEY_LEFTCTRL),
                expected_control,
                "{source}"
            );
            assert_eq!(
                cfg.mapped_keys.contains(&OsCode::KEY_LEFTSHIFT),
                expected_shift,
                "{source}"
            );
        }
    }

    #[test]
    fn output_key_names_follow_the_session_output_rule() {
        // Keyboard page and in the host map.
        assert_eq!(output_key_name_supported("a", HOST), Some(true));
        assert_eq!(output_key_name_supported("f1", HOST), Some(true));
        assert_eq!(output_key_name_supported("home", HOST), Some(true));
        // Native Caps is always an output, even though the host omits it.
        assert_eq!(output_key_name_supported("caps", HOST), Some(true));
        // Consumer page: the media and brightness keys the worker posts.
        for name in [
            "volu", "voldwn", "mute", "pp", "next", "prev", "brup", "brdown",
        ] {
            assert_eq!(output_key_name_supported(name, HOST), Some(true), "{name}");
        }
        // Consumer page, but not one the worker posts.
        assert_eq!(output_key_name_supported("calc", HOST), Some(false));
        // Keyboard page but outside the host map.
        assert_eq!(output_key_name_supported("f13", HOST), Some(false));
        // Not a Kanata key at all.
        assert_eq!(output_key_name_supported("not-a-key", HOST), None);
    }

    #[test]
    fn consumer_table_matches_kanata_names_for_outputs_and_inputs() {
        for (name, code) in [
            ("volu", 0xE9), ("vold", 0xEA), ("mute", 0xE2), ("brup", 0x6F), ("brdn", 0x70),
            ("pp", 0xCD), ("next", 0xB5), ("prev", 0xB6),
        ] {
            let os = kanata_parser::keys::str_to_oscode(name).unwrap();
            let pc = PageCode::try_from(os).unwrap();
            assert_eq!((pc.page, pc.code), (0x0C, code), "{name}");
            assert!(CONSUMER_OUTPUT_CODES.contains(&pc.code), "{name}");
        }
        // The tap reads media events, so a media key is an input too...
        let cfg = kanata_parser::cfg::new_from_str("(defsrc volu)(deflayer base a)", Default::default()).unwrap();
        assert!(supported(&cfg, HOST));
        // ...but a consumer key the worker cannot read is not.
        let cfg = kanata_parser::cfg::new_from_str("(defsrc calc)(deflayer base a)", Default::default()).unwrap();
        assert!(!supported(&cfg, HOST));
        // And under managed Caps the same holds.
        let cfg = kanata_parser::cfg::new_from_str("(defsrc mute caps)(deflayer base pp a)", Default::default()).unwrap();
        assert!(supported_with_managed_caps(&cfg, HOST));
        // ...but it is an output anywhere a keyboard key would be.
        let cfg = kanata_parser::cfg::new_from_str("(defsrc a)(deflayer base volu)", Default::default()).unwrap();
        assert!(supported(&cfg, HOST));
    }

    #[test]
    fn native_caps_output_does_not_require_capturing_physical_caps() {
        for action in [
            "caps",
            "(tap-hold 200 200 esc caps)",
            "(macro caps)",
            "(tap-dance 200 (esc caps))",
        ] {
            let cfg = kanata_parser::cfg::new_from_str(
                &format!("(defsrc a)(deflayer base {action})"),
                Default::default(),
            )
            .unwrap();
            assert!(supported(&cfg, &[4, 41]), "{action}");
        }
        let input = kanata_parser::cfg::new_from_str(
            "(defsrc caps)(deflayer base esc)",
            Default::default(),
        )
        .unwrap();
        assert!(
            !supported(&input, &[4, 41]),
            "Output support must not authorize physical Caps capture"
        );
    }

    #[test]
    fn caps_word_is_admitted() {
        let letters = "a b c d e f g h i j k l m n o p q r s t u v w x y z min";
        let keep = "1 2 3 4 5 6 7 8 9 0 bspc del up down left rght lsft rsft";
        // HID usages: a-z, 1-0, Return..Space, -, arrows, Delete, Shift.
        let usages: Vec<u32> = (4..=56).chain([42, 76, 79, 80, 81, 82, 225, 229]).collect();
        for action in [
            "(caps-word 3000)".to_string(),
            "(caps-word-toggle 3000)".to_string(),
            format!("(caps-word-custom-toggle 3000 ({letters}) ({keep}))"),
            format!("(fork lsft (caps-word-custom-toggle 3000 ({letters}) ({keep})) (rsft))"),
        ] {
            let cfg = kanata_parser::cfg::new_from_str(
                &format!("(defcfg process-unmapped-keys yes)(defsrc lsft a)(deflayer base {action} a)"),
                Default::default(),
            )
            .unwrap();
            assert!(supported(&cfg, &usages), "{action}");
        }
    }

    #[test]
    fn managed_caps_admits_caps_word_tap() {
        assert!(managed(
            "(defsrc caps)(deflayer base (tap-hold 200 200 (caps-word-toggle 3000) lctl))"
        ));
    }

    fn managed(text: &str) -> bool {
        let cfg = kanata_parser::cfg::new_from_str(text, Default::default()).unwrap();
        // Deliberately include both reserved usages to prove caller input cannot
        // authorize Caps/F18 output through aggregates or unchanged-key logic.
        supported_with_managed_caps(&cfg, &[4, 5, 41, 57, 109, 224])
    }

    #[test]
    fn managed_caps_accepts_only_explicit_safe_actions() {
        for action in [
            "esc",
            "lctl",
            "(tap-hold 200 200 esc lctl)",
            "(tap-hold 200 200 esc (layer-while-held nav))",
            "XX",
        ] {
            assert!(
                managed(&format!(
                    "(defsrc caps a)(deflayer base {action} a)(deflayer nav esc b)"
                )),
                "{action}"
            );
        }
        assert!(managed("(defvirtualkeys vk_test XX)(defsrc caps)(deflayer base (switch ((input virtual vk_test)) esc break () lctl break))"));
    }

    #[test]
    fn managed_caps_accepts_native_latch_outputs() {
        for action in [
            "caps",
            "(tap-hold 200 200 esc caps)",
            "(macro esc caps)",
            "(tap-dance 200 (esc caps))",
            "(one-shot 200 caps)",
            "(multi esc caps)",
        ] {
            assert!(
                managed(&format!("(defsrc caps)(deflayer base {action})")),
                "{action}"
            );
        }
    }

    #[test]
    fn managed_caps_rejects_source_transparency_repeat_and_reserved_outputs() {
        for action in [
            "f18",
            "_",
            "use-defsrc",
            "rpt-any",
            "(tap-hold 200 200 esc f18)",
            "(tap-hold-release-timeout 200 200 esc lctl f18)",
            "(macro esc f18)",
            "(multi esc rpt-any)",
            "(multi esc use-defsrc)",
        ] {
            assert!(
                !managed(&format!("(defsrc caps)(deflayer base {action})")),
                "{action}"
            );
        }
        assert!(managed("(defsrc caps a)(deflayer base esc caps)"));
        assert!(managed(
            "(defchords grp 200 (x) caps)(defsrc caps)(deflayer base (chord grp x))"
        ));
        assert!(!managed(
            "(defvirtualkeys vk_bad f18)(defsrc caps)(deflayer base esc)"
        ));
        assert!(managed(
            "(defcfg process-unmapped-keys yes)(defsrc caps)(deflayer base esc)"
        ));
        assert!(!managed(
            "(defcfg process-unmapped-keys yes)(defsrc caps f18)(deflayer base esc f18)"
        ));
        assert!(!managed(
            "(defcfg process-unmapped-keys yes)(defsrc a)(deflayer base a)"
        ));
        assert!(!managed("(defsrc caps f18)(deflayer base esc a)"));
        assert!(!managed("(defsrc caps f18)(deflayer base esc f18)"));
        assert!(!managed("(defsrc caps)(deflayer base esc)(deflayer nav _)"));
        assert!(managed(
            "(defvirtualkeys vk_bad (macro caps))(defsrc caps)(deflayer base esc)"
        ));
        assert!(managed("(defvirtualkeys vk_test XX)(defsrc caps)(deflayer base (switch ((input virtual vk_test)) esc break () caps break))"));
    }

    #[test]
    fn managed_caps_rejects_virtual_source_coordinates_and_non_caps_replay() {
        for reserved in [OsCode::KEY_CAPSLOCK, OsCode::KEY_F18] {
            let index = u16::from(reserved);
            let mut text = String::from("(defvirtualkeys ");
            for n in 0..index {
                text.push_str(&format!("vk_{n} XX "));
            }
            text.push_str("vk_reserved use-defsrc)(defsrc caps)(deflayer base esc)");
            assert!(!managed(&text), "virtual source index {index}");
        }
        assert!(!managed("(defsrc caps a)(deflayer base esc use-defsrc)"));
        assert!(!managed("(defsrc caps a)(deflayer base esc _)"));
        assert!(!managed("(defsrc caps a)(deflayer base esc rpt-any)"));
        assert!(!managed(
            "(defsrc caps a b)(deflayer base esc (multi a use-defsrc) rpt-any)"
        ));
    }

    #[test]
    fn managed_caps_refuses_global_overrides_and_unsafe_chords_v2() {
        assert!(!managed(
            "(defoverrides (a) (caps))(defsrc caps a)(deflayer base esc a)"
        ));
        assert!(!managed(
            "(defoverrides (a) (b))(defsrc caps a)(deflayer base esc a)"
        ));
        assert!(managed("(defcfg concurrent-tap-hold yes)(defchordsv2 (caps a) caps 100 all-released ())(defsrc caps a)(deflayer base esc a)"));
        assert!(managed("(defcfg concurrent-tap-hold yes)(defchordsv2 (caps a) esc 100 all-released ())(defsrc caps a)(deflayer base esc a)"));
        assert!(!managed("(defcfg concurrent-tap-hold yes)(defchordsv2 (caps a) f18 100 all-released ())(defsrc caps a)(deflayer base esc a)"));
        assert!(!managed("(defcfg concurrent-tap-hold yes)(defchordsv2 (caps a) (macro f18) 100 all-released ())(defsrc caps a)(deflayer base esc a)"));
        assert!(!managed("(defcfg concurrent-tap-hold yes)(defchordsv2 (caps a) caps 100 all-released ())(defsrc caps)(deflayer base esc)"));
    }

    #[test]
    fn chosen_intermediate_reserves_that_key_and_frees_f18() {
        let parse =
            |text: &str| kanata_parser::cfg::new_from_str(text, Default::default()).unwrap();
        let usages = [4, 5, 41, 57, 109, 110, 111, 224];
        // A profile using F18 cannot run with F18 as the intermediate, but can with F19.
        let f18_rule = parse("(defsrc caps f18)(deflayer base esc a)");
        assert!(!supported_with_managed_caps_reserving(
            &f18_rule, &usages, 109
        ));
        assert!(supported_with_managed_caps_reserving(
            &f18_rule, &usages, 110
        ));
        let f18_output = parse("(defsrc caps a)(deflayer base esc f18)");
        assert!(supported_with_managed_caps_reserving(
            &f18_output,
            &usages,
            110
        ));
        // The chosen key is reserved exactly as F18 was.
        assert!(!supported_with_managed_caps_reserving(
            &parse("(defsrc caps f19)(deflayer base esc a)"),
            &usages,
            110
        ));
        assert!(!supported_with_managed_caps_reserving(
            &parse("(defsrc caps a)(deflayer base esc f19)"),
            &usages,
            110
        ));
        assert!(!supported_with_managed_caps_reserving(
            &parse("(defsrc caps a)(deflayer base (tap-hold 200 200 esc f19) a)"),
            &usages,
            110
        ));
        // Only F13-F20 can be an intermediate.
        let plain = parse("(defsrc caps)(deflayer base esc)");
        for usage in [0, 57, 103, 112, 115] {
            assert!(
                !supported_with_managed_caps_reserving(&plain, &usages, usage),
                "{usage}"
            );
        }
        for usage in 104..=111 {
            assert!(
                supported_with_managed_caps_reserving(&plain, &usages, usage),
                "{usage}"
            );
        }
    }

    #[test]
    fn managed_caps_preserves_generated_unmapped_slots_and_old_admission() {
        let cfg =
            kanata_parser::cfg::new_from_str("(defsrc a)(deflayer base a)", Default::default())
                .unwrap();
        assert!(supported(&cfg, &[4]));
        assert!(!supported_with_managed_caps(&cfg, &[4]));
        let caps = kanata_parser::cfg::new_from_str(
            "(defsrc caps)(deflayer base esc)",
            Default::default(),
        )
        .unwrap();
        assert!(!supported(&caps, &[4, 41, 224]));
        assert!(supported_with_managed_caps(&caps, &[4, 41, 224]));
    }

    fn eligible(branch: &str, condition: &str) -> bool {
        let text = format!("(defvirtualkeys vk_test XX)(defalias kp-a (switch {condition} {branch} break () a break))(defsrc a)(deflayer base @kp-a)");
        let cfg = kanata_parser::cfg::new_from_str(&text, Default::default()).unwrap();
        supported(&cfg, &[4, 5])
    }

    #[test]
    fn session_virtual_switch_validates_every_nested_branch() {
        assert!(eligible("b", "((input virtual vk_test))"));
        assert!(eligible(
            "(switch ((input virtual vk_test)) b break () a break)",
            "((input virtual vk_test))"
        ));
        assert!(!eligible(
            "(switch ((input virtual vk_test)) calc break () b break)",
            "((input virtual vk_test))"
        ));
        assert!(!eligible("(unicode λ)", "((input virtual vk_test))"));
        assert!(!eligible("b", "((input real a))"));
        assert!(!eligible("b", "((input-history virtual vk_test 1))"));
    }

    /// Usages for a, b, q, Caps (57), Escape (41), F18 (109) and the modifiers.
    const MODIFIER_HOST: &[u32] = &[
        4, 5, 20, 41, 57, 109, 224, 225, 226, 227, 228, 229, 230, 231,
    ];
    const LEFT_COMMAND_ONLY: &str = "(and (input real lmet) (not (input real rmet) \
        (input real lctl) (input real rctl) (input real lalt) (input real ralt)))";

    fn trigger_cfg(defcfg: &str, trigger: &str) -> Cfg {
        let trigger = trigger.replace("LEFT_COMMAND_ONLY", LEFT_COMMAND_ONLY);
        let text = format!("(defcfg {defcfg})(defsrc caps a q)(deflayer base esc {trigger} a)");
        kanata_parser::cfg::new_from_str(&text, Default::default()).unwrap()
    }

    #[test]
    fn left_command_trigger_is_admitted_only_in_its_exact_shape() {
        const MAPPED: &str = "process-unmapped-keys yes";
        for (defcfg, trigger, expected) in [
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b) break () a break)", true),
            // The engine cannot see the modifiers the condition reads.
            ("", "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b) break () a break)", false),
            // A condition that would also fire with Control or right Command held.
            (MAPPED, "(switch ((input real lmet)) (unmod-consume (lmet) b) break () a break)", false),
            (MAPPED, "(switch ((and (input real lmet) (not (input real lctl)))) (unmod-consume (lmet) b) break () a break)", false),
            // Any other modifier, more than one, or the wrong one consumed.
            (MAPPED, "(switch ((input real lctl)) (unmod-consume (lctl) b) break () a break)", false),
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lctl) b) break () a break)", false),
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet lsft) b) break () a break)", false),
            // More than one output key, a modifier output, or an unsupported one.
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b a) break () a break)", false),
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) lctl) break () a break)", false),
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) calc) break () a break)", false),
            // Fallthrough, extra cases, a missing or unsupported fallback.
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b) fallthrough () a break)", false),
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b) break)", false),
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b) break () calc break)", false),
            // Any other branch under the physical condition.
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) b break () a break)", false),
            (MAPPED, "(switch (LEFT_COMMAND_ONLY) (unmod (lmet) b) break () a break)", false),
            // Nested, or without its condition.
            (MAPPED, "(multi (switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b) break () a break))", false),
            (MAPPED, "(tap-hold 200 200 a (switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b) break () a break))", false),
            (MAPPED, "(unmod-consume (lmet) b)", false),
            (MAPPED, "(unmod (lmet) b)", false),
        ] {
            let cfg = trigger_cfg(defcfg, trigger);
            assert_eq!(supported(&cfg, MODIFIER_HOST), expected, "{trigger}");
            // Managed Caps admits the same shape, and nothing wider.
            assert_eq!(
                supported_with_managed_caps(&cfg, MODIFIER_HOST),
                expected,
                "managed caps: {trigger}"
            );
        }
    }

    #[test]
    fn left_command_trigger_is_admitted_behind_app_rules() {
        const TRIGGER: &str =
            "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b) break () a break)";
        const APP: &str = "(input virtual vk_app)";
        let cfg = |action: &str| {
            let action = action
                .replace("TRIGGER", TRIGGER)
                .replace("LEFT_COMMAND_ONLY", LEFT_COMMAND_ONLY);
            let text = format!(
                "(defcfg process-unmapped-keys yes)(defvirtualkeys vk_app XX vk_two XX)\
                 (defsrc caps a q)(deflayer base esc {action} a)"
            );
            kanata_parser::cfg::new_from_str(&text, Default::default()).unwrap()
        };
        for (action, expected) in [
            (format!("(switch ({APP}) b break () TRIGGER break)"), true),
            (format!("(switch ({APP}) b break ((input virtual vk_two)) q break () TRIGGER break)"), true),
            // Only an app's virtual key may choose, and only its own rule may be chosen.
            ("(switch ((input real q)) b break () TRIGGER break)".to_string(), false),
            (format!("(switch ({APP}) calc break () TRIGGER break)"), false),
            (format!("(switch ({APP}) b fallthrough () TRIGGER break)"), false),
            (format!("(switch ({APP}) TRIGGER break () a break)"), false),
            // One level only.
            (format!("(switch ({APP}) b break () (switch ({APP}) b break () TRIGGER break) break)"), false),
            (format!("(switch ({APP}) b break () (switch ((input real lmet)) (unmod-consume (lmet) b) break () a break) break)"), false),
        ] {
            let cfg = cfg(&action);
            assert_eq!(supported(&cfg, MODIFIER_HOST), expected, "{action}");
            assert_eq!(
                supported_with_managed_caps(&cfg, MODIFIER_HOST),
                expected,
                "managed caps: {action}"
            );
        }
        // Command still has to reach the engine, as for a trigger directly on a key.
        let nested = cfg(&format!("(switch ({APP}) b break () TRIGGER break)"));
        assert!(!is_identity_modifier(
            &nested.layout,
            &nested.overrides,
            OsCode::KEY_LEFTMETA
        ));
    }

    #[test]
    fn left_command_trigger_never_sits_on_a_modifier_key() {
        let text = format!(
            "(defcfg process-unmapped-keys yes)(defsrc lalt)(deflayer base \
             (switch ({LEFT_COMMAND_ONLY}) (unmod-consume (lmet) b) break () lalt break))"
        );
        let cfg = kanata_parser::cfg::new_from_str(&text, Default::default()).unwrap();
        assert!(!supported(&cfg, MODIFIER_HOST));
    }

    #[test]
    fn left_command_trigger_keeps_every_modifier_in_the_engine() {
        let mut cfg = trigger_cfg(
            "process-unmapped-keys yes",
            "(switch (LEFT_COMMAND_ONLY) (unmod-consume (lmet) b) break () a break)",
        );
        preserve_native_modifiers(&mut cfg);
        for modifier in [
            OsCode::KEY_LEFTMETA,
            OsCode::KEY_RIGHTMETA,
            OsCode::KEY_LEFTSHIFT,
            OsCode::KEY_LEFTCTRL,
            OsCode::KEY_RIGHTALT,
        ] {
            assert!(cfg.mapped_keys.contains(&modifier), "{modifier:?} unmapped");
            assert!(
                !is_identity_modifier(&cfg.layout, &cfg.overrides, modifier),
                "{modifier:?} would bypass the engine"
            );
        }
        // Without the trigger the same layout keeps the native route.
        let plain = trigger_cfg("process-unmapped-keys yes", "a");
        assert!(is_identity_modifier(
            &plain.layout,
            &plain.overrides,
            OsCode::KEY_LEFTMETA
        ));
    }

    #[test]
    fn layer_release_keeps_recursive_output_and_release_key_restrictions() {
        for (action, expected) in [
            ("(release-layer nav)", true),
            (
                "(multi (release-layer nav) XX (push-msg \"layer:base\"))",
                true,
            ),
            ("(multi (release-layer nav) calc)", false),
            ("(multi (release-layer nav) (unicode λ))", false),
            ("(release-key lctl)", false),
            ("(release-key calc)", false),
        ] {
            let cfg = kanata_parser::cfg::new_from_str(
                &format!(
                    "(defsrc a b)(deflayer base (layer-while-held nav) b)(deflayer nav _ {action})"
                ),
                Default::default(),
            )
            .unwrap();
            assert_eq!(supported(&cfg, &[4, 5, 224]), expected, "{action}");
        }
    }

    #[test]
    fn virtual_index_cannot_bypass_output_key_validation() {
        let index = u16::from(OsCode::KEY_VOLUMEUP);
        let mut definitions = String::from("(defvirtualkeys ");
        for n in 0..index {
            definitions.push_str(&format!("vk_{n} XX "));
        }
        definitions.push_str("vk_media calc)(defsrc a)(deflayer base a)");
        let cfg = kanata_parser::cfg::new_from_str(&definitions, Default::default()).unwrap();
        assert!(!supported(&cfg, &[4, 5]));
    }

    #[test]
    fn session_virtual_switch_rejects_unsupported_virtual_key_action() {
        let cfg = kanata_parser::cfg::new_from_str("(defvirtualkeys vk_test calc)(defalias kp-a (switch ((input virtual vk_test)) b break () a break))(defsrc a)(deflayer base @kp-a)", Default::default()).unwrap();
        assert!(!supported(&cfg, &[4, 5]));
    }

    #[test]
    fn legacy_session_simple_mapping() {
        let cfg =
            kanata_parser::cfg::new_from_str("(defsrc a)(deflayer base b)", Default::default())
                .unwrap();
        assert_eq!(supported(&cfg, &[4, 5, 41, 224]), true);
    }

    #[test]
    fn legacy_session_startup_unsupported() {
        let cfg = kanata_parser::cfg::new_from_str(
            "(defcfg alias-to-trigger-on-load boot)(defalias boot calc)(defsrc a)(deflayer base a)",
            Default::default(),
        )
        .unwrap();
        assert_eq!(supported(&cfg, &[4, 5, 41, 224]), false);
    }

    #[test]
    fn legacy_session_startup_opaque() {
        let cfg = kanata_parser::cfg::new_from_str(
            "(defcfg alias-to-trigger-on-load boot)(defalias boot b)(defsrc a)(deflayer base a)",
            Default::default(),
        )
        .unwrap();
        assert_eq!(supported(&cfg, &[4, 5, 41, 224]), false);
    }

    #[test]
    fn legacy_session_override_unsupported() {
        let cfg = kanata_parser::cfg::new_from_str(
            "(defoverrides (a) (calc))(defsrc a)(deflayer base a)",
            Default::default(),
        )
        .unwrap();
        assert_eq!(supported(&cfg, &[4, 5, 41, 224]), false);
    }

    #[test]
    fn legacy_session_override_opaque() {
        let cfg = kanata_parser::cfg::new_from_str(
            "(defoverrides (a) (b))(defsrc a)(deflayer base a)",
            Default::default(),
        )
        .unwrap();
        assert_eq!(supported(&cfg, &[4, 5, 41, 224]), false);
    }

    #[test]
    fn legacy_session_chord_unsupported() {
        let cfg = kanata_parser::cfg::new_from_str("(defcfg concurrent-tap-hold yes)(defchordsv2 (a b) calc 100 all-released ())(defsrc a b)(deflayer base a b)", Default::default()).unwrap();
        assert_eq!(supported(&cfg, &[4, 5, 41, 224]), false);
    }

    #[test]
    fn legacy_session_chord_nested_unsupported() {
        let cfg = kanata_parser::cfg::new_from_str("(defcfg concurrent-tap-hold yes)(defchordsv2 (a b) (macro calc) 100 all-released ())(defsrc a b)(deflayer base a b)", Default::default()).unwrap();
        assert_eq!(supported(&cfg, &[4, 5, 41, 224]), false);
    }

    #[test]
    fn legacy_session_chord_supported() {
        let cfg = kanata_parser::cfg::new_from_str("(defcfg concurrent-tap-hold yes)(defchordsv2 (a b) esc 100 all-released ())(defsrc a b)(deflayer base a b)", Default::default()).unwrap();
        assert_eq!(supported(&cfg, &[4, 5, 41, 224]), true);
    }

    #[test]
    fn legacy_session_chord_uncapturable_input() {
        let cfg = kanata_parser::cfg::new_from_str("(defcfg concurrent-tap-hold yes)(defchordsv2 (caps a) esc 100 all-released ())(defsrc caps a)(deflayer base caps a)", Default::default()).unwrap();
        assert_eq!(supported(&cfg, &[4, 5, 41, 224]), false);
    }
}
