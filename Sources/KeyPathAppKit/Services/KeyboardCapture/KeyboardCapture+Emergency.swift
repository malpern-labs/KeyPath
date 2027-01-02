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
        emergencyCallback = callback
    }

    func stopEmergencyMonitoring() {
        pressedKeys.removeAll()
        stopEmergencyTap?()
        stopEmergencyTap = nil
    }

    /// Returns what stops the tap, or nil when there can be none yet.
    private func emergencyTap() -> (() -> Void)? {
        // Avoid event taps in test/CI to prevent hangs
        if TestEnvironment.isRunningTests {
            AppLogger.shared.debug("🧪 [KeyboardCapture] Test environment – skipping emergency monitoring tap")
            return nil
        }
        // Don't prompt for permissions: the wizard does that, and the app asks for the tap again.
        guard checkAccessibilityPermissionsSilently() else { return nil }

        let eventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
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

    func handleEmergencyKey(keyCode: Int64, type: CGEventType, flags: CGEventFlags) {
        // Key codes for the emergency sequence: Ctrl (59), Space (49), Esc (53)
        let leftControlKey: Int64 = 59
        let spaceKey: Int64 = 49
        let escapeKey: Int64 = 53

        // A modifier never sends keyDown or keyUp, only that the flags changed.
        let isDown = type == .keyDown || type == .flagsChanged && flags.contains(.maskControl)
        if type == .flagsChanged, keyCode != leftControlKey { return }
        if isDown {
            pressedKeys.insert(keyCode)

            // Check if all three keys are pressed simultaneously
            if pressedKeys.contains(leftControlKey),
               pressedKeys.contains(spaceKey),
               pressedKeys.contains(escapeKey)
            {
                AppLogger.shared.log("🚨 [Emergency] Kanata emergency stop sequence detected!")

                Task { @MainActor [weak self] in
                    self?.emergencyCallback?()
                }

                // Clear the set to prevent repeated triggers
                pressedKeys.removeAll()
            }
        } else {
            pressedKeys.remove(keyCode)
        }
    }
}
