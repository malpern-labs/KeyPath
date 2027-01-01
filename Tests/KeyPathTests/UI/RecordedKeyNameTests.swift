@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import Testing

@Suite("The name a recorded key is saved under")
@MainActor
struct RecordedKeyNameTests {
    private func name(_ code: Int64, _ modifiers: ModifierSet = []) -> String? {
        let press = KeyPress(baseKey: KeyboardCapture().keyCodeToString(code), modifiers: modifiers, keyCode: code)
        return KanataKeyConverter.knownKanataKey(KeyMappingFormatter.toKanataFormat(KeySequence(keys: [press], captureMode: .single)))
    }

    @Test("Every recorded key gets a name Kanata accepts, or is not recorded", arguments: [
        (Int64(115), "home"), (116, "pgup"), (117, "del"), (119, "end"), (121, "pgdn"), (106, "f16"), (0, "a"),
        (36, "ret"), (48, "tab"), (49, "spc"), (51, "bspc"), (53, "esc"), (57, "caps"), (76, "kprt"), (71, "nlck"), (75, "kp/"), (81, nil), (82, "kp0"), (92, "kp9"), (123, "left"),
        (54, "rmet"), (55, "lmet"), (56, "lsft"), (58, "lalt"), (59, "lctl"), (60, "rsft"), (61, "ralt"), (62, "rctl"),
        (200, nil)
    ] as [(Int64, String?)])
    func namesKeys(code: Int64, expected: String?) {
        #expect(name(code) == expected)
        #expect(name(code, .command) == expected.map { "M-" + $0 })
    }

    @Test("Keycap words read as on a Mac keyboard", arguments: [("HOME", "home"), ("A", "A"), ("F16", "F16"), ("⌥", "⌥")])
    func keycapWords(label: String, shown: String) {
        #expect(MapperKeycapView.keycapWord(label) == shown)
    }
}
