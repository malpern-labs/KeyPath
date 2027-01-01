import Foundation
import KeyPathCore
import KeyPathRulesCore

extension LiveKeyboardOverlayController {
    // MARK: - Key Click Handling

    func handleKeymapChanged(keymapId: String, includePunctuation: Bool) {
        guard let ruleCollectionsManager else {
            AppLogger.shared.log("⚠️ [OverlayController] Cannot apply keymap - RuleCollectionsManager not configured")
            return
        }

        AppLogger.shared.log("⌨️ [OverlayController] Keymap changed to '\(keymapId)' (punctuation: \(includePunctuation))")

        Task { @MainActor in
            // AppStorage observes rollback too. Do not turn restoration of the
            // already-active selection into another save/reload attempt.
            guard ruleCollectionsManager.activeKeymapId != keymapId
                || ruleCollectionsManager.keymapIncludesPunctuation != includePunctuation
            else { return }
            let conflicts = await ruleCollectionsManager.setActiveKeymap(keymapId, includePunctuation: includePunctuation)

            if !conflicts.isEmpty {
                AppLogger.shared.log("⚠️ [OverlayController] Keymap change had \(conflicts.count) conflict(s)")
            }
        }
    }

    func handleKeyClick(key: PhysicalKey, layerInfo: LayerKeyInfo?) {
        if key.layoutRole == .touchId {
            toggleInspectorPanel()
            return
        }

        guard kanataViewModel != nil else {
            AppLogger.shared.log("⚠️ [OverlayController] Cannot open Mapper - KanataViewModel not configured")
            return
        }

        let inputKey = OverlayKeyboardView.keyCodeToKanataName(key.keyCode)

        if viewModel.isLauncherModeActive {
            let normalizedKey = inputKey.lowercased()

            if normalizedKey == "esc" {
                AppLogger.shared.log("🖱️ [OverlayController] Launcher cancel clicked (esc)")
                ActionDispatcher.shared.dispatch(message: "layer:base")
                return
            }

            // When inspector or Pack Detail window is open, clicking a launcher key opens the editor
            let inspectorOpen = uiState.isInspectorOpen || uiState.inspectorReveal > 0
            let packDetailOpen = PackDetailWindowController.shared.currentPackID == PackRegistry.launcher.id
            if inspectorOpen || packDetailOpen {
                AppLogger.shared.log("🖱️ [OverlayController] Launcher key clicked for editing: \(normalizedKey)")
                NotificationCenter.default.post(
                    name: .launcherSelectKey,
                    object: nil,
                    userInfo: ["key": normalizedKey]
                )
                return
            }

            if let mapping = viewModel.launcherMappings[normalizedKey],
               let message = Self.launcherActionMessage(for: mapping.action)
            {
                AppLogger.shared.log("🖱️ [OverlayController] Launcher key clicked: \(normalizedKey) -> \(message)")
                ActionDispatcher.shared.dispatch(message: message)
                ActionDispatcher.shared.dispatch(message: "layer:base")
                return
            }
        }

        let userInfo = mapperSelection(key: key, layerInfo: layerInfo)
        AppLogger.shared.log("🖱️ [OverlayController] Key clicked: \(key.label) (keyCode: \(key.keyCode)) -> \(userInfo["outputKey"] ?? inputKey) [layer: \(viewModel.currentLayerName)]")

        guard isInspectorVisible else {
            AppLogger.shared.log("🖱️ [OverlayController] Key click ignored (drawer not visible)")
            return
        }

        viewModel.selectedKeyCode = key.keyCode
        Foundation.NotificationCenter.default.post(
            name: Foundation.Notification.Name.mapperDrawerKeySelected,
            object: nil,
            userInfo: userInfo.merging([MapperDrawerSelectionRequest.isClick: true]) { $1 }
        )
    }

    var isInspectorVisible: Bool {
        uiState.isInspectorOpen || uiState.isInspectorAnimating || uiState.inspectorReveal > 0
    }

    /// Right-click "Remap…": show this key in the mapper, opening the drawer if needed.
    /// A drawer that is not on screen yet receives the key as a pending selection,
    /// because the mapper selects its default key when it appears.
    func openMapper(for key: PhysicalKey, layerInfo: LayerKeyInfo?) {
        guard key.layoutRole != .touchId, kanataViewModel != nil else { return }
        let userInfo = mapperSelection(key: key, layerInfo: layerInfo)
        AppLogger.shared.log("🖱️ [OverlayController] Remap requested from context menu: \(key.label) (keyCode: \(key.keyCode))")
        viewModel.selectedKeyCode = key.keyCode
        MapperDrawerSelectionRequest.pending = userInfo
        UserDefaults.standard.set(InspectorSection.mapper.rawValue, forKey: "inspectorSection")
        if isInspectorVisible {
            Foundation.NotificationCenter.default.post(
                name: Foundation.Notification.Name.mapperDrawerKeySelected,
                object: nil,
                userInfo: userInfo
            )
        } else {
            toggleInspectorPanel()
        }
    }

