import Foundation
import KeyPathRulesCore
@preconcurrency import XCTest

/// Exercise the generated aliases and paths in Kanata without using the
/// host keyboard, the UI, or wall-clock delays.
final class LeaderSequenceRuntimeTests: XCTestCase {
    private func output(
        _ key: String, _ script: String, mode: ContextHUDTriggerMode = .tapToToggle,
        withHomeRowAndChords: Bool = false,
        managedPaths: [SequenceDefinition] = [.navigationPreset],
        includeAllEvents: Bool = false
    ) async throws -> [String] {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        let nav = RuleCollection(
            name: "Navigation", summary: "", category: .navigation,
            mappings: [
                KeyMapping(input: "h", action: .keystroke(key: "left")),
                KeyMapping(input: "j", action: .keystroke(key: "down")),
            ], targetLayer: .navigation
        )
        let paths = RuleCollection(
            id: RuleCollectionIdentifier.sequences, name: "Sequences", summary: "", category: .productivity,
            mappings: [], configuration: .sequences(.init(sequences: managedPaths))
        )
        var rules = [nav, paths]
        if withHomeRowAndChords {
            let catalog = RuleCollectionCatalog().defaultCollections()
            var mods = try XCTUnwrap(catalog.first { $0.id == RuleCollectionIdentifier.homeRowMods })
            mods.isEnabled = true
            mods.configuration = .homeRowMods(HomeRowModsConfig(enabledKeys: ["f"], timing: TimingConfig(requirePriorIdleMs: 150)))
            var chord = try XCTUnwrap(catalog.first { $0.id == RuleCollectionIdentifier.backupCapsLock })
            chord.isEnabled = true
            rules += [mods, chord]
        }
        let config = try KanataConfiguration.generateFromCollections(
            rules,
            leaderKeyPreference: LeaderKeyPreference(key: key, targetLayer: .navigation, enabled: true),
            navActivationMode: mode, navHoldDelayMs: 300,
            sequences: HandwrittenSequences.read("(defvirtualkeys personal f4)\n(defseq personal (g p))")
        )
        if withHomeRowAndChords {
            XCTAssertTrue(config.contains("tap-hold-require-prior-idle 150"))
            XCTAssertTrue(config.contains("concurrent-tap-hold yes"))
        }
        let result = try await simulator.simulateRaw(simContent: script + " t:100", configPath: simulatorConfig(config))
        return result.events.compactMap { event -> String? in
            guard case let .output(_, action, key) = event else { return nil }
            if includeAllEvents { return "\(action.rawValue) \(key)" }
            return action == .press ? key : nil
        }
    }

    func testTapDedicatedLeaderStartsTreeAndHoldKeepsDirectNavigation() async throws {
        for leader in ["caps", "rctl", "ralt"] {
            let events = try await output(leader, """
            d:\(leader) u:\(leader) d:n u:n d:h u:h d:h u:h t:60
            d:\(leader) t:340 d:h t:20 u:h t:20 u:\(leader) t:50 d:h u:h
            """, mode: .holdToShow)
            XCTAssertEqual(events, ["left", "h", "left", "h"], leader)
        }
    }

    func testTypingLeaderKeepsTapsAndOverlappingTypingLiteral() async throws {
        for leader in ["spc", "tab", "grv"] {
            let events = try await output(leader, """
            d:\(leader) t:40 u:\(leader) t:350
            d:\(leader) t:40 d:n t:20 u:\(leader) t:20 u:n t:20 d:h t:10 u:h
            """)
            XCTAssertEqual(events, [leader, leader, "n", "h"], leader)
        }
    }

    func testBareHoldReleaseArmsEvenWhenAllFollowingKeysAreQueued() async throws {
        for leader in ["spc", "tab", "grv"] {
            let events = try await output(leader, """
            d:\(leader) t:340 u:\(leader) d:n u:n d:h u:h d:h u:h t:500
            d:\(leader) t:340 u:\(leader) d:g u:g d:p u:p
            """)
            XCTAssertEqual(events, ["left", "h", "f4"], leader)
        }
    }

    func testRepeatedDirectNavigationNeverArmsAnotherShortcutOnRelease() async throws {
        for mode in ContextHUDTriggerMode.allCases {
            let events = try await output("space", """
            d:spc t:340 d:h t:20 u:h t:20 d:j t:20 u:j u:spc d:n u:n d:h u:h
            """, mode: mode)
            XCTAssertEqual(events, ["left", "down", "n", "h"])
        }
    }

    func testTypingAndEnteringAPathBackToBackDoesNotRepeatTheLastSpace() async throws {
        let events = try await output("space", """
        d:spc t:40 u:spc t:40 d:spc t:340 u:spc d:n u:n d:h u:h t:400
        d:spc t:40 u:spc t:30 d:spc t:40 u:spc
        """)
        XCTAssertEqual(events, ["spc", "left", "spc", "spc"])
    }

    func testOneKeyModeAndOverlappingTapsKeepUpWithRepeatedPaths() async throws {
        for mode in ContextHUDTriggerMode.allCases {
            let events = try await output("rctl", """
            d:rctl t:30 d:n t:20 u:rctl t:10 u:n d:h u:h
            d:rctl u:rctl d:n u:n d:h u:h d:h u:h
            """, mode: mode)
            XCTAssertEqual(events, ["left", "left", "h"])
        }
        let events = try await output("rctl", "d:rctl t:350 u:rctl t:70 d:h u:h d:h u:h")
        XCTAssertEqual(events, ["left", "h"])
    }

