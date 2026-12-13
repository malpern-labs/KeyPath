import Foundation
import KeyPathRulesCore

/// Pure mapping logic between the "Typing Feel" slider and raw `TimingConfig` values.
/// No UI — this is the bidirectional projection that lets a single slider control
/// tapWindow and holdDelay simultaneously.
public enum TypingFeelMapping {
    // MARK: - Feel Slider ↔ Raw Values

    /// Slider extremes (position 0.0 = "More Letters", 1.0 = "More Modifiers").
    /// Both ranges are 100ms so the default (200, 150) lands exactly at 0.5.
    private static let tapWindowRange = (min: 150, max: 250) // ms
    private static let holdDelayRange = (min: 100, max: 200) // ms

    /// Convert a slider position (0.0–1.0) to raw timing values.
    /// Position 0.0 ("More Letters"): tapWindow=250, holdDelay=200
    /// Position 0.5 (default): tapWindow=200, holdDelay=150
    /// Position 1.0 ("More Modifiers"): tapWindow=150, holdDelay=100
    public static func timingValues(forSliderPosition position: Double) -> (tapWindow: Int, holdDelay: Int) {
        let clamped = min(max(position, 0), 1)
        // Inverted: 0.0 maps to max (slow/forgiving), 1.0 maps to min (fast/aggressive)
        let tapWindow = Int(round(Double(tapWindowRange.max) - clamped * Double(tapWindowRange.max - tapWindowRange.min)))
        let holdDelay = Int(round(Double(holdDelayRange.max) - clamped * Double(holdDelayRange.max - holdDelayRange.min)))
        return (tapWindow, holdDelay)
    }

    /// Derive slider position from raw values. Returns `nil` if values don't lie on
    /// the linear curve (user edited in Expert mode → UI should show "Custom").
    public static func sliderPosition(tapWindow: Int, holdDelay: Int) -> Double? {
        let tapSpan = Double(tapWindowRange.max - tapWindowRange.min)
        let holdSpan = Double(holdDelayRange.max - holdDelayRange.min)

        guard tapSpan > 0, holdSpan > 0 else { return nil }

        let tapPosition = Double(tapWindowRange.max - tapWindow) / tapSpan
        let holdPosition = Double(holdDelayRange.max - holdDelay) / holdSpan

        // Both must be in range
        guard tapPosition >= -0.001, tapPosition <= 1.001,
              holdPosition >= -0.001, holdPosition <= 1.001
        else { return nil }

        // Both must agree (within rounding tolerance)
        guard abs(tapPosition - holdPosition) < 0.05 else { return nil }

        let average = (tapPosition + holdPosition) / 2
        return min(max(average, 0), 1)
    }

    /// Opposite-hand actions render only the hold timeout. A saved tap window
    /// from Off mode must neither move the thumb nor be overwritten.
    static func sliderPosition(for config: HomeRowModsConfig) -> Double? {
        let timing = config.timing
        if config.oppositeHandMode.usesTapWindow {
            return sliderPosition(tapWindow: timing.tapWindow, holdDelay: timing.holdDelay)
        }
        let range = holdDelayRange
        guard (range.min ... range.max).contains(timing.holdDelay) else { return nil }
        return Double(timing.holdDelay - range.min) / Double(range.max - range.min)
    }

    static func applySliderPosition(_ position: Double, to config: inout HomeRowModsConfig) {
        // Ordinary timeout activates a hold. Opposite-hand timeout emits
        // the letter, so a longer window gives the other hand more time.
        let values = timingValues(forSliderPosition: config.oppositeHandMode.isEnabled ? 1 - position : position)
        if config.oppositeHandMode.usesTapWindow {
            config.timing.tapWindow = values.tapWindow
        }
        config.timing.holdDelay = values.holdDelay
    }

    /// Dynamic helper text for the current slider position.
    public static func helperText(forSliderPosition position: Double) -> String {
        switch position {
        case 0 ..< 0.3:
            String(localized: "Favors fast typing. Longer window before a hold registers.")
        case 0.3 ..< 0.7:
            String(localized: "Balanced. Works well for most users.")
        case 0.7 ... 1.0:
            String(localized: "Modifiers trigger quickly. Best for shortcut-heavy workflows.")
        default:
            String(localized: "Balanced. Works well for most users.")
        }
    }

    // MARK: - Per-Finger Sensitivity

    /// Finger groups that pair left/right keys.
    public enum FingerGroup: String, CaseIterable, Sendable {
        case pinky
        case ring
        case middle
        case index

        /// The two canonical home-row keys for this finger group.
        public var keys: (left: String, right: String) {
            keys(topRow: false)
        }

        /// Keys for this finger, switching between home row and Vallack top row.
        public func keys(topRow: Bool) -> (left: String, right: String) {
            if topRow {
                switch self {
                case .pinky: return ("q", "o")
                case .ring: return ("w", "i")
                case .middle: return ("e", "u")
                case .index: return ("f", "j")
                }
            }
            switch self {
            case .pinky: return ("a", ";")
            case .ring: return ("s", "l")
            case .middle: return ("d", "k")
            case .index: return ("f", "j")
            }
        }

        public var displayName: String {
            rawValue.capitalized
        }
    }

    /// Whether the config uses Vallack top-row keys.
    public static func usesTopRow(_ enabledKeys: Set<String>) -> Bool {
        enabledKeys.contains(where: { HomeRowModsConfig.vallackTopRowKeys.contains($0) })
    }

    /// Read the current sensitivity offset for a finger group.
    /// Returns `nil` if the finger's keys have inconsistent tap vs hold offsets
    /// (i.e., left tap != left hold, or left != right).
    public static func fingerSensitivity(for finger: FingerGroup, in timing: TimingConfig, topRow: Bool = false, usesTapWindow: Bool = true) -> Int? {
        let (left, right) = finger.keys(topRow: topRow)
        let leftTap = timing.tapOffsets[left] ?? 0
        let leftHold = timing.holdOffsets[left] ?? 0
        let rightTap = timing.tapOffsets[right] ?? 0
        let rightHold = timing.holdOffsets[right] ?? 0

        guard leftHold == rightHold, !usesTapWindow || (leftTap == leftHold && rightTap == rightHold) else {
            return nil
        }
        return leftHold
    }

    /// Apply a uniform sensitivity offset to both keys in a finger group.
    /// Adjusts only the offsets used by the active mode. Range: 0–80ms.
    public static func applyFingerSensitivity(_ ms: Int, for finger: FingerGroup, to timing: inout TimingConfig, topRow: Bool = false, usesTapWindow: Bool = true) {
        let clamped = min(max(ms, 0), 80)
        let (left, right) = finger.keys(topRow: topRow)

        for key in [left, right] {
            let offset = clamped == 0 ? nil : clamped
            if usesTapWindow {
                timing.tapOffsets[key] = offset
            }
            timing.holdOffsets[key] = offset
        }
    }
}