    /// Right-click "Reset to Default": remove the user's own rule for this key on
    /// the current layer through the canonical rule transaction.
    func resetKeyToDefault(_ key: PhysicalKey) {
        guard let kanataViewModel else { return }
        let input = OverlayKeyboardView.keyCodeToKanataName(key.keyCode)
        guard let rule = Self.resettableRule(input: input, layer: viewModel.currentLayerName,
                                             in: kanataViewModel.customRules) else { return }
        AppLogger.shared.log("🖱️ [OverlayController] Reset to default from context menu: \(input) [layer: \(viewModel.currentLayerName)]")
        Task { await kanataViewModel.removeCustomRule(rule.id) }
    }

    /// Only rules the user made, for this input, on this layer. Pack rules and
    /// other layers are excluded: Reset removes exactly what the key shows here.
    static func resettableRule(input: String, layer: String, in rules: [CustomRule]) -> CustomRule? {
        RuleBook(rules.filter { $0.packSource == nil }).rule(for: input, layer: RuleCollectionLayer(kanataName: layer))
    }

    /// The name the on-screen keyboard uses for each key, by its Kanata name.
    private static let overlayNames: [String: Set<String>] = {
        var names: [String: Set<String>] = [:]
        for code in UInt16(0) ... 127 {
            let name = OverlayKeyboardView.keyCodeToKanataName(code).lowercased()
            guard KanataKeyCodeMap.keyCode(for: name) == code else { continue }
            names[KanataKeyConverter.identity(of: name), default: []].insert(name)
        }
        return names
    }()

    /// A rule can be saved under another name for its key, such as ret for enter.
    static func resettableInputs(in rules: [CustomRule], layer: String) -> Set<String> {
        // Keys pressed together are not one key to reset, and converting them logs a warning.
        Set(rules.filter {
            $0.packSource == nil && $0.targetLayer.kanataName == layer.lowercased() && KanataKeyConverter.chordKeys(in: $0.input) == nil
        }
        .flatMap { overlayNames[KanataKeyConverter.identity(of: $0.input)] ?? [$0.input.lowercased()] })
    }

    func mapperSelection(key: PhysicalKey, layerInfo: LayerKeyInfo?) -> [String: Any] {
        let inputKey = OverlayKeyboardView.keyCodeToKanataName(key.keyCode)
        let outputKey: String = if let simpleOutput = layerInfo?.outputKey {
            simpleOutput
        } else if let displayLabel = layerInfo?.displayLabel, !displayLabel.isEmpty {
            displayLabel
        } else {
            inputKey
        }
        let currentLayer = viewModel.currentLayerName

        var userInfo: [String: Any] = [
            "keyCode": key.keyCode,
            "inputKey": inputKey,
            "outputKey": outputKey,
            "layer": currentLayer,
        ]
        if let displayLabel = layerInfo?.displayLabel, !displayLabel.isEmpty {
            userInfo["displayLabel"] = displayLabel
        }
        if let appId = layerInfo?.appLaunchIdentifier {
            userInfo["appIdentifier"] = appId
        }
        if let systemId = layerInfo?.systemActionIdentifier {
            userInfo["systemActionIdentifier"] = systemId
        }
        if let urlId = layerInfo?.urlIdentifier {
            userInfo["urlIdentifier"] = urlId
        }
        let layer = RuleCollectionLayer(kanataName: currentLayer)
        if let shiftedOutput = kanataViewModel?.underlyingManager.getCustomRule(forInput: inputKey, layer: layer)?.shiftedOutput {
            userInfo["shiftedOutputKey"] = shiftedOutput
        }
        return userInfo
    }

    func handleKeyDoubleClick(key: PhysicalKey, layerInfo _: LayerKeyInfo?) {
        guard viewModel.isLauncherModeActive else { return }
        let inputKey = OverlayKeyboardView.keyCodeToKanataName(key.keyCode)
        let normalizedKey = inputKey.lowercased()

        AppLogger.shared.log("🖱️ [OverlayController] Launcher key double-clicked for editing: \(normalizedKey)")

        let inspectorOpen = uiState.isInspectorOpen || uiState.inspectorReveal > 0
        if !inspectorOpen {
            toggleInspectorPanel()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NotificationCenter.default.post(
                name: .launcherSelectKey,
                object: nil,
                userInfo: ["key": normalizedKey]
            )
        }
    }
}

/// One-shot key selection for a mapper that is not on screen yet. Consumed when
/// the mapper appears, or cleared when a visible mapper handles the selection.
@MainActor
enum MapperDrawerSelectionRequest {
    /// Set when a key on the on-screen keyboard was clicked. Only that can answer "Press the key you want".
    static let isClick = "isClick"

    static var pending: [String: Any]?

    /// The selection for editing a saved rule. An input that is not one key has no key code.
    static func editing(input: String, output: String, shiftedOutput: String? = nil, layer: RuleCollectionLayer? = nil) -> [String: Any] {
        var selection: [String: Any] = ["inputKey": input, "outputKey": output]
        selection["keyCode"] = KanataKeyCodeMap.keyCode(for: input)
        selection["shiftedOutputKey"] = shiftedOutput
        selection["layer"] = layer?.kanataName
        return selection
    }

    static func take() -> [String: Any]? {
        defer { pending = nil }
        return pending
    }

    /// The selection to show now, or nil when it has to wait until the editor is ready.
    static func receive(_ selection: [AnyHashable: Any], isReady: Bool) -> [AnyHashable: Any]? {
        pending = isReady ? nil : selection as? [String: Any]
        return isReady ? selection : nil
    }
}
