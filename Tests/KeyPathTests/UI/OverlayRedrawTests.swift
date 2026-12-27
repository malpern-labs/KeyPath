import AppKit
@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI
import XCTest

/// How much the overlay draws, counted instead of timed, so the answer is the
/// same on every Mac. Drawing every key on every press cost 55 ms a key.
@MainActor
final class OverlayRedrawTests: XCTestCase {
    @MainActor
    @Observable
    final class Keyboard {
        let liveKeys = LiveKeyStates()
        var layer = "base"
        var map: [UInt16: LayerKeyInfo] = [:]
        var emphasized: Set<UInt16> = []
    }

    private struct Harness: View {
        let keyboard: Keyboard

        var body: some View {
            OverlayKeyboardView(
                layout: .macBookUS, keymap: .qwertyUS, includeKeymapPunctuation: false,
                currentLayerName: keyboard.layer, layerKeyMap: keyboard.map, liveKeys: keyboard.liveKeys,
                emphasizedKeyCodes: keyboard.emphasized,
                // New closures on every pass, as the overlay's own view passes them.
                onKeyClick: { _, _ in }, onKeyRemap: { _, _ in }, onKeyReset: { _ in }
            )
            .frame(width: 900, height: 340)
        }
    }

    func testAPressDrawsOneKeyAndALayerChangeDrawsEachKeyOnce() throws {
        let fixture = try IsolatedPreferenceDefaults()
        let preferences = PreferencesService(leaderDefaults: fixture.defaults, defaults: fixture.defaults)
        let probe = OverlayRedrawProbe()
        let keyboard = Keyboard()
        let host = NSHostingView(rootView: Harness(keyboard: keyboard)
            .environment(\.overlayRedrawProbe, probe)
            .environment(\.services, ServiceContainer(preferences: preferences)))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 340)
        func drawn(after change: () -> Void) -> [UInt16: Int] {
            host.layoutSubtreeIfNeeded()
            probe.reset()
            change()
            host.layoutSubtreeIfNeeded()
            return probe.counts
        }
        let keyCount = PhysicalLayout.macBookUS.keys.count
        XCTAssertEqual(drawn {}.count, 0, "nothing draws while nothing changes")

        XCTAssertEqual(drawn { keyboard.liveKeys.update(from: [0: .init(isPressed: true)]) }, [0: 1], "press")
        XCTAssertEqual(drawn { keyboard.liveKeys.update(from: [:]) }, [0: 1], "release")
        XCTAssertEqual(drawn { keyboard.emphasized = [4] }, [4: 1], "a highlight draws its key")

        let layer = drawn {
            keyboard.layer = "nav"
            keyboard.map = [4: .mapped(displayLabel: "←", outputKey: "left", outputKeyCode: 123)]
        }
        XCTAssertEqual(layer.values.max(), 1, "a layer change draws no key twice")
        XCTAssertLessThanOrEqual(layer.count, keyCount)
        XCTAssertGreaterThan(layer.count, 0)

        // The same layer again, with one key changed, draws that key alone.
        XCTAssertEqual(
            drawn { keyboard.map = [4: .mapped(displayLabel: "→", outputKey: "right", outputKeyCode: 124)] },
            [4: 1], "one changed mapping"
        )
    }
}
