@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// The generator asks Kanata, through the bridge, whether a token is a key.
/// A key it knows is emitted as that key, so admission can refuse it with a
/// reason; only a word Kanata does not know is typed as a macro.
@MainActor
final class GeneratorKeyNameTests: KeyPathTestCase {
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try await super.tearDown()
    }

    func testKanataKeysAreEmittedAsKeysAndWordsAreTyped() {
        BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            XCTAssertEqual(KanataKeyConverter.convertToKanataSequence("f21"), "f21")
            XCTAssertEqual(KanataKeyConverter.convertToKanataSequence("calc"), "calc")
            XCTAssertEqual(KanataKeyConverter.convertToKanataSequence("esc"), "esc")
            XCTAssertEqual(KanataKeyConverter.convertToKanataSequence("hello"), "(macro h e l l o)")
            XCTAssertEqual(KanataKeyConverter.convertToKanataSequence("notakey"), "(macro n o t a k e y)")
        }
    }

    /// A name the engine lacks makes it refuse the whole configuration.
    func testTheEngineKnowsEveryKeyInTheTable() {
        let profile = SessionBridgeTestFixture.profile
        XCTAssertEqual(KeyNames.all.map(\.kanata).filter { profile.knowsKey($0) != true }, [])
        let presets = SimpleModsCatalog.shared.getAllPresets().flatMap { [$0.fromKey, $0.toKey] }
        XCTAssertEqual(Set(presets).filter { profile.knowsKey($0) != true }, [])
    }

    /// "volume up" was accepted as one key and written as two words, so the engine refused every rule.
    func testEveryNameAcceptedForAKeyIsWrittenAsOne() {
        BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            let profile = SessionBridgeTestFixture.profile
            for name in CustomRuleValidator.validKanataKeys.union(CustomRuleValidator.keyAliases.keys) {
                let action = RulesFacade.remapRule(input: "f13", output: name).action
                XCTAssertEqual(profile.knowsKey(KanataKeyConverter.convertToKanataSequence(action.outputString)), true, name)
            }
            XCTAssertEqual(KanataKeyConverter.convertToKanataSequence("volume up"), "volu", "as 1.8.0 saved it")
            XCTAssertEqual(KanataKeyConverter.convertToKanataSequence("a b"), "(macro a b)")
        }
    }

    func testTheProfileTellsKeysFromWordsAndSaysWhenItCannot() {
        let profile = SessionBridgeTestFixture.profile
        XCTAssertEqual(profile.knowsKey("f21"), true)
        XCTAssertEqual(profile.knowsKey("volu"), true)
        XCTAssertEqual(profile.knowsKey("hello"), false)
        XCTAssertNil(BackendCapabilityProfile { _ in nil }.knowsKey("f21"), "no bridge, no answer")
    }

    /// `f21` used to become `(macro f 2 1)` and type three characters. Now it
    /// is a key the session cannot send, refused before anything is written.
    func testAKeyTheSessionCannotSendIsRefusedNotTyped() async {
        await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
            let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
            let service = ConfigurationService.sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
            let manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service)
            manager.ruleCollections = []
            manager.customRules = []
            let rule = CustomRule(title: "Twenty-one", input: "f9", action: .keystroke(key: "f21"))
            XCTAssertEqual(manager.reviewAdmission(forProposed: rule).refusal,
                           "Twenty-one sends f21, which the current backend can't send.")
            do {
                try await service.saveConfiguration(ruleCollections: [], customRules: [rule])
                XCTFail("an output the session cannot send must not be saved")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("cannot run this configuration"), error.localizedDescription)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: service.configurationPath)
                && ((try? String(contentsOfFile: service.configurationPath, encoding: .utf8))?.contains("(macro f 2 1)") ?? false))
        }
    }
}
