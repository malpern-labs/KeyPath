import AppKit
@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// Cancelling, removing and undoing a behavior in the Mapper: cancelling writes
/// nothing, removing changes one action, and undo brings the whole rule back.
@MainActor
final class MapperBehaviorEditingTests: KeyPathTestCase {
    private final class StubCapture: KeyboardCapture {
        var deliver: ((KeySequence) -> Void)?
        override func startSequenceCapture(mode _: CaptureMode, callback: @escaping (KeySequence) -> Void) {
            deliver = callback
        }

        override func stopCapture() {}
    }

    private var directory: URL!
    private var coordinator: RuntimeCoordinator!
    private var service: ConfigurationService!
    private var reloadSucceeds = true

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("behavior-editing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        service = ConfigurationService.sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
        let manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service)
        manager.ruleCollections = []
        manager.customRules = []
        try await service.saveRuleState(ruleCollections: [], customRules: [], collectionStore: collections, customStore: rules)
        coordinator = RuntimeCoordinator(injectedConfigurationService: service, injectedRuleCollectionsManager: manager)
        manager.onRulesChanged = { [weak self] in
            let applied = self?.reloadSucceeds ?? false
            return ReloadResult(success: applied, response: nil, errorMessage: applied ? nil : "injected", disposition: applied ? .applied : .rejected)
        }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        coordinator = nil
        service = nil
        directory = nil
        try await super.tearDown()
    }

    private var rules: [CustomRule] {
        coordinator.ruleCollectionsManager.customRules
    }

    private var config: String {
        (try? String(contentsOfFile: service.configurationPath, encoding: .utf8)) ?? ""
    }

    private func mapper(output: String = "esc") -> MapperViewModel {
        let vm = MapperViewModel()
        vm.kanataManager = coordinator
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: output)
        return vm
    }

    private func withBridge(_ body: () async throws -> Void) async throws {
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            try await body()
        }
    }

    // MARK: - Remove and undo

    func testRemovingHoldSavesTheTapAloneAndUndoRestoresBoth() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let original = try XCTUnwrap(rules.first)
            var undo: RuleCollectionsManager.RemapUndo?
            vm.onRemapApplied = { _, _, applied in undo = applied }

            let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)

            XCTAssertTrue(removed, vm.statusMessage ?? "")
            XCTAssertEqual(rules.map(\.id), [original.id])
            XCTAssertEqual(rules.first?.action, .keystroke(key: "esc"))
            XCTAssertNil(rules.first?.behavior)
            XCTAssertEqual(vm.holdAction, "")
            XCTAssertFalse(config.contains("esc lctl"))

            let undone = try await coordinator.ruleCollectionsManager.undoRemap(XCTUnwrap(undo))
            XCTAssertTrue(undone)
            XCTAssertEqual(rules.first?.behavior, original.behavior)
            XCTAssertTrue(config.contains("esc lctl"))
            vm.reloadStoredBehavior(kanataManager: coordinator)
            XCTAssertEqual(vm.holdAction, "lctl")
        }
    }

    func testRemovingHoldFromAPlainKeyLeavesNoRule() async throws {
        try await withBridge {
            let vm = mapper(output: "f")
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(rules.count, 1)

            let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)

            XCTAssertTrue(removed, vm.statusMessage ?? "")
            XCTAssertTrue(rules.isEmpty)
        }
    }

    func testDoubleTapIsKeptWhileTripleTapIsSet() async throws {
        try await withBridge {
            let vm = mapper()
            vm.doubleTapAction = "tab"
            vm.tapDanceSteps = [(label: "Triple Tap", action: "ret", isRecording: false)]
            await vm.save(kanataManager: coordinator)
            let before = config

            let refused = await vm.removeBehavior(.multiTap(2), kanataManager: coordinator)

            XCTAssertFalse(refused)
            XCTAssertEqual(vm.statusMessage, MapperViewModel.laterTapRefusal)
            XCTAssertEqual(vm.doubleTapAction, "tab")
            XCTAssertEqual(config, before)

            let removed = await vm.removeBehavior(.multiTap(3), kanataManager: coordinator)
            XCTAssertTrue(removed, vm.statusMessage ?? "")
            XCTAssertTrue(config.contains("(esc tab))"))
        }
    }

    func testARejectedRemovalKeepsTheRuleAndTheEditor() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let savedRules = directory.appendingPathComponent("CustomRules.json")
            let before = try (Data(contentsOf: savedRules), config)
            reloadSucceeds = false

            let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)

            XCTAssertFalse(removed)
            XCTAssertTrue(vm.statusIsError)
            XCTAssertEqual(vm.holdAction, "lctl")
            XCTAssertEqual(try Data(contentsOf: savedRules), before.0)
            XCTAssertEqual(config, before.1)
            XCTAssertNotNil(rules.first?.behavior)
            XCTAssertFalse(vm.isSaving)
        }
    }

    func testRemovingAnActionThatNeverSavedOnlyClearsTheEditor() async {
        let vm = mapper()
        vm.holdAction = "lctl"
        let before = config

        let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)

        XCTAssertTrue(removed)
        XCTAssertEqual(vm.holdAction, "")
        XCTAssertEqual(config, before)
    }

    // MARK: - Cancel

    private func tab(_ capture: StubCapture) async {
        capture.deliver?(KeySequence(keys: [KeyPress(baseKey: "tab", modifiers: [], keyCode: 48)], captureMode: .sequence))
        await Task.yield()
    }

    func testCancellingADoubleTapCaptureRestoresTheOldActionAndCommitsNothing() async {
        let vm = mapper()
        let capture = StubCapture()
        vm.keyboardCapture = capture
        vm.doubleTapAction = "ret"
        vm.toggleDoubleTapRecording()
        vm.multiTapUpdateHandler?("tab")
        XCTAssertEqual(vm.doubleTapAction, "tab")

        vm.stopAllRecording()

        XCTAssertEqual(vm.doubleTapAction, "ret")
        XCTAssertFalse(vm.isRecordingDoubleTap)
        XCTAssertEqual(vm.committedBehaviorCaptures, 0)

        // A key already on its way arrives after the cancel.
        await tab(capture)
        XCTAssertEqual(vm.doubleTapAction, "ret")
        XCTAssertNil(vm.multiTapPendingSequence)
    }

    func testFinishedCapturesCommitOnceIncludingTripleTap() {
        let vm = mapper()
        vm.keyboardCapture = StubCapture()
        let sequence = KeySequence(keys: [KeyPress(baseKey: "tab", modifiers: [], keyCode: 48)], captureMode: .single)
        for (commits, count) in [2, 3].enumerated() {
            vm.toggleMultiTapRecording(for: count)
            vm.multiTapPendingSequence = sequence
            vm.finalizeMultiTapSequence()
            XCTAssertEqual(vm.multiTapAction(for: count), "tab")
            XCTAssertEqual(vm.committedBehaviorCaptures, commits + 1)
        }
    }

    func testAHoldCaptureEndsWhenAnotherKeyIsSelected() {
        let vm = mapper()
        vm.startHoldCapture()
        vm.setInputFromKeyClick(keyCode: 38, inputLabel: "j", outputLabel: "j")

        XCTAssertFalse(vm.isRecordingHold)
        XCTAssertNil(vm.simpleKeyCaptureMonitor)
        vm.completeHoldCapture("lctl")
        XCTAssertEqual(vm.holdAction, "")
        XCTAssertEqual(vm.committedBehaviorCaptures, 0)
    }

    func testRefreshingTheSameKeyKeepsACaptureInProgress() {
        let vm = mapper()
        vm.startHoldCapture()
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "esc")
        XCTAssertTrue(vm.isRecordingHold)

        vm.completeHoldCapture("lctl")
        XCTAssertEqual(vm.holdAction, "lctl")
        XCTAssertEqual(vm.committedBehaviorCaptures, 1)
    }

    func testTripleTapDoesNotFollowToTheNextKey() {
        let vm = mapper()
        vm.doubleTapAction = "tab"
        vm.tapDanceSteps = [(label: "Triple Tap", action: "ret", isRecording: false)]
        vm.setInputFromKeyClick(keyCode: 38, inputLabel: "j", outputLabel: "j")
        XCTAssertTrue(vm.tapDanceSteps.isEmpty)
        XCTAssertNil(vm.multiTapAction(for: 2))
    }
}
