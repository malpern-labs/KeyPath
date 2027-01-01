@testable import KeyPathAppKit
@testable import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// The Mapper's first view: what a key does, changing one part of it, and turning it off.
@MainActor
final class MapperFirstViewTests: KeyPathTestCase {
    private final class StubCapture: KeyboardCapture {
        var deliver: ((KeySequence) -> Void)?
        override func startSequenceCapture(mode _: CaptureMode, callback: @escaping (KeySequence) -> Void) {
            deliver = callback
        }

        override func stopCapture() {}
    }

    private var directory: URL!
    private var coordinator: RuntimeCoordinator!
    private var tracker: InstalledPackTracker!
    private var accepts = true

    private var manager: RuleCollectionsManager {
        coordinator.rulesManager
    }

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("first-view-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(
            configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules
        )
        tracker = InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        let manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules,
                                             configurationService: service, installedPackTracker: tracker)
        coordinator = RuntimeCoordinator(injectedConfigurationService: service, injectedRuleCollectionsManager: manager)
        manager.onRulesChanged = { [weak self] in
            let applied = self?.accepts ?? false
            return ReloadResult(success: applied, response: nil, errorMessage: applied ? nil : "injected", disposition: applied ? .applied : .rejected)
        }
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        coordinator = nil
        tracker = nil
        directory = nil
        try await super.tearDown()
    }

    /// Start from these packs and rules, saved as the app saves them.
    private func start(with ids: [UUID], rules: [CustomRule] = []) async throws {
        let catalog = RuleCollectionCatalog().defaultCollections()
        let collections = try ids.map { id in
            var collection = try XCTUnwrap(catalog.first { $0.id == id })
            collection.isEnabled = true
            return collection
        }
        manager.ruleCollections = collections
        manager.customRules = rules
        try await manager.configurationService.saveRuleState(
            ruleCollections: collections, customRules: rules,
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
    }

    private func answer(_ key: String, _ layer: RuleCollectionLayer = .base) -> KeyAnswer? {
        SavedRules(collections: manager.ruleCollections, customRules: manager.customRules).answer(for: key, layer: layer)
    }

    private func withBridge(_ body: () async throws -> Void) async throws {
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) { try await body() }
    }

    private let mods = RuleCollectionIdentifier.homeRowMods

    private func modsConfiguration() throws -> HomeRowModsConfig {
        try XCTUnwrap(manager.ruleCollections.first { $0.id == mods }?.configuration.homeRowModsConfig)
    }

    // MARK: - Turn off

    func testTurningOffOneKeyKeepsTheRestOfThePackAndUndoBringsItBack() async throws {
        try await withBridge {
            try await start(with: [mods])
            let before = try modsConfiguration()
            let shown = try XCTUnwrap(answer("a"))

            let outcome = await manager.turnOffKey("a", layer: .base, expecting: shown)

            guard case let .turnedOff(undo?) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertNil(answer("a"))
            XCTAssertNotNil(answer("s"))
            XCTAssertEqual(manager.ruleCollections.first?.isEnabled, true)
            XCTAssertEqual(try modsConfiguration().enabledKeys, before.enabledKeys.subtracting(["a"]))
            let stored = try await manager.ruleCollectionStore.loadForMutation().first { $0.id == mods }
            XCTAssertEqual(stored?.configuration.homeRowModsConfig, try modsConfiguration(), "saved, not only shown")

            let undone = await manager.undoRemap(undo)
            XCTAssertTrue(undone)
            XCTAssertEqual(try modsConfiguration(), before)
            XCTAssertEqual(answer("a"), shown)
        }
    }

    func testTurningOffTheLastKeyTurnsOffThePack() async throws {
        try await withBridge {
            try await start(with: [mods])
            for key in try modsConfiguration().enabledKeys.sorted() {
                let shown = try XCTUnwrap(answer(key), key)
                let isLast = try modsConfiguration().enabledKeys.count == 1
                XCTAssertEqual(shown.reach == .collection(mods), isLast, key)
                let outcome = await manager.turnOffKey(key, layer: .base, expecting: shown)
                guard case .turnedOff = outcome else { return XCTFail("\(key): \(outcome)") }
            }
            XCTAssertEqual(manager.ruleCollections.first?.isEnabled, false)
        }
    }

    func testTurningOffAPersonsRuleKeepsItForLater() async throws {
        try await withBridge {
            let rule = CustomRule(input: "f13", action: .keystroke(key: "f14"))
            try await start(with: [], rules: [rule])
            let outcome = try await manager.turnOffKey("f13", layer: .base, expecting: XCTUnwrap(answer("f13")))
            guard case .turnedOff(.some) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertEqual(manager.customRules.map(\.id), [rule.id])
            XCTAssertEqual(manager.customRules.first?.isEnabled, false)
        }
    }

    /// A pack that the Gallery turned on has a record, which must go and come back with it.
    func testTurningOffAWholePackClearsItsRecordAndUndoRestoresBoth() async throws {
        try await withBridge {
            try await start(with: [])
            let pack = PackRegistry.capsLockToEscape
            manager.ruleCollections = RuleCollectionCatalog().defaultCollections().filter { $0.id == pack.associatedCollectionID }
            try await PackInstaller.shared.install(pack, manager: manager, installedPackTracker: tracker)
            let record = await tracker.record(for: pack.id)
            XCTAssertNotNil(record)
            let shown = try XCTUnwrap(answer("caps"))

            let outcome = await manager.turnOffKey("caps", layer: .base, expecting: shown)
            guard case let .turnedOff(undo?) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertNil(answer("caps"))
            let cleared = await tracker.record(for: pack.id)
            XCTAssertNil(cleared)

            let undone = await manager.undoRemap(undo)
            XCTAssertTrue(undone)
            XCTAssertEqual(answer("caps"), shown)
            let restored = await tracker.record(for: pack.id)
            XCTAssertEqual(restored, record)
        }
    }

    func testNothingIsTurnedOffWhenTheKeyHasChanged() async throws {
        try await withBridge {
            try await start(with: [mods])
            let shown = try XCTUnwrap(answer("a"))
            let saved = await manager.saveRemap(CustomRule(input: "a", action: .keystroke(key: "b")))
            XCTAssertTrue(saved.saved)
            let changed = answer("a"), collections = manager.ruleCollections
            guard case .changed = await manager.turnOffKey("a", layer: .base, expecting: shown) else { return XCTFail("should refuse") }
            XCTAssertEqual(answer("a"), changed)
            XCTAssertNotEqual(changed, shown)
            XCTAssertEqual(manager.ruleCollections, collections)
        }
    }

    func testARefusedTurnOffChangesNothing() async throws {
        try await withBridge {
            try await start(with: [mods])
            let shown = try XCTUnwrap(answer("a"))
            accepts = false
            guard case .failed = await manager.turnOffKey("a", layer: .base, expecting: shown) else { return XCTFail("should fail") }
            XCTAssertEqual(answer("a"), shown)
        }
    }

    // MARK: - Changing one part

    private func mapper(_ keyCode: UInt16, _ label: String) -> (MapperViewModel, StubCapture) {
        let vm = MapperViewModel(), capture = StubCapture()
        vm.kanataManager = coordinator
        vm.onRemapApplied = { _, _, _ in }
        vm.keyboardCapture = capture
        vm.setInputFromKeyClick(keyCode: keyCode, inputLabel: label, outputLabel: label)
        return (vm, capture)
    }

    func testChangingTheTapOfAPackKeyKeepsItsHoldTimingAndTheRestOfThePack() async throws {
        try await withBridge {
            try await start(with: [mods])
            let shown = try XCTUnwrap(answer("a"))
            guard case let .dualRole(pack) = shown.behavior else { return XCTFail("A should have tap and hold") }
            let (vm, _) = mapper(0, "a")
            vm.startChange(from: shown, kanataManager: coordinator)
            XCTAssertEqual(vm.holdAction, pack.holdActionString)
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .single))
            await vm.save(kanataManager: coordinator)

            let now = try XCTUnwrap(answer("a"), vm.statusMessage ?? "")
            guard case .rule = now.source, case let .dualRole(saved) = now.behavior else { return XCTFail("\(now)") }
            var expected = pack
            expected.tapAction = .keystroke(key: "b")
            XCTAssertEqual(saved, expected)
            XCTAssertNotNil(answer("s"))
            XCTAssertEqual(manager.ruleCollections.first?.isEnabled, true)
        }
    }

    func testChangingTheHoldOfAPackKeyKeepsItsTapAndTiming() async throws {
        try await withBridge {
            try await start(with: [mods])
            let shown = try XCTUnwrap(answer("a"))
            guard case let .dualRole(pack) = shown.behavior else { return XCTFail("A should have tap and hold") }
            let (vm, _) = mapper(0, "a")
            vm.startChange(from: shown, kanataManager: coordinator)
            vm.setAddedAction("ralt", for: .hold)
            await vm.save(kanataManager: coordinator, keepingStoredTap: true)

            guard case let .dualRole(saved) = answer("a")?.behavior else { return XCTFail(vm.statusMessage ?? "") }
            var expected = pack
            expected.holdAction = .keystroke(key: "ralt")
            XCTAssertEqual(saved, expected)
            XCTAssertNotNil(answer("s"))
        }
    }

    func testARuleOnAPackKeyTakesOnlyThatKey() async throws {
        try await withBridge {
            try await start(with: [mods])
            let before = try modsConfiguration()
            let saved = await manager.saveRemap(CustomRule(input: "a", action: .keystroke(key: "b")))
            XCTAssertTrue(saved.saved)
            XCTAssertEqual(manager.ruleCollections.first?.isEnabled, true)
            XCTAssertEqual(try modsConfiguration().enabledKeys, before.enabledKeys.subtracting(["a"]))
            let undone = try await manager.undoRemap(XCTUnwrap(saved.undo))
            XCTAssertTrue(undone)
            XCTAssertEqual(try modsConfiguration(), before)
        }
    }

    func testARuleThatIsOffDoesNotComeBackWithItsHold() async throws {
        try await withBridge {
            let off = CustomRule(input: "f", action: .keystroke(key: "f"), isEnabled: false,
                                 behavior: .dualRole(DualRoleBehavior(tapAction: .keystroke(key: "f"), holdAction: .keystroke(key: "lctl"))))
            try await start(with: [], rules: [off])
            let (vm, _) = mapper(3, "f")
            XCTAssertNil(answer("f"))
            vm.startChange(from: answer("f"), kanataManager: coordinator)
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .single))
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(answer("f")?.parts, [KeyAnswer.Part(trigger: .tap, action: .keystroke(key: "b"))], vm.statusMessage ?? "")
        }
    }

    func testOneKeyPressIsSavedAtOnce() async throws {
        try await withBridge {
            try await start(with: [])
            let (vm, capture) = mapper(3, "f")
            vm.startChange(from: nil, kanataManager: coordinator)
            vm.startOutputRecording(single: true)
            XCTAssertNil(vm.statusMessage, "the view itself says what to press")
            capture.deliver?(KeySequence(keys: [KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .single))
            for _ in 0 ..< 200 where manager.customRules.isEmpty {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(vm.isRecordingOutput)
            XCTAssertEqual(answer("f")?.parts, [KeyAnswer.Part(trigger: .tap, action: .keystroke(key: "b"))], vm.statusMessage ?? "")
        }
    }

    func testAPressAfterCancelIsNotSaved() async throws {
        try await withBridge {
            try await start(with: [])
            let (vm, capture) = mapper(3, "f")
            vm.startOutputRecording(single: true)
            vm.stopRecording()
            capture.deliver?(KeySequence(keys: [KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .single))
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(manager.customRules.isEmpty)
        }
    }

    // MARK: - Wording

    func testTheSentence() async throws {
        try await start(with: [mods])
        XCTAssertEqual(try KeyAnswerSentence.text(XCTUnwrap(answer("d"))), "When tapped D, when held Left Option")
        XCTAssertEqual(KeyAnswerSentence.action(.activateLayer(name: "nav")), "the \(LayerInfo.displayName(for: "nav")) layer")
        XCTAssertEqual(KeyAnswerSentence.action(.keystroke(key: "ret")), "Return")
    }
}
