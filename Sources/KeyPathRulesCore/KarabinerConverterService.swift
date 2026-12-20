import Foundation
import KeyPathCore

// MARK: - Conversion Result

/// The output of a Karabiner → KeyPath conversion.
package struct KarabinerConversionResult: Sendable {
    package let collections: [RuleCollection]
    package let appKeymaps: [AppKeymap]
    package let launcherMappings: [LauncherMapping]
    package let skippedRules: [KarabinerSkippedRule]
    package let warnings: [String]
    package let profileName: String
}

/// A rule that was skipped during conversion, with reason.
package struct KarabinerSkippedRule: Identifiable, Sendable {
    package let id = UUID()
    package let description: String
    package let reason: String
}

// MARK: - Error Type

package enum KarabinerImportError: LocalizedError {
    case invalidJSON(String)
    case noProfiles
    case fileTooLarge
    case profileIndexOutOfRange(Int)

    package var errorDescription: String? {
        switch self {
        case let .invalidJSON(detail):
            String(localized: "Invalid Karabiner JSON: \(detail)")
        case .noProfiles:
            String(localized: "No profiles found in Karabiner configuration")
        case .fileTooLarge:
            String(localized: "Configuration file is too large (max 10 MB)")
        case let .profileIndexOutOfRange(index):
            String(localized: "Profile index \(index) is out of range")
        }
    }
}

// MARK: - Converter Service

