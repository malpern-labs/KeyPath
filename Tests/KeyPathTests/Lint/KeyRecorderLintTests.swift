import Foundation
import XCTest

/// A person's key is recorded by `KeyboardCapture`, which ends when they go to another app.
/// Hold once had a listener of its own, with its own list of key names and its own rules for ending.
/// Each listener here only reacts to keys. Add one with its reason, or use `MapperViewModel.recordOneKey`.
final class KeyRecorderLintTests: XCTestCase {
    private static let listeners: [String: (count: Int, reason: String)] = [
        "Sources/KeyPathAppKit/Services/KeyboardCapture/KeyboardCapture.swift": (4, "the recorder"),
        "Sources/KeyPathAppKit/Services/KeyboardCapture/ObservingEventTap.swift": (1, "watches for the emergency stop"),
        "Sources/KeyPathAppKit/Services/KindaVim/VimSequenceObserver.swift": (1, "shows Vim keys as they are typed"),
        "Sources/KeyPathAppKit/Services/SessionRuntime/SessionRuntimeWorker.swift": (1, "the engine's own input"),
        "Sources/KeyPathAppKit/UI/ContextHUD/ContextHUDController+Window.swift": (3, "closes the panel"),
        "Sources/KeyPathAppKit/UI/Overlay/HideHintWindowController.swift": (2, "notices the hide shortcut"),
        "Sources/KeyPathAppKit/UI/Overlay/LiveKeyboardOverlayView+Header.swift": (1, "a menu's shortcuts"),
        "Sources/KeyPathAppKit/UI/Overlay/OverlayKeyboardView.swift": (1, "shows modifiers as they are held"),
        "Sources/KeyPathAppKit/UI/Overlay/Popover/WindowAnchoredPopover.swift": (2, "closes the popover"),
        "Sources/KeyPathAppKit/UI/Rules/AutoShiftCollectionView.swift": (1, "a typing test"),
        "Sources/KeyPathAppKit/UI/Settings/GlobalShortcutsSettings.swift": (1, "records a shortcut for KeyPath itself, not a rule"),
        "Sources/KeyPathAppKit/UI/Simulator/SimulatorViewModel.swift": (1, "plays keys in the simulator")
    ]

    func testOnlyTheSharedRecorderRecordsAKey() throws {
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [
            #"add(Local|Global)MonitorForEvents\((?!matching: \.scrollWheel)"#, #"\btapCreate\("#
        ])
        let found = Dictionary(grouping: lines) { String($0.prefix { $0 != ":" }) }
        for file in Set(found.keys).union(Self.listeners.keys).sorted() {
            XCTAssertEqual(found[file]?.count ?? 0, Self.listeners[file]?.count ?? 0,
                           "\(file) listens for keys. Record with recordOneKey, or say why not here.")
        }
    }

    /// The Mapper has one recorder, made in one place.
    func testTheMapperMakesItsRecorderOnce() throws {
        let made = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [#"\bKeyboardCapture\("#])
        XCTAssertEqual(made.count, 2, "recorder() in the Mapper, and the emergency stop in App.swift.\n\(made.joined(separator: "\n"))")
    }
}
