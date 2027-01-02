import AppKit
import Carbon
import Foundation
import KeyPathCore
import KeyPathPermissions
import KeyPathRulesCore
import Observation

// Import the event processing infrastructure
#if canImport(KeyPath)
    // This is to handle potential circular dependencies during build
#endif

@MainActor
@Observable
public class KeyboardCapture {
    @ObservationIgnored var eventTap: CFMachPort?
    @ObservationIgnored var runLoopSource: CFRunLoopSource?
    @ObservationIgnored var sequenceCallback: ((KeySequence) -> Void)?
    @ObservationIgnored var isCapturing = false
    @ObservationIgnored var noKeyBreadcrumbTimer: Timer?
    @ObservationIgnored var anyEventSeen = false

    // Enhanced sequence capture properties
    @ObservationIgnored var captureMode: CaptureMode = .single
    @ObservationIgnored var capturedKeys: [KeyPress] = []
    @ObservationIgnored let chordWindow: TimeInterval = 0.05 // 50ms window for chord detection
    @ObservationIgnored let sequenceTimeout: TimeInterval = 2.0 // 2 seconds for sequence completion
    @ObservationIgnored var lastKeyTime: Date?
    @ObservationIgnored var chordTimer: Timer?
    @ObservationIgnored var sequenceTimer: Timer?
    @ObservationIgnored var localMonitor: Any?
    @ObservationIgnored var mediaKeyMonitor: Any?
    @ObservationIgnored var otherAppClickMonitor: Any?
    @ObservationIgnored var appActivationObserver: NSObjectProtocol?
    @ObservationIgnored var lastCapturedKey: KeyPress?
    @ObservationIgnored var lastCaptureAt: Date?
    @ObservationIgnored let dedupWindow: TimeInterval = 0.04 // 40ms
    @ObservationIgnored var pressedModifierKeyCodes: Set<Int64> = []
    /// A modifier was let go during this capture. Cleared when the capture stops.
    @ObservationIgnored var onModifierReleased: ((Int64) -> Void)?
    /// Recording could not start, and why. Kept apart from the keys, so it cannot be saved as one.
    @ObservationIgnored var onFailure: ((String) -> Void)?
    /// The person went to another app, where keys are typing and not answers.
    /// Called once the capture has stopped.
    @ObservationIgnored var onLeave: (() -> Void)?
    /// Listen until stopped, however long the person takes, instead of ending a sequence
    /// after a pause. Set before starting; cleared when the capture stops.
    @ObservationIgnored var listensUntilStopped = false

    /// Emergency stop sequence detection
    @ObservationIgnored var stopEmergencyTap: (() -> Void)?
    /// Tests put a tap of their own here.
    @ObservationIgnored var makeEmergencyTap: (() -> (() -> Void)?)?
    @ObservationIgnored var emergencyCallback: (() -> Void)?
    @ObservationIgnored var pressedKeys: Set<Int64> = []

