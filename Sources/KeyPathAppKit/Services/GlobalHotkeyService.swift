import AppKit
import Carbon
import KeyPathCore
import KeyPathRulesCore
import Observation

/// The shortcuts that show, center and open KeyPath's keyboard from any app.
/// macOS delivers them to KeyPath alone, so the app in front never sees the keys,
/// and no permission is needed.
@MainActor
@Observable
final class GlobalHotkeyService {
    static let shared = GlobalHotkeyService()

    /// What the shortcuts need from macOS. Tests pass their own.
    struct System {
        /// Claims the keys and answers with how to let go of them, or nil if macOS refuses.
        var claim: @MainActor (GlobalShortcut, GlobalHotkeyAction) -> (@MainActor () -> Void)?
        var isTaken: @MainActor (GlobalShortcut) -> Bool
        var systemShortcuts: @MainActor () -> [[String: Any]]
        var configuration: @MainActor () -> String
    }

    enum Conflict: Equatable {
        case keyPath(GlobalHotkeyAction), macOS, rule, otherApp
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let system: System
    @ObservationIgnored private var claimed: [@MainActor () -> Void] = []
    @ObservationIgnored private var hasStarted = false

    /// nil where the person removed the shortcut.
    private(set) var shortcuts: [GlobalHotkeyAction: GlobalShortcut] = [:]

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            refresh()
        }
    }

    /// While new keys are being pressed, none of them may act.
    var isRecording = false {
        didSet { refresh() }
    }

    private static let enabledKey = "KeyPath.GlobalHotkey.Enabled"
    private static func key(_ action: GlobalHotkeyAction) -> String {
        "KeyPath.GlobalHotkey.\(action.rawValue)"
    }

    init(defaults: UserDefaults = .standard, system: System = .live) {
        self.defaults = defaults
        self.system = system
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        for action in GlobalHotkeyAction.allCases {
            let saved = defaults.string(forKey: Self.key(action))
            shortcuts[action] = saved == "none" ? nil : saved.flatMap(GlobalShortcut.init(text:)) ?? action.usual
        }
    }

    /// Call once at launch.
    func startMonitoring() {
        hasStarted = true
        refresh()
    }

    private func refresh() {
        claimed.forEach { $0() }
        claimed = []
        guard hasStarted, isEnabled, !isRecording else { return }
        for (action, shortcut) in shortcuts {
            if let release = system.claim(shortcut, action) {
                claimed.append(release)
            } else {
                AppLogger.shared.warn("⚠️ [GlobalHotkey] macOS refused \(shortcut.text) for \(action.rawValue)")
            }
        }
    }

    // MARK: - Changing them

    /// The keys to show for an action now, or nil when pressing them would do nothing.
    func active(_ action: GlobalHotkeyAction) -> GlobalShortcut? {
        isEnabled ? shortcuts[action] : nil
    }

    func set(_ shortcut: GlobalShortcut?, for action: GlobalHotkeyAction) {
        shortcuts[action] = shortcut
        // Only a choice is saved, so better usual keys can still reach everyone else.
        defaults.set(shortcut == action.usual ? nil : shortcut?.text ?? "none", forKey: Self.key(action))
        refresh()
    }

    var areUsual: Bool {
        GlobalHotkeyAction.allCases.allSatisfy { shortcuts[$0] == $0.usual }
    }

    func restoreUsual() {
        for action in GlobalHotkeyAction.allCases {
            defaults.removeObject(forKey: Self.key(action))
            shortcuts[action] = action.usual
        }
        refresh()
    }

    /// Who already uses these keys.
    func conflict(_ shortcut: GlobalShortcut, for action: GlobalHotkeyAction) -> Conflict? {
        if let other = shortcuts.first(where: { $0.key != action && $0.value == shortcut })?.key { return .keyPath(other) }
        if usesSystemShortcut(shortcut) { return .macOS }
        if shortcut.isSent(byConfiguration: system.configuration()) { return .rule }
        return shortcuts[action] != shortcut && system.isTaken(shortcut) ? .otherApp : nil
    }

    func usesSystemShortcut(_ shortcut: GlobalShortcut) -> Bool {
        shortcut.isUsed(bySystem: system.systemShortcuts())
    }
}

// MARK: - What they do

extension GlobalHotkeyAction {
    @MainActor func perform(viaShortcut: Bool = false) {
        let overlay = LiveKeyboardOverlayController.shared
        AppLogger.shared.log("⌨️ [GlobalHotkey] \(rawValue)")
        switch self {
        case .toggleOverlay:
            // Counts towards having learned the shortcut.
            overlay.toggle(viaKeyboardShortcut: viaShortcut)
        case .resetOverlay:
            overlay.showResetCentered()
        case .toggleDrawer:
            if !overlay.isVisible { overlay.isVisible = true }
            overlay.bringToFront()
            overlay.toggleDrawerWithHighlight()
        }
    }
}

// MARK: - macOS

extension GlobalHotkeyService.System {
    private static let signature: OSType = 0x4B50_5448 // "KPTH"
    @MainActor private static var isListening = false

    static let live = Self(
        claim: { shortcut, action in
            listen()
            let id = EventHotKeyID(signature: signature, id: UInt32(GlobalHotkeyAction.allCases.firstIndex(of: action)!))
            var reference: EventHotKeyRef?
            guard RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.carbonModifiers, id, GetApplicationEventTarget(), 0, &reference) == noErr,
                  let reference else { return nil }
            return { UnregisterEventHotKey(reference) }
        },
        isTaken: { shortcut in
            // Asking for the keys exclusively fails when any app already has them.
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.carbonModifiers, EventHotKeyID(signature: signature, id: .max),
                                             GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference)
            if let reference { UnregisterEventHotKey(reference) }
            return status == eventHotKeyExistsErr
        },
        systemShortcuts: {
            var entries: Unmanaged<CFArray>?
            guard CopySymbolicHotKeys(&entries) == noErr else { return [] }
            return entries?.takeRetainedValue() as? [[String: Any]] ?? []
        },
        configuration: { (try? String(contentsOfFile: WizardSystemPaths.userConfigPath, encoding: .utf8)) ?? "" }
    )

    @MainActor private static func listen() {
        guard !isListening else { return }
        isListening = true
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                GlobalHotkeyAction.allCases.indices.contains(Int(id.id)) else { return OSStatus(eventNotHandledErr) }
            // macOS calls this on the main thread.
            MainActor.assumeIsolated { GlobalHotkeyAction.allCases[Int(id.id)].perform(viaShortcut: true) }
            return noErr
        }, 1, &pressed, nil, nil)
    }
}
