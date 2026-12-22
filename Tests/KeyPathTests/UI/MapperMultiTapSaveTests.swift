import AppKit
@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// The Mapper must not report "Saved" for a Hold and multi-tap setup it cannot
/// express: Hold used to win and drop the Double Tap, and a Triple Tap with no
/// Double Tap fired on the second tap.
@MainActor
final class MapperMultiTapSaveTests: KeyPathTestCase {
    private struct Fixture {
        let directory: URL
        let coordinator: RuntimeCoordinator
        let service: ConfigurationService
        let collections: RuleCollectionStore
        let rules: CustomRulesStore
    }

    private func makeFixture() async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("multitap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
        let manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service)
        manager.ruleCollections = []
        manager.customRules = []
        try await service.saveRuleState(ruleCollections: [], customRules: [], collectionStore: collections, customStore: rules)
        let coordinator = RuntimeCoordinator(injectedConfigurationService: service, injectedRuleCollectionsManager: manager)
        return Fixture(directory: directory, coordinator: coordinator, service: service, collections: collections, rules: rules)
    }

    private func mapper(_ fixture: Fixture) -> MapperViewModel {
        let vm = MapperViewModel()
        vm.configure(kanataManager: fixture.coordinator)
        vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "f", modifiers: [], keyCode: 3)], captureMode: .single)
        vm.outputSequence = KeySequence(keys: [KeyPress(baseKey: "escape", modifiers: [], keyCode: 53)], captureMode: .single)
        return vm
    }

    private func config(_ fixture: Fixture) -> String {
        (try? String(contentsOfFile: fixture.service.configurationPath, encoding: .utf8)) ?? ""
    }

    // MARK: - The rule

    func testRefusalRule() {
        func refusal(_ hold: String, _ double: String, _ later: [String]) -> String? {
            MapperViewModel.multiTapRefusal(holdAction: hold, doubleTapAction: double, laterTapActions: later)
        }
        XCTAssertNil(refusal("", "", []))
        XCTAssertNil(refusal("lctl", "", []))
        XCTAssertNil(refusal("lctl", "", [""]))
        XCTAssertNil(refusal("", "tab", []))
        XCTAssertNil(refusal("", "tab", ["esc"]))
        XCTAssertNil(refusal("", "tab", ["esc", ""]))
        XCTAssertNotNil(refusal("lctl", "tab", []))
        XCTAssertNotNil(refusal("lctl", "", ["esc"]))
        XCTAssertNotNil(refusal("", "", ["esc"]))
        XCTAssertNotNil(refusal("", "tab", ["", "esc"]))
        XCTAssertNotEqual(refusal("lctl", "tab", []), refusal("", "", ["esc"]))
    }

    // MARK: - Through the save path

    func testHoldWithDoubleTapIsRefusedAndWritesNothing() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            let fixture = try await makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let before = config(fixture)
            let vm = mapper(fixture)
            vm.holdAction = "lctl"
            vm.doubleTapAction = "tab"

            await vm.save(kanataManager: fixture.coordinator)

            XCTAssertTrue(vm.statusIsError)
            XCTAssertEqual(vm.statusMessage, MapperViewModel.multiTapRefusal(holdAction: "lctl", doubleTapAction: "tab", laterTapActions: []))
            XCTAssertFalse(vm.isSaving)
            XCTAssertTrue(fixture.coordinator.ruleCollectionsManager.customRules.isEmpty)
            XCTAssertEqual(config(fixture), before)
        }
    }

    func testTripleTapWithoutDoubleTapIsRefusedAndWritesNothing() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            let fixture = try await makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let before = config(fixture)
            let vm = mapper(fixture)
            vm.tapDanceSteps = [(label: "Triple Tap", action: "tab", isRecording: false)]

            await vm.save(kanataManager: fixture.coordinator)

            XCTAssertTrue(vm.statusIsError)
            XCTAssertEqual(vm.statusMessage, MapperViewModel.multiTapRefusal(holdAction: "", doubleTapAction: "", laterTapActions: ["tab"]))
            XCTAssertTrue(fixture.coordinator.ruleCollectionsManager.customRules.isEmpty)
            XCTAssertEqual(config(fixture), before)
        }
    }

    func testSupportedSetupsStillSave() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            let setups: [(name: String, apply: (MapperViewModel) -> Void, expected: String)] = [
                ("hold", { $0.holdAction = "lctl" }, "esc lctl)"),
                ("double", { $0.doubleTapAction = "tab" }, "(esc tab))"),
                ("double and triple", {
                    $0.doubleTapAction = "tab"
                    $0.tapDanceSteps = [(label: "Triple Tap", action: "ret", isRecording: false)]
                }, "(esc tab ret))"),
            ]
            for setup in setups {
                let fixture = try await makeFixture()
                defer { try? FileManager.default.removeItem(at: fixture.directory) }
                let vm = mapper(fixture)
                setup.apply(vm)

                await vm.save(kanataManager: fixture.coordinator)

                XCTAssertFalse(vm.statusIsError, "\(setup.name): \(vm.statusMessage ?? "")")
                XCTAssertTrue(config(fixture).contains(setup.expected), "\(setup.name) not generated as expected")
            }
        }
    }

    // MARK: - Rules saved before the refusal existed

    func testStoredTapDanceWithAnEmptyStepKeepsItsPlace() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            let fixture = try await makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let dance = TapDanceBehavior(windowMs: 200, steps: [
                TapDanceStep(label: "Single tap", action: .keystroke(key: "esc")),
                TapDanceStep(label: "Double tap", action: KanataBehaviorRenderer.parseActionString("")),
                TapDanceStep(label: "Triple Tap", action: .keystroke(key: "tab")),
            ])
            let rule = CustomRule(input: "f", action: .keystroke(key: "esc"), behavior: .tapOrTapDance(.tapDance(dance)))

            try await fixture.service.saveRuleState(
                ruleCollections: [], customRules: [rule],
                collectionStore: fixture.collections, customStore: fixture.rules
            )

            let generated = config(fixture)
            XCTAssertTrue(generated.contains("(tap-dance 200 (esc XX tab))"), "the empty second step lost its place")
            let validation = await fixture.service.validateConfiguration(generated)
            XCTAssertTrue(validation.isValid, validation.errors.first ?? "")

            // An empty step at the end renders as it always did.
            let trailing = TapDanceBehavior(windowMs: 200, steps: Array(dance.steps.prefix(2)))
            let trailingRule = CustomRule(input: "f", action: .keystroke(key: "esc"), behavior: .tapOrTapDance(.tapDance(trailing)))
            try await fixture.service.saveRuleState(
                ruleCollections: [], customRules: [trailingRule],
                collectionStore: fixture.collections, customStore: fixture.rules
            )
            XCTAssertFalse(config(fixture).contains("XX)"), "a trailing empty step gained a placeholder")
        }
    }
}
