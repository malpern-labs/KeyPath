import Foundation

/// Caps Word: after the trigger, letters type in capitals until a key outside
/// the keep-going set, or a pause, ends it (#178).
public struct CapsWordOptions: Codable, Equatable, Sendable {
    public static let timeoutRangeMs = 1000 ... 10000
    public static let defaultTimeoutMs = 3000
    /// The tap choice in Caps Lock Remap that runs Caps Word.
    public static let tapOutput = "caps-word"
    public static let tapPreset = SingleKeyPreset(
        output: tapOutput,
        label: "⇪ Caps Word",
        description: "Type ONE WORD in capitals. It turns itself off.",
        icon: "textformat.size.larger"
    )

    /// Idle time that ends Caps Word. Typing restarts the timer.
    public var timeoutMs: Int
    /// Hyphens become underscores, for names like MAX_RETRY_COUNT. When off, `-` stays `-`
    /// and does not end Caps Word.
    public var underscoreForHyphen: Bool
    /// Optional independent trigger. Only the physical left and right Shift count.
    public var bothShiftTrigger: Bool
    package struct TapRestoration: Codable, Equatable, Sendable {
        package var output: String?
        package var wasEnabled: Bool

        package init(output: String?, wasEnabled: Bool) {
            self.output = output
            self.wasEnabled = wasEnabled
        }
    }

    package var tapRestoration: TapRestoration?
    public static let physicalShiftVirtualKey = "kp-physical-both-shift-caps-word"

    public init(timeoutMs: Int = CapsWordOptions.defaultTimeoutMs, underscoreForHyphen: Bool = true, bothShiftTrigger: Bool = false) {
        self.timeoutMs = timeoutMs
        self.underscoreForHyphen = underscoreForHyphen
        self.bothShiftTrigger = bothShiftTrigger
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timeoutMs = try container.decodeIfPresent(Int.self, forKey: .timeoutMs) ?? Self.defaultTimeoutMs
        underscoreForHyphen = try container.decodeIfPresent(Bool.self, forKey: .underscoreForHyphen) ?? true
        bothShiftTrigger = try container.decodeIfPresent(Bool.self, forKey: .bothShiftTrigger) ?? false
        tapRestoration = try container.decodeIfPresent(TapRestoration.self, forKey: .tapRestoration)
    }

    private static let letters = "abcdefghijklmnopqrstuvwxyz".map(String.init)
    /// Keys that keep Caps Word on without being shifted. Both Shifts are here:
    /// a held Shift would otherwise end Caps Word the moment it starts.
    private static let keepGoing = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0",
                                    "kp0", "kp1", "kp2", "kp3", "kp4", "kp5", "kp6", "kp7", "kp8", "kp9",
                                    "bspc", "del", "up", "down", "left", "rght", "lsft", "rsft"]

    /// The Kanata action. A toggle, so pressing the trigger again ends it early.
    public var kanataAction: String {
        let timeout = min(max(timeoutMs, Self.timeoutRangeMs.lowerBound), Self.timeoutRangeMs.upperBound)
        let shifted = Self.letters + (underscoreForHyphen ? ["min"] : [])
        let kept = Self.keepGoing + (underscoreForHyphen ? [] : ["min"])
        return "(caps-word-custom-toggle \(timeout) (\(shifted.joined(separator: " "))) (\(kept.joined(separator: " "))))"
    }
}

public extension RuleCollection {
    /// Backup Caps Lock can also use a double-tap of Esc, which leaves both Shifts to Caps Word.
    var turnsOnCapsLockWithBothShifts: Bool {
        isEnabled && id == RuleCollectionIdentifier.backupCapsLock && mappings.contains { $0.input == "lsft rsft" }
    }
}
