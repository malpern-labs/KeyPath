import Foundation

/// What a choice in a pack's options changes, for the app and the command line alike.
package extension RuleCollection {
    /// Choose what a single-key pack does.
    mutating func choose(_ output: String) {
        configuration.updateSelectedOutput(output)
        guard let config = configuration.singleKeyPickerConfig, config.inputKey != "leader" else { return }
        let description = config.presetOptions.first { $0.output == output }?.label ?? "Custom"
        let action: KeyAction = output.hasPrefix("(") ? .rawKanata(output) : .keystroke(key: output)
        mappings = id == RuleCollectionIdentifier.backupCapsLock
            ? [Self.backupCapsLockMapping(pressing: output, description: description)]
            : [KeyMapping(input: config.inputKey, action: action, description: description)]
    }

    /// Choose which key opens Window Snapping.
    mutating func activateWindows(with mode: WindowSnappingActivationMode) {
        windowSnappingActivationMode = mode
        switch mode {
        case .leader:
            momentaryActivator = MomentaryActivator(input: "w", targetLayer: .custom("window"), sourceLayer: .navigation)
            activationHint = "Leader → w → action key"
        case .quickLauncher:
            momentaryActivator = MomentaryActivator(input: "w", targetLayer: .custom("window"), sourceLayer: .custom("launcher"))
            activationHint = "Hyper + w → action key"
        }
    }

    /// Backup Caps Lock's choice is what you press, not what it sends.
    private static func backupCapsLockMapping(pressing choice: String, description: String) -> KeyMapping {
        let caps = KeyAction.keystroke(key: "caps")
        switch choice {
        case "both-shifts":
            return KeyMapping(input: "lsft rsft", action: caps, description: description)
        case "double-tap-esc":
            let escape = KeyAction.keystroke(key: "esc")
            return KeyMapping(input: "esc", action: escape, description: description,
                              behavior: .tapOrTapDance(.tapDance(.twoStep(singleTap: escape, doubleTap: caps))))
        default:
            return KeyMapping(input: choice, action: caps, description: description)
        }
    }
}
