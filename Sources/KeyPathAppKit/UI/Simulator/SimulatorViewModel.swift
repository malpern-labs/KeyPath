import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// ViewModel for the keyboard simulator.
/// Manages queued key taps, simulation execution, and results display.
/// Tracks physical keyboard state for visual feedback.
@Observable
@MainActor
final class SimulatorViewModel {
    // MARK: - Input State

    /// Queued key taps waiting to be simulated
    var queuedTaps: [SimulatorKeyTap] = []

    /// Default delay between taps in milliseconds
    var defaultDelayMs: UInt64 = 200

    /// Default hold duration in milliseconds
    var holdDelayMs: UInt64 = 400

    /// Currently pressed key codes (from physical keyboard)
    var pressedKeyCodes: Set<UInt16> = []

    // MARK: - App Context (for app-specific mappings)

    /// Selected app bundle ID for simulation (nil = no app context)
    var selectedAppBundleId: String?

    /// Available apps with app-specific keymaps
    var availableApps: [(bundleId: String, displayName: String)] = []

    // MARK: - Output State

    /// Latest simulation result
    var result: SimulationResult?

    /// Whether simulation is currently running
    var isRunning = false

    /// Last error that occurred
    var error: Error?

    // MARK: - Key Monitoring

    @ObservationIgnored private var eventMonitor: Any?

    // MARK: - Dependencies

    @ObservationIgnored private let service: SimulatorService

    /// Path to the user's config file
    var configPath: String {
        WizardSystemPaths.userConfigPath
    }

    init(service: SimulatorService = SimulatorService()) {
        self.service = service
    }

    // MARK: - App Context Loading

    /// Load available apps that have app-specific keymaps
    func loadAvailableApps() async {
        let keymaps = await AppKeymapStore.shared.loadKeymaps()
        availableApps = keymaps
            .filter { $0.mapping.isEnabled && !$0.overrides.isEmpty }
            .map { ($0.mapping.bundleIdentifier, $0.mapping.displayName) }
            .sorted { $0.displayName < $1.displayName }
    }

    /// Get the virtual key name for the selected app (if any)
    func virtualKeyForSelectedApp() async -> String? {
        guard let bundleId = selectedAppBundleId else { return nil }
        return await AppKeymapStore.shared.getKeymap(bundleIdentifier: bundleId)?.mapping.virtualKeyName
    }

    // MARK: - Actions

    /// Add a key tap to the queue
    func tapKey(_ key: PhysicalKey) {
        let kanataKey = Self.keyCodeToKanataName(key.keyCode)
        let tap = SimulatorKeyTap(
            kanataKey: kanataKey,
            displayLabel: key.label,
            delayAfterMs: defaultDelayMs,
            isHold: false
        )
        queuedTaps.append(tap)
    }

    /// Add a key hold to the queue
    func holdKey(_ key: PhysicalKey) {
        let kanataKey = Self.keyCodeToKanataName(key.keyCode)
        let tap = SimulatorKeyTap(
            kanataKey: kanataKey,
            displayLabel: key.label,
            delayAfterMs: holdDelayMs,
            isHold: true
        )
        queuedTaps.append(tap)
    }

    /// Remove the last tap from the queue
    func removeLastTap() {
        _ = queuedTaps.popLast()
    }

    /// Clear all taps and results
    func clearAll() {
        queuedTaps.removeAll()
        result = nil
        error = nil
    }

    // MARK: - Physical Keyboard Monitoring

    /// Start monitoring physical keyboard events for visual feedback
    func startKeyMonitoring() {
        guard eventMonitor == nil else { return }

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            Task { @MainActor in
                self?.handleKeyEvent(event)
            }
            return event
        }
    }

    /// Stop monitoring physical keyboard events
    func stopKeyMonitoring() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        pressedKeyCodes.removeAll()
    }

    /// Handle a physical keyboard event
    private func handleKeyEvent(_ event: NSEvent) {
        let keyCode = UInt16(event.keyCode)

        switch event.type {
        case .keyDown:
            pressedKeyCodes.insert(keyCode)
        case .keyUp:
            pressedKeyCodes.remove(keyCode)
        default:
            break
        }
    }

    /// Run the simulation with queued taps
    func runSimulation() async {
        guard !queuedTaps.isEmpty else { return }
        guard FeatureFlags.simulatorAndVirtualKeysEnabled else {
            error = SimulatorError.featureDisabled
            return
        }

        isRunning = true
        error = nil

        do {
            // Generate base sim content from taps
            var simContent = await service.generateSimContent(from: queuedTaps)

            // If an app is selected, prepend virtual key activation
            if let virtualKey = await virtualKeyForSelectedApp() {
                // Activate the app's virtual key before the actual key sequence
                // Virtual key stays "pressed" to simulate the app being frontmost
                simContent = "d:\(virtualKey) " + simContent
            }

            result = try await service.simulateRaw(
                simContent: simContent,
                configPath: configPath
            )
        } catch {
            self.error = error
        }

        isRunning = false
    }

    // MARK: - Key Code Mapping

    /// Maps CGEvent key codes to Kanata key names.
    nonisolated static func keyCodeToKanataName(_ keyCode: UInt16) -> String {
        KeyNames.key(code: keyCode)?.kanata ?? "unknown-\(keyCode)"
    }

    /// Get a display label for a Kanata key name
    nonisolated static func displayLabelForKanataKey(_ key: String) -> String {
        switch key {
        case "spc": String(localized: "Space", comment: "Key name")
        case "ret": String(localized: "Return", comment: "Key name")
        case "tab": String(localized: "Tab", comment: "Key name")
        case "bspc": String(localized: "key.name.delete", defaultValue: "Delete", comment: "Name of the Delete key")
        case "esc": String(localized: "Esc", comment: "Key name: Escape, abbreviated")
        case "caps": String(localized: "Caps", comment: "Key name: Caps Lock, abbreviated")
        case "lsft", "rsft": String(localized: "Shift", comment: "Key name")
        case "lctl", "rctl": String(localized: "Ctrl", comment: "Key name: Control, abbreviated")
        case "lalt", "ralt": String(localized: "Opt", comment: "Key name: Option, abbreviated")
        case "lmet", "rmet": String(localized: "Cmd", comment: "Key name: Command, abbreviated")
        case "grv": "`"
        case "left": "←"
        case "right": "→"
        case "up": "↑"
        case "down": "↓"
        default: key.uppercased()
        }
    }

    /// Convert a SwiftUI KeyPress character to a PhysicalKey for adding to queue
    nonisolated static func physicalKeyFromCharacter(_ character: Character) -> PhysicalKey? {
        let char = character.lowercased()

        guard let keyCode = char == " " ? KeyNames.key("spc")?.code : KeyNames.key(char)?.code else { return nil }

        return PhysicalKey(
            keyCode: keyCode,
            label: char.uppercased(),
            x: 0,
            y: 0
        )
    }
}

// MARK: - Testing Support

extension SimulatorViewModel {
    /// Create a ViewModel with a custom service (for testing)
    static func forTesting(service: SimulatorService) -> SimulatorViewModel {
        SimulatorViewModel(service: service)
    }
}
