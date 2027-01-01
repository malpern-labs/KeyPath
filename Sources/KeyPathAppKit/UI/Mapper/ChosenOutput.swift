import AppKit
import KeyPathCore
import KeyPathRulesCore

/// What a tap does in the editor: one thing, whatever kind it is. Changed as a whole,
/// so what was chosen before is never saved in place of what was chosen last.
@MainActor
struct ChosenOutput {
    enum Kind {
        case keys(KeySequence?)
        case app(AppLaunchInfo)
        case systemAction(SystemActionInfo)
        case url(String)
        case folder(path: String, name: String?)
        case script(path: String, name: String?)
        case layer(String)
    }

    var label: String
    var kind: Kind
    var favicon: NSImage?

    init(label: String, _ kind: Kind = .keys(nil)) {
        self.label = label
        self.kind = kind
    }

    static func app(_ app: AppLaunchInfo) -> ChosenOutput {
        ChosenOutput(label: app.name, .app(app))
    }

    static func systemAction(_ action: SystemActionInfo) -> ChosenOutput {
        ChosenOutput(label: action.name, .systemAction(action))
    }

    static func url(_ url: String) -> ChosenOutput {
        ChosenOutput(label: KeyMappingFormatter.extractDomain(from: url), .url(url))
    }

    static func folder(path: String, name: String?) -> ChosenOutput {
        ChosenOutput(label: name ?? URL(fileURLWithPath: path).lastPathComponent, .folder(path: path, name: name))
    }

    static func script(path: String, name: String?) -> ChosenOutput {
        ChosenOutput(
            label: name ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, .script(path: path, name: name)
        )
    }

    static func layer(_ name: String) -> ChosenOutput {
        ChosenOutput(label: "→ \(name.capitalized)", .layer(name))
    }

    /// The action this is, or nil for typed keys.
    var action: KeyAction? {
        switch kind {
        case .keys: nil
        case let .app(app): KanataBehaviorRenderer.parseActionString(app.kanataOutput)
        case let .systemAction(action): KanataBehaviorRenderer.parseActionString(action.kanataOutput)
        case let .url(url): .openURL(url)
        case let .folder(path, name): .openFolder(path: path, name: name)
        case let .script(path, name): .runScript(path: path, name: name)
        case let .layer(name): .activateLayer(name: name)
        }
    }
}

extension MapperViewModel {
    /// Keys to type. Nil while none are recorded, or when the tap does something else.
    var outputSequence: KeySequence? {
        get { if case let .keys(keys) = output.kind { keys } else { nil } }
        set { output.kind = .keys(newValue) }
    }

    var outputLabel: String {
        get { output.label }
        set { output.label = newValue }
    }

    var selectedApp: AppLaunchInfo? {
        if case let .app(app) = output.kind { app } else { nil }
    }

    var selectedSystemAction: SystemActionInfo? {
        if case let .systemAction(action) = output.kind { action } else { nil }
    }

    var selectedURL: String? {
        if case let .url(url) = output.kind { url } else { nil }
    }

    var selectedFolder: (path: String, name: String?)? {
        if case let .folder(path, name) = output.kind { (path, name) } else { nil }
    }

    var selectedScript: (path: String, name: String?)? {
        if case let .script(path, name) = output.kind { (path, name) } else { nil }
    }

    var selectedLayerOutput: String? {
        if case let .layer(name) = output.kind { name } else { nil }
    }

    /// Choose what a tap does, and save it when the key is known.
    func choose(_ chosen: ChosenOutput) {
        stopRecording(replacingOutput: true)
        output = chosen
        clearShiftedOutput()
        AppLogger.shared.pressedKey("🎯 [MapperViewModel] Chose an action: \(chosen.label)")
        guard let kanataManager, inputSequence != nil else { return }
        autosave = Task { await saveChosenAction(kanataManager: kanataManager) }
    }

    /// The saved action of a key as the keyboard describes it.
    func output(app: String?, url: String?, systemAction: String?, key: String) -> ChosenOutput {
        if let app, let info = appLaunchInfo(for: app) { return .app(info) }
        if let url { return .url(url) }
        if let action = systemAction.flatMap(SystemActionInfo.find(byOutput:)) ?? SystemActionInfo.find(byOutput: key) {
            return .systemAction(action)
        }
        return ChosenOutput(label: formatKeyForDisplay(key), .keys(Self.sequence(of: key)))
    }

    static func sequence(of key: String, keyCode: Int64 = 0) -> KeySequence {
        KeySequence(keys: [KeyPress(baseKey: key, modifiers: [], keyCode: keyCode)], captureMode: .single)
    }

    /// Save the chosen action, for the app or keyboard it is limited to. The only save for
    /// every kind of action, so none of them can skip a step the others take.
    func saveChosenAction(kanataManager: RuntimeCoordinator) async {
        guard let inputSequence, let action = output.action else {
            return refuse(String(localized: "Set input key first"))
        }
        if let selectedSystemAction, !selectedSystemAction.isSupportedInDriverlessSession {
            return refuse(SystemActionInfo.driverlessMediaUnavailableReason)
        }
        isSaving = true
        defer { isSaving = false }
        statusMessage = nil

        let input = convertSequenceToKanataFormat(inputSequence)
        if let selectedAppCondition {
            return await saveScopedOutput(
                input: input, output: action.kanataOutput, condition: selectedAppCondition, kanataManager: kanataManager
            )
        }
        let layer = layerFromString(currentLayer)
        var rule = kanataManager.makeCustomRule(input: input, output: action.kanataOutput, layer: layer)
        rule.action = action
        rule.notes = "\(output.label) [\(currentLayer) layer]"
        rule.targetLayer = layer
        rule.shiftedOutput = nil
        keepAddedBehavior(in: &rule, kanataManager: kanataManager)
        limitToSelectedKeyboard(&rule)

        let review = kanataManager.reviewAdmission(forProposed: rule)
        if let refusal = review.refusal { return refuse(refusal) }
        let (saved, turnedOff) = await commit(rule, from: inputSequence, kanataManager: kanataManager)
        guard saved else {
            AppLogger.shared.error("❌ [MapperViewModel] The chosen action could not be saved")
            return refuse(String(localized: "Failed to save"))
        }
        lastSavedRuleID = rule.id
        if turnedOff.isEmpty, let note = review.notes.first {
            showSaved(String(localized: "✓ Saved. \(note)"), offering: nil, duration: .seconds(6))
        } else {
            showSaved(turningOff: turnedOff)
        }
    }

    /// With a keyboard chosen, the change is for that keyboard and the key stays itself elsewhere.
    func limitToSelectedKeyboard(_ rule: inout CustomRule) {
        guard let selectedDeviceCondition else { return }
        rule.deviceOverrides = [
            DeviceKeyOverride(deviceHash: selectedDeviceCondition.deviceHash, output: rule.action, behavior: rule.behavior)
        ]
        rule.action = .keystroke(key: rule.input)
        rule.behavior = nil
    }
}
