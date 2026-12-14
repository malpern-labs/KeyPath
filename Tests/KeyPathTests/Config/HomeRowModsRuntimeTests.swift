@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

final class HomeRowModsRuntimeTests: XCTestCase {
    private func catalogCollection() throws -> RuleCollection {
        try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first {
            $0.id == RuleCollectionIdentifier.homeRowMods
        })
    }

    func testStartingSetsMatchPhysicalMappingsAndLayoutLabels() {
        XCTAssertEqual(HomeRowSetup.command.labels(in: .qwertyUS), "F J")
        XCTAssertEqual(HomeRowSetup.shortcuts.labels(in: .qwertyUS), "S D F J K L")
        XCTAssertEqual(HomeRowSetup.full.labels(in: .qwertyUS), "A S D F J K L ;")
        XCTAssertEqual(HomeRowSetup.command.labels(in: .colemak), "T N")
        XCTAssertEqual(HomeRowSetup.shortcuts.labels(in: .colemak), "R S T N E I")
        for setup in HomeRowSetup.allCases {
            let config = setup.applying(to: HomeRowModsConfig())
            let mappings = KanataConfiguration.generateHomeRowModsMappings(from: config)
            XCTAssertEqual(Set(mappings.map(\.input)), Set(setup.keys.map { KanataKeyConverter.convertToKanataKey($0) }))
        }
    }

    func testStartingSetsRetainOverridesAndOnlyFillMissingAssignmentsWhenNeeded() {
        var custom = HomeRowModsConfig(modifierAssignments: HomeRowModsConfig.gacsWindows)
        custom.timing.holdOffsets = ["a": 40, "k": 10]
        custom.timing.tapAgainToRepeat = true
        custom.timing.requirePriorIdleMs = 0
        custom.oppositeHandMode = .release
        custom.layerAssignments["s"] = "symbols"
        let pair = HomeRowSetup.command.applying(to: custom)
        XCTAssertNotEqual(HomeRowSetup.command.title(for: pair), HomeRowSetup.command.title(for: HomeRowModsConfig()))
        XCTAssertEqual(HomeRowSetup.full.applying(to: HomeRowSetup.shortcuts.applying(to: pair)), custom)
        var sparse = pair
        sparse.modifierAssignments["k"] = nil
        XCTAssertEqual(HomeRowSetup.shortcuts.applying(to: sparse).modifierAssignments["k"], "ralt")
        XCTAssertFalse(HomeRowSetup.supports(.vallackDefault))
        XCTAssertFalse(HomeRowSetup.supports(HomeRowModsConfig(holdMode: .layers)))
    }

    func testPreviewMatchesGeneratedDefaultBindings() throws {
        let config = try XCTUnwrap(catalogCollection().configuration.homeRowModsConfig)
        let mappings = KanataConfiguration.generateHomeRowModsMappings(from: config)
        let bindings = PackRegistry.homeRowMods.bindings
        XCTAssertEqual(bindings.map(\.input), ["a", "s", "d", "f", "j", "k", "l", "scln"])
        XCTAssertEqual(bindings.count, mappings.count)
        for binding in bindings {
            let key = KanataKeyConverter.convertToKanataKey(binding.input)
            let mapping = try XCTUnwrap(mappings.first { $0.input == key })
            guard case let .dualRole(behavior)? = mapping.behavior else {
                return XCTFail("Expected dual role for \(key)")
            }
            XCTAssertEqual(binding.output, binding.input)
            XCTAssertEqual(behavior.tapAction, .keystroke(key: key))
            let modifier = try XCTUnwrap(binding.holdOutput)
            XCTAssertEqual(behavior.holdAction, .keystroke(key: modifier), key)
        }
    }

    func testTimingSliderMatchesCatalogAndPreservesCustomValues() throws {
        let config = try XCTUnwrap(catalogCollection().configuration.homeRowModsConfig)
        let pack = PackRegistry.homeRowMods
        let setting = try XCTUnwrap(pack.quickSettings.first { $0.id == "holdTimeout" })
        switch setting.kind {
        case let .slider(value, minimum, maximum, step, _):
            XCTAssertEqual(value, config.timing.holdDelay)
            XCTAssertTrue((minimum ... maximum).contains(value))
            XCTAssertEqual(step, 10)
            XCTAssertEqual((value - minimum) % 10, 0)
        }
        let custom = ["holdTimeout": 175]
        XCTAssertEqual(pack.resolvedQuickSettings(overrides: custom), custom)
    }

    func testDefaultOnPressShortcuts() async throws {
        try await checkShortcuts(mode: .press)
    }

    func testOnReleaseShortcuts() async throws {
        try await checkShortcuts(mode: .release)
    }

    func testOppositeHandSliderFavorsLettersOnLeftAndCopyOnRight() async throws {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        for mode in [OppositeHandMode.press, .release] {
            var collection = try catalogCollection()
            var settings = try XCTUnwrap(collection.configuration.homeRowModsConfig)
            settings.oppositeHandMode = mode
            collection.isEnabled = true
            for (position, expected) in [(0.0, "↓j ↓c ↑c ↑j"), (1.0, "↓rmet ↓c ↑c ↑rmet")] {
                TypingFeelMapping.applySliderPosition(position, to: &settings)
                collection.configuration = .homeRowMods(settings)
                let config = try simulatorConfig(KanataConfiguration.generateFromCollections([collection]))
                // C starts after the short window and ends before the long one.
                let script = "t:300 d:j t:140 d:c t:25 u:c t:10 u:j t:300"
                let result = try await simulator.simulateRaw(simContent: script, configPath: config)
                let output = result.events.compactMap { event -> String? in
                    guard case let .output(_, action, key) = event else { return nil }
                    return "\(action.symbol)\(key)"
                }.joined(separator: " ")
                XCTAssertEqual(output, expected, "\(mode) at \(position)")
            }
        }
    }

    func testRepeatIsOptInAndIndependentOfOtherTimingSettings() throws {
        var settings = HomeRowModsConfig()
        let defaults = try JSONEncoder().encode(settings)
        XCTAssertFalse(String(decoding: defaults, as: UTF8.self).contains("tapAgainToRepeat"))
        XCTAssertFalse(try JSONDecoder().decode(HomeRowModsConfig.self, from: defaults).timing.tapAgainToRepeat)

        settings.timing.tapAgainToRepeat = true
        settings.timing.tapWindow = 270
        settings.timing.quickTapEnabled = true
        settings.timing.quickTapTermMs = 15
        settings.timing.holdDelay = 175
        let saved = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(HomeRowModsConfig.self, from: saved), settings)

        for mode in [OppositeHandMode.off, .press, .release] {
            settings.oppositeHandMode = mode
            let mapping = try XCTUnwrap(KanataConfiguration.generateHomeRowModsMappings(from: settings).first { $0.input == "j" })
            let rendered = KanataBehaviorRenderer.render(mapping)
            switch mode {
            case .off:
                XCTAssertEqual(rendered, "(tap-hold-press 285 175 j rmet)")
            case .press:
                XCTAssertEqual(rendered, "(tap-hold-opposite-hand 175 j rmet (tap-repress-timeout 200))")
            case .release:
                XCTAssertEqual(rendered, "(tap-hold-opposite-hand-release 175 j rmet (tap-repress-timeout 200))")
            }
        }
    }

    func testRepeatWindowControlsWhenSecondLetterGoesDown() async throws {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        for mode in [OppositeHandMode.press, .release] {
            var collection = try catalogCollection()
            var settings = try XCTUnwrap(collection.configuration.homeRowModsConfig)
            collection.isEnabled = true
            settings.oppositeHandMode = mode
            for enabled in [false, true] {
                settings.timing.tapAgainToRepeat = enabled
                collection.configuration = .homeRowMods(settings)
                let generated = KanataConfiguration.generateFromCollections([collection])
                XCTAssertEqual(generated.contains("tap-repress-timeout"), enabled)
                let config = try simulatorConfig(generated)
                // All gaps clear the 150 ms typing guard. The 20 ms tap plus
                // the gap places the second press on either side of 200 ms.
                for gap in [165, 179, 180, 181, 205] {
                    let script = "t:300 d:j t:20 u:j t:\(gap) d:j t:400 u:j t:300"
                    let result = try await simulator.simulateRaw(simContent: script, configPath: config)
                    let output = result.events.filter { if case .output = $0 { true } else { false } }
                    let context = "\(mode), repeat \(enabled), gap \(gap)"
                    XCTAssertEqual(output.map(\.displayDescription), ["↓j", "↑j", "↓j", "↑j"], context)
                    guard output.count == 4 else { continue }
                    // macOS handles auto-repeat while the second letter stays down.
                    let duration = Int(output[3].timestamp) - Int(output[2].timestamp)
                    let expected = enabled && gap + 20 < 200 ? 400 : 250
                    XCTAssertEqual(duration, expected, accuracy: 2, context)
                }
            }
        }
    }

    func testRepeatLeavesDifferentKeyRollsAndShortcutsIntact() async throws {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        for mode in [OppositeHandMode.press, .release] {
            var collection = try catalogCollection()
            var settings = try XCTUnwrap(collection.configuration.homeRowModsConfig)
            settings.oppositeHandMode = mode
            settings.timing.tapAgainToRepeat = true
            settings.timing.requirePriorIdleMs = 0
            collection.configuration = .homeRowMods(settings)
            collection.isEnabled = true
            let config = try simulatorConfig(KanataConfiguration.generateFromCollections([collection]))
            // Start with a tap inside the repeat window, then use a different key.
            let cases = [
                ("d:f t:30 d:c t:25 u:c t:10 u:f", "↓f ↓c ↑c ↑f"),
                ("d:j t:30 d:c t:25 u:c t:10 u:j", "↓rmet ↓c ↑c ↑rmet"),
                ("d:j t:30 d:c t:25 u:j t:10 u:c", mode == .press ? "↓rmet ↓c ↑rmet ↑c" : "↓j ↓c ↑j ↑c")
            ]
            for (roll, expected) in cases {
                let script = "t:300 d:s t:25 u:s t:40 \(roll) t:300"
                let result = try await simulator.simulateRaw(simContent: script, configPath: config)
                let output = result.events.compactMap { event -> String? in
                    guard case .output = event else { return nil }
                    return event.displayDescription
                }.joined(separator: " ")
                XCTAssertEqual(output, "↓s ↑s \(expected)", "\(mode), \(roll)")
            }
        }
    }

    func testShiftOnlyChangeEnablesPackResetAndRestoresDefault() {
        let baseline = HomeRowModsConfig()
        var mods = baseline
        mods.shiftPause = .disabled
        XCTAssertTrue(mods.hasCustomTiming(comparedTo: baseline))
        mods.resetTiming(to: baseline)
        XCTAssertFalse(mods.hasCustomTiming(comparedTo: baseline))
        XCTAssertEqual(mods, baseline)
    }

    func testShiftPauseFollowsAssignment() throws {
        var mods = HomeRowModsConfig(enabledKeys: ["f"], modifierAssignments: ["f": "rsft"], timing: TimingConfig(requirePriorIdleMs: 150))
        mods.shiftPause = .shorter
        let decoded = try JSONDecoder().decode(HomeRowModsConfig.self, from: JSONEncoder().encode(mods))
        XCTAssertEqual(decoded.priorIdleOverride(for: "f", fallback: 150), 75)
        mods.holdMode = .layers
        XCTAssertEqual(mods.priorIdleOverride(for: "f", fallback: 150), 150)
        mods.holdMode = .modifiers
        mods.timing.requirePriorIdleMs = 1
        XCTAssertEqual(mods.priorIdleOverride(for: "f", fallback: nil), 1)
        mods.timing.requirePriorIdleMs = 0
        XCTAssertNil(mods.priorIdleOverride(for: "f", fallback: nil))
    }

    func testShiftPauseDuringTyping() async throws {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        for (mode, delay) in [(OppositeHandMode.press, 150), (.release, 150), (.release, 250)] {
            for (pause, idle) in [(HomeRowShiftPause.standard, 150), (.shorter, 75), (.disabled, 0)] {
                var mods = HomeRowModsConfig(enabledKeys: ["a", "j"], timing: TimingConfig(requirePriorIdleMs: 150))
                mods.shiftPause = pause
                mods.oppositeHandMode = mode
                mods.timing.holdDelay = delay
                let collection = RuleCollection(name: "Mods", summary: "", category: .custom, mappings: [], configuration: .homeRowMods(mods))
                let config = try simulatorConfig(KanataConfiguration.generateFromCollections([collection]))
                for gap in [30, 80, 150] {
                    for (key, other, modifier, threshold) in [("a", "p", "lsft", idle), ("j", "c", "rmet", 150)] {
                        for roll in [false, true] {
                            let up = roll ? "u:\(key) t:10 u:\(other)" : "u:\(other) t:10 u:\(key)"
                            let script = "t:300 d:i t:20 u:i t:\(gap) d:\(key) t:30 d:\(other) t:25 \(up) t:300"
                            let result = try await simulator.simulateRaw(simContent: script, configPath: config)
                            let output = result.events.compactMap { event -> String? in
                                guard case .output = event else { return nil }
                                return event.displayDescription
                            }.joined(separator: " ")
                            let held = gap + 20 >= threshold && (!roll || mode == .press)
                            let first = held ? modifier : key
                            let releases = roll ? "↑\(first) ↑\(other)" : "↑\(other) ↑\(first)"
                            XCTAssertEqual(output, "↓i ↑i ↓\(first) ↓\(other) \(releases)", "\(mode) \(pause) \(script)")
                        }
                    }
                }
            }
        }
    }

    func testHomeRowPacksHonorIndependentTypingPauses() async throws {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        let navigation = RuleCollection(
            name: "Navigation", summary: "", category: .custom,
            mappings: [KeyMapping(input: "c", action: .keystroke(key: "v"))],
            targetLayer: .navigation
        )
        for (modsIdle, layersIdle) in [(0, 230), (230, 0), (150, 230), (230, 150), (150, 150)] {
            var mods = HomeRowModsConfig(enabledKeys: ["j"], timing: TimingConfig(requirePriorIdleMs: modsIdle))
            mods.timing.tapAgainToRepeat = true
            let layers = HomeRowLayerTogglesConfig(
                enabledKeys: ["k"], layerAssignments: ["k": "nav"],
                timing: TimingConfig(requirePriorIdleMs: layersIdle), oppositeHandMode: .release
            )
            let collections = [
                RuleCollection(name: "Mods", summary: "", category: .custom, mappings: [], configuration: .homeRowMods(mods)),
                RuleCollection(name: "Layers", summary: "", category: .custom, mappings: [], configuration: .homeRowLayerToggles(layers)),
                navigation
            ]
            let config = try simulatorConfig(KanataConfiguration.generateFromCollections(collections))
            // After recent typing, J+C should send Command-C and K+C should send
            // the navigation layer's V only when each pack's own pause is met.
            // Prior idle runs from the previous key-down, including the 20 ms tap.
            for gap in [50, 129, 130, 131, 180, 209, 210, 211, 270] {
                for (key, idle, shortcut) in [("j", modsIdle, "↓rmet ↓c ↑c ↑rmet"), ("k", layersIdle, "↓v ↑v")] {
                    let script = "t:300 d:s t:20 u:s t:\(gap) d:\(key) t:30 d:c t:25 u:c t:10 u:\(key) t:300"
                    let result = try await simulator.simulateRaw(simContent: script, configPath: config)
                    let output = result.events.compactMap { event -> String? in
                        guard case .output = event else { return nil }
                        return event.displayDescription
                    }.joined(separator: " ")
                    let expected = gap + 20 >= idle ? shortcut : "↓\(key) ↓c ↑c ↑\(key)"
                    XCTAssertEqual(output, "↓s ↑s \(expected)", "mods \(modsIdle), layers \(layersIdle), gap \(gap), key \(key)")
                }
            }
        }
    }

    private func checkShortcuts(mode: OppositeHandMode) async throws {
        var collection = try catalogCollection()
        var settings = try XCTUnwrap(collection.configuration.homeRowModsConfig)
        XCTAssertEqual(settings.oppositeHandMode, .press)
        settings.oppositeHandMode = mode
        collection.configuration = .homeRowMods(settings)
        collection.isEnabled = true

        let config = try simulatorConfig(KanataConfiguration.generateFromCollections([collection]))
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())

        // On US QWERTY, J is opposite C and V. F shares C's hand and Tab has no hand.
        let cases = [
            ("j", "c", "↓rmet ↓c ↑c ↑rmet"),
            ("j", "v", "↓rmet ↓v ↑v ↑rmet"),
            ("f", "c", "↓f ↓c ↑c ↑f"),
            ("a", "tab", "↓a ↓tab ↑tab ↑a")
        ]
        for (first, second, expected) in cases {
            // Start after the typing guard, then finish the second tap inside 150 ms.
            let script = "t:300 d:\(first) t:50 d:\(second) t:50 u:\(second) t:25 u:\(first) t:300"
            let result = try await simulator.simulateRaw(simContent: script, configPath: config)
            let output = result.events.compactMap { event -> String? in
                guard case let .output(_, action, key) = event else { return nil }
                return "\(action.symbol)\(key)"
            }.joined(separator: " ")
            XCTAssertEqual(output, expected, "\(mode) · \(first) + \(second)")
        }
    }
}