/// Converts Karabiner-Elements JSON configurations into KeyPath rule collections.
///
/// Usage:
/// ```swift
/// let service = KarabinerConverterService()
/// let profiles = try service.getProfiles(from: data)
/// let result = try service.convert(data: data, profileIndex: 0)
/// ```
package struct KarabinerConverterService: Sendable {
    package init() {}

    /// Maximum file size we'll accept (10 MB).
    private static let maxFileSize = 10 * 1024 * 1024

    // MARK: - Public API

    /// List available profiles in a Karabiner config file.
    package func getProfiles(from data: Data) throws -> [(name: String, index: Int, isSelected: Bool)] {
        let config = try decodeConfig(data)
        return config.profiles.enumerated().map { index, profile in
            (name: profile.name, index: index, isSelected: profile.selected ?? false)
        }
    }

    /// Convert a Karabiner JSON config into KeyPath rule collections.
    /// - Parameters:
    ///   - data: Raw JSON data from karabiner.json
    ///   - profileIndex: Which profile to convert (nil = first selected, or first profile)
    package func convert(data: Data, profileIndex: Int?) throws -> KarabinerConversionResult {
        let config = try decodeConfig(data)
        guard !config.profiles.isEmpty else {
            throw KarabinerImportError.noProfiles
        }

        let profileIdx: Int
        if let idx = profileIndex {
            guard idx >= 0, idx < config.profiles.count else {
                throw KarabinerImportError.profileIndexOutOfRange(idx)
            }
            profileIdx = idx
        } else {
            profileIdx = config.profiles.firstIndex(where: { $0.selected == true }) ?? 0
        }

        let profile = config.profiles[profileIdx]
        return convertProfile(profile)
    }

    // MARK: - Decoding

    private func decodeConfig(_ data: Data) throws -> KarabinerConfig {
        guard data.count <= Self.maxFileSize else {
            throw KarabinerImportError.fileTooLarge
        }
        do {
            return try JSONDecoder().decode(KarabinerConfig.self, from: data)
        } catch let error as DecodingError {
            // Valid JSON that is not a Karabiner config: say which field stopped us.
            if case .dataCorrupted = error {
                throw KarabinerImportError.invalidJSON(error.localizedDescription)
            }
            throw KarabinerImportError.invalidJSON(
                String(localized: "Could not read the field \(karabinerUnreadableField(error))")
            )
        } catch {
            throw KarabinerImportError.invalidJSON(error.localizedDescription)
        }
    }

    // MARK: - Profile Conversion

    private func convertProfile(_ profile: KarabinerProfile) -> KarabinerConversionResult {
        var collections: [RuleCollection] = []
        var appKeymaps: [AppKeymap] = []
        var skipped: [KarabinerSkippedRule] = []
        var warnings: [String] = []

        // 1. Convert simple modifications
        for field in profile.unreadableSimpleModifications {
            skipped.append(KarabinerSkippedRule(
                description: String(localized: "Simple modification"),
                reason: String(localized: "Could not read the field \(field)")
            ))
        }
        if let simpleMods = profile.simpleModifications, !simpleMods.isEmpty {
            let mappings = convertSimpleModifications(simpleMods, skipped: &skipped)
            if !mappings.isEmpty {
                let collection = RuleCollection(
                    name: String(localized: "Karabiner Simple Remaps"),
                    summary: String(localized: "Imported from Karabiner simple modifications"),
                    category: .custom,
                    mappings: mappings,
                    icon: "arrow.right.arrow.left",
                    tags: ["karabiner", "imported"]
                )
                collections.append(collection)
            }
        }

        // 2. Convert complex modifications
        if let complexMods = profile.complexModifications, let rules = complexMods.rules {
            let enabled = rules.filter { $0.enabled != false }
            // A layer's key and its rules are often in different Karabiner rules.
            let layerVariables = detectLayerVariables(in: enabled.flatMap { $0.manipulators ?? [] })
            var ruleResults = enabled.map { convertRule($0, layerVariables: layerVariables) }
            let layers = layerCollections(from: &ruleResults, layers: layerVariables)
            removeOverlappingCommandTriggers(
                from: &ruleResults, simpleRemaps: collections.flatMap(\.mappings) + layers.flatMap(\.mappings)
            )
            collections.append(contentsOf: layers)
            for ruleResult in ruleResults {
                if !ruleResult.mappings.isEmpty {
                    let collection = RuleCollection(
                        name: ruleResult.name,
                        summary: ruleResult.summary,
                        category: .custom,
                        mappings: ruleResult.mappings,
                        icon: ruleResult.icon,
                        tags: ["karabiner", "imported"]
                    )
                    collections.append(collection)
                }

                appKeymaps.append(contentsOf: ruleResult.appKeymaps)
                skipped.append(contentsOf: ruleResult.skipped)
                warnings.append(contentsOf: ruleResult.warnings)
            }
        }

        // Deduplicate app keymaps by bundle identifier
        appKeymaps = deduplicateAppKeymaps(appKeymaps)

        return KarabinerConversionResult(
            collections: collections,
            appKeymaps: appKeymaps,
            launcherMappings: [],
            skippedRules: skipped,
            warnings: warnings,
            profileName: profile.name
        )
    }

    // MARK: - Simple Modifications

    private func convertSimpleModifications(
        _ mods: [KarabinerSimpleModification],
        skipped: inout [KarabinerSkippedRule]
    ) -> [KeyMapping] {
        var mappings: [KeyMapping] = []

        for mod in mods {
            let fromKey = mod.from.keyCode ?? mod.from.consumerKeyCode
            let toKey = mod.to.first?.keyCode ?? mod.to.first?.consumerKeyCode

            guard mod.to.count == 1 else {
                skipped.append(KarabinerSkippedRule(
                    description: "Simple: \(fromKey ?? "unknown")",
                    reason: String(localized: "Simple remaps require exactly one output")
                ))
                continue
            }
            if mod.from.modifiers?.isEmpty == false || mod.to.first?.modifiers?.isEmpty == false {
                skipped.append(KarabinerSkippedRule(
                    description: "Simple: \(fromKey ?? "unknown") → \(toKey ?? "unknown")",
                    reason: String(localized: "Simple remaps cannot preserve input or output modifiers")
                ))
                continue
            }
            guard let fromKey, let toKey else {
                let desc = "Simple: \(mod.from.keyCode ?? mod.from.consumerKeyCode ?? "unknown") → \(mod.to.first?.keyCode ?? "unknown")"
                skipped.append(KarabinerSkippedRule(description: desc, reason: String(localized: "Unsupported key type (pointing button or unknown)")))
                continue
            }

            let kanataFrom: String?
            let kanataTo: String?

            if mod.from.keyCode != nil {
                kanataFrom = KarabinerKeyTranslator.toKanata(fromKey)
            } else {
                kanataFrom = KarabinerKeyTranslator.consumerKeyToKanata(fromKey)
            }

            if mod.to.first?.keyCode != nil {
                kanataTo = KarabinerKeyTranslator.toKanata(toKey)
            } else {
                kanataTo = KarabinerKeyTranslator.consumerKeyToKanata(toKey)
            }

            guard let input = kanataFrom, let output = kanataTo else {
                skipped.append(KarabinerSkippedRule(
                    description: "Simple: \(fromKey) → \(toKey)",
                    reason: String(localized: "Unknown key code")
                ))
                continue
            }

            let keyAction: KeyAction = if output.hasPrefix("(") || output.contains(" ") {
                .rawKanata(output)
            } else {
                .keystroke(key: output)
            }
            mappings.append(KeyMapping(
                input: input,
                action: keyAction,
                description: "\(fromKey) → \(toKey)"
            ))
        }

        return mappings
    }

    // MARK: - Rule Conversion

    private struct RuleConversionResult {
        var name: String
        var summary: String
        var icon: String
        var mappings: [KeyMapping] = []
        var appKeymaps: [AppKeymap] = []
        var skipped: [KarabinerSkippedRule] = []
        var warnings: [String] = []
        /// Inputs of left Command triggers, with the rule each came from.
        var commandTriggers: [String: String] = [:]
        /// Mappings that apply while a held layer is on, by Karabiner variable.
        var layerMappings: [String: [KeyMapping]] = [:]
        /// Variables whose hold key this rule imported, with that key.
        var layerKeys: [String: [String]] = [:]
        /// Notes about a layer's hold key, added only if the key is kept.
        var layerKeyNotes: [String: [String]] = [:]
    }

    /// The collections to import when only some are ticked. A key that turns on
    /// an imported layer is dropped when that layer's collection is left out,
    /// because it would point at a layer that does not exist.
    public static func collectionsToImport(from collections: [RuleCollection], selected: Set<UUID>) -> [RuleCollection] {
        let omittedLayers = Set(collections.compactMap { collection -> String? in
            guard !selected.contains(collection.id), case let .custom(name) = collection.targetLayer else { return nil }
            return name
        })
        return collections.compactMap { collection in
            guard selected.contains(collection.id) else { return nil }
            guard !omittedLayers.isEmpty else { return collection }
            var kept = collection
            kept.mappings.removeAll { mapping in
                let layer: String? = if case let .dualRole(key) = mapping.behavior { key.holdAction.heldLayerName } else { mapping.action.heldLayerName }
                return layer.map(omittedLayers.contains) ?? false
            }
            return kept.mappings.isEmpty ? nil : kept
        }
    }

    /// A Karabiner variable that one or more keys hold at a single value.
    struct HeldLayer {
        /// KeyPath layer name, unique within the profile.
        let name: String
        /// The value the variable has while the layer is on.
        let on: KarabinerVariableValue
    }

    /// One collection per held layer. A layer whose hold key was not imported
    /// could never be turned on, so its rules are reported as skipped. A hold key
    /// whose layer has no imported rules would point at nothing, so it is skipped too.
    private func layerCollections(
        from results: inout [RuleConversionResult], layers: [String: HeldLayer]
    ) -> [RuleCollection] {
        let reachable = Set(results.flatMap(\.layerKeys.keys))
        var order: [String] = []
        var mappings: [String: [KeyMapping]] = [:]
        for index in results.indices {
            for (variable, layerMappings) in results[index].layerMappings.sorted(by: { $0.key < $1.key }) {
                guard reachable.contains(variable) else {
                    let reason = String(localized: "The key that turns on the layer '\(variable)' could not be imported")
                    results[index].skipped.append(contentsOf: layerMappings.map { _ in
                        KarabinerSkippedRule(description: results[index].name, reason: reason)
                    })
                    continue
                }
                if mappings[variable] == nil { order.append(variable) }
                mappings[variable, default: []].append(contentsOf: layerMappings)
            }
            results[index].layerMappings = [:]
        }
        for index in results.indices {
            for (variable, inputs) in results[index].layerKeys.sorted(by: { $0.key < $1.key }) {
                guard mappings[variable]?.isEmpty != false else {
                    for note in results[index].layerKeyNotes[variable] ?? [] where !results[index].warnings.contains(note) {
                        results[index].warnings.append(note)
                    }
                    continue
                }
                let layerName = layers[variable]?.name
                results[index].mappings.removeAll { mapping in
                    guard inputs.contains(mapping.input) else { return false }
                    if case let .dualRole(key) = mapping.behavior { return key.holdAction.heldLayerName == layerName }
                    return mapping.action.heldLayerName == layerName
                }
                let reason = String(localized: "No rule for the layer '\(variable)' could be imported, so its key was left alone")
                results[index].skipped.append(contentsOf: inputs.map { _ in
                    KarabinerSkippedRule(description: results[index].name, reason: reason)
                })
            }
        }
        return order.compactMap { variable in
            guard let layer = layers[variable], let layerMappings = mappings[variable], !layerMappings.isEmpty else { return nil }
            return RuleCollection(
                name: String(localized: "Karabiner layer: \(variable)"),
                summary: String(localized: "Imported from Karabiner. Applies while the key for '\(variable)' is held."),
                category: .custom,
                mappings: layerMappings,
                icon: "square.3.layers.3d",
                tags: ["karabiner", "imported"],
                targetLayer: .custom(layer.name)
            )
        }
    }

    private func convertRule(_ rule: KarabinerRule, layerVariables: [String: HeldLayer]) -> RuleConversionResult {
        let description = rule.description ?? String(localized: "Untitled Rule")
        var result = RuleConversionResult(
            name: description,
            summary: String(localized: "Imported from Karabiner: \(description)"),
            icon: "keyboard"
        )

        for field in rule.$manipulators {
            result.skipped.append(KarabinerSkippedRule(
                description: description, reason: String(localized: "Could not read the field \(field)")
            ))
        }
        guard let manipulators = rule.manipulators else { return result }

        for manipulator in manipulators {
            convertManipulator(manipulator, rule: description, layerVariables: layerVariables, result: &result)
        }

        // Choose icon based on content
        if !result.appKeymaps.isEmpty {
            result.icon = "app.badge"
        } else if result.mappings.contains(where: { $0.behavior != nil }) {
            result.icon = "rectangle.on.rectangle"
        }

        return result
    }

    // MARK: - Manipulator Classification & Conversion

    private func convertManipulator(
        _ manipulator: KarabinerManipulator,
        rule: String,
        layerVariables: [String: HeldLayer],
        insideLayer: Bool = false,
        result: inout RuleConversionResult
    ) {
        guard manipulator.type == "basic" || manipulator.type == nil else {
            result.skipped.append(KarabinerSkippedRule(
                description: rule,
                reason: String(localized: "Unsupported manipulator type: \(manipulator.type ?? "unknown")")
            ))
            return
        }

        // Check for unsupported features
        if manipulator.from?.pointingButton != nil {
            result.skipped.append(KarabinerSkippedRule(
                description: rule,
                reason: String(localized: "Mouse button remapping not supported")
            ))
            return
        }

        if manipulator.to?.contains(where: { $0.mouseKey != nil }) == true {
            result.skipped.append(KarabinerSkippedRule(
                description: rule,
                reason: String(localized: "Mouse key emulation not supported")
            ))
            return
        }

        if manipulator.to?.contains(where: { $0.selectInputSource != nil }) == true {
            result.skipped.append(KarabinerSkippedRule(
                description: rule,
                reason: String(localized: "Input source switching not supported")
            ))
            return
        }

        if isVariableActivator(manipulator, layerVariables: layerVariables) {
            convertLayerKey(manipulator, rule: rule, layers: layerVariables, result: &result)
            return
        }

        // A rule that applies while one held layer is on goes into that layer.
        let variableConditions = (manipulator.conditions ?? []).filter { $0.type == "variable_if" || $0.type == "variable_unless" }
        if !insideLayer, let condition = variableConditions.first, variableConditions.count == 1,
           condition.type == "variable_if",
           let variable = condition.name, let layer = layerVariables[variable]
        {
            // A rule for another value of the variable belongs to no held layer.
            guard condition.value == layer.on else {
                result.skipped.append(KarabinerSkippedRule(
                    description: rule,
                    reason: String(localized: "No key holds '\(variable)' at the value this rule needs")
                ))
                return
            }
            guard manipulator.conditions?.count == 1 else {
                result.skipped.append(KarabinerSkippedRule(
                    description: rule,
                    reason: String(localized: "Cannot combine the layer '\(variable)' with another condition")
                ))
                return
            }
            guard manipulator.from?.modifiers?.mandatory?.isEmpty != false else {
                result.skipped.append(KarabinerSkippedRule(
                    description: rule,
                    reason: String(localized: "Cannot preserve required modifiers inside the layer '\(variable)'")
                ))
                return
            }
            // KeyPath chords apply on every layer, so one cannot be limited to this layer.
            guard manipulator.from?.simultaneous == nil else {
                result.skipped.append(KarabinerSkippedRule(
                    description: rule,
                    reason: String(localized: "Keys pressed together cannot be limited to the layer '\(variable)'")
                ))
                return
            }
            var inLayer = RuleConversionResult(name: result.name, summary: "", icon: "")
            convertManipulator(manipulator, rule: rule, layerVariables: [:], insideLayer: true, result: &inLayer)
            if !inLayer.mappings.isEmpty {
                result.layerMappings[variable, default: []].append(contentsOf: inLayer.mappings)
            }
            result.skipped.append(contentsOf: inLayer.skipped)
            // Neither can be produced inside a layer today. Never drop one silently.
            for _ in 0 ..< inLayer.appKeymaps.count + inLayer.commandTriggers.count {
                result.skipped.append(KarabinerSkippedRule(
                    description: rule, reason: String(localized: "This rule cannot be placed inside the layer '\(variable)'")
                ))
            }
            for warning in inLayer.warnings where !result.warnings.contains(warning) {
                result.warnings.append(warning)
            }
            return
        }

        let outputs = [
            manipulator.to, manipulator.toIfAlone, manipulator.toIfHeldDown,
            manipulator.toAfterKeyUp, manipulator.toDelayedAction?.toIfInvoked,
            manipulator.toDelayedAction?.toIfCanceled, manipulator.from?.simultaneousOptions?.toAfterKeyUp
        ].compactMap { $0 }.joined()
        if let condition = outputs.lazy.compactMap({ $0.conditions?.first }).first {
            result.skipped.append(KarabinerSkippedRule(
                description: rule,
                reason: String(localized: "Unsupported condition on an output action: \(condition.type)")
            ))
            return
        }

        let appBundleIdentifiers: [String]
        // Inside a layer the only condition is the layer itself.
        switch appScope(for: insideLayer ? [] : manipulator.conditions ?? []) {
        case let .supported(bundleIdentifiers):
            appBundleIdentifiers = bundleIdentifiers
        case let .unsupported(reason):
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: reason))
            return
        }

        let importedBefore = result.mappings.count + result.appKeymaps.count
        defer {
            // Imported, but looser than Karabiner: say so once per rule.
            if result.mappings.count + result.appKeymaps.count > importedBefore {
                noteIfNoModifiersAllowed(manipulator, rule: rule, result: &result)
                // A plainly written bundle ID can match more apps in Karabiner.
                for pattern in insideLayer ? [] : manipulator.conditions?.first?.bundleIdentifiers ?? []
                    where pattern.wholeMatch(of: Self.exactBundleIdentifierPattern) == nil
                {
                    let app = pattern.trimmingCharacters(in: ["^", "$"]).replacingOccurrences(of: #"\."#, with: ".")
                    let note = String(localized: "'\(rule)' applies in \(app) only. In Karabiner, '\(pattern)' also matches any app whose bundle ID contains it.")
                    if !result.warnings.contains(note) { result.warnings.append(note) }
                }
            }
        }

        switch classifyManipulator(manipulator) {
        case .dualRole:
            convertDualRole(manipulator, rule: rule, appBundleIdentifiers: appBundleIdentifiers, result: &result)

        case .chord:
            convertChord(manipulator, rule: rule, appBundleIdentifiers: appBundleIdentifiers, result: &result)

        case .macro:
            convertMacro(manipulator, rule: rule, appBundleIdentifiers: appBundleIdentifiers, result: &result)

        case .simpleRemap:
            convertSimpleRemap(manipulator, rule: rule, appBundleIdentifiers: appBundleIdentifiers, result: &result)

        case let .leftCommandTrigger(input, output):
            guard appBundleIdentifiers.isEmpty else {
                result.skipped.append(KarabinerSkippedRule(
                    description: rule,
                    reason: String(localized: "Cannot preserve the required modifier left_command in an app-specific rule")
                ))
                return
            }
            result.commandTriggers[input] = rule
            result.mappings.append(KeyMapping(
                input: input,
                action: .rawKanata(Self.leftCommandTriggerAction(input: input, output: output)),
                description: "left_command+\(input) → \(output)"
            ))

        case let .unsupported(reason):
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: reason))
        }
    }

    /// Imported, but looser than Karabiner: say so once per rule.
    private func noteIfNoModifiersAllowed(_ manipulator: KarabinerManipulator, rule: String, result: inout RuleConversionResult) {
        guard let note = noModifiersNote(manipulator, rule: rule) else { return }
        if !result.warnings.contains(note) { result.warnings.append(note) }
    }

    private func noModifiersNote(_ manipulator: KarabinerManipulator, rule: String) -> String? {
        guard Self.allowedModifiers(manipulator) == .none else { return nil }
        return String(localized: "'\(rule)' applies only with no modifiers held in Karabiner. KeyPath also applies it while modifiers are held.")
    }

    /// The key that turns a layer on while held. Karabiner switches the layer on
    /// at key down, so the hold starts as soon as another key is pressed.
    private func convertLayerKey(
        _ manipulator: KarabinerManipulator, rule: String, layers: [String: HeldLayer], result: inout RuleConversionResult
    ) {
        func skip(_ reason: String) {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: reason))
        }
        guard let variable = manipulator.to?.first?.setVariable?.name, manipulator.to?.count == 1,
              let layer = layers[variable]
        else {
            return skip(String(localized: "A layer key that also does something else cannot be imported"))
        }
        guard let from = manipulator.from, from.simultaneous == nil, let key = from.keyCode,
              let input = KarabinerKeyTranslator.toKanata(key)
        else {
            return skip(String(localized: "Only a single key can turn on the layer '\(variable)'"))
        }
        let turnsOff = (manipulator.toAfterKeyUp ?? []).contains { $0.setVariable?.name == variable && $0.setVariable?.value.isOn == false }
        guard turnsOff, manipulator.toAfterKeyUp?.count == 1, manipulator.conditions?.isEmpty != false,
              from.modifiers?.mandatory?.isEmpty != false,
              manipulator.toIfHeldDown?.isEmpty != false, manipulator.toDelayedAction == nil
        else {
            return skip(String(localized: "The key for the layer '\(variable)' has conditions or actions KeyPath cannot preserve"))
        }
        let hold = KeyAction.rawKanata("(layer-while-held \(layer.name))")
        let taps = manipulator.toIfAlone ?? []
        if taps.isEmpty {
            result.mappings.append(KeyMapping(input: input, action: hold, description: "\(key): hold for \(variable)"))
        } else {
            guard taps.count == 1, let tap = keyOutput(taps[0]) else {
                return skip(String(localized: "Cannot translate what the key for the layer '\(variable)' does when tapped"))
            }
            let behavior = MappingBehavior.dualRole(DualRoleBehavior(
                tapAction: KanataBehaviorRenderer.parseActionString(tap),
                holdAction: hold,
                tapTimeout: 200,
                // Karabiner still sends the tap when the key is released alone
                // within this time, 1,000 ms unless the rule says otherwise.
                holdTimeout: manipulator.parameters?.basicToIfAloneTimeoutMilliseconds ?? 1000,
                activateHoldOnOtherKey: true
            ))
            result.mappings.append(KeyMapping(
                input: input, action: hold, description: "\(key): tap \(tap), hold for \(variable)", behavior: behavior
            ))
        }
        result.layerKeys[variable, default: []].append(input)
        // The key may still be dropped if its layer imports no rules, so the
        // note waits until the layers are assembled.
        if let note = noModifiersNote(manipulator, rule: rule) {
            result.layerKeyNotes[variable, default: []].append(note)
        }
    }

    // MARK: - Classification

    private enum ManipulatorClassification {
        case simpleRemap
        case dualRole
        case chord
        case macro
        /// Left Command plus one letter or digit, Shift optional, to one letter or digit.
        case leftCommandTrigger(input: String, output: String)
        case unsupported(String)
    }

    enum AllowedModifiers: Equatable {
        case any
        case none
        case some([String])
    }

    /// Which extra modifiers a trigger without required modifiers tolerates.
    /// Listing Command, Control, Option and Shift one by one means the same as
    /// "any". Caps Lock and fn are not modifiers to KeyPath, so they do not count.
    static func allowedModifiers(_ manipulator: KarabinerManipulator) -> AllowedModifiers {
        let optional = manipulator.from?.modifiers?.optional ?? []
        if optional.contains("any") { return .any }
        var sides: [String: Set<String>] = [:]
        for name in optional where name != "caps_lock" && name != "fn" {
            let parts = name.split(separator: "_", maxSplits: 1).map(String.init)
            let sided = parts.count == 2 && (parts[0] == "left" || parts[0] == "right")
            let family = (sided ? parts[1] : name).replacingOccurrences(of: "gui", with: "command")
                .replacingOccurrences(of: "alt", with: "option")
            sides[family, default: []].formUnion(sided ? [parts[0]] : ["left", "right"])
        }
        if sides.isEmpty { return .none }
        let all = ["command", "control", "option", "shift"].allSatisfy { sides[$0]?.count == 2 }
        return all ? .any : .some(optional)
    }

    /// The one required-modifier trigger KeyPath can reproduce. Live capture on
    /// 2026-12-19 matched Karabiner for exactly this shape: left Command, either
    /// Shift allowed, every other modifier keeping the original shortcut.
    private func leftCommandTrigger(_ manipulator: KarabinerManipulator) -> (input: String, output: String)? {
        func plainKey(_ name: String?) -> String? {
            guard let name, let key = KarabinerKeyTranslator.toKanata(name), key.count == 1,
                  let character = key.unicodeScalars.first,
                  ("a" ... "z").contains(character) || ("0" ... "9").contains(character)
            else { return nil }
            return key
        }
        guard let from = manipulator.from, from.simultaneous == nil, from.consumerKeyCode == nil,
              let mandatory = from.modifiers?.mandatory, mandatory == ["left_command"] || mandatory == ["left_gui"],
              let optional = from.modifiers?.optional,
              Set(optional) == ["shift"] || Set(optional) == ["left_shift", "right_shift"],
              let to = manipulator.to, to.count == 1, let target = to.first,
              target.modifiers?.isEmpty != false, target.lazy != true, target.repeat != false,
              target.halt != true, target.holdDownMilliseconds == nil,
              let input = plainKey(from.keyCode), let output = plainKey(target.keyCode)
        else { return nil }
        return (input, output)
    }

    /// The switch condition and action the session bridge admits, and nothing else.
    static func leftCommandTriggerAction(input: String, output: String) -> String {
        "(switch ((and (input real lmet) (not (input real rmet) (input real lctl) (input real rctl) "
            + "(input real lalt) (input real ralt)))) (unmod-consume (lmet) \(output)) break () \(input) break)"
    }

    /// A trigger falls back to its own plain key, so it cannot share that key with
    /// another imported mapping. It also reads the physical left Command key, while
    /// Karabiner reads modifier state after its other rules have run. So refuse the
    /// trigger when another imported rule uses its key, or remaps or produces
    /// Command, Control or Option. The other rules are kept.
    private func removeOverlappingCommandTriggers(from results: inout [RuleConversionResult], simpleRemaps: [KeyMapping]) {
        func isTrigger(_ mapping: KeyMapping) -> Bool {
            if case let .rawKanata(action) = mapping.action { return action.contains("unmod-consume") }
            return false
        }
        func keys(_ mapping: KeyMapping) -> [String] {
            if case let .chord(chord) = mapping.behavior { return chord.keys }
            return [mapping.input]
        }
        let overrides = results.flatMap(\.appKeymaps).flatMap(\.overrides)
        let mappings = results.flatMap(\.mappings) + simpleRemaps
        let inputs = mappings.flatMap(keys) + overrides.map(\.inputKey)
        let uses = Dictionary(inputs.map { ($0, 1) }, uniquingKeysWith: +)

        // Kanata key names, modifier prefixes such as M- or C-S-, and the Hyper and Meh actions.
        let modifierPattern = #"\b(lmet|rmet|lctl|rctl|lalt|ralt|hyper|meh)\b|\b([CMAS]-)*[CMA]-"#
        let encoder = JSONEncoder()
        let others = mappings.filter { !isTrigger($0) }.compactMap { try? encoder.encode($0) }
            + overrides.compactMap { try? encoder.encode($0) }
        let touchesModifiers = others.contains { data in
            String(decoding: data, as: UTF8.self).range(of: modifierPattern, options: .regularExpression) != nil
        }

        for index in results.indices {
            for (input, rule) in results[index].commandTriggers.sorted(by: { $0.key < $1.key }) {
                let reason: String
                if uses[input, default: 0] > 1 {
                    reason = String(localized: "Cannot preserve the required modifier left_command: another imported rule also uses \(input)")
                } else if touchesModifiers {
                    reason = String(localized: "Cannot preserve the required modifier left_command: another imported rule changes Command, Control or Option")
                } else {
                    continue
                }
                results[index].mappings.removeAll { $0.input == input && isTrigger($0) }
                results[index].skipped.append(KarabinerSkippedRule(description: rule, reason: reason))
            }
        }
    }

    private func classifyManipulator(_ manipulator: KarabinerManipulator) -> ManipulatorClassification {
        let action = classifyActions(manipulator)
        if case .unsupported = action { return action }

        // Kanata defsrc accepts physical keys, not output expressions like M-a.
        // A bare mapping also passes through held modifiers, so it cannot enforce
        // Karabiner's default of rejecting every unlisted modifier.
        let modifiers = manipulator.from?.modifiers
        if case .simpleRemap = action, let trigger = leftCommandTrigger(manipulator) {
            return .leftCommandTrigger(input: trigger.input, output: trigger.output)
        }
        if let required = modifiers?.mandatory, !required.isEmpty {
            let names = required.joined(separator: ", ")
            return .unsupported(String(localized: "Cannot preserve these required modifiers for this trigger: \(names)"))
        }
        // KeyPath matches a key whatever modifiers are held. That equals "any"
        // and is looser than "none", which is imported with a note. Allowing
        // only some modifiers has no close equivalent.
        if case let .some(names) = Self.allowedModifiers(manipulator) {
            return .unsupported(String(localized: "Cannot preserve these optional modifiers for this trigger: \(names.joined(separator: ", "))"))
        }
        return action
    }

    private func classifyActions(_ manipulator: KarabinerManipulator) -> ManipulatorClassification {
        // Only plain key sequences can preserve more than one output.
        let to = manipulator.to ?? []
        let taps = manipulator.toIfAlone ?? []
        let extraActions = [
            manipulator.toIfHeldDown, manipulator.toAfterKeyUp,
            manipulator.toDelayedAction?.toIfInvoked, manipulator.toDelayedAction?.toIfCanceled,
            manipulator.from?.simultaneousOptions?.toAfterKeyUp
        ]
        if extraActions.contains(where: { $0?.isEmpty == false }) {
            return .unsupported(String(localized: "Cannot preserve held, release or delayed actions"))
        }

        let shell = to.contains { $0.shellCommand != nil }
        let chord = manipulator.from?.simultaneous != nil
        for action in to + taps {
            let kinds = [
                action.keyCode != nil, action.consumerKeyCode != nil, action.pointingButton != nil,
                action.setVariable != nil, action.mouseKey != nil, action.shellCommand != nil, action.selectInputSource != nil
            ]
            if kinds.count(where: { $0 }) > 1 || (action.shellCommand != nil && action.modifiers?.isEmpty == false) {
                return .unsupported(String(localized: "Cannot preserve this combination of output actions"))
            }
        }
        if to.count > 1 {
            guard !shell, !chord, taps.isEmpty else {
                return .unsupported(String(localized: "Cannot preserve this combination of output actions"))
            }
            return .macro
        }
        if shell || chord {
            guard taps.isEmpty, !(shell && chord) else {
                return .unsupported(String(localized: "Cannot preserve this combination of output actions"))
            }
            if shell {
                // The launcher grid uses its own activation layer and single-key inputs.
                return .unsupported(String(localized: "Launcher shortcuts cannot preserve the original trigger for a shell command"))
            }
            return .chord
        }
        if taps.count > 1 {
            return .unsupported(String(localized: "Cannot preserve this combination of output actions"))
        }
        if !taps.isEmpty { return .dualRole }

        // Simple remap
        if manipulator.from != nil, !to.isEmpty {
            return .simpleRemap
        }

        return .unsupported(String(localized: "No recognized from/to mapping"))
    }

    /// Never fall back to a bare key or an untranslated Karabiner name.
    private func keyOutput(_ action: KarabinerTo) -> String? {
        let modifiers = action.modifiers ?? []
        guard modifiers.allSatisfy(KarabinerKeyTranslator.supportsModifierPrefix) else { return nil }
        if let key = action.keyCode {
            return KarabinerKeyTranslator.toKanataExpression(keyCode: key, modifiers: modifiers)
        }
        if let key = action.consumerKeyCode {
            return KarabinerKeyTranslator.consumerKeyToKanataExpression(keyCode: key, modifiers: modifiers)
        }
        return nil
    }

    // MARK: - Simple Remap Conversion

    private func convertSimpleRemap(
        _ manipulator: KarabinerManipulator,
        rule: String,
        appBundleIdentifiers: [String],
        result: inout RuleConversionResult
    ) {
        guard let from = manipulator.from,
              let toFirst = manipulator.to?.first
        else { return }

        // Handle variable set (layer toggle)
        if let setVar = toFirst.setVariable {
            // This sets a variable — treat as a remap that doesn't produce a key
            result.warnings.append(String(localized: "Variable '\(setVar.name)' toggle in '\(rule)' — layer variables are informational only"))
            return
        }

        let fromKey = from.keyCode ?? from.consumerKeyCode
        guard let fromKey else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Missing from key")))
            return
        }

        let toKey = toFirst.keyCode ?? toFirst.consumerKeyCode
        guard let toKey else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Missing to key")))
            return
        }

        // Translate keys

        let kanataInput: String? = if from.keyCode != nil {
            KarabinerKeyTranslator.toKanata(fromKey)
        } else {
            KarabinerKeyTranslator.consumerKeyToKanata(fromKey)
        }

        guard let input = kanataInput, let output = keyOutput(toFirst) else {
            result.skipped.append(KarabinerSkippedRule(
                description: rule,
                reason: String(localized: "Cannot translate key or modifiers for \(fromKey) → \(toKey)")
            ))
            return
        }

        let remapAction: KeyAction = if output.hasPrefix("(") || output.contains(" ") {
            .rawKanata(output)
        } else {
            .keystroke(key: output)
        }
        let mapping = KeyMapping(
            input: input,
            action: remapAction,
            description: "\(fromKey) → \(toKey)"
        )

        routeMapping(mapping, appBundleIdentifiers: appBundleIdentifiers, rule: rule, result: &result)
    }

    // MARK: - Dual Role Conversion

    private func convertDualRole(
        _ manipulator: KarabinerManipulator,
        rule: String,
        appBundleIdentifiers: [String],
        result: inout RuleConversionResult
    ) {
        guard let from = manipulator.from,
              let toFirst = manipulator.to?.first,
              let aloneFirst = manipulator.toIfAlone?.first
        else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Incomplete dual-role definition")))
            return
        }

        let fromKey = from.keyCode ?? from.consumerKeyCode
        guard let fromKey else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Missing from key in dual-role")))
            return
        }

        let kanataFrom: String? = if from.keyCode != nil {
            KarabinerKeyTranslator.toKanata(fromKey)
        } else {
            KarabinerKeyTranslator.consumerKeyToKanata(fromKey)
        }

        guard let input = kanataFrom else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Unknown from key: \(fromKey)")))
            return
        }

        let hold: String? = if toFirst.keyCode == nil, toFirst.consumerKeyCode == nil,
                               toFirst.pointingButton == nil, toFirst.setVariable == nil,
                               toFirst.mouseKey == nil, toFirst.selectInputSource == nil,
                               let modifiers = toFirst.modifiers, modifiers.count == 1
        {
            KarabinerKeyTranslator.modifierToKanata(modifiers[0])
        } else {
            keyOutput(toFirst)
        }
        guard let tapAction = keyOutput(aloneFirst), let holdAction = hold else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Could not translate dual-role actions")))
            return
        }

        let tapTimeout = manipulator.parameters?.basicToIfAloneTimeoutMilliseconds ?? 200
        let holdTimeout = manipulator.parameters?.basicToIfHeldDownThresholdMilliseconds ?? 500

        let behavior = MappingBehavior.dualRole(DualRoleBehavior(
            tapAction: KanataBehaviorRenderer.parseActionString(tapAction),
            holdAction: KanataBehaviorRenderer.parseActionString(holdAction),
            tapTimeout: tapTimeout,
            holdTimeout: holdTimeout,
            activateHoldOnOtherKey: true
        ))

        let holdKeyAction: KeyAction = if holdAction.hasPrefix("(") || holdAction.contains(" ") {
            .rawKanata(holdAction)
        } else {
            .keystroke(key: holdAction)
        }
        let mapping = KeyMapping(
            input: input,
            action: holdKeyAction,
            description: "Tap: \(tapAction), Hold: \(holdAction)",
            behavior: behavior
        )

        routeMapping(mapping, appBundleIdentifiers: appBundleIdentifiers, rule: rule, result: &result)
    }

    // MARK: - Chord Conversion

    private func convertChord(
        _ manipulator: KarabinerManipulator,
        rule: String,
        appBundleIdentifiers: [String],
        result: inout RuleConversionResult
    ) {
        guard let from = manipulator.from,
              let simultaneous = from.simultaneous,
              !simultaneous.isEmpty,
              let toFirst = manipulator.to?.first
        else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Incomplete chord definition")))
            return
        }

        // Translate chord keys
        var chordKeys: [String] = []
        for simKey in simultaneous {
            if let keyCode = simKey.keyCode, let kanata = KarabinerKeyTranslator.toKanata(keyCode) {
                chordKeys.append(kanata)
            } else if let consumerKey = simKey.consumerKeyCode, let kanata = KarabinerKeyTranslator.consumerKeyToKanata(consumerKey) {
                chordKeys.append(kanata)
            } else {
                result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Unknown chord key")))
                return
            }
        }

        // Also include the from key itself
        if let fromKey = from.keyCode, let kanata = KarabinerKeyTranslator.toKanata(fromKey) {
            if !chordKeys.contains(kanata) {
                chordKeys.insert(kanata, at: 0)
            }
        }

        guard chordKeys.count >= 2 else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Chord needs at least 2 keys")))
            return
        }

        guard let output = keyOutput(toFirst) else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "No output for chord")))
            return
        }

        let timeout = manipulator.parameters?.basicSimultaneousThresholdMilliseconds ?? 200

        let behavior = MappingBehavior.chord(ChordBehavior(
            keys: chordKeys,
            output: KanataBehaviorRenderer.parseActionString(output),
            timeout: max(50, timeout),
            description: rule
        ))

        let chordAction: KeyAction = if output.hasPrefix("(") || output.contains(" ") {
            .rawKanata(output)
        } else {
            .keystroke(key: output)
        }
        let mapping = KeyMapping(
            input: chordKeys.first ?? "",
            action: chordAction,
            description: "Chord: \(chordKeys.joined(separator: "+")) → \(output)",
            behavior: behavior
        )

        routeMapping(mapping, appBundleIdentifiers: appBundleIdentifiers, rule: rule, result: &result)
    }

    // MARK: - Macro Conversion

    private func convertMacro(
        _ manipulator: KarabinerManipulator,
        rule: String,
        appBundleIdentifiers: [String],
        result: inout RuleConversionResult
    ) {
        guard let from = manipulator.from,
              let toArray = manipulator.to, toArray.count > 1
        else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Incomplete macro definition")))
            return
        }

        let fromKey = from.keyCode ?? from.consumerKeyCode
        guard let fromKey else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Missing from key in macro")))
            return
        }

        let kanataInput: String? = if from.keyCode != nil {
            KarabinerKeyTranslator.toKanata(fromKey)
        } else {
            KarabinerKeyTranslator.consumerKeyToKanata(fromKey)
        }

        guard let input = kanataInput else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Unknown from key: \(fromKey)")))
            return
        }

        var outputs: [String] = []
        for (index, action) in toArray.enumerated() {
            guard let output = keyOutput(action) else {
                result.skipped.append(KarabinerSkippedRule(
                    description: rule,
                    reason: String(localized: "Cannot translate output action \(index + 1) in this sequence")
                ))
                return
            }
            outputs.append(output)
        }

        let behavior = MappingBehavior.macro(MacroBehavior(
            outputs: outputs,
            description: rule,
            source: .keys
        ))

        let macroFirstOutput = outputs.first ?? ""
        let macroAction: KeyAction = if macroFirstOutput.hasPrefix("(") || macroFirstOutput.contains(" ") {
            .rawKanata(macroFirstOutput)
        } else {
            .keystroke(key: macroFirstOutput)
        }
        let mapping = KeyMapping(
            input: input,
            action: macroAction,
            description: "Macro: \(outputs.joined(separator: " "))",
            behavior: behavior
        )

        routeMapping(mapping, appBundleIdentifiers: appBundleIdentifiers, rule: rule, result: &result)
    }

    // MARK: - App Condition Helpers

    private enum AppScope {
        case supported([String])
        case unsupported(String)
    }

    /// Anchored at both ends with escaped dots: matches one bundle ID and nothing else.
    private nonisolated(unsafe) static let exactBundleIdentifierPattern = #/\^[a-zA-Z0-9-]+(?:\\\.[a-zA-Z0-9-]+)*\$/#

    private func appScope(for conditions: [KarabinerCondition]) -> AppScope {
        guard let condition = conditions.first else { return .supported([]) }
        if let unsupported = conditions.first(where: { $0.type != "frontmost_application_if" }) {
            return .unsupported(String(localized: "Unsupported rule condition: \(unsupported.type)"))
        }
        guard conditions.count == 1 else {
            return .unsupported(String(localized: "Combining multiple app conditions is unsupported"))
        }
        guard condition.filePaths?.isEmpty != false else {
            return .unsupported(String(localized: "App conditions based on file paths are unsupported"))
        }
        guard let patterns = condition.bundleIdentifiers, !patterns.isEmpty else {
            return .unsupported(String(localized: "App condition has no bundle identifiers"))
        }

        var seen: Set<String> = []
        var bundleIdentifiers: [String] = []
        for pattern in patterns {
            // Karabiner searches a regex. A fully anchored, escaped pattern names
            // exactly one app. People also write the bundle ID plainly, without
            // anchors or with bare dots; that is read as the one app it names,
            // provided it has at least two parts so a single word cannot match widely.
            let exact = pattern.wholeMatch(of: Self.exactBundleIdentifierPattern) != nil
            let plain = pattern.wholeMatch(of: #/\^?[a-zA-Z0-9-]+(?:\\?\.[a-zA-Z0-9-]+)+\$?/#) != nil
            guard exact || plain else {
                return .unsupported(String(localized: "App condition pattern '\(pattern)' cannot be represented as an exact bundle identifier"))
            }
            let bundleIdentifier = pattern.trimmingCharacters(in: ["^", "$"]).replacingOccurrences(of: #"\."#, with: ".")
            if seen.insert(bundleIdentifier).inserted {
                bundleIdentifiers.append(bundleIdentifier)
            }
        }
        return .supported(bundleIdentifiers)
    }

    private func routeMapping(
        _ mapping: KeyMapping,
        appBundleIdentifiers: [String],
        rule: String,
        result: inout RuleConversionResult
    ) {
        guard !appBundleIdentifiers.isEmpty else {
            result.mappings.append(mapping)
            return
        }
        // App key overrides carry a single input and action, with no mapping behavior.
        guard mapping.behavior == nil else {
            result.skipped.append(KarabinerSkippedRule(
                description: rule,
                reason: String(localized: "This remap behavior cannot be preserved in an app-specific rule")
            ))
            return
        }
        for bundleIdentifier in appBundleIdentifiers {
            let override = AppKeyOverride(
                inputKey: mapping.input,
                action: mapping.action,
                description: mapping.description
            )
            let displayName = bundleIdentifier.split(separator: ".").last.map(String.init) ?? bundleIdentifier
            result.appKeymaps.append(AppKeymap(
                bundleIdentifier: bundleIdentifier,
                displayName: displayName.capitalized,
                overrides: [override]
            ))
        }
    }

    // MARK: - Layer Variable Detection

    /// Detect variables used as on/off layer toggles.
    /// Pattern: set_variable name=X value=1 in `to`, set_variable name=X value=0 in `to_after_key_up`.
    private func detectLayerVariables(in manipulators: [KarabinerManipulator]) -> [String: HeldLayer] {
        var values: [String: [KarabinerVariableValue]] = [:]
        for manipulator in manipulators {
            for to in manipulator.to ?? [] {
                guard let setVar = to.setVariable, setVar.value.isOn,
                      (manipulator.toAfterKeyUp ?? []).contains(where: {
                          $0.setVariable?.name == setVar.name && $0.setVariable?.value.isOn == false
                      })
                else { continue }
                if values[setVar.name]?.contains(setVar.value) != true {
                    values[setVar.name, default: []].append(setVar.value)
                }
            }
        }
        // A variable held at several values by different keys is a mode with
        // more than two states, which one on/off layer cannot represent.
        var layers: [String: HeldLayer] = [:]
        var used: Set<String> = []
        for (variable, held) in values.sorted(by: { $0.key < $1.key }) where held.count == 1 {
            let cleaned = "kb_" + String(variable.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
            var name = cleaned
            var suffix = 2
            while !used.insert(name).inserted {
                name = "\(cleaned)_\(suffix)"
                suffix += 1
            }
            layers[variable] = HeldLayer(name: name, on: held[0])
        }
        return layers
    }

    /// Check if a manipulator is purely a variable activator (layer toggle) with no key output.
    private func isVariableActivator(_ manipulator: KarabinerManipulator, layerVariables: [String: HeldLayer]) -> Bool {
        guard let toActions = manipulator.to else { return false }

        let allAreVariables = toActions.allSatisfy { to in
            to.setVariable != nil && to.keyCode == nil && to.consumerKeyCode == nil && to.shellCommand == nil
        }

        if allAreVariables {
            return toActions.contains { to in
                if let name = to.setVariable?.name {
                    return layerVariables[name] != nil
                }
                return false
            }
        }

        return false
    }

    // MARK: - Deduplication

    private func deduplicateAppKeymaps(_ keymaps: [AppKeymap]) -> [AppKeymap] {
        var byBundleId: [String: Int] = [:] // bundleId → index in result
        var result: [AppKeymap] = []

        for keymap in keymaps {
            let bundleId = keymap.mapping.bundleIdentifier
            if let existingIndex = byBundleId[bundleId] {
                result[existingIndex].overrides.append(contentsOf: keymap.overrides)
            } else {
                byBundleId[bundleId] = result.count
                result.append(keymap)
            }
        }

        return result
    }
}

public extension KeyAction {
    /// The full target, so a person importing shortcuts can see what each one
    /// will open or run. `displayName` shortens URLs to a domain and scripts to
    /// a name, which hides exactly what matters here.
    var importReviewDescription: String {
        switch self {
        case let .launchApp(name, bundleId):
            String(localized: "Opens \(bundleId ?? name)")
        case let .openURL(url):
            String(localized: "Opens \(url)")
        case let .openFolder(path, _):
            String(localized: "Opens the folder \(path)")
        case let .runScript(path, _):
            String(localized: "Runs \(path)")
        default:
            displayName
        }
    }
}
