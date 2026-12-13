@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

final class HomeRowModsRuntimeTests: XCTestCase {
    private func catalogCollection() throws -> RuleCollection {
        try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first {
            $0.id == RuleCollectionIdentifier.homeRowMods
        })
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
                // Both gaps clear the default 150 ms typing guard. The second
                // key goes down 185 or 225 ms after the first press.
                for gap in [165, 205] {
                    let script = "t:300 d:j t:20 u:j t:\(gap) d:j t:400 u:j t:300"
                    let result = try await simulator.simulateRaw(simContent: script, configPath: config)
                    let output = result.events.filter { if case .output = $0 { true } else { false } }
                    let context = "\(mode), repeat \(enabled), gap \(gap)"
                    XCTAssertEqual(output.map(\.displayDescription), ["↓j", "↑j", "↓j", "↑j"], context)
                    guard output.count == 4 else { continue }
                    // macOS handles auto-repeat while the second letter stays down.
                    let duration = Int(output[3].timestamp) - Int(output[2].timestamp)
                    let expected = enabled && gap == 165 ? 400 : 250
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