    func testHomeRowPriorIdleAndConcurrentChordsDoNotStealLeader() async throws {
        let events = try await output("space", """
        d:j t:30 u:j t:10 d:spc t:350 u:spc d:n u:n d:h u:h t:100
        d:j t:30 u:j t:10 d:spc t:350 d:h u:h u:spc d:n u:n d:h u:h
        """, withHomeRowAndChords: true)
        XCTAssertEqual(events, ["j", "left", "j", "left", "n", "h"])
    }

    func testEmptyEditorLeavesExistingLeaderBehaviorAlone() async throws {
        let events = try await output("space", """
        d:spc t:350 u:spc t:50 d:h u:h d:n u:n d:h u:h
        """, managedPaths: [])
        XCTAssertEqual(events, ["left", "n", "h"])
    }

    func testPathEditsKeepHeldNavigationOtherLinksAndHandwrittenActionsIndependent() async throws {
        var edited = SequenceDefinition.navigationPreset
        edited.bindings = ["h": .perform(.keystroke(key: "right")), "j": .omit, "k": .original("j")]
        let other = SequenceDefinition(name: "Other", keys: ["o"], action: .activateLayer(.navigation))
        // K enters defsrc only for this link. It must still type normally
        // on the base layer, even immediately after the one-shot action.
        let events = try await output("rctl", """
        d:k u:k t:80
        d:rctl u:rctl d:n u:n d:h u:h t:80
        d:rctl u:rctl d:n u:n d:k u:k d:k u:k t:80
        d:rctl u:rctl d:n u:n d:j u:j t:80
        d:rctl u:rctl d:o u:o d:h u:h t:80
        d:rctl t:340 d:h t:20 u:h t:20 u:rctl t:80
        d:rctl u:rctl d:g u:g d:p u:p
        """, managedPaths: [edited, other])
        XCTAssertEqual(events, ["k", "right", "down", "k", "j", "left", "left", "f4"])
    }

    func testNamedGroupsResolveFastNestedActionsWithoutWaitingForTheHUD() async throws {
        let events = try await output("rctl", """
        d:rctl u:rctl d:w u:w d:t u:t d:2 u:2
        d:rctl u:rctl d:w u:w d:h u:h
        d:rctl u:rctl d:g u:g d:p u:p
        """, managedPaths: [
            .init(name: "Windows", keys: ["w"], action: .group),
            .init(name: "Thirds", keys: ["w", "t"], action: .group),
            .init(name: "Up", keys: ["w", "t", "2"], action: .perform(.keystroke(key: "up"))),
            .init(name: "Left", keys: ["w", "h"], action: .perform(.keystroke(key: "left"))),
        ])
        XCTAssertEqual(events, ["up", "left", "f4"])
    }

    func testHiddenKeysStaySilentWhileAnEarlierShiftIsHeld() async throws {
        let paths = [SequenceDefinition(name: "Next", keys: ["n", "p"], action: .perform(.keystroke(key: "right")))]
        for (input, result) in [
            ("d:n u:n d:p u:p", ["press right", "release right"]),
            ("d:n d:p t:40 u:n u:p", ["press right", "release right"]),
            ("d:g u:g d:p u:p", ["press f4", "release f4"]), // Handwritten
            ("d:n d:x u:x u:n", []),
            ("d:n d:esc u:esc u:n", []),
            ("d:n t:700 r:n u:n", []),
        ] {
            let events = try await output("rctl", """
            d:lsft t:10 d:rctl u:rctl \(input) t:10 d:n u:n u:lsft
            """, managedPaths: paths, includeAllEvents: true)
            XCTAssertEqual(events, ["press lsft"] + result + ["press n", "release n", "release lsft"], input)
        }
    }

    func testEditingChordsCanReuseSuppressedKeysWithoutModifyingTheNextLetter() async throws {
        // No idle time after each command. The last path still has C held
        // when the matcher consumes P.
        let events = try await output("rctl", """
        d:rctl u:rctl d:w u:w d:c u:c d:v u:v
        d:rctl u:rctl d:w u:w d:v u:v d:k u:k
        d:rctl u:rctl d:w u:w d:z u:z d:k u:k
        d:rctl u:rctl d:c d:p u:c u:p d:k u:k
        """, managedPaths: [
            .init(name: "Work", keys: ["w"], action: .group),
            .init(name: "Copy", keys: ["w", "c"], action: .perform(.keystroke(key: "M-c"))),
            .init(name: "Paste", keys: ["w", "v"], action: .perform(.keystroke(key: "M-v"))),
            .init(name: "Redo", keys: ["w", "z"], action: .perform(.keystroke(key: "M-S-z"))),
            .init(name: "Other Copy", keys: ["c", "p"], action: .perform(.keystroke(key: "M-c"))),
        ], includeAllEvents: true)
        XCTAssertEqual(events, [
            "press lmet", "press c", "release lmet", "release c", "press v", "release v",
            "press lmet", "press v", "release lmet", "release v", "press k", "release k",
            "press lmet", "press lsft", "press z", "release lmet", "release lsft", "release z", "press k", "release k",
            "press lmet", "press c", "release lmet", "release c", "press k", "release k",
        ])
    }

    func testTimeoutStartsWhenLeaderIsReleased() async throws {
        let events = try await output("space", """
        d:spc t:1200 u:spc t:300 d:n u:n d:h u:h t:300
        d:spc t:400 u:spc t:600 d:n u:n d:h u:h
        """)
        XCTAssertEqual(events, ["left", "n", "h"])
    }
}
