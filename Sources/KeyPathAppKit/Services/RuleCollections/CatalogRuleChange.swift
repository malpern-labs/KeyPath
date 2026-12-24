import Foundation
import KeyPathRulesCore

struct CatalogRuleChange: Equatable {
    let title: String
    let current: String
    let proposed: String

    static func compare(_ current: RuleCollection, _ proposed: RuleCollection) -> [Self] {
        let oldMappings = mappingsByInput(current)
        let newMappings = mappingsByInput(proposed)
        var changes: [Self] = []

        func compare(_ title: String, _ before: String, _ after: String) {
            guard before != after else { return }
            changes.append(Self(title: title, current: before, proposed: after))
        }

        compare(String(localized: "Layer"), current.targetLayer.displayName, proposed.targetLayer.displayName)
        compare(String(localized: "Layer shortcut"), activator(current), activator(proposed))
        compare(String(localized: "Key sequences"), sequences(current), sequences(proposed))
        compare(String(localized: "Key repeat"), keyRepeat(current), keyRepeat(proposed))

        let inputs = Set(oldMappings.keys).union(newMappings.keys).sorted()
        for input in inputs {
            let before = oldMappings[input, default: []]
            let after = newMappings[input, default: []]
            let oldActions = before.map(mappingSignature)
            let newActions = after.map(mappingSignature)
            guard oldActions != newActions else { continue }
            let oldDisplay = before.map(mappingDescription).joined(separator: "\n")
            let newDisplay = after.map(mappingDescription).joined(separator: "\n")
            if oldDisplay == newDisplay {
                compare(KeyDisplayFormatter.formatSequence(input),
                        oldActions.joined(separator: "\n"), newActions.joined(separator: "\n"))
            } else {
                compare(KeyDisplayFormatter.formatSequence(input), oldDisplay, newDisplay)
            }
        }
        return changes
    }

    private static func mappingsByInput(_ collection: RuleCollection) -> [String: [KeyMapping]] {
        Dictionary(grouping: KanataConfiguration.effectiveMappings(for: collection)) {
            KanataKeyConverter.convertToKanataSequence($0.input)
        }
    }

    private static func mappingSignature(_ mapping: KeyMapping) -> String {
        let action: String = if case let .chord(behavior) = mapping.behavior {
            KanataBehaviorRenderer.renderChordDefinition(behavior)
        } else {
            KanataBehaviorRenderer.render(mapping)
        }
        return ([action] + modifierOutputs(mapping) + deviceOutputs(mapping)).joined(separator: "\n")
    }

    private static func mappingDescription(_ mapping: KeyMapping) -> String {
        let action = switch mapping.behavior {
        case let .dualRole(behavior):
            String(localized: "Tap \(actionName(behavior.tapAction)) · Hold \(actionName(behavior.holdAction))")
        case let .tapOrTapDance(.tapDance(dance)):
            dance.steps.enumerated().map { index, step in
                String(localized: "\(index + 1) taps → \(actionName(step.action))")
            }.joined(separator: "\n")
        case let .macro(macro):
            macro.displayString
        case let .chord(chord):
            "\(chord.keys.map(KeyDisplayFormatter.format).joined(separator: " + ")) → \(actionName(chord.output))"
        case .tapOrTapDance(.tap), nil:
            actionName(mapping.action)
        }
        return ([action] + modifierOutputs(mapping) + deviceOutputs(mapping)).joined(separator: "\n")
    }

    private static func actionName(_ action: KeyAction) -> String {
        if action.kanataOutput.hasPrefix("(caps-word") {
            return String(localized: "Caps Word")
        }
        if let layer = action.heldLayerName {
            return String(localized: "Open the \(layer.capitalized) layer")
        }
        if case let .keystroke(key) = action {
            return KeyDisplayFormatter.formatSequence(key)
        }
        return action.displayName
    }

    private static func modifierOutputs(_ mapping: KeyMapping) -> [String] {
        var lines: [String] = []
        if let shift = mapping.shiftedOutput {
            lines.append(String(localized: "With Shift → \(KeyDisplayFormatter.formatSequence(shift))"))
        }
        if let control = mapping.ctrlOutput {
            lines.append(String(localized: "With Control → \(KeyDisplayFormatter.formatSequence(control))"))
        }
        return lines
    }

    private static func deviceOutputs(_ mapping: KeyMapping) -> [String] {
        (mapping.deviceOverrides ?? []).map { override in
            let output = KeyMapping(input: mapping.input, action: override.output, behavior: override.behavior)
            let action = KanataBehaviorRenderer.render(output)
            return String(localized: "Keyboard \(override.deviceHash) → \(action)")
        }
    }

    private static func activator(_ collection: RuleCollection) -> String {
        if collection.windowSnappingActivationMode == .quickLauncher {
            return WindowSnappingActivationMode.quickLauncher.displayName
        }
        guard let activator = collection.momentaryActivator else { return "" }
        let key = KeyDisplayFormatter.formatSequence(activator.input)
        return String(localized: "Hold \(key) in \(activator.sourceLayer.displayName) to open \(activator.targetLayer.displayName)")
    }

    private static func sequences(_ collection: RuleCollection) -> String {
        guard case let .sequences(config) = collection.configuration, !config.sequences.isEmpty else { return "" }
        let shortcuts = config.sequences.map { String(localized: "Leader → \($0.prettyKeys) → \($0.action.displayName)") }
        let pause = String(localized: "Up to \(config.clampedPauseLimitMs) ms between keys")
        return (shortcuts + [pause]).joined(separator: "\n")
    }

    private static func keyRepeat(_ collection: RuleCollection) -> String {
        guard case let .keyRepeatControl(config) = collection.configuration, config.isEnabled else { return "" }
        let general = String(localized: "\(config.globalDelayMs) ms delay, then every \(config.globalIntervalMs) ms")
        let overrides = config.perKeyOverrides.map {
            String(localized: "\($0.displayLabel) → \($0.delayMs) ms delay, then every \($0.intervalMs) ms")
        }
        return ([general] + overrides).joined(separator: "\n")
    }
}
