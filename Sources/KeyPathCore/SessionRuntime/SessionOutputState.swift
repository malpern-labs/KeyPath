import Foundation

/// Function-key events carry the Function flag even when physical Fn is not
/// held. Only Fn's own flagsChanged event establishes passthrough Fn state.
public struct SessionPhysicalModifierState: Sendable {
    private var fnHeld = false
    private var nativeKeyboardSides: UInt64 = 0

    public init() {}

    public mutating func passthroughFlags(keyCode: UInt16, isFlagsChanged: Bool, flags: UInt64) -> UInt64 {
        if keyCode == 63, isFlagsChanged { fnHeld = flags & (1 << 23) != 0 }
        return (flags & (1 << 16)) | (fnHeld ? (1 << 23) : 0)
    }

    /// Keep a native press on the native route through its release, even if
    /// reloading the config maps that modifier while it is held.
    package mutating func updateKeyboardModifiers(
        flags: UInt64, engineInputs: Set<UInt32>, isMapped: (UInt32) -> Bool
    ) -> (flags: UInt64, nativeEventSides: UInt64) {
        let before = nativeKeyboardSides
        var passthrough: UInt64 = 0
        for usage: UInt32 in 224 ... 231 {
            let side = SessionKeyMap.deviceModifierFlag(for: usage)
            if flags & side == 0 {
                nativeKeyboardSides &= ~side
            } else if nativeKeyboardSides & side != 0 || (!engineInputs.contains(usage) && !isMapped(usage)) {
                nativeKeyboardSides |= side
                passthrough |= SessionKeyMap.modifierFlags(for: usage)
            }
        }
        return (passthrough, before | nativeKeyboardSides)
    }
}

/// Identity modifiers whose hardware event passes natively while the engine
/// still receives it. The engine's matching replay is dropped, so a watcher
/// with taps at both the HID and session points sees one press, not two
/// (docs/bugs/aqua-voice-held-modifier-trigger.md).
public struct SessionNativeIdentityModifiers: Sendable {
    private var pressed: Set<UInt32> = []
    /// Replays to drop, by usage: true for a press, false for a release.
    private var expected: [UInt32: Bool] = [:]

    public init() {}

    public var expectsReplays: Bool {
        !expected.isEmpty
    }

    /// Decide, before the engine receives it, whether a physical modifier
    /// transition also passes natively. `owners` counts engine states emitting
    /// the modifier, nil unless the running config emits it as itself.
    /// `engineSettled` means nothing is in flight that it could overtake;
    /// `engineHolds` means the output ledger holds the modifier.
    public mutating func passNatively(
        usage: UInt32, isDown: Bool, owners: Int?, engineSettled: Bool, engineHolds: Bool
    ) -> Bool {
        guard expected[usage] == nil else {
            // The engine has not replayed the press yet; it orders the release.
            if !isDown { pressed.remove(usage) }
            return false
        }
        if isDown {
            guard owners == 0, engineSettled else { return false }
            pressed.insert(usage)
            expected[usage] = true
            return true
        }
        guard pressed.remove(usage) != nil else { return false }
        // The engine never emitted the press, so only the native route releases it.
        guard engineHolds else { return true }
        // Another owner keeps it down, or a key is in flight: the engine decides.
        guard owners == 1, engineSettled else { return false }
        expected[usage] = false
        return true
    }

    /// Whether an engine output is the replay of a passed hardware event.
    public mutating func dropsReplay(usage: UInt32, isDown: Bool) -> Bool {
        guard expected[usage] == isDown else { return false }
        expected[usage] = nil
        return true
    }

    /// Replays still owed: usage and direction.
    public var pendingReplays: [(usage: UInt32, isDown: Bool)] {
        expected.map { ($0.key, $0.value) }
    }

    /// Stop waiting for a replay the engine has moved past without emitting.
    public mutating func expireReplay(usage: UInt32, isDown: Bool) {
        if expected[usage] == isDown { expected[usage] = nil }
    }
}

public struct SessionKeyOutput: Equatable, Sendable {
    public let keyCode: UInt16
    public let isDown: Bool
    public let isRepeat: Bool
    public let flags: UInt64
}

