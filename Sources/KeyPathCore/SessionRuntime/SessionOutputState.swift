import Foundation

/// Observes only physical Shift transitions after the worker has excluded its
/// own output and other apps' injected events. Aggregate Shift and home-row
/// modifier outputs cannot establish a physical press.
public struct SessionPhysicalShiftTrigger: Sendable {
    private var held: Set<UInt16> = []

    public init() {}

    public mutating func receive(keyCode: UInt16, isFlagsChanged: Bool, flags: UInt64) -> Bool {
        guard isFlagsChanged, keyCode == 56 || keyCode == 60 else { return false }
        // A release can disappear when a keyboard disconnects. Device flags
        // may revoke a tracked side, but only that side's own event can add it.
        if flags & SessionKeyMap.deviceModifierFlag(for: 225) == 0 { held.remove(56) }
        if flags & SessionKeyMap.deviceModifierFlag(for: 229) == 0 { held.remove(60) }
        let wasBothDown = held.count == 2
        let usage: UInt32 = keyCode == 56 ? 225 : 229
        if flags & SessionKeyMap.deviceModifierFlag(for: usage) != 0 {
            held.insert(keyCode)
        } else {
            held.remove(keyCode)
        }
        return !wasBothDown && held.count == 2
    }
}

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
    /// Replays to drop, by usage, in order: true for a press, false for a release.
    private var expected: [UInt32: [Bool]] = [:]

    public init() {}

    public var expectsReplays: Bool {
        !expected.isEmpty
    }

    /// Decide, before the engine receives it, whether a physical modifier
    /// transition also passes natively. `owners` counts engine states emitting
    /// the modifier, -1 when the running config does not emit it as itself,
    /// nil when unknown. `engineSettled` means nothing is in flight that it
    /// could overtake; `engineHolds` means the output ledger holds it.
    public mutating func passNatively(
        usage: UInt32, isDown: Bool, owners: Int?, engineSettled: Bool, engineHolds: Bool
    ) -> Bool {
        if isDown {
            guard expected[usage] == nil, owners == 0, engineSettled else { return false }
            pressed.insert(usage)
            expected[usage] = [true]
            return true
        }
        guard pressed.remove(usage) != nil else { return false }
        // A quick tap, or a press the engine never replayed (a reload made the
        // key a hold): the hardware release must reach the system too.
        if expected[usage] == [true] {
            expected[usage] = [true, false]
            return true
        }
        // The engine never emitted the press, so only the native route releases it.
        guard engineHolds else { return true }
        // Another owner keeps it down, or a key is in flight: the engine decides.
        guard expected[usage] == nil, owners == 1, engineSettled else { return false }
        expected[usage] = [false]
        return true
    }

    /// Whether an engine output is the replay of a passed hardware event.
    public mutating func dropsReplay(usage: UInt32, isDown: Bool) -> Bool {
        guard var owed = expected[usage], owed.first == isDown else { return false }
        owed.removeFirst()
        expected[usage] = owed.isEmpty ? nil : owed
        return true
    }

    /// What the system holds now. The ledger only learns of a passed event from
    /// its replay, so two modifiers released at once would otherwise report the
    /// first as still held, and nothing would correct it until the next key.
    public func systemHolds(_ ledger: Set<UInt32>) -> Set<UInt32> {
        expected.reduce(into: ledger) { held, replay in
            if replay.value.last == true { held.insert(replay.key) } else { held.remove(replay.key) }
        }
    }

    /// Replays still owed, with the next direction expected per usage.
    public var pendingReplays: [(usage: UInt32, owed: [Bool])] {
        expected.map { ($0.key, $0.value) }
    }

    /// Stop waiting for replays the engine has moved past without emitting.
    public mutating func expireReplays(usage: UInt32) {
        expected[usage] = nil
    }

    /// Whether, with the engine settled and its output drained, owed replays
    /// can no longer come: the config no longer emits the key as itself, or
    /// the engine already shows the owed transition processed.
    public static func replaysAreStale(owed: [Bool], owners: Int) -> Bool {
        if owners < 0 { return true }
        switch owed {
        case [true]: return owners > 0
        case [false]: return owners == 0
        default: return false
        }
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
