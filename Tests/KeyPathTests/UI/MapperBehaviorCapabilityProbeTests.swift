import AppKit
@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// 1.7 prework: for each behavior the Mapper could add to a key (Hold, Double
/// Tap, Triple Tap) and each kind of output, drive the real Mapper save path
/// against the real bridge and report what was saved, what was generated, and
/// what came back after reloading the store.
///
/// This is a probe, not an acceptance test. It prints one `MATRIX|` line per
/// combination and asserts only that every combination was exercised. It says
/// nothing about live key events, the recorder, or the picker.
@MainActor
final class MapperBehaviorCapabilityProbeTests: KeyPathTestCase {
    private struct Fixture {
        let directory: URL
        let coordinator: RuntimeCoordinator
        let service: ConfigurationService
        let rules: CustomRulesStore
    }

    private func makeFixture() async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
        let manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service)
        manager.ruleCollections = []
        manager.customRules = []
        try await service.saveRuleState(ruleCollections: [], customRules: [], collectionStore: collections, customStore: rules)
        let coordinator = RuntimeCoordinator(injectedConfigurationService: service, injectedRuleCollectionsManager: manager)
        return Fixture(directory: directory, coordinator: coordinator, service: service, rules: rules)
    }

    private static let outputs: [(name: String, action: String, marker: String)] = [
        ("key", "esc", "esc"),
        ("left-control", "lctl", "lctl"),
        ("right-control", "rctl", "rctl"),
        ("chord", "C-c", "C-c"),
        ("hyper", "hyper", "lmet"),
        ("held-layer", "(layer-while-held nav)", "layer-while-held nav"),
        ("layer-switch", "(layer-switch nav)", "layer-switch nav"),
        ("app", "(push-msg \"launch:com.apple.Safari\")", "launch:com.apple.Safari"),
        ("system-action", "(push-msg \"system:mission-control\")", "system:mission-control"),
        ("url", "(push-msg \"open:https%3A%2F%2Fexample.com\")", "open:https"),
        ("folder", "(push-msg \"folder:/tmp\")", "folder:/tmp"),
        ("script", "(push-msg \"script:/tmp/x.sh\")", "script:/tmp/x.sh"),
        ("window", "(push-msg \"window:left\")", "window:left"),
        ("macro", "(macro h i)", "macro h i"),
    ]

    private static let triggers = ["hold", "double", "triple-only", "double+triple", "hold+double"]
    private static let taps: [(name: String, key: String, code: Int64)] = [("identity", "f", 3), ("escape", "escape", 53)]

    func testProbeEveryBehaviorAndOutput() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        var lines: [String] = []
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            for trigger in Self.triggers {
                for tap in Self.taps {
                    for output in Self.outputs {
                        let fixture = try await makeFixture()
                        defer { try? FileManager.default.removeItem(at: fixture.directory) }
                        let vm = MapperViewModel()
                        vm.configure(kanataManager: fixture.coordinator)
                        vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "f", modifiers: [], keyCode: 3)], captureMode: .single)
                        vm.outputSequence = KeySequence(keys: [KeyPress(baseKey: tap.key, modifiers: [], keyCode: tap.code)], captureMode: .single)
                        let other = "tab"
                        switch trigger {
                        case "hold": vm.holdAction = output.action
                        case "double": vm.doubleTapAction = output.action
                        case "triple-only": vm.tapDanceSteps = [(label: "Triple Tap", action: output.action, isRecording: false)]
                        case "double+triple":
                            vm.doubleTapAction = other
                            vm.tapDanceSteps = [(label: "Triple Tap", action: output.action, isRecording: false)]
                        default:
                            vm.holdAction = output.action
                            vm.doubleTapAction = other
                        }
                        await vm.save(kanataManager: fixture.coordinator)

                        let saved = !vm.statusIsError && (vm.statusMessage?.hasPrefix("✓") ?? false)
                        let rule = fixture.coordinator.ruleCollectionsManager.customRules.first { $0.input == "f" }
                        let kind: String = switch rule?.behavior {
                        case .dualRole: "dualRole"
                        case let .tapOrTapDance(.tapDance(dance)): "tapDance(\(dance.steps.count))"
                        case .tapOrTapDance: "tap"
                        case .macro: "macro"
                        case .chord: "chord"
                        case nil: rule == nil ? "no-rule" : "plain"
                        }
                        // What a fresh launch would read back.
                        let reloaded = await (try? fixture.rules.loadRules())?.first { $0.input == "f" }
                        let roundTrip = reloaded == nil ? "absent" : (reloaded?.behavior == rule?.behavior ? "same" : "DIFFERENT")
                        let config = (try? String(contentsOfFile: fixture.service.configurationPath, encoding: .utf8)) ?? ""
                        let line = config.split(separator: "\n").first { $0.contains("tap-hold") || $0.contains("tap-dance") }.map(String.init) ?? ""
                        let generated = config.contains(output.marker)
                        let validation = await fixture.service.validateConfiguration(config)
                        let tapKept = tap.name == "identity" ? true : config.contains("esc")
                        let siblingKept = trigger == "hold+double" || trigger == "double+triple" ? config.contains(other) : true
                        let emptyStep: Bool = if case let .tapOrTapDance(.tapDance(dance)) = rule?.behavior {
                            dance.steps.contains { $0.action == .keystroke(key: "") }
                        } else { false }
                        lines.append([
                            "MATRIX", trigger, tap.name, output.name,
                            saved ? "saved" : "REFUSED", kind, "store:\(roundTrip)",
                            generated ? "generated" : "NOT-GENERATED",
                            validation
                                .isValid ? "engine-valid" :
                                "ENGINE-INVALID: \(validation.errors.first?.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "/").prefix(120) ?? "")",
                            tapKept ? "tap-kept" : "TAP-LOST",
                            siblingKept ? "sibling-kept" : "SIBLING-LOST",
                            emptyStep ? "EMPTY-STEP" : "steps-ok",
                            (vm.statusMessage ?? "").replacingOccurrences(of: "\n", with: " ").prefix(90).description,
                            line.trimmingCharacters(in: .whitespaces).prefix(150).description,
                        ].joined(separator: "|"))
                    }
                }
            }
        }
        // The validator must be able to say no, or "engine-valid" above means nothing.
        let control = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: control.directory) }
        let good = try String(contentsOfFile: control.service.configurationPath, encoding: .utf8)
        let goodResult = await control.service.validateConfiguration(good)
        let badResult = await control.service.validateConfiguration(good + "\n(defalias probe_bad (layer-while-held no_such_layer_xyz))\n")
        print("CONTROL|baseline valid=\(goodResult.isValid)|unknown layer valid=\(badResult.isValid)|\(badResult.errors.first?.prefix(120) ?? "")")
        XCTAssertTrue(goodResult.isValid)
        XCTAssertFalse(badResult.isValid, "the engine validator accepted an unknown layer")
        for line in lines {
            print(line)
        }
        XCTAssertEqual(lines.count, Self.triggers.count * Self.taps.count * Self.outputs.count)
    }
}