/// A media key the worker posts as a system-defined event. No repeat: macOS
/// repeats a held media key itself (driverless-media-keys.md §2c).
public struct SessionMediaOutput: Equatable, Sendable {
    public let usage: UInt32
    /// `NX_KEYTYPE_*`, from `SessionKeyMap.mediaKeyType(forUsage:)`.
    public let keyType: Int
    public let isDown: Bool

    public init(usage: UInt32, keyType: Int, isDown: Bool) {
        self.usage = usage
        self.keyType = keyType
        self.isDown = isDown
    }
}

/// Tracks only keys actually emitted by this runtime. Failure cleanup releases
/// that set, never a guessed list of every key on the user's keyboard.
public struct SessionOutputState: Sendable {
    public enum Failure: Error, Equatable {
        case unsupportedEvent(page: UInt32, usage: UInt32, value: UInt64)
        case repeatWithoutPress(usage: UInt32)
    }

    public private(set) var heldUsages: Set<UInt32> = []
    /// Consumer-page media keys currently down, released like keys on cleanup.
    public private(set) var heldMediaUsages: Set<UInt32> = []

    public init() {}

    /// A consumer-page event as the media output to post, or nil for a repeat
    /// (dropped: the system repeats a held media key on its own).
    public mutating func translateMedia(_ event: KanataHostBridgePassthruOutputEvent) throws -> SessionMediaOutput? {
        guard event.usagePage == SessionKeyMap.consumerPage,
              let keyType = SessionKeyMap.mediaKeyType(forUsage: event.usage), event.value <= 2
        else {
            throw Failure.unsupportedEvent(page: event.usagePage, usage: event.usage, value: event.value)
        }
        if event.value == 2 {
            guard heldMediaUsages.contains(event.usage) else { throw Failure.repeatWithoutPress(usage: event.usage) }
            return nil
        }
        if event.value == 0 {
            heldMediaUsages.remove(event.usage)
        } else {
            heldMediaUsages.insert(event.usage)
        }
        return SessionMediaOutput(usage: event.usage, keyType: keyType, isDown: event.value != 0)
    }

    public mutating func releaseAllMedia() -> [SessionMediaOutput] {
        heldMediaUsages.sorted().compactMap { usage in
            try? translateMedia(.init(value: 0, usagePage: SessionKeyMap.consumerPage, usage: usage)) ?? nil
        }
    }

    public var modifierFlags: UInt64 {
        heldUsages.reduce(0) { $0 | SessionKeyMap.modifierFlags(for: $1) }
    }

    public mutating func translate(
        _ event: KanataHostBridgePassthruOutputEvent
    ) throws -> SessionKeyOutput {
        guard event.usagePage == SessionKeyMap.keyboardPage,
              // Caps changes WindowServer's latch upstream of this tap. Even
              // a managed Caps input must never synthesize a Caps output.
              event.usage != 57,
              let code = SessionKeyMap.keyCode(forUsage: event.usage), event.value <= 2
        else {
            throw Failure.unsupportedEvent(page: event.usagePage, usage: event.usage, value: event.value)
        }
        if event.value == 2, !heldUsages.contains(event.usage) {
            throw Failure.repeatWithoutPress(usage: event.usage)
        }
        if event.value == 0 {
            heldUsages.remove(event.usage)
        } else {
            heldUsages.insert(event.usage)
        }
        return SessionKeyOutput(
            keyCode: code, isDown: event.value != 0,
            isRepeat: event.value == 2, flags: modifierFlags
        )
    }

    public mutating func releaseAll() -> [SessionKeyOutput] {
        // Release ordinary keys first while their output modifiers still apply.
        let usages = heldUsages.sorted {
            let lhs = SessionKeyMap.isModifier($0)
            let rhs = SessionKeyMap.isModifier($1)
            return lhs == rhs ? $0 < $1 : !lhs
        }
        return usages.compactMap { usage in
            try? translate(.init(value: 0, usagePage: SessionKeyMap.keyboardPage, usage: usage))
        }
    }
}
