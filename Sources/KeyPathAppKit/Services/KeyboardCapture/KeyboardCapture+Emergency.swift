import AppKit
import Foundation
import KeyPathCore

@MainActor
extension KeyboardCapture {
    // MARK: - Emergency Stop Sequence Detection

    /// Armed only while there is a tap, so an attempt that fails can be made again.
    var isMonitoringEmergency: Bool {
        stopEmergencyTap != nil
    }

    func startEmergencyMonitoring(callback: @escaping () -> Void) {
        // A tap made before access was taken away never works again, so make a new one each time,
        // and let go of the old one only once there is another.
        guard let stop = (makeEmergencyTap ?? emergencyTap)() else { return }
        stopEmergencyTap?()
        stopEmergencyTap = stop
        // A release the old tap missed must not count as held.
        pressedKeys.removeAll()
        emergencyCallback = callback
    }

    func stopEmergencyMonitoring() {
        pressedKeys.removeAll()
        stopEmergencyTap?()
        stopEmergencyTap = nil
    }

    /// A modifier never sends keyDown or keyUp, only that the flags changed.
    static let emergencyEvents: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]

    /// Returns what stops the tap, or nil when there can be none yet.
    private func emergencyTap() -> (() -> Void)? {
        // Avoid event taps in test/CI to prevent hangs
        if TestEnvironment.isRunningTests {
            AppLogger.shared.debug("🧪 [KeyboardCapture] Test environment – skipping emergency monitoring tap")
            return nil
        }
        // Don't prompt for permissions: the wizard does that, and the app asks for the tap again.
        guard checkAccessibilityPermissionsSilently() else { return nil }

        let eventMask = Self.emergencyEvents.reduce(0) { $0 | (1 << $1.rawValue) }
        // The tap runs on its own thread so a busy main thread never delays typing;
        // chord detection hops back to the main actor in event order.
        let tap = ObservingEventTap.start(
            place: .headInsertEventTap,
            events: CGEventMask(eventMask),
            threadName: "com.keypath.emergency-stop-tap"
        ) { [weak self] type, event in
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleEmergencyKey(keyCode: keyCode, type: type, flags: flags) }
            }
        }
        guard let tap else {
            AppLogger.shared.error("❌ [KeyboardCapture] Failed to create emergency event tap")
            return nil
        }
        AppLogger.shared.log("🛑 [KeyboardCapture] Emergency stop tap active (passThrough=\(tap.passThrough))")
        return { tap.stop() }
    }

    /// Left Control, Space and Escape together. Control is read from each event instead of being
    /// remembered, so a release that was never seen cannot leave it held.
    func handleEmergencyKey(keyCode: Int64, type: CGEventType, flags: CGEventFlags) {
        let space: Int64 = 49, escape: Int64 = 53
        switch type {
        case .keyDown: pressedKeys.insert(keyCode)
        case .keyUp: pressedKeys.remove(keyCode)
        default: break
        }
        guard type != .keyUp, pressedKeys.isSuperset(of: [space, escape]),
              flags.rawValue & SessionKeyMap.deviceModifierFlag(for: 224) != 0 else { return }
        AppLogger.shared.log("🚨 [Emergency] Kanata emergency stop sequence detected!")
        // Once for each press.
        pressedKeys.removeAll()
        Task { @MainActor [weak self] in self?.emergencyCallback?() }
    }
}
