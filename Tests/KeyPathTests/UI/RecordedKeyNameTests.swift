@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import Testing

@Suite("The name a recorded key is saved under")
@MainActor
struct RecordedKeyNameTests {
    private func name(_ code: Int64, _ modifiers: ModifierSet = []) -> String? {
        let press = KeyPress(baseKey: KeyboardCapture().keyCodeToString(code), modifiers: modifiers, keyCode: code)
        guard KeyboardCapture.canRecord(press) else { return nil }
        return KanataKeyConverter.knownKanataKey(KeyMappingFormatter.toKanataFormat(KeySequence(keys: [press], captureMode: .single)))
    }

    @Test("Every recorded key gets a name Kanata accepts, or is not recorded", arguments: [
        (Int64(115), "home"), (116, "pgup"), (117, "del"), (119, "end"), (121, "pgdn"), (106, "f16"), (0, "a"),
        (36, "ret"), (48, "tab"), (49, "spc"), (51, "bspc"), (53, "esc"), (57, "caps"), (76, "kprt"), (71, "nlck"), (75, "kp/"), (81, nil), (82, "kp0"), (92, "kp9"), (123, "left"),
        (54, "rmet"), (55, "lmet"), (56, "lsft"), (58, "lalt"), (59, "lctl"), (60, "rsft"), (61, "ralt"), (62, "rctl"),
        (64, "f17"), (79, "f18"), (80, "f19"), (10, "nubs"), (94, "ro"), (104, "kana"), (114, "help"), (200, nil)
    ] as [(Int64, String?)])
    func namesKeys(code: Int64, expected: String?) {
        #expect(name(code) == expected)
        #expect(name(code, .command) == expected.map { "M-" + $0 })
    }

    /// Control held before recording began, as when VoiceOver presses the button, then let go.
    @Test("A modifier's flags say whether it is pressed", arguments: [
        (Int64(59), UInt64(0x40001), true), (59, 0, false), (59, 0x40000, true), (59, 0x42000, false), (62, 0x42000, true),
        (57, 0x10000, nil)
    ] as [(Int64, UInt64, Bool?)])
    func modifierState(code: Int64, flags: UInt64, expected: Bool?) {
        #expect(KeyboardCapture.isDown(code, flags: flags) == expected)
    }

    @Test("Keycap words read as on a Mac keyboard", arguments: [("HOME", "home"), ("A", "A"), ("F16", "F16"), ("⌥", "⌥")])
    func keycapWords(label: String, shown: String) {
        #expect(MapperKeycapView.keycapWord(label) == shown)
    }
}
