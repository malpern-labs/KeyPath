import Foundation
import KeyPathCore
import KeyPathRulesCore

enum LayerMappingBuilder {
    /// What the overlay shows for each key: the simulator's result, then what only the
    /// saved rules know. Every overlay view goes through here, so they cannot differ.
    /// - Parameter base: The simulator's result for Base, or nil when this layer cannot reach it.
    static func overlayMapping(
        from simulated: [UInt16: LayerKeyInfo],
        base: [UInt16: LayerKeyInfo]? = nil,
        customRules: [CustomRule],
        ruleCollections: [RuleCollection],
        layer: String,
        menu: WindowManagerMenu? = nil,
        appOverrides: [AppKeyOverride] = []
    ) -> [UInt16: LayerKeyInfo] {
        var mapping = augmentWithPushMsgActions(
            mapping: simulated, customRules: customRules, ruleCollections: ruleCollections, currentLayerName: layer
        )
        mapping = enrichWithActionLegends(
            mapping: mapping, customRules: customRules, ruleCollections: ruleCollections, currentLayerName: layer
        )
        mapping = applyWindowManagerMenu(menu, to: mapping, ruleCollections: ruleCollections, currentLayerName: layer)
        let isBase = layer.lowercased() == "base"
        mapping = enrichWithCustomShiftLabels(
            mapping: mapping, customRules: customRules, ruleCollections: ruleCollections, currentLayerName: layer,
            reachesBase: base != nil
        )
        // App rules replace the entire Base binding, including its Shift label and trigger legends.
        if isBase { return applyAppOverrides(appOverrides, to: mapping) }
        guard let base else { return mapping }
        let shownOnBase = overlayMapping(
            from: base, customRules: customRules, ruleCollections: ruleCollections, layer: "base",
            menu: menu, appOverrides: appOverrides
        )
        let appKeys = Set(appOverrides.compactMap { KanataKeyCodeMap.keyCode(for: $0.inputKey) })
        let used = keysUsed(on: layer, customRules: customRules, ruleCollections: ruleCollections)
        for (keyCode, info) in simulated {
            let name = KanataKeyCodeMap.overlayName(for: keyCode)
            guard !used.contains(KanataKeyConverter.identity(of: name)),
                  let onBase = base[keyCode], let rule = shownOnBase[keyCode], !rule.isTransparent, !rule.isLayerSwitch
            else { continue }
            // The layer either lets the key through or, in a setup with a Caps Lock rule, repeats the Base rule.
            let repeatsBase = !info.isTransparent && !info.displayLabel.isEmpty && info.doesTheSame(as: onBase)
            guard repeatsBase || (info.isTransparent && info.outputKey != nil) else { continue }
            // A key that types itself on Base, such as one with Home Row Mods, already looks right.
            if appKeys.contains(keyCode) || !onBase.isTransparent {
                var unused = LayerKeyInfo(
                    displayLabel: name, outputKey: name, outputKeyCode: keyCode, isTransparent: true, isLayerSwitch: false
                )
                unused.customShiftLabel = mapping[keyCode]?.customShiftLabel
                unused.baseRule = [rule]
                mapping[keyCode] = unused
            }
        }
        return mapping
    }

