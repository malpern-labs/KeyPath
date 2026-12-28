import AppKit
@testable import KeyPathAppKit
import Testing

@Suite("Recording a modifier by itself")
struct LoneModifierCaptureTests {
    private static let none: NSEvent.ModifierFlags = []

    private static func flags(_ shared: NSEvent.ModifierFlags, _ sides: UInt = 0) -> NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: shared.rawValue | sides)
    }

    @Test("Each side records under its own name", arguments: [
        (UInt16(59), NSEvent.ModifierFlags.control, UInt(0x01), "lctl"), (62, .control, 0x2000, "rctl"),
        (56, .shift, 0x02, "lsft"), (60, .shift, 0x04, "rsft"),
        (58, .option, 0x20, "lalt"), (61, .option, 0x40, "ralt"),
        (55, .command, 0x08, "lmet"), (54, .command, 0x10, "rmet")
    ])
    func recordsOnRelease(keyCode: UInt16, shared: NSEvent.ModifierFlags, side: UInt, name: String) {
        var capture = LoneModifierCapture()
        #expect(capture.flagsChanged(keyCode: keyCode, flags: Self.flags(shared, side)) == nil)
        #expect(capture.flagsChanged(keyCode: keyCode, flags: Self.none) == name)
    }

    @Test("Every recorded key gets a name Kanata accepts, or is not recorded", arguments: [
        (UInt16(115), "home"), (116, "pgup"), (117, "del"), (119, "end"), (121, "pgdn"), (106, "f16"), (0, "a"),
        (200, nil)
    ] as [(UInt16, String?)])
    @MainActor func namesKeys(keyCode: UInt16, name: String?) {
        #expect(MapperViewModel.keyName(keyCode: keyCode, modifiers: []) == name)
        #expect(MapperViewModel.keyName(keyCode: keyCode, modifiers: .command) == name.map { "M-" + $0 })
    }

    @Test("Keycap words read as on a Mac keyboard", arguments: [("HOME", "home"), ("A", "A"), ("F16", "F16"), ("⌥", "⌥")])
    @MainActor func keycapWords(label: String, shown: String) {
        #expect(MapperKeycapView.keycapWord(label) == shown)
    }

    @Test("Events without side information still record")
    func recordsWithoutSideBits() {
        var capture = LoneModifierCapture()
        #expect(capture.flagsChanged(keyCode: 59, flags: .control) == nil)
        #expect(capture.flagsChanged(keyCode: 59, flags: Self.none) == "lctl")
    }

    @Test("Two modifiers together record nothing, in either release order")
    func ignoresTwoModifiers() {
        for releaseFirst in [UInt16(59), 56] {
            var capture = LoneModifierCapture()
            _ = capture.flagsChanged(keyCode: 59, flags: Self.flags(.control, 0x01))
            _ = capture.flagsChanged(keyCode: 56, flags: Self.flags([.control, .shift], 0x03))
            let remaining = releaseFirst == 59 ? Self.flags(.shift, 0x02) : Self.flags(.control, 0x01)
            #expect(capture.flagsChanged(keyCode: releaseFirst, flags: remaining) == nil)
            #expect(capture.flagsChanged(keyCode: releaseFirst == 59 ? 56 : 59, flags: Self.none) == nil)
        }
    }

    @Test("Releasing a modifier that was held when recording began records nothing")
    func ignoresAlreadyHeldModifier() {
        var capture = LoneModifierCapture()
        #expect(capture.flagsChanged(keyCode: 59, flags: Self.none) == nil)
    }

    @Test("Releasing one side while the other stays down is a release")
    func distinguishesSidesWhileOtherIsHeld() {
        var capture = LoneModifierCapture()
        _ = capture.flagsChanged(keyCode: 62, flags: Self.flags(.control, 0x2001))
        #expect(capture.flagsChanged(keyCode: 62, flags: Self.flags(.control, 0x01)) == "rctl")
    }
}
