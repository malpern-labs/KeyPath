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

        guard uiState.prepareKeyClick() else {
            AppLogger.shared.log("🖱️ [OverlayController] Key click ignored (drawer not visible)")
            return
        }

        viewModel.selectedKeyCode = Self.assignmentSelection(userInfo)
        Foundation.NotificationCenter.default.post(
            name: Foundation.Notification.Name.mapperDrawerKeySelected,
            object: nil,
            userInfo: userInfo
        )
    }

    var isInspectorVisible: Bool {
        uiState.isInspectorVisible
    }

    /// Right-click "Remap…": show this key in the mapper, opening the drawer if needed.
    /// A drawer that is not on screen yet receives the key as a pending selection,
    /// because the mapper selects its default key when it appears.
    func openMapper(for key: PhysicalKey, layerInfo: LayerKeyInfo?, request: MapperDrawerSelectionRequest = .shared) {
        guard key.layoutRole != .touchId, kanataViewModel != nil else { return }
        let userInfo = mapperSelection(key: key, layerInfo: layerInfo)
        AppLogger.shared.log("🖱️ [OverlayController] Remap requested from context menu: \(key.label) (keyCode: \(key.keyCode))")
        viewModel.selectedKeyCode = Self.assignmentSelection(userInfo)
        request.deliver(userInfo) {
            if uiState.isInspectorClosing {
                openInspector(animated: true, section: .mapper)
            } else if !uiState.prepareMapperForKey() {
                toggleInspectorPanel(opening: .mapper)
            }
        }
    }

    /// Right-click "Reset to Default": remove the user's own rule for this key on
    /// the current layer through the canonical rule transaction.
    func resetKeyToDefault(_ key: PhysicalKey) {
        guard let kanataViewModel else { return }
        let input = OverlayKeyboardView.keyCodeToKanataName(key.keyCode)
        guard viewModel.layerKeyMap[key.keyCode]?.overrideBundleID == nil, let rule = Self.resettableRule(input: input, layer: viewModel.currentLayerName,
                                                                                                          in: kanataViewModel.customRules) else { return }
        AppLogger.shared.log("🖱️ [OverlayController] Reset to default from context menu: \(input) [layer: \(viewModel.currentLayerName)]")
        Task { await kanataViewModel.underlyingManager.removeCustomRule(withID: rule.id, expected: rule) }
    }

    /// Only rules the user made, for this input, on this layer. Pack rules and
    /// other layers are excluded: Reset removes exactly what the key shows here.
    static func resettableRule(input: String, layer: String, in rules: [CustomRule], matching ruleID: UUID? = nil) -> CustomRule? {
        rules.first {
            (ruleID == nil ? $0.isEnabled : $0.id == ruleID) && $0.deviceOverrides?.isEmpty != false && $0.packSource == nil && $0.isForKey(input)
                && $0.targetLayer.kanataName == layer.lowercased()
        }
    }

    static func resettableInputs(in rules: [CustomRule], layer: String) -> Set<String> {
        Set(rules.filter { $0.isEnabled && $0.deviceOverrides?.isEmpty != false && $0.packSource == nil && $0.targetLayer.kanataName == layer.lowercased() }
            .map { rule in
                guard let code = KanataKeyCodeMap.keyCode(for: rule.input) else { return rule.input.lowercased() }
                return KanataKeyCodeMap.overlayName(for: code)
            })
    }

    static func assignmentSelection(_ request: [AnyHashable: Any]) -> UInt16? {
        request["appBundleId"] == nil ? request["keyCode"] as? UInt16 : nil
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
        if let bundle = layerInfo?.overrideBundleID {
            userInfo["inferredApp"] = true
            userInfo["appOverride"] = layerInfo?.appOverride
            userInfo["appBundleId"] = bundle
            userInfo["appDisplayName"] = layerInfo?.overrideAppName ?? bundle
            return userInfo
        }
        let layer = RuleCollectionLayer(kanataName: currentLayer)
        if let rule = kanataViewModel?.underlyingManager.getCustomRule(forInput: inputKey, layer: layer), rule.isEnabled, let shiftedOutput = rule.shiftedOutput {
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
final class MapperDrawerSelectionRequest {
    static let shared = MapperDrawerSelectionRequest()
    private let center: NotificationCenter

    init(center: NotificationCenter = .default) {
        self.center = center
    }

    /// A sequence uses its first key for the highlight only. Keep its complete
    /// input in the payload for saving and rule ownership.
    private static func highlightCode(_ input: String) -> UInt16? {
        var key = KanataKeyConverter.chordKeys(in: input)?.first ?? input
        while ["C-", "A-", "S-", "M-"].contains(String(key.prefix(2)).uppercased()) {
            key.removeFirst(2)
        }
        return KeyboardVisualizationViewModel.kanataNameToKeyCode(key) ?? KeyMappingFormatter.mediaCaptureCode(for: key)
    }

    private static func accepts(_ input: String) -> Bool {
        let first = KanataKeyConverter.chordKeys(in: input)?.first ?? input
        var token = first
        while token.count > 2, ["C-", "A-", "S-", "M-"].contains(String(token.prefix(2)).uppercased()) {
            token.removeFirst(2)
        }
        return highlightCode(token) != nil || KanataKeyConverter.isNamedInput(token)
    }

    static func preset(_ rule: CustomRule) -> [String: Any]? {
        guard accepts(rule.input) else { return nil }
        var info: [String: Any] = [
            "inputKey": rule.input, "outputKey": rule.action.outputString,
            "layer": rule.targetLayer.kanataName, "ruleID": rule.id, "ruleSnapshot": rule
        ]
        info["keyCode"] = highlightCode(rule.input)
        info["shiftedOutputKey"] = rule.shiftedOutput
        return info
    }

    static func appPreset(input: String, output: String, bundleID: String, name: String) -> [String: Any]? {
        guard accepts(input) else { return nil }
        var info: [String: Any] = ["inputKey": input, "outputKey": output,
                                   "appBundleId": bundleID, "appDisplayName": name, "layer": "base"]
        info["keyCode"] = highlightCode(input)
        return info
    }

    /// A closing drawer can reverse without mounting Mapper again. Let a
    /// mounted editor consume the request now, otherwise keep it for onAppear.
    func deliver(_ info: [String: Any], reveal: () -> Void) {
        pending = info
        // Centering a new inspector first closes the old one synchronously.
        revealing = true
        reveal()
        revealing = false
        if let pending {
            center.post(name: .mapperDrawerKeySelected, object: nil, userInfo: pending)
        }
    }

    private var revealing = false

    func drawerClosed() {
        if !revealing { pending = nil }
    }

    var pending: [String: Any]?

    func take() -> [String: Any]? {
        defer { pending = nil }
        return pending
    }
}