    /// Whether an unused key on this layer does what it does on Base. It does while the layer is
    /// held or used once from Base. After a rule switches to the layer, the key types itself.
    /// When another layer opens it, that layer's own rules come first.
    /// With a Caps Lock rule, every layer spells out the Base rules, so none of that matters.
    /// - Parameter switched: KeyPath itself switched to the layer, which no rule shows.
    static func reachesBase(
        from layer: String, configPath: String, customRules: [CustomRule], ruleCollections: [RuleCollection],
        switched: Bool = false
    ) -> Bool {
        let layer = layer.lowercased()
        // A customized Leader path has its own copy of a layer, which the saved rules don't describe.
        guard layer != "base", !SequenceDefinition.isPathLayer(layer),
              let main = try? String(contentsOfFile: configPath, encoding: .utf8)
        else { return false }
        if inputs(inConfig: main).contains("caps") { return true }
        if switched { return false }
        let appRules = URL(fileURLWithPath: configPath).deletingLastPathComponent().appendingPathComponent("keypath-apps.kbd")
        let config = main + ((try? String(contentsOf: appRules, encoding: .utf8)) ?? "")
        guard !config.lowercased().contains("(layer-switch \(layer))") else { return false }
        let enabled = (customRules.asRuleCollections() + ruleCollections).filter(\.isEnabled)
        let openedByActivator = enabled.compactMap(\.momentaryActivator).contains {
            $0.targetLayer.kanataName == layer && $0.sourceLayer != .base
        }
        let openedByRule = enabled.filter { $0.targetLayer != .base }.contains {
            KanataConfiguration.effectiveMappings(for: $0).contains {
                let action = KanataBehaviorRenderer.render($0).lowercased()
                return action.contains("(layer-while-held \(layer))") || action.contains("(layer-toggle \(layer))")
            }
        }
        return !openedByActivator && !openedByRule
    }

    /// The keys listed in the config's `defsrc`.
    private static func inputs(inConfig text: String) -> Set<Substring> {
        guard let start = text.firstRange(of: "\n(defsrc") else { return [] }
        var keys = Set<Substring>()
        for line in text[start.upperBound...].split(separator: "\n") {
            let code = line.firstRange(of: ";;").map { line[..<$0.lowerBound] } ?? line
            keys.formUnion(code.split { $0.isWhitespace || $0 == ")" })
            if code.contains(")") { break }
        }
        return keys
    }

    /// The keys with a rule or an activator on this layer.
    private static func keysUsed(on layer: String, customRules: [CustomRule], ruleCollections: [RuleCollection]) -> Set<String> {
        let enabled = (customRules.asRuleCollections() + ruleCollections).filter(\.isEnabled)
        return Set((
            enabled.filter { $0.targetLayer.kanataName == layer.lowercased() }
                .flatMap { KanataConfiguration.effectiveMappings(for: $0) }.map(\.input)
                + enabled.compactMap(\.momentaryActivator).filter { $0.sourceLayer.kanataName == layer.lowercased() }.map(\.input)
        ).map(KanataKeyConverter.identity(of:)))
    }

    // MARK: - Pipeline Steps

    static func applyAppOverrides(_ overrides: [AppKeyOverride], to mapping: [UInt16: LayerKeyInfo]) -> [UInt16: LayerKeyInfo] {
        var result = mapping
        for override in overrides {
            guard let keyCode = KanataKeyCodeMap.keyCode(for: override.inputKey) else { continue }
            let output = override.action.outputString
            result[keyCode] = .mapped(
                displayLabel: appOverrideLabel(output), outputKey: output,
                outputKeyCode: KanataKeyCodeMap.keyCode(for: output)
            )
        }
        return result
    }

    private static func appOverrideLabel(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("(") else { return KeyDisplayFormatter.formatSequence(trimmed) }
        if trimmed.contains("macro") { return "⌘M" }
        if trimmed.contains("tap-hold") { return "⇥" }
        return "..."
    }

