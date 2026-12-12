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

    // Cached regex patterns for shell command parsing (compiled once)
    // Handles flags before -a (e.g. open -n -a "Safari"), optional .app suffix, and extra args after app name
    // swiftlint:disable:next force_try
    private static let openAppRegex = try! NSRegularExpression(pattern: #"^open\s+(?:-\w+\s+)*-a\s+[\"']?([^\"']+?)[\"']?(?:\s+--args\b.*)?$"#)
    // swiftlint:disable:next force_try
    private static let openURLRegex = try! NSRegularExpression(pattern: #"^open\s+[\"']?(https?://[^\s\"']+)[\"']?\s*$"#)
    // swiftlint:disable:next force_try
    private static let openPathRegex = try! NSRegularExpression(pattern: #"^open\s+[\"']?([~/][^\s\"']+)[\"']?\s*$"#)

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
        } catch {
            throw KarabinerImportError.invalidJSON(error.localizedDescription)
        }
    }

    // MARK: - Profile Conversion

    private func convertProfile(_ profile: KarabinerProfile) -> KarabinerConversionResult {
        var collections: [RuleCollection] = []
        var appKeymaps: [AppKeymap] = []
        var launcherMappings: [LauncherMapping] = []
        var skipped: [KarabinerSkippedRule] = []
        var warnings: [String] = []

        // 1. Convert simple modifications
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
            for rule in rules {
                if rule.enabled == false { continue }

                let ruleResult = convertRule(rule)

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
                launcherMappings.append(contentsOf: ruleResult.launcherMappings)
                skipped.append(contentsOf: ruleResult.skipped)
                warnings.append(contentsOf: ruleResult.warnings)
            }
        }

        // Deduplicate app keymaps by bundle identifier
        appKeymaps = deduplicateAppKeymaps(appKeymaps)

        return KarabinerConversionResult(
            collections: collections,
            appKeymaps: appKeymaps,
            launcherMappings: launcherMappings,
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
        var launcherMappings: [LauncherMapping] = []
        var skipped: [KarabinerSkippedRule] = []
        var warnings: [String] = []
    }

    private func convertRule(_ rule: KarabinerRule) -> RuleConversionResult {
        let description = rule.description ?? String(localized: "Untitled Rule")
        var result = RuleConversionResult(
            name: description,
            summary: String(localized: "Imported from Karabiner: \(description)"),
            icon: "keyboard"
        )

        guard let manipulators = rule.manipulators else { return result }

        // Detect variable-based layers (set_variable / variable_if patterns)
        let layerVariables = detectLayerVariables(in: manipulators)

        for manipulator in manipulators {
            convertManipulator(manipulator, rule: description, layerVariables: layerVariables, result: &result)
        }

        // Choose icon based on content
        if !result.appKeymaps.isEmpty {
            result.icon = "app.badge"
        } else if !result.launcherMappings.isEmpty {
            result.icon = "arrow.up.forward.app"
        } else if result.mappings.contains(where: { $0.behavior != nil }) {
            result.icon = "rectangle.on.rectangle"
        }

        return result
    }

    // MARK: - Manipulator Classification & Conversion

    private func convertManipulator(
        _ manipulator: KarabinerManipulator,
        rule: String,
        layerVariables: Set<String>,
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

        // Variable activators describe layers and produce no imported mapping.
        if isVariableActivator(manipulator, layerVariables: layerVariables) {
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
        switch appScope(for: manipulator.conditions ?? []) {
        case let .supported(bundleIdentifiers):
            appBundleIdentifiers = bundleIdentifiers
        case let .unsupported(reason):
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: reason))
            return
        }

        // Classify and convert
        let classification = classifyManipulator(manipulator)

        // Validate before routing to collections, app keymaps or launcher shortcuts.
        // Chords and tap-hold rules consume bare triggers, even for known prefixes.
        let required = manipulator.from?.modifiers?.mandatory ?? []
        let lost: [String] = switch classification {
        case .dualRole, .chord:
            required
        case .simpleRemap, .macro, .shellCommand:
            required.filter { !KarabinerKeyTranslator.supportsModifierPrefix($0) }
        case .unsupported:
            []
        }
        if !lost.isEmpty {
            let names = lost.joined(separator: ", ")
            result.skipped.append(KarabinerSkippedRule(
                description: rule,
                reason: String(localized: "Cannot preserve these required modifiers for this trigger: \(names)")
            ))
            return
        }

        // Kanata passes held modifiers through physical key mappings. Keep the
        // existing approximation for absent or empty lists. A nonempty list
        // needs unrestricted pass-through, without a required prefix.
        let optional = manipulator.from?.modifiers?.optional ?? []
        let losesOptional: Bool = switch classification {
        case .simpleRemap, .dualRole, .macro, .chord: !required.isEmpty || optional != ["any"]
        case .shellCommand: true
        case .unsupported: false // Preserve the original skip reason.
        }
        if !optional.isEmpty, losesOptional {
            let names = optional.joined(separator: ", ")
            result.skipped.append(KarabinerSkippedRule(
                description: rule,
                reason: String(localized: "Cannot preserve these optional modifiers for this trigger: \(names)")
            ))
            return
        }

        switch classification {
        case .shellCommand:
            guard appBundleIdentifiers.isEmpty else {
                result.skipped.append(KarabinerSkippedRule(
                    description: rule,
                    reason: String(localized: "Launcher shortcuts cannot preserve an app condition")
                ))
                return
            }
            convertShellCommand(manipulator, rule: rule, result: &result)

        case .dualRole:
            convertDualRole(manipulator, rule: rule, appBundleIdentifiers: appBundleIdentifiers, result: &result)

        case .chord:
            convertChord(manipulator, rule: rule, appBundleIdentifiers: appBundleIdentifiers, result: &result)

        case .macro:
            convertMacro(manipulator, rule: rule, appBundleIdentifiers: appBundleIdentifiers, result: &result)

        case .simpleRemap:
            convertSimpleRemap(manipulator, rule: rule, appBundleIdentifiers: appBundleIdentifiers, result: &result)

        case let .unsupported(reason):
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: reason))
        }
    }

    // MARK: - Classification

    private enum ManipulatorClassification {
        case simpleRemap
        case dualRole
        case chord
        case macro
        case shellCommand
        case unsupported(String)
    }

    private func classifyManipulator(_ manipulator: KarabinerManipulator) -> ManipulatorClassification {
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
            return shell ? .shellCommand : .chord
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
        let mandatoryMods = from.modifiers?.mandatory ?? []

        let kanataInput: String? = if from.keyCode != nil {
            KarabinerKeyTranslator.toKanataExpression(keyCode: fromKey, modifiers: mandatoryMods)
        } else {
            KarabinerKeyTranslator.consumerKeyToKanataExpression(keyCode: fromKey, modifiers: mandatoryMods)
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

        let mandatoryMods = from.modifiers?.mandatory ?? []
        let kanataInput: String? = if from.keyCode != nil {
            KarabinerKeyTranslator.toKanataExpression(keyCode: fromKey, modifiers: mandatoryMods)
        } else {
            KarabinerKeyTranslator.consumerKeyToKanataExpression(keyCode: fromKey, modifiers: mandatoryMods)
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

    // MARK: - Shell Command Conversion

    private func convertShellCommand(
        _ manipulator: KarabinerManipulator,
        rule: String,
        result: inout RuleConversionResult
    ) {
        guard let from = manipulator.from,
              let shellCmd = manipulator.to?.first(where: { $0.shellCommand != nil })?.shellCommand
        else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Incomplete shell command")))
            return
        }

        let fromKey = from.keyCode ?? from.consumerKeyCode
        guard let fromKey else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Missing trigger key for shell command")))
            return
        }

        let mandatoryMods = from.modifiers?.mandatory ?? []
        let kanataInput: String? = if from.keyCode != nil {
            KarabinerKeyTranslator.toKanataExpression(keyCode: fromKey, modifiers: mandatoryMods)
        } else {
            KarabinerKeyTranslator.consumerKeyToKanataExpression(keyCode: fromKey, modifiers: mandatoryMods)
        }

        guard let input = kanataInput else {
            result.skipped.append(KarabinerSkippedRule(description: rule, reason: String(localized: "Unknown trigger key: \(fromKey)")))
            return
        }

        // Parse shell command to detect app launches and URL opens
        let action = parseShellCommand(shellCmd)

        let launcherMapping = LauncherMapping(
            key: input,
            action: action
        )
        result.launcherMappings.append(launcherMapping)
    }

    /// Parse a shell command string to detect `open -a "App"`, `open "URL"`, or raw scripts.
    private func parseShellCommand(_ cmd: String) -> KeyAction {
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)

        // Detect: open [-n] -a "AppName" [--args ...] or open -a AppName.app
        if let captured = captureGroup(in: trimmed, regex: Self.openAppRegex) {
            let appName = captured.hasSuffix(".app") ? String(captured.dropLast(4)) : captured
            return .launchApp(name: appName, bundleId: nil)
        }

        // Detect: open "https://..." or open https://...
        if let captured = captureGroup(in: trimmed, regex: Self.openURLRegex) {
            return .openURL(captured)
        }

        // Detect: open /path/to/folder or open ~/folder
        if let captured = captureGroup(in: trimmed, regex: Self.openPathRegex) {
            return .openFolder(path: captured, name: nil)
        }

        // Generic script
        return .runScript(path: trimmed, name: nil)
    }

    /// Extract the first capture group from a pre-compiled regex match.
    private func captureGroup(in string: String, regex: NSRegularExpression) -> String? {
        guard let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: string)
        else { return nil }
        return String(string[captureRange]).trimmingCharacters(in: .whitespaces)
    }

    // MARK: - App Condition Helpers

    private enum AppScope {
        case supported([String])
        case unsupported(String)
    }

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
            // Karabiner searches a regex. Both anchors and escaped dots are
            // required for it to match the same bundle ID as the app override.
            guard pattern.wholeMatch(of: #/\^[a-zA-Z0-9-]+(?:\\\.[a-zA-Z0-9-]+)*\$/#) != nil else {
                return .unsupported(String(localized: "App condition pattern '\(pattern)' cannot be represented as an exact bundle identifier"))
            }
            let bundleIdentifier = pattern.dropFirst().dropLast().replacingOccurrences(of: #"\."#, with: ".")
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
    private func detectLayerVariables(in manipulators: [KarabinerManipulator]) -> Set<String> {
        var layerVars = Set<String>()

        for manipulator in manipulators {
            if let toActions = manipulator.to {
                for to in toActions {
                    if let setVar = to.setVariable, setVar.value.isOn {
                        // Check if there's a corresponding off in to_after_key_up
                        if let afterKeyUp = manipulator.toAfterKeyUp {
                            for after in afterKeyUp {
                                if let afterVar = after.setVariable,
                                   afterVar.name == setVar.name,
                                   !afterVar.value.isOn
                                {
                                    layerVars.insert(setVar.name)
                                }
                            }
                        }
                    }
                }
            }
        }

        return layerVars
    }

    /// Check if a manipulator is purely a variable activator (layer toggle) with no key output.
    private func isVariableActivator(_ manipulator: KarabinerManipulator, layerVariables: Set<String>) -> Bool {
        guard let toActions = manipulator.to else { return false }

        let allAreVariables = toActions.allSatisfy { to in
            to.setVariable != nil && to.keyCode == nil && to.consumerKeyCode == nil && to.shellCommand == nil
        }

        if allAreVariables {
            return toActions.contains { to in
                if let name = to.setVariable?.name {
                    return layerVariables.contains(name)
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