    /// Enhanced capture method that supports different capture modes
    func startSequenceCapture(mode: CaptureMode, callback: @escaping (KeySequence) -> Void) {
        guard !isCapturing else { return }

        captureMode = mode
        sequenceCallback = callback
        capturedKeys = []
        lastKeyTime = nil
        isCapturing = true

        // Trust the caller to have validated permissions before calling this method
        anyEventSeen = false
        AppLogger.shared.log("🎹 [KeyboardCapture] Starting \(mode) capture")

        // Install a local keyDown monitor to (a) prevent the audible beep in this app
        // and (b) guarantee immediate UI feedback even if the global tap is delayed.
        // This only affects KeyPath while recording, not other apps.
        // Tests must not listen to the real keyboard.
        let isTest = TestEnvironment.isRunningTests
        if localMonitor == nil, !isTest {
            AppLogger.shared.log(
                "🎹 [KeyboardCapture] Installing local keyDown monitor for recording (swallow only)"
            )
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { _ in
                // Swallow the key to avoid system beep while recording, but do NOT
                // feed it into the capture pipeline to prevent duplicate events.
                nil
            }
        }

        // Install a global monitor for media keys (volume, brightness, play/pause, etc.)
        // These come through as systemDefined events, not regular keyDown events.
        if mediaKeyMonitor == nil, !isTest {
            AppLogger.shared.log("🎹 [KeyboardCapture] Installing media key monitor")
            mediaKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak self] event in
                Task { @MainActor in
                    self?.handleMediaKeyEvent(event)
                }
            }
        }
        stopWhenLeaving()
        // These timers are scheduled on the main run loop. Handle expiry there
        // so invalidating a timer also prevents a queued callback on the next capture.
        noKeyBreadcrumbTimer?.invalidate()
        noKeyBreadcrumbTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isCapturing, !self.anyEventSeen {
                    AppLogger.shared
                        .log(
                            "⏱️ [KeyboardCapture] No key events received after 1.0s (mode=\(self.captureMode), captureMode=CGEvent)"
                        )
                }
            }
        }

        setupEventTap()
    }

    /// The event tap takes keys from every app, so a capture must not outlast KeyPath being in use.
    /// A click is watched too: the app under the keyboard may be in front already.
    private func stopWhenLeaving() {
        // Another app on the Mac running the tests must not end theirs.
        guard !TestEnvironment.isRunningTests else { return }
        otherAppClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.leave() }
        }
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let processID = app?.processIdentifier
            MainActor.assumeIsolated { self?.appCameForward(processID) }
        }
    }

    func appCameForward(_ processID: pid_t?) {
        guard let processID, processID != ProcessInfo.processInfo.processIdentifier else { return }
        leave()
    }

    func leave() {
        guard isCapturing else { return }
        AppLogger.shared.log("🎹 [KeyboardCapture] Another app is in use; recording ends")
        stopCapture()
        onLeave?()
    }

    func stopCapture() {
        guard isCapturing else { return }

        isCapturing = false
        sequenceCallback = nil
        onModifierReleased = nil
        listensUntilStopped = false
        capturedKeys = []
        lastKeyTime = nil

        // Cancel all timers
        chordTimer?.invalidate()
        chordTimer = nil
        sequenceTimer?.invalidate()
        sequenceTimer = nil
        noKeyBreadcrumbTimer?.invalidate()
        noKeyBreadcrumbTimer = nil

        // Clean up CGEvent tap
        if let eventTap {
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }

        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }

        // Remove local monitor if present
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }

        // Remove media key monitor if present
        if let monitor = mediaKeyMonitor {
            NSEvent.removeMonitor(monitor)
            mediaKeyMonitor = nil
        }

        if let monitor = otherAppClickMonitor {
            NSEvent.removeMonitor(monitor)
            otherAppClickMonitor = nil
        }
        if let observer = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivationObserver = nil
        }

        pressedModifierKeyCodes.removeAll()
    }

    private func setupEventTap() {
        // In tests (including CI), avoid creating CGEvent taps to prevent hangs and permission prompts
        if TestEnvironment.isRunningTests {
            AppLogger.shared.debug(
                "🧪 [KeyboardCapture] Test environment detected – skipping CGEvent tap setup"
            )
            return
        }
        let eventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon -> Unmanaged<CGEvent>? in
            guard let refcon else { return Unmanaged.passRetained(event) }

            let capture = Unmanaged<KeyboardCapture>.fromOpaque(refcon).takeUnretainedValue()
            // macOS disables a tap that is slow or interrupted; turn it back on.
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = capture.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }

            capture.handleKeyEvent(event, type: event.type)
            return nil
        }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask), callback: callback, userInfo: userInfo
        )

        guard let eventTap else {
            handleEventTapCreationFailure()
            return
        }

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)
        AppLogger.shared.info("✅ [KeyboardCapture] Session event tap created")
    }

    func handleEventTapCreationFailure() {
        AppLogger.shared.error("❌ [KeyboardCapture] Failed to create session event tap")
        stopCapture()
        onFailure?(String(localized: "⚠️ Couldn't start recording"))
    }

    private func handleKeyEvent(_ event: CGEvent, type: CGEventType) {
        if type == .flagsChanged {
            handleModifierEvent(event)
            return
        }

        guard type == .keyDown else { return }

        // Ignore autorepeat frames
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 1 {
            return
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let keyName = keyCodeToString(keyCode)
        let modifiers = ModifierSet(cgEventFlags: event.flags)
        let now = Date()

        AppLogger.shared.pressedKey(
            "🎹 [KeyboardCapture] keyDown: \(keyName) code=\(keyCode)"
        )
        anyEventSeen = true
        noKeyBreadcrumbTimer?.invalidate()
        noKeyBreadcrumbTimer = nil

        // Create KeyPress
        let keyPress = KeyPress(
            baseKey: keyName,
            modifiers: modifiers,
            timestamp: now,
            keyCode: keyCode
        )

        // De-dup identical events arriving within a small window
        if let last = lastCapturedKey, let lastAt = lastCaptureAt {
            if last.baseKey == keyPress.baseKey,
               last.modifiers == keyPress.modifiers,
               now.timeIntervalSince(lastAt) <= dedupWindow
            {
                AppLogger.shared.pressedKey("🎹 [KeyboardCapture] Deduped duplicate keyDown: \(keyName)")
                return
            }
        }
        lastCapturedKey = keyPress
        lastCaptureAt = now

        Task { @MainActor [weak self] in
            guard let self else { return }
            processKeyPress(keyPress)
        }
    }

    func handleModifierEvent(_ event: CGEvent) {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard modifierForKeyCode(keyCode) != nil || keyCode == 57 else { return }

        // flagsChanged fires for both press and release; only capture presses.
        // The flags say which, also for a key that was already held when recording began.
        let isPress = Self.isDown(keyCode, flags: event.flags.rawValue) ?? !pressedModifierKeyCodes.contains(keyCode)
        if !isPress {
            pressedModifierKeyCodes.remove(keyCode)
            // Delivered the way presses are, so it cannot overtake one.
            Task { @MainActor [weak self] in self?.onModifierReleased?(keyCode) }
            return
        }
        pressedModifierKeyCodes.insert(keyCode)

        let keyName = keyCodeToString(keyCode)
        let now = Date()

        AppLogger.shared.pressedKey(
            "🎹 [KeyboardCapture] flagsChanged: \(keyName) code=\(keyCode)"
        )
        anyEventSeen = true
        noKeyBreadcrumbTimer?.invalidate()
        noKeyBreadcrumbTimer = nil

        let keyPress = KeyPress(
            baseKey: keyName,
            modifiers: [],
            timestamp: now,
            keyCode: keyCode
        )

        if let last = lastCapturedKey, let lastAt = lastCaptureAt {
            if last.baseKey == keyPress.baseKey,
               now.timeIntervalSince(lastAt) <= dedupWindow
            {
                AppLogger.shared.pressedKey("🎹 [KeyboardCapture] Deduped duplicate flagsChanged: \(keyName)")
                return
            }
        }
        lastCapturedKey = keyPress
        lastCaptureAt = now

        Task { @MainActor [weak self] in
            guard let self else { return }
            processKeyPress(keyPress)
        }
    }

    /// Handle media key events (volume, brightness, play/pause, etc.)
    /// These come through NSEvent.systemDefined, not regular keyDown events.
    /// The key press a system-defined (subtype 8) media event captures, or nil
    /// for a key-up or a key KeyPath does not name. Pure, so the capture → save
    /// path can be tested from a synthesized event.
    ///
    /// data1 carries the `NX_KEYTYPE_*` code in bits 16–23, the key state in
    /// bit 8 (0 down, 1 up) and the repeat count in bits 0–7. The key code is
    /// offset by 1000 so it cannot collide with a keyboard key code.
    static func mediaKeyPress(from event: NSEvent, at now: Date = Date()) -> KeyPress? {
        guard event.subtype.rawValue == 8 else { return nil }
        let data1 = event.data1
        let mediaKeyCode = (data1 & 0x00FF_0000) >> 16
        guard (data1 & 0x0000_0100) >> 8 == 0 else { return nil }
        guard let keyName = mediaKeyCodeToString(Int(mediaKeyCode)) else { return nil }
        return KeyPress(baseKey: keyName, modifiers: [], timestamp: now, keyCode: Int64(mediaKeyCode) + 1000)
    }

    private func handleMediaKeyEvent(_ event: NSEvent) {
        guard isCapturing else { return }
        let now = Date()
        guard let keyPress = Self.mediaKeyPress(from: event, at: now) else { return }
        let keyName = keyPress.baseKey
        AppLogger.shared.pressedKey("🎹 [KeyboardCapture] mediaKey: \(keyName) code=\(keyPress.keyCode - 1000)")
        anyEventSeen = true
        noKeyBreadcrumbTimer?.invalidate()
        noKeyBreadcrumbTimer = nil

        // De-dup identical events
        if let last = lastCapturedKey, let lastAt = lastCaptureAt {
            if last.baseKey == keyPress.baseKey,
               now.timeIntervalSince(lastAt) <= dedupWindow
            {
                AppLogger.shared.pressedKey("🎹 [KeyboardCapture] Deduped duplicate mediaKey: \(keyName)")
                return
            }
        }
        lastCapturedKey = keyPress
        lastCaptureAt = now

        processKeyPress(keyPress)
    }

    /// Convert NX_KEYTYPE media key code to a string name
    static func mediaKeyCodeToString(_ keyCode: Int) -> String? {
        // NX_KEYTYPE values from IOKit/hidsystem/ev_keymap.h
        let mediaKeyMap: [Int: String] = [
            0: "volumeup", // NX_KEYTYPE_SOUND_UP
            1: "volumedown", // NX_KEYTYPE_SOUND_DOWN
            2: "brightnessup", // NX_KEYTYPE_BRIGHTNESS_UP
            3: "brightnessdown", // NX_KEYTYPE_BRIGHTNESS_DOWN
            7: "mute", // NX_KEYTYPE_MUTE
            16: "playpause", // NX_KEYTYPE_PLAY
            17: "next", // NX_KEYTYPE_NEXT (fast forward)
            18: "previous", // NX_KEYTYPE_PREVIOUS (rewind)
            19: "fastforward", // NX_KEYTYPE_FAST
            20: "rewind", // NX_KEYTYPE_REWIND
            14: "eject", // NX_KEYTYPE_EJECT
            21: "kbillumup", // NX_KEYTYPE_ILLUMINATION_UP
            22: "kbillumdown", // NX_KEYTYPE_ILLUMINATION_DOWN
            23: "kbillumtoggle" // NX_KEYTYPE_ILLUMINATION_TOGGLE
        ]
        return mediaKeyMap[keyCode]
    }

    /// Whether a rule can hold this key. Any other would be saved as text to type, or as another key.
    static func canRecord(_ keyPress: KeyPress) -> Bool {
        let written = KeyMappingFormatter.toKanataFormat(KeySequence(keys: [keyPress], captureMode: .single))
        return KanataKeyConverter.knownKanataKey(written) != nil
    }

    func processKeyPress(_ keyPress: KeyPress) {
        guard Self.canRecord(keyPress) else {
            if !TestEnvironment.isRunningTests { NSSound.beep() }
            return
        }
        if !isModifierOnlyKeyPress(keyPress) {
            removeModifierOnlyKeys(matching: keyPress.modifiers)
        }
        let now = keyPress.timestamp

        switch captureMode {
        case .single:
            // Single key - complete immediately
            let sequence = KeySequence(keys: [keyPress], captureMode: .single)
            sequenceCallback?(sequence)
            stopCapture()

        case .chord:
            // Chord detection - look for keys pressed within window
            if let lastTime = lastKeyTime, now.timeIntervalSince(lastTime) <= chordWindow {
                // Add to existing chord
                capturedKeys.append(keyPress)
            } else {
                // Start new chord or single key
                capturedKeys = [keyPress]
            }

            lastKeyTime = now

            // REAL-TIME UPDATE: Invoke callback immediately to show keys as they're pressed
            let provisionalSequence = KeySequence(keys: capturedKeys, captureMode: .chord)
            sequenceCallback?(provisionalSequence)

            // Reset chord timer
            chordTimer?.invalidate()
            chordTimer = Timer.scheduledTimer(withTimeInterval: chordWindow, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.completeChord() }
            }

        case .sequence:
            // Sequence capture - accumulate keys
            capturedKeys.append(keyPress)
            lastKeyTime = now

            // REAL-TIME UPDATE: Invoke callback immediately to show keys as they're pressed
            let provisionalSequence = KeySequence(keys: capturedKeys, captureMode: .sequence)
            sequenceCallback?(provisionalSequence)

            // Reset sequence timer
            sequenceTimer?.invalidate()
            guard !listensUntilStopped else { return }
            sequenceTimer = Timer.scheduledTimer(withTimeInterval: sequenceTimeout, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.completeSequence() }
            }
        }
    }

    private func isModifierOnlyKeyPress(_ keyPress: KeyPress) -> Bool {
        keyPress.modifiers.isEmpty && modifierForKey(keyPress.baseKey) != nil
    }

    private func removeModifierOnlyKeys(matching modifiers: ModifierSet) {
        guard modifiers.hasModifiers else { return }
        capturedKeys.removeAll { keyPress in
            guard keyPress.modifiers.isEmpty,
                  let modifier = modifierForKey(keyPress.baseKey) else { return false }
            return modifiers.contains(modifier)
        }
    }

    /// Whether the event left this modifier pressed, or nil for a key that is not one, such as Caps Lock.
    static func isDown(_ keyCode: Int64, flags: UInt64) -> Bool? {
        // The shared flag, then the bits for this side and the other (`NX_DEVICE…KEYMASK`).
        let bits: [Int64: (CGEventFlags, UInt64, UInt64)] = [
            54: (.maskCommand, 0x10, 0x08), 55: (.maskCommand, 0x08, 0x10),
            56: (.maskShift, 0x02, 0x04), 60: (.maskShift, 0x04, 0x02),
            58: (.maskAlternate, 0x20, 0x40), 61: (.maskAlternate, 0x40, 0x20),
            59: (.maskControl, 0x01, 0x2000), 62: (.maskControl, 0x2000, 0x01)
        ]
        guard let (shared, side, otherSide) = bits[keyCode] else { return nil }
        guard flags & shared.rawValue != 0 else { return false }
        // The shared flag stays set while the other side is held. Some synthesized
        // events carry no side at all; the shared flag is all there is then.
        let sides = flags & (side | otherSide)
        return sides == 0 || sides & side != 0
    }

    private func modifierForKeyCode(_ keyCode: Int64) -> ModifierSet? {
        switch keyCode {
        case 56, 60: // left/right shift
            .shift
        case 59, 62: // left/right control
            .control
        case 58, 61: // left/right option
            .option
        case 55, 54: // left/right command
            .command
        default:
            nil
        }
    }

    private func modifierForKey(_ baseKey: String) -> ModifierSet? {
        switch baseKey.lowercased() {
        case "lsft", "rsft":
            .shift
        case "lctl", "rctl":
            .control
        case "lalt", "ralt", "lopt", "ropt":
            .option
        case "lmet", "rmet":
            .command
        default:
            nil
        }
    }

    private func completeChord() {
        guard !capturedKeys.isEmpty else { return }

        let sequence = KeySequence(keys: capturedKeys, captureMode: .chord)
        sequenceCallback?(sequence)
        stopCapture()
    }

    private func completeSequence() {
        guard !capturedKeys.isEmpty else { return }

        let sequence = KeySequence(keys: capturedKeys, captureMode: .sequence)
        sequenceCallback?(sequence)
        stopCapture()
    }

    /// The engine's name for a key, which is what a rule is written with.
    func keyCodeToString(_ keyCode: Int64) -> String {
        UInt16(exactly: keyCode).flatMap { KeyNames.key(code: $0)?.kanata } ?? "key\(keyCode)"
    }

    /// Check permissions without prompting - using synchronous method to avoid deadlocks
    func checkAccessibilityPermissionsSilently() -> Bool {
        SystemStateProvider.shared.keyPathAccessibilityStatus().isReady
    }
}