    static func augmentWithPushMsgActions(
        mapping: [UInt16: LayerKeyInfo],
        customRules: [CustomRule],
        ruleCollections: [RuleCollection],
        currentLayerName: String
    ) -> [UInt16: LayerKeyInfo] {
        var augmented = mapping
        var actionByInput: [String: LayerKeyInfo] = [:]

        for collection in ruleCollections where collection.isEnabled {
            let collectionLayerName = collection.targetLayer.kanataName.lowercased()
            let currentLayer = currentLayerName.lowercased()

            guard collectionLayerName == currentLayer else {
                AppLogger.shared.debug("🗺️ [LayerMappingBuilder] Skipping collection '\(collection.name)' (targets '\(collectionLayerName)', current layer '\(currentLayer)')")
                continue
            }

            for keyMapping in collection.mappings {
                let input = KanataKeyConverter.identity(of: keyMapping.input)
                // A layout's keys are letters. Their description is a note for the Rules list.
                let description = collection.id == RuleCollectionIdentifier.keymapLayout ? nil : keyMapping.description
                if let info = extractPushMsgInfo(from: keyMapping.action.kanataOutput, description: description) {
                    actionByInput[input] = info
                } else {
                    let outputKey = keyMapping.action.outputString.lowercased()
                    if let description,
                       let outputKeyCode = KanataKeyCodeMap.keyCode(for: outputKey)
                    {
                        actionByInput[input] = .mapped(
                            displayLabel: description,
                            outputKey: outputKey,
                            outputKeyCode: outputKeyCode,
                            collectionId: collection.id
                        )
                    } else if let systemAction = SystemActionInfo.find(byOutput: outputKey) {
                        actionByInput[input] = .systemAction(
                            action: systemAction.id,
                            description: description ?? systemAction.name,
                            collectionId: collection.id
                        )
                    } else if let outputKeyCode = KanataKeyCodeMap.keyCode(for: outputKey) {
                        actionByInput[input] = .mapped(
                            displayLabel: KeyDisplayFormatter.formatSequence(outputKey),
                            outputKey: outputKey,
                            outputKeyCode: outputKeyCode,
                            collectionId: collection.id
                        )
                    }
                }
            }

            if case let .homeRowMods(config) = collection.configuration,
               config.holdMode == .modifiers
            {
                for key in config.enabledKeys {
                    guard let modifier = config.modifierAssignments[key],
                          let displayLabel = KeyDisplayFormatter.tapHoldLabel(for: modifier)
                    else { continue }
                    let input = KanataKeyConverter.identity(of: key)
                    let info = LayerKeyInfo.mapped(
                        displayLabel: displayLabel,
                        outputKey: modifier,
                        outputKeyCode: nil,
                        collectionId: collection.id
                    )
                    actionByInput[input] = info
                }
            } else if case let .homeRowMods(config) = collection.configuration,
                      config.holdMode == .layers
            {
                for key in config.enabledKeys {
                    guard let layerName = config.layerAssignments[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !layerName.isEmpty
                    else { continue }
                    let input = KanataKeyConverter.identity(of: key)
                    let info = LayerKeyInfo.mapped(
                        displayLabel: LayerInfo.displayName(for: layerName),
                        outputKey: layerName,
                        outputKeyCode: nil,
                        collectionId: collection.id
                    )
                    actionByInput[input] = info
                }
            }
        }

        for rule in customRules where rule.isEnabled {
            let ruleLayerName = rule.targetLayer.kanataName.lowercased()
            let currentLayer = currentLayerName.lowercased()

            guard ruleLayerName == currentLayer else {
                continue
            }

            let input = KanataKeyConverter.identity(of: rule.input)
            if let info = extractPushMsgInfo(from: rule.action.kanataOutput, description: rule.notes) {
                actionByInput[input] = info
            } else {
                let outputKey = rule.action.outputString.lowercased()

                if let systemAction = SystemActionInfo.find(byOutput: outputKey) {
                    actionByInput[input] = .systemAction(
                        action: systemAction.id,
                        description: systemAction.name
                    )
                } else if let outputKeyCode = KanataKeyCodeMap.keyCode(for: outputKey) {
                    actionByInput[input] = .mapped(
                        displayLabel: KeyDisplayFormatter.formatSequence(outputKey),
                        outputKey: outputKey,
                        outputKeyCode: outputKeyCode
                    )
                }
            }
        }

        AppLogger.shared.info("🗺️ [LayerMappingBuilder] Found \(actionByInput.count) actions (push-msg + simple remaps)")

        for (keyCode, originalInfo) in mapping {
            if let info = actionByInput[KanataKeyConverter.identity(of: KanataKeyCodeMap.overlayName(for: keyCode))] {
                let resolvedInfo = mergeAugmentation(info, with: originalInfo)
                augmented[keyCode] = resolvedInfo
            }
        }

        return augmented
    }

    static func enrichWithActionLegends(
        mapping: [UInt16: LayerKeyInfo],
        customRules: [CustomRule],
        ruleCollections: [RuleCollection],
        currentLayerName: String
    ) -> [UInt16: LayerKeyInfo] {
        let layer = currentLayerName.lowercased()
        let enabledCollections = (customRules.asRuleCollections() + ruleCollections).filter {
            $0.isEnabled && $0.id != RuleCollectionIdentifier.neovimTerminal
        }

        var legendsByInput: [String: [KeycapActionLegend]] = [:]
        if layer == "base" {
            // The generator places Base activators before regular assignments.
            // Chained activators are single-action one-shots, and Hyper activators
            // are handled by the parent tap/hold binding.
            for activator in enabledCollections.compactMap(\.momentaryActivator)
                where activator.sourceLayer == .base && activator.input.lowercased() != "hyper"
            {
                let input = KanataKeyConverter.convertToKanataKey(activator.input)
                if legendsByInput[input] == nil {
                    legendsByInput[input] = [
                        KeycapActionLegend(trigger: .tap, action: .keystroke(key: input)),
                        KeycapActionLegend(trigger: .hold, action: .activateLayer(name: activator.targetLayer.kanataName))
                    ]
                }
            }
        }

        // deflayer merging keeps the first configured Base behavior and the last
        // explicit output on other layers. Admission normally prevents overlap.
        for collection in enabledCollections where collection.targetLayer.kanataName.lowercased() == layer {
            for assignment in KanataConfiguration.effectiveMappings(for: collection) {
                let input = KanataKeyConverter.convertToKanataKey(assignment.input)
                if layer == "base", legendsByInput[input] != nil { continue }
                // Device-specific overrides are resolved by the runtime. Keep
                // existing keycap presentation when the outcome varies by device.
                if assignment.deviceOverrides?.isEmpty ?? true, let behavior = assignment.behavior {
                    legendsByInput[input] = KeycapActionLegend.actions(for: behavior)
                } else {
                    legendsByInput[input] = []
                }
            }
        }

        guard !legendsByInput.isEmpty else { return mapping }

        var result = mapping
        for (keyCode, var info) in mapping {
            let input = KanataKeyConverter.convertToKanataKey(KanataKeyCodeMap.overlayName(for: keyCode))
            guard let legends = legendsByInput[input], legends.count > 1 else { continue }

            // A single-tap simulation can time out before the first dance step.
            // The typed assignment still proves ownership on this layer.
            info.actionLegends = legends
            result[keyCode] = info
        }

        return result
    }

    /// Name each key after the running window manager's own action. The simulator only
    /// knows the shortcut the key sends.
    static func applyWindowManagerMenu(
        _ menu: WindowManagerMenu?,
        to mapping: [UInt16: LayerKeyInfo],
        ruleCollections: [RuleCollection],
        currentLayerName: String
    ) -> [UInt16: LayerKeyInfo] {
        guard let menu, !menu.rows.isEmpty,
              let rule = ruleCollections.first(where: { $0.id == RuleCollectionIdentifier.windowManagerMenu && $0.isEnabled }),
              let activator = rule.momentaryActivator
        else { return mapping }
        let layer = currentLayerName.lowercased()
        var result = mapping

        if layer == activator.sourceLayer.kanataName.lowercased(), let keyCode = KanataKeyCodeMap.keyCode(for: activator.input) {
            var info = LayerKeyInfo.layerSwitch(displayLabel: menu.appName, collectionId: rule.id)
            info.windowManagerLegends = [.init(held: "", word: nil, symbol: LayerInfo.iconName(for: WindowManagerMenu.layer), detail: menu.appName)]
            result[keyCode] = info
        } else if layer == WindowManagerMenu.layer {
            // Shift and Control only keep the menu open, so they look like themselves.
            for key in ["lsft", "rsft", "lctl", "rctl"] {
                if let keyCode = KanataKeyCodeMap.keyCode(for: key) { result[keyCode] = nil }
            }
            for (key, rows) in Dictionary(grouping: menu.rows, by: \.key) {
                guard let keyCode = KanataKeyCodeMap.keyCode(for: key) else { continue }
                let rows = rows.sorted { ($0.held == .shift ? 1 : $0.held.rawValue * 2) < ($1.held == .shift ? 1 : $1.held.rawValue * 2) }
                var info = LayerKeyInfo(
                    displayLabel: rows[0].shortcut.title, outputKey: nil, outputKeyCode: nil,
                    isTransparent: false, isLayerSwitch: false, collectionId: rule.id
                )
                info.windowManagerLegends = rows.map { row in
                    let shortcut = row.shortcut
                    return .init(
                        held: row.held.symbols, word: shortcut.keycapWord, symbol: shortcut.symbol,
                        detail: "\(row.held.symbols)\(KeyDisplayFormatter.format(key)) — \(shortcut.title)"
                    )
                }
                result[keyCode] = info
            }
        }
        return result
    }

    static func enrichWithCustomShiftLabels(
        mapping: [UInt16: LayerKeyInfo],
        customRules: [CustomRule],
        ruleCollections: [RuleCollection],
        currentLayerName: String,
        reachesBase: Bool = true
    ) -> [UInt16: LayerKeyInfo] {
        // A key with nothing on this layer does what it does on Base.
        let layer = currentLayerName.lowercased()
        let usedHere = keysUsed(on: layer, customRules: customRules, ruleCollections: ruleCollections)
        var shiftOverrides: [String: String] = [:]
        var fromBase: [String: String] = [:]
        for rule in customRules where rule.isEnabled {
            guard let shiftedOutput = rule.shiftedOutput, !shiftedOutput.isEmpty else { continue }
            let key = KanataKeyConverter.identity(of: rule.input)
            if rule.targetLayer.kanataName == layer {
                shiftOverrides[key] = KeyDisplayFormatter.format(shiftedOutput)
            } else if reachesBase, rule.targetLayer == .base, !usedHere.contains(key) {
                fromBase[key] = KeyDisplayFormatter.format(shiftedOutput)
            }
        }
        guard !shiftOverrides.isEmpty || !fromBase.isEmpty else { return mapping }

        var result = mapping
        for (keyCode, info) in mapping {
            let key = KanataKeyConverter.identity(of: KanataKeyCodeMap.overlayName(for: keyCode))
            // A key that types nothing here is blocked, so it does not reach Base.
            if let customShift = shiftOverrides[key] ?? (info.outputKey == nil ? nil : fromBase[key]) {
                var updated = info
                updated.customShiftLabel = customShift
                result[keyCode] = updated
            }
        }
        return result
    }

    static func buildRemapOutputMap(from mapping: [UInt16: LayerKeyInfo]) -> [UInt16: UInt16] {
        var result: [UInt16: UInt16] = [:]
        for (inputKeyCode, info) in mapping {
            guard let outputKeyCode = info.outputKeyCode,
                  outputKeyCode != inputKeyCode,
                  !info.isTransparent
            else {
                continue
            }
            result[inputKeyCode] = outputKeyCode
        }
        return result
    }

    // MARK: - Merge

    static func mergeAugmentation(
        _ augmented: LayerKeyInfo,
        with original: LayerKeyInfo
    ) -> LayerKeyInfo {
        let collectionId = original.collectionId ?? augmented.collectionId
        let vimLabel = original.vimLabel ?? augmented.vimLabel
        let displayLabel = vimLabel != nil
            ? (original.displayLabel.isEmpty ? augmented.displayLabel : original.displayLabel)
            : augmented.displayLabel

        return LayerKeyInfo(
            displayLabel: displayLabel,
            outputKey: augmented.outputKey ?? original.outputKey,
            outputKeyCode: augmented.outputKeyCode ?? original.outputKeyCode,
            isTransparent: augmented.isTransparent,
            isLayerSwitch: augmented.isLayerSwitch,
            appLaunchIdentifier: augmented.appLaunchIdentifier,
            systemActionIdentifier: augmented.systemActionIdentifier,
            urlIdentifier: augmented.urlIdentifier,
            collectionId: collectionId,
            vimLabel: vimLabel
        )
    }

    // MARK: - Push-Msg Parsing

    private static let pushMsgTypeValueRegex = try? NSRegularExpression(
        pattern: #"\(push-msg\s+\"([^:\"]+):([^\"]+)\"\)"#,
        options: [.caseInsensitive]
    )

    private static let pushMsgLaunchRegex = try? NSRegularExpression(
        pattern: #"\(push-msg\s+\"launch:([^\"]+)\"\)"#,
        options: [.caseInsensitive]
    )

    private static let pushMsgOpenRegex = try? NSRegularExpression(
        pattern: #"\(push-msg\s+\"open:([^\"]+)\"\)"#,
        options: [.caseInsensitive]
    )

    private static let pushMsgSystemRegex = try? NSRegularExpression(
        pattern: #"\(push-msg\s+\"system:([^\"]+)\"\)"#,
        options: [.caseInsensitive]
    )

    static func extractPushMsgInfo(from output: String, description: String?) -> LayerKeyInfo? {
        guard let pushMsgTypeValueRegex,
              let match = pushMsgTypeValueRegex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
              let typeRange = Range(match.range(at: 1), in: output),
              let valueRange = Range(match.range(at: 2), in: output)
        else {
            return nil
        }

        let msgType = String(output[typeRange]).lowercased()
        let msgValue = String(output[valueRange])

        switch msgType {
        case "launch":
            return .appLaunch(appIdentifier: msgValue)
        case "system":
            let displayLabel = description ?? systemActionDisplayLabel(msgValue)
            return .systemAction(action: msgValue, description: displayLabel)
        case "open":
            return .webURL(url: URLMappingFormatter.decodeFromPushMessage(msgValue))
        default:
            return .pushMsg(message: description ?? msgValue)
        }
    }

    static func extractAppLaunchIdentifier(from output: String) -> String? {
        guard let pushMsgLaunchRegex,
              let match = pushMsgLaunchRegex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
              let range = Range(match.range(at: 1), in: output)
        else {
            return nil
        }
        let value = String(output[range])
        return URLMappingFormatter.decodeFromPushMessage(value)
    }

    static func extractUrlIdentifier(from output: String) -> String? {
        guard let pushMsgOpenRegex,
              let match = pushMsgOpenRegex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
              let range = Range(match.range(at: 1), in: output)
        else {
            return nil
        }
        let value = String(output[range])
        return URLMappingFormatter.decodeFromPushMessage(value)
    }

    static func extractSystemActionIdentifier(from output: String) -> String? {
        guard let pushMsgSystemRegex,
              let match = pushMsgSystemRegex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
              let range = Range(match.range(at: 1), in: output)
        else {
            return nil
        }
        return String(output[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func systemActionDisplayLabel(_ action: String) -> String {
        switch action.lowercased() {
        case "dnd", "do-not-disturb", "donotdisturb", "focus":
            String(localized: "Do Not Disturb")
        case "spotlight":
            "Spotlight"
        case "dictation":
            String(localized: "Dictation")
        case "mission-control", "missioncontrol":
            String(localized: "Mission Control")
        case "launchpad":
            "Launchpad"
        case "notification-center", "notificationcenter":
            String(localized: "Notification Center")
        case "siri":
            "Siri"
        default:
            action.capitalized
        }
    }

    static func mediaKeyDisplayLabel(_ kanataKey: String) -> String? {
        switch kanataKey.lowercased() {
        case "brup": String(localized: "Brightness Up")
        case "brdn", "brdown": String(localized: "Brightness Down")
        case "volu": String(localized: "Volume Up")
        case "vold", "voldwn": String(localized: "Volume Down")
        case "mute": String(localized: "Mute")
        case "pp": String(localized: "Play/Pause")
        case "next": String(localized: "Next Track")
        case "prev": String(localized: "Previous Track")
        default: nil
        }
    }
}
