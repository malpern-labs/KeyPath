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
        "Sources/KeyPathAppKit/UI/Help/HelpBrowserView.swift": (1, "opens a topic by its number"),
        "Sources/KeyPathAppKit/UI/Rules/AutoShiftCollectionView.swift": (1, "a typing test"),
        "Sources/KeyPathAppKit/UI/Rules/HomeRowPractice.swift": (1, "a typing test"),
        "Sources/KeyPathAppKit/UI/Rules/KeyPathTour.swift": (2, "moves through the tour"),
        "Sources/KeyPathAppKit/UI/Rules/LeaderTreeCommand.swift": (1, "one key of a Leader shortcut, typed into a focused box"),
        "Sources/KeyPathAppKit/UI/Rules/SequencesModalView.swift": (1, "practice for a Leader shortcut"),
        "Sources/KeyPathAppKit/UI/Rules/SequencesModalView+Outline.swift": (1, "moves through the list"),
        "Sources/KeyPathAppKit/UI/Settings/GlobalShortcutsSettings.swift": (1, "records a shortcut for KeyPath itself, not a rule"),
        "Sources/KeyPathAppKit/UI/Simulator/SimulatorView.swift": (1, "plays keys in the simulator"),
        "Sources/KeyPathAppKit/UI/Simulator/SimulatorViewModel.swift": (1, "plays keys in the simulator")
    ]

    func testOnlyTheSharedRecorderRecordsAKey() throws {
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [
            #"add(Local|Global)MonitorForEvents\((?!matching: \.scrollWheel)"#, #"\btapCreate\("#,
            // Not `.onKeyPress(.escape)`, which takes one key it names.
            #"\boverride func (keyDown|performKeyEquivalent)\("#, #"\.onKeyPress(\((?!\.)| \{)"#
        ])
        let found = Dictionary(grouping: lines) { String($0.prefix { $0 != ":" }) }
        for file in Set(found.keys).union(Self.listeners.keys).sorted() {
            XCTAssertEqual(found[file]?.count ?? 0, Self.listeners[file]?.count ?? 0,
                           "\(file) listens for keys. Record with recordOneKey, or say why not here.")
        }
    }

    /// The Mapper has one recorder, made in one place.
    func testTheMapperMakesItsRecorderOnce() throws {
        let made = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [#"\bKeyboardCapture(\.init)?\("#])
        XCTAssertEqual(made.count, 2, "recorder() in the Mapper, and the emergency stop in App.swift.\n\(made.joined(separator: "\n"))")
    }

    /// Dropping what was typed is for a choice that replaces it. Views have one: removing the row being recorded.
    func testViewsKeepWhatWasTyped() throws {
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources/KeyPathAppKit/UI/Overlay"), patterns: [
            #"endRecordings\(replacing"#, #"\.keyboardCapture = "#, #"viewModel\.finish\(\."#
        ])
        XCTAssertEqual(lines.count, 1, lines.joined(separator: "\n"))
    }

    /// A recording ends by `endRecordings()`, which keeps what was typed, or `cancelRecordings()`, which does not.
    /// When each screen chose which parts to stop, a key already typed was lost or a recording was left running.
    func testRecordingsEndInOnePlace() throws {
        let allowed: [String: (Int, String)] = [
            "MapperViewModel+CaptureManagement.swift": (12, "the one place, and the recorders it gives out"),
            "KeyChange.swift": (1, "its own question, when it is answered or cancelled"),
            "MapperViewModel.swift": (1, "Escape while recording a combo"),
            "MapperViewModel+BehaviorRows.swift": (1, "Escape while recording a Hold"),
            "OverlayMapperSection+Lifecycle.swift": (1, "Escape")
        ]
        let ends = #"\.stopCapture\(|\bendOneKeyRecording\(|\bcancelRecordings\("#
        let lines = try ["Mapper", "Overlay"].flatMap {
            try LintScanner.matchingLines(under: LintScanner.path("Sources/KeyPathAppKit/UI/\($0)"), patterns: [ends])
        }.filter { !$0.contains("func ") }
        let found = Dictionary(grouping: lines) { line in
            String(line.prefix { $0 != ":" }.split(separator: "/").last ?? "")
        }
        for file in Set(found.keys).union(allowed.keys).sorted() {
            XCTAssertEqual(found[file]?.count ?? 0, allowed[file]?.0 ?? 0,
                           "\(file) ends a recording itself. Call endRecordings().\n\(found[file]?.joined(separator: "\n") ?? "")")
        }
    }
}
