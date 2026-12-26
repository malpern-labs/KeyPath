import AppKit

/// Tells a modifier pressed and released alone from one held for a chord, so
/// Control by itself can be recorded while Control-K still records as a chord.
struct LoneModifierCapture {
    private struct Modifier {
        let name: String
        let flag: NSEvent.ModifierFlags
        /// Device-dependent bit for this side (`NX_DEVICE…KEYMASK`).
        let side: UInt
        let otherSide: UInt
    }

    private static let modifiers: [UInt16: Modifier] = [
        54: Modifier(name: "rmet", flag: .command, side: 0x10, otherSide: 0x08),
        55: Modifier(name: "lmet", flag: .command, side: 0x08, otherSide: 0x10),
        56: Modifier(name: "lsft", flag: .shift, side: 0x02, otherSide: 0x04),
        58: Modifier(name: "lalt", flag: .option, side: 0x20, otherSide: 0x40),
        59: Modifier(name: "lctl", flag: .control, side: 0x01, otherSide: 0x2000),
        60: Modifier(name: "rsft", flag: .shift, side: 0x04, otherSide: 0x02),
        61: Modifier(name: "ralt", flag: .option, side: 0x40, otherSide: 0x20),
        62: Modifier(name: "rctl", flag: .control, side: 0x2000, otherSide: 0x01)
    ]

    private var held: Set<UInt16> = []
    private var candidate: UInt16?

    /// Returns the Kanata name once a single modifier has been pressed and released.
    /// Two modifiers pressed together give nil.
    mutating func flagsChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> String? {
        guard let modifier = Self.modifiers[keyCode] else { return nil }
        if Self.isDown(modifier, flags: flags) {
            candidate = held.isEmpty ? keyCode : nil
            held.insert(keyCode)
            return nil
        }
        held.remove(keyCode)
        guard candidate == keyCode else { return nil }
        candidate = nil
        return modifier.name
    }

    private static func isDown(_ modifier: Modifier, flags: NSEvent.ModifierFlags) -> Bool {
        guard flags.contains(modifier.flag) else { return false }
        // The shared flag stays set while the other side is held. Some synthesized
        // events carry no side at all; the shared flag is all there is then.
        let sides = flags.rawValue & (modifier.side | modifier.otherSide)
        return sides == 0 || sides & modifier.side != 0
    }
}
