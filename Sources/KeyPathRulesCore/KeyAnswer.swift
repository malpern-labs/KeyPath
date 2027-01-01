import Foundation

/// What one key does on one layer, and where that came from: a rule or a pack.
package struct KeyAnswer: Equatable, Sendable {
    package enum Trigger: Hashable, Sendable {
        case tap
        case hold
        case repeatedTap(Int)
        case withShift
        case withControl
    }

    package struct Part: Equatable, Sendable {
        package let trigger: Trigger
        package let action: KeyAction

        package init(trigger: Trigger, action: KeyAction) {
            self.trigger = trigger
            self.action = action
        }
    }

    package enum Source: Equatable, Sendable {
        case rule(UUID)
        case collection(UUID)
    }

    /// How much turning it off changes.
    package enum Reach: Equatable, Sendable {
        /// The person's own rule, which is for this key alone.
        case rule(UUID)
        /// This key's part of a pack. The rest of the pack stays on.
        case key(in: UUID, leaving: RuleCollectionConfiguration)
        /// The pack cannot leave out one key, or this is its last.
        case collection(UUID)
    }

    /// Empty when the key does something that has no tap or hold, such as a macro.
    package let parts: [Part]
    /// Tap and hold as saved, with their timing.
    package let behavior: MappingBehavior?
    package let source: Source
    package let reach: Reach
    /// The rule does something else on some keyboards. The parts are for the others.
    package var dependsOnKeyboard = false

    /// Whether this part can be changed without losing the others. A pack that opens a layer
    /// needs its key for both tap and hold, and a pack's Shift and Control have no editor.
    package func canChange(_ trigger: Trigger) -> Bool {
        guard case .collection = source else { return true }
        switch trigger {
        case .withShift, .withControl: return false
        case .tap: return behavior != nil || !parts.contains { $0.trigger == .hold }
        case .hold, .repeatedTap: return true
        }
    }

    package static func parts(tap: KeyAction, behavior: MappingBehavior?) -> [Part] {
        switch behavior {
        case nil, .tapOrTapDance(.tap):
            [Part(trigger: .tap, action: tap)]
        case let .dualRole(dualRole):
            [Part(trigger: .tap, action: dualRole.tapAction), Part(trigger: .hold, action: dualRole.holdAction)]
        case let .tapOrTapDance(.tapDance(dance)):
            dance.steps.enumerated().map { index, step in
                Part(trigger: index == 0 ? .tap : .repeatedTap(index + 1), action: step.action)
            }
        case .macro, .chord:
            []
        }
    }
}

package extension SavedRules {
    /// Nil when nothing that is on gives the key something to do on this layer.
    /// A person's own rule comes first, as it does in the generated configuration.
    func answer(for input: String, layer: RuleCollectionLayer) -> KeyAnswer? {
        if let rule = RuleBook(customRules.filter(\.isEnabled)).rule(for: input, layer: layer) {
            let dependsOnKeyboard = rule.deviceOverrides?.isEmpty == false
            let behavior = dependsOnKeyboard ? nil : rule.behavior
            var parts = KeyAnswer.parts(tap: rule.action, behavior: behavior)
            if let shifted = rule.shiftedOutput, !shifted.isEmpty {
                parts.append(KeyAnswer.Part(trigger: .withShift, action: .keystroke(key: shifted)))
            }
            return KeyAnswer(parts: parts, behavior: behavior, source: .rule(rule.id), reach: .rule(rule.id),
                             dependsOnKeyboard: dependsOnKeyboard)
        }
        let on = ConfigurationService.globalCollections(enabledCollections)
        // Base puts the keys that open a layer before every other assignment.
        for collection in on {
            guard let activator = collection.momentaryActivator, activator.input.lowercased() != "hyper",
                  activator.sourceLayer.kanataName == layer.kanataName,
                  KanataKeyConverter.isSameKey(activator.input, input) else { continue }
            let opens = KeyAnswer.Part(trigger: layer == .base ? .hold : .tap, action: .activateLayer(name: activator.targetLayer.kanataName))
            let types = KeyAnswer.Part(trigger: .tap, action: .keystroke(key: KanataKeyConverter.convertToKanataKey(activator.input)))
            return KeyAnswer(parts: layer == .base ? [types, opens] : [opens], behavior: nil,
                             source: .collection(collection.id), reach: .collection(collection.id))
        }
        for collection in on where collection.targetLayer.kanataName == layer.kanataName {
            guard let mapping = KanataConfiguration.effectiveMappings(for: collection).first(where: {
                KanataKeyConverter.chordKeys(in: $0.input) == nil && KanataKeyConverter.isSameKey($0.input, input)
            }) else { continue }
            let reach = collection.configuration.leavingOut(input).map { KeyAnswer.Reach.key(in: collection.id, leaving: $0) }
            var parts = KeyAnswer.parts(tap: mapping.action, behavior: mapping.behavior)
            for (trigger, output) in [(KeyAnswer.Trigger.withShift, mapping.shiftedOutput), (.withControl, mapping.ctrlOutput)] {
                if let output, !output.isEmpty { parts.append(KeyAnswer.Part(trigger: trigger, action: .keystroke(key: output))) }
            }
            return KeyAnswer(parts: parts, behavior: mapping.behavior,
                             source: .collection(collection.id), reach: reach ?? .collection(collection.id))
        }
        return nil
    }
}

package extension RuleCollectionConfiguration {
    /// The same settings with one key left out. Nil when this kind of pack
    /// cannot leave a key out, or when nothing would be left.
    func leavingOut(_ key: String) -> RuleCollectionConfiguration? {
        func remaining(_ keys: Set<String>) -> Set<String>? {
            let left = keys.filter { !KanataKeyConverter.isSameKey($0, key) }
            return left.isEmpty || left.count == keys.count ? nil : left
        }
        switch self {
        case var .homeRowMods(config):
            guard let left = remaining(config.enabledKeys) else { return nil }
            config.enabledKeys = left
            config.keySelection = .custom
            return .homeRowMods(config)
        case var .homeRowLayerToggles(config):
            guard let left = remaining(config.enabledKeys) else { return nil }
            config.enabledKeys = left
            config.keySelection = .custom
            return .homeRowLayerToggles(config)
        case var .autoShiftSymbols(config):
            guard let left = remaining(config.enabledKeys) else { return nil }
            config.enabledKeys = left
            return .autoShiftSymbols(config)
        case var .launcherGrid(config):
            let matches = config.mappings.indices.filter {
                config.mappings[$0].isEnabled && KanataKeyConverter.isSameKey(config.mappings[$0].key, key)
            }
            guard !matches.isEmpty, config.mappings.filter(\.isEnabled).count > matches.count else { return nil }
            for index in matches {
                config.mappings[index].isEnabled = false
            }
            return .launcherGrid(config)
        default:
            return nil
        }
    }
}
