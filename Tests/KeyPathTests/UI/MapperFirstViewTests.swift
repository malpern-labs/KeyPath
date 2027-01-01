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
        vm.onRemapApplied = { [weak vm] _, _, _ in vm?.undoLastRemap = PendingUndo {} }
        vm.keyboardCapture = capture
        vm.setInputFromKeyClick(keyCode: keyCode, inputLabel: label, outputLabel: label)
        return (vm, capture)
    }

    /// Ask for a change as the first view does, from what it shows.
    private func ask(_ ask: KeyChange.Ask, _ key: String, _ vm: MapperViewModel, layer: RuleCollectionLayer = .base) {
        vm.startChange(ask, of: answer(key, layer), key: key, layer: layer)
    }

    private func type(_ key: KeyPress, _ capture: StubCapture) {
        capture.deliver?(KeySequence(keys: [key], captureMode: .sequence))
    }

    private func actions(_ key: String) -> [KeyAction]? {
        answer(key)?.parts.map(\.action)
    }

    /// Whatever the editor behind More choices still holds, only the answer is saved.
    private func fillEditor(_ vm: MapperViewModel) {
        vm.output = .url("https://example.com")
        vm.holdAction = "lmet"
        vm.doubleTapAction = "y"
        vm.shiftedOutputSequence = KeySequence(keys: [press("z", 6)], captureMode: .single)
        vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "com.example.app", displayName: "Example", icon: NSImage())
    }

    func testOnlyTheAnswerIsSavedWhateverTheEditorHolds() async throws {
        try await withBridge {
            for (choice, expected) in [(KeyChange.Ask.key, [KeyAction.keystroke(key: "b")]),
                                       (.hold, [.keystroke(key: "f"), .keystroke(key: "b")])]
            {
                try await start(with: [])
                let (vm, capture) = mapper(3, "f")
                fillEditor(vm)
                ask(choice, "f", vm)
                XCTAssertNil(vm.statusMessage, "the view itself says what to press")
                type(press("b", 11), capture)
                try await settle { !manager.customRules.isEmpty && !vm.isSaving }
                XCTAssertNil(vm.change)
                XCTAssertEqual(actions("f"), expected, vm.statusMessage ?? "")
                XCTAssertNil(manager.customRules.first?.shiftedOutput)
            }
        }
    }

    func testAnAppIsSavedForTheKeyItWasChosenFor() async throws {
        try await withBridge {
            try await start(with: [])
            let (vm, _) = mapper(3, "f")
            ask(.app, "f", vm)
            let change = try XCTUnwrap(vm.change)
            vm.setInputFromKeyClick(keyCode: 5, inputLabel: "g", outputLabel: "g")
            XCTAssertNil(vm.change, "selecting another key ends it")
            let app = KeyAction.launchApp(name: "Notes", bundleId: "com.apple.Notes")
            await vm.finish(change, doing: app)
            XCTAssertEqual(answer("f")?.parts.first?.action.kanataOutput, app.kanataOutput, vm.statusMessage ?? "")
            XCTAssertNil(answer("g"))
        }
    }

    func testChangingOnePartOfAPackKeyKeepsTheOtherItsTimingAndTheRestOfThePack() async throws {
        try await withBridge {
            for choice in [KeyChange.Ask.key, .hold] {
                try await start(with: [mods])
                let shown = try XCTUnwrap(answer("a"))
                guard case var .dualRole(expected) = shown.behavior else { return XCTFail("A should have tap and hold") }
                XCTAssertTrue(expected.useOppositeHand || expected.useOppositeHandRelease || expected.useReleaseOrder,
                              "the pack has something to lose")
                // Twice: the second change starts from the person's own rule.
                for key in ["b", "c"] {
                    let (vm, _) = mapper(0, "a")
                    ask(choice, "a", vm)
                    try await vm.finish(XCTUnwrap(vm.change), doing: .keystroke(key: key))
                    if choice == .hold { expected.holdAction = .keystroke(key: key) } else { expected.tapAction = .keystroke(key: key) }
                    guard case let .rule(id) = answer("a")?.source else { return XCTFail(vm.statusMessage ?? "") }
                    XCTAssertEqual(answer("a")?.behavior, .dualRole(expected))
                    XCTAssertEqual(manager.customRules.map(\.id), [id])
                    XCTAssertNil(vm.tryIt, "it already had a hold")
                }
                XCTAssertNotNil(answer("s"))
                XCTAssertEqual(manager.ruleCollections.first?.isEnabled, true)
            }
        }
    }

    func testARuleThatIsOffDoesNotComeBackWithItsHold() async throws {
        try await withBridge {
            let off = CustomRule(input: "f", action: .keystroke(key: "f"), shiftedOutput: "x", isEnabled: false,
                                 behavior: .dualRole(DualRoleBehavior(tapAction: .keystroke(key: "f"), holdAction: .keystroke(key: "lctl"))))
            try await start(with: [], rules: [off])
            let (vm, _) = mapper(3, "f")
            XCTAssertNil(answer("f"))
            ask(.key, "f", vm)
            try await vm.finish(XCTUnwrap(vm.change), doing: .keystroke(key: "b"))
            XCTAssertEqual(actions("f"), [.keystroke(key: "b")], vm.statusMessage ?? "")
            XCTAssertEqual(manager.customRules.map(\.id), [off.id], "the same key is never saved twice")
        }
    }

    func testACancelledChangeSavesNothing() async throws {
        try await withBridge {
            try await start(with: [])
            let endings: [(String, (MapperViewModel, StubCapture) -> Void)] = [
                ("cancel", { vm, _ in vm.cancelChange() }),
                ("escape", { _, capture in self.type(self.press("esc", 53), capture) }),
                ("another key", { vm, _ in vm.setInputFromKeyClick(keyCode: 5, inputLabel: "g", outputLabel: "g") }),
                ("another layer", { vm, _ in vm.setLayer("nav") }),
                ("closing", { vm, _ in vm.stopKeyCapture() }),
                ("another app", { _, capture in capture.onLeave?() }),
            ]
            for (name, end) in endings {
                let (vm, capture) = mapper(3, "f")
                ask(.key, "f", vm)
                let late = capture.deliver
                end(vm, capture)
                try await settle { vm.change == nil }
                XCTAssertNil(vm.change, name)
                late?(KeySequence(keys: [press("b", 11)], captureMode: .sequence))
                await drain(vm)
                XCTAssertTrue(manager.customRules.isEmpty, name)
            }
        }
    }

    /// The modifier of a shortcut arrives on its own first, as the real capture sends it.
    func testAShortcutIsSavedWholeNotAsItsModifier() async throws {
        try await withBridge {
            try await start(with: [])
            let (vm, capture) = mapper(3, "f")
            ask(.shortcut, "f", vm)
            type(press("lmet", 55), capture)
            await drain(vm)
            XCTAssertNotNil(vm.change, "still waiting for the key")
            XCTAssertTrue(manager.customRules.isEmpty)
            type(press("c", 8, .command), capture)
            try await settle { !manager.customRules.isEmpty }
            XCTAssertEqual(actions("f"), [.keystroke(key: "M-c")], vm.statusMessage ?? "")
        }
    }

    func testAModifierPressedAndLetGoIsSaved() async throws {
        try await withBridge {
            for choice in [KeyChange.Ask.key, .hold] {
                try await start(with: [])
                let (vm, capture) = mapper(3, "f")
                ask(choice, "f", vm)
                type(press("rsft", 60), capture)
                await drain(vm)
                capture.onModifierReleased?(60)
                try await settle { !manager.customRules.isEmpty }
                XCTAssertEqual(actions("f")?.last, .keystroke(key: "rsft"), vm.statusMessage ?? "")
            }
        }
    }

    /// The real capture ends a sequence after a pause. Here the person may take their time.
    func testHoldingAModifierDoesNotEndTheWait() async throws {
        try await withBridge {
            try await start(with: [])
            let (vm, _) = mapper(3, "f")
            let capture = KeyboardCapture()
            vm.keyboardCapture = capture
            defer { capture.stopCapture() }
            ask(.shortcut, "f", vm)
            capture.processKeyPress(press("lmet", 55))
            XCTAssertNil(capture.sequenceTimer, "nothing ends it but the person")
            XCTAssertTrue(capture.isCapturing)
            capture.processKeyPress(press("c", 8, .command))
            try await settle { !manager.customRules.isEmpty && !vm.isSaving }
            XCTAssertEqual(actions("f"), [.keystroke(key: "M-c")], vm.statusMessage ?? "")
            XCTAssertFalse(capture.isCapturing)
            XCTAssertFalse(capture.listensUntilStopped, "other recordings still end after a pause")
        }
    }

    /// Each way of recording, in the first view and behind More choices.
    func testARecordingThatCannotStartSaysWhyAndSavesNothing() async throws {
        try await withBridge {
            let recordings: [(String, (MapperViewModel) -> Void)] = [
                ("first view", { self.ask(.key, "f", $0) }),
                ("output", { $0.toggleOutputRecording() }),
                ("double tap", { $0.toggleMultiTapRecording(for: 2) }),
                ("hold", { $0.toggleHoldRecording() })
            ]
            for (name, record) in recordings {
                try await start(with: [])
                let (vm, capture) = mapper(3, "f")
                let before = vm.outputLabel
                record(vm)
                let fail = try XCTUnwrap(capture.onFailure, name)
                fail("Couldn't start")
                try await settle { vm.statusMessage == "Couldn't start" }
                XCTAssertTrue(vm.statusIsError, name)
                XCTAssertNil(vm.change, name)
                XCTAssertFalse(vm.isRecordingOutput || vm.isRecordingAddedBehavior, name)
                XCTAssertEqual(vm.outputLabel, before, name)
                await vm.autosave?.value
                XCTAssertTrue(manager.customRules.isEmpty, name)
            }
        }
    }

    /// The recorder takes keys from every app, so each recording that uses it ends with the visit to KeyPath.
    func testEveryRecordingEndsWhenAnotherAppIsUsed() async throws {
        try await withBridge {
            let recordings: [(String, (MapperViewModel) -> Void)] = [
                ("first view", { self.ask(.key, "f", $0) }),
                ("input", { $0.toggleInputRecording() }),
                ("output", { $0.toggleOutputRecording() }),
                ("double tap", { $0.toggleMultiTapRecording(for: 2) }),
                ("hold", { $0.toggleHoldRecording() })
            ]
            for (name, record) in recordings {
                try await start(with: [])
                let (vm, _) = mapper(3, "f")
                let capture = KeyboardCapture()
                vm.keyboardCapture = capture
                let before = vm.outputLabel
                record(vm)
                XCTAssertTrue(capture.isCapturing && vm.isRecordingAnything, name)

                capture.appCameForward(1)
                XCTAssertFalse(capture.isCapturing, name)
                XCTAssertFalse(vm.isRecordingAnything, name)
                XCTAssertEqual(vm.outputLabel, before, name)

                capture.processKeyPress(press("b", 11))
                await drain(vm)
                XCTAssertTrue(manager.customRules.isEmpty, name)
            }
        }
    }

    /// One rule, however a recording ends: what was typed is kept, for the key it was typed for.
    func testWhatWasTypedIsSavedForItsKeyWhenTheRecordingEndsEarly() async throws {
        let endings: [(String, (MapperViewModel, KeyboardCapture) -> Void)] = [
            ("another app", { $1.appCameForward(1) }),
            ("another key", { vm, _ in vm.setInputFromKeyClick(keyCode: 5, inputLabel: "g", outputLabel: "g") }),
            ("another layer", { vm, _ in vm.setLayer("nav") })
        ]
        let recordings: [(String, (MapperViewModel) -> Void, [KeyAction])] = [
            ("output", { $0.toggleOutputRecording() }, [.keystroke(key: "b")]),
            ("double tap", { $0.toggleMultiTapRecording(for: 2) }, [.keystroke(key: "f"), .keystroke(key: "b")])
        ]
        try await withBridge {
            for (ending, end) in endings {
                for (name, record, expected) in recordings {
                    try await start(with: [])
                    let (vm, _) = mapper(3, "f")
                    let capture = KeyboardCapture()
                    vm.keyboardCapture = capture
                    record(vm)
                    capture.processKeyPress(press("b", 11))
                    try await settle { vm.outputSequence?.keys.first?.baseKey == "b" || vm.doubleTapAction == "b" }
                    end(vm, capture)
                    await drain(vm)
                    XCTAssertFalse(capture.isCapturing || vm.isRecordingAnything, "\(name), \(ending)")
                    XCTAssertEqual(manager.customRules.map(\.input), ["f"], "\(name), \(ending)")
                    XCTAssertEqual(actions("f"), expected, "\(name), \(ending)")
                }
            }
        }
    }

    /// What was typed is saved before the next recording listens, whichever comes next.
    func testStartingAnotherRecordingKeepsWhatWasTyped() async throws {
        let next: [(String, (MapperViewModel) -> Void)] = [
            ("shift", { $0.toggleShiftedOutputRecording() }), ("hold", { $0.startHoldCapture() }),
            ("double tap", { $0.toggleMultiTapRecording(for: 2) }), ("input", { $0.toggleInputRecording() })
        ]
        try await withBridge {
            for (name, begin) in next {
                try await start(with: [])
                let (vm, _) = mapper(3, "f")
                let capture = KeyboardCapture()
                vm.keyboardCapture = capture
                vm.toggleOutputRecording()
                capture.processKeyPress(press("b", 11))
                try await settle { vm.outputSequence?.keys.first?.baseKey == "b" }
                begin(vm)
                await drain(vm)
                XCTAssertEqual(actions("f"), [.keystroke(key: "b")], name)
                vm.cancelRecordings()
            }
        }
    }

    /// The reason a recording was not saved outlives the next recording's prompt, and is given to whoever moves on.
    func testWhyARecordingWasNotSavedStaysWhenTheNextBegins() async throws {
        func typed() async throws -> MapperViewModel {
            let vm = MapperViewModel()
            vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f")
            let capture = KeyboardCapture()
            vm.keyboardCapture = capture
            vm.toggleOutputRecording()
            capture.processKeyPress(press("b", 11))
            try await settle { vm.outputSequence?.keys.first?.baseKey == "b" }
            return vm
        }
        // Nothing to save with, so the save is refused.
        let next = try await typed()
        next.toggleShiftedOutputRecording()
        XCTAssertTrue(next.isRecordingShiftedOutput && next.statusIsError && next.statusMessage != nil)
        next.cancelRecordings()
        XCTAssertTrue(next.statusIsError && next.statusMessage != nil)

        let moved = try await typed()
        let refusal = moved.endRecordings()
        XCTAssertNotNil(refusal)
        XCTAssertEqual(refusal, moved.statusMessage)
        XCTAssertNil(moved.endRecordings(), "said once")
    }

    /// Every way of starting, while every other is under way: only the second is on, and it listens.
    func testStartingARecordingEndsTheOneBeforeIt() {
        typealias Start = (name: String, start: (MapperViewModel) -> Void, isOn: (MapperViewModel) -> Bool)
        let starts: [Start] = [
            ("input", { $0.toggleInputRecording() }, { $0.isRecordingInput }),
            ("output", { $0.toggleOutputRecording() }, { $0.isRecordingOutput }),
            ("shift", { $0.toggleShiftedOutputRecording() }, { $0.isRecordingShiftedOutput }),
            ("hold", { $0.startHoldCapture() }, { $0.isRecordingHold }),
            ("double tap", { $0.toggleMultiTapRecording(for: 2) }, { $0.isRecordingMultiTap(for: 2) }),
            ("triple tap", { $0.toggleMultiTapRecording(for: 3) }, { $0.isRecordingMultiTap(for: 3) }),
            ("combo", { $0.toggleComboOutputRecording() }, { $0.isRecordingComboOutput })
        ]
        for first in starts {
            for second in starts where second.name != first.name {
                let vm = MapperViewModel()
                vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f")
                let capture = KeyboardCapture()
                vm.keyboardCapture = capture
                defer { capture.stopCapture() }
                first.start(vm)
                XCTAssertTrue(first.isOn(vm), first.name)
                second.start(vm)
                XCTAssertEqual(starts.filter { $0.isOn(vm) }.map(\.name), [second.name], "\(second.name) after \(first.name)")
                XCTAssertTrue(capture.isCapturing, "\(second.name) after \(first.name) listens")
                vm.endRecordings()
                XCTAssertFalse(vm.isRecordingAnything || capture.isCapturing, "\(second.name) after \(first.name)")
            }
        }
    }

    /// Undo and Clear take the Shift output off the screen. Its recorder must not go on listening unseen.
    func testClearingTheShiftOutputEndsItsRecording() {
        let vm = MapperViewModel()
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f")
        let capture = KeyboardCapture()
        vm.keyboardCapture = capture
        vm.toggleShiftedOutputRecording()
        XCTAssertTrue(capture.isCapturing)
        vm.clearShiftedOutput()
        XCTAssertFalse(vm.isRecordingAnything || capture.isCapturing)
    }

    /// Removing Hold right after typing a new tap does both, in that order.
    func testRemovingHoldWhileANewTapIsSavingWaitsForIt() async throws {
        try await withBridge {
            try await start(with: [], rules: [CustomRule(
                input: "f", action: .keystroke(key: "f"),
                behavior: .dualRole(DualRoleBehavior(tapAction: .keystroke(key: "f"), holdAction: .keystroke(key: "lctl")))
            )])
            let (vm, _) = mapper(3, "f")
            vm.reloadStoredBehavior(kanataManager: coordinator)
            let capture = KeyboardCapture()
            vm.keyboardCapture = capture
            vm.toggleOutputRecording()
            capture.processKeyPress(press("b", 11))
            try await settle { vm.outputSequence?.keys.first?.baseKey == "b" }
            vm.endRecordings()
            let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)
            XCTAssertTrue(removed)
            await drain(vm)
            XCTAssertEqual(manager.customRules.first?.action, .keystroke(key: "b"))
            XCTAssertNil(manager.customRules.first?.behavior)
        }
    }

    /// Escape and Cancel drop what was typed, for every kind of recording alike.
    func testCancellingDropsWhatWasTyped() async throws {
        try await withBridge {
            for record in [{ $0.toggleOutputRecording() }, { $0.toggleMultiTapRecording(for: 2) }] as [(MapperViewModel) -> Void] {
                try await start(with: [])
                let (vm, _) = mapper(3, "f")
                let capture = KeyboardCapture()
                vm.keyboardCapture = capture
                let before = vm.outputLabel
                record(vm)
                capture.processKeyPress(press("b", 11))
                try await settle { vm.outputSequence?.keys.first?.baseKey == "b" || vm.doubleTapAction == "b" }
                vm.cancelRecordings()
                await drain(vm)
                XCTAssertFalse(vm.isRecordingAnything || capture.isCapturing)
                XCTAssertEqual(vm.outputLabel, before)
                XCTAssertEqual(vm.doubleTapAction, "")
                XCTAssertTrue(manager.customRules.isEmpty)
            }
        }
    }

    func testHoldIsRecordedByTheSharedRecorder() async throws {
        try await withBridge {
            try await start(with: [])
            let (vm, _) = mapper(3, "f")
            let capture = KeyboardCapture()
            vm.keyboardCapture = capture
            vm.toggleHoldRecording()
            XCTAssertTrue(capture.isCapturing)
            // No name for this one, so it is not an answer.
            capture.processKeyPress(press("key200", 200))
            await drain(vm)
            XCTAssertTrue(vm.isRecordingHold)
            capture.processKeyPress(press("lctl", 59))
            await drain(vm)
            XCTAssertTrue(vm.isRecordingHold, "held, perhaps for a shortcut")
            capture.onModifierReleased?(59)
            await drain(vm)
            XCTAssertFalse(vm.isRecordingHold || capture.isCapturing)
            XCTAssertEqual(actions("f"), [.keystroke(key: "f"), .keystroke(key: "lctl")])

            vm.toggleHoldRecording()
            capture.processKeyPress(press("escape", 53))
            await drain(vm)
            XCTAssertFalse(vm.isRecordingHold || capture.isCapturing)
            XCTAssertEqual(vm.holdAction, "lctl", "Escape leaves the current one alone")
        }
    }

    /// What Back does, and what it must leave on screen.
    func testLeavingMoreChoicesSavesWhatWasRecordedAndKeepsTheResult() async throws {
        try await withBridge {
            for succeeds in [true, false] {
                try await start(with: [mods])
                let (vm, capture) = mapper(0, "a")
                vm.showPack(answer("a"))
                vm.toggleOutputRecording()
                type(press("b", 11), capture)
                try await settle { vm.outputSequence?.keys.first?.baseKey == "b" }
                accepts = succeeds
                defer { accepts = true }
                let sameKey = await vm.finishRecordings()
                XCTAssertTrue(sameKey)
                XCTAssertFalse(vm.isRecordingAnything)
                XCTAssertNotNil(vm.statusMessage, "the result of the save stays")
                XCTAssertEqual(vm.statusIsError, !succeeds, vm.statusMessage ?? "")
                XCTAssertEqual(actions("a")?.first, .keystroke(key: succeeds ? "b" : "a"), vm.statusMessage ?? "")
                XCTAssertEqual(actions("a")?.count, 2, "the pack's hold stays")
            }
        }
    }

    /// Back leaves at once while a key is being recorded, whether or not one was pressed.
    func testLeavingMoreChoicesWhileRecordingAKeyIsOnePress() async {
        for pressed in [true, false] {
            let vm = MapperViewModel()
            vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f")
            vm.savedInput = (vm.inputLabel, vm.inputSequence, vm.inputKeyCode)
            vm.begin(.input)
            vm.inputKeyCode = nil
            vm.inputSequence = pressed ? MapperViewModel.sequence(of: "j", keyCode: 38) : nil
            let sameKey = await vm.finishRecordings()
            XCTAssertTrue(sameKey, "pressed: \(pressed)")
            XCTAssertFalse(vm.isRecordingAnything)
            XCTAssertEqual(vm.inputKeyCode, pressed ? 38 : 3)
        }
    }

    /// Its tap cannot change without losing the layer, so the view does not offer it.
    func testTheTapOfAKeyThatOpensALayerIsNotChangedAlone() async throws {
        try await withBridge {
            try await start(with: [RuleCollectionIdentifier.vimNavigation])
            let activator = try XCTUnwrap(manager.ruleCollections.first?.momentaryActivator)
            let shown = try XCTUnwrap(answer(activator.input))
            XCTAssertEqual(shown.parts.map(\.trigger), [.tap, .hold])
            XCTAssertFalse(shown.canChange(.tap))
            XCTAssertTrue(shown.canChange(.hold))
            let (vm, _) = mapper(49, "spc")
            vm.startChange(.key, of: shown, key: activator.input, layer: .base)
            XCTAssertNil(vm.change)
        }
    }

    func testAPacksShiftIsShownButNotOffered() async throws {
        try await start(with: [RuleCollectionIdentifier.vimNavigation])
        let shown = try XCTUnwrap(answer("g", .navigation))
        XCTAssertNotNil(shown.parts.first { $0.trigger == .withShift })
        XCTAssertFalse(shown.canChange(.withShift))
    }

    func testAKeyThatChangedMeanwhileIsNotOverwritten() async throws {
        try await withBridge {
            try await start(with: [])
            let (vm, _) = mapper(3, "f")
            ask(.key, "f", vm)
            let change = try XCTUnwrap(vm.change)
            _ = await manager.saveRemap(CustomRule(input: "f", action: .keystroke(key: "c")))
            await vm.finish(change, doing: .keystroke(key: "b"))
            XCTAssertEqual(actions("f"), [.keystroke(key: "c")])
            XCTAssertTrue(vm.statusIsError)
        }
    }

    func testAChangeIsSavedOnItsOwnLayer() async throws {
        try await withBridge {
            try await start(with: [RuleCollectionIdentifier.vimNavigation])
            let (vm, _) = mapper(12, "q")
            vm.setLayer(RuleCollectionLayer.navigation.kanataName)
            ask(.key, "q", vm, layer: .navigation)
            try await vm.finish(XCTUnwrap(vm.change), doing: .keystroke(key: "b"))
            XCTAssertEqual(answer("q", .navigation)?.parts.map(\.action), [.keystroke(key: "b")], vm.statusMessage ?? "")
            XCTAssertNil(answer("q"))
        }
    }

    func testAKeySetToItselfIsNotSavedAsARule() async throws {
        try await withBridge {
            try await start(with: [], rules: [CustomRule(input: "g", action: .keystroke(key: "b"))])
            let (unchanged, _) = mapper(3, "f")
            ask(.key, "f", unchanged)
            try await unchanged.finish(XCTUnwrap(unchanged.change), doing: .keystroke(key: "f"))
            XCTAssertTrue(unchanged.statusIsError)
            XCTAssertNil(answer("f"))

            let (changed, _) = mapper(5, "g")
            ask(.key, "g", changed)
            try await changed.finish(XCTUnwrap(changed.change), doing: .keystroke(key: "g"))
            XCTAssertFalse(changed.statusIsError, changed.statusMessage ?? "")
            XCTAssertTrue(manager.customRules.isEmpty, "the leftover rule goes")
        }
    }

    func testARuleForOneKeyboardIsNotChangedHere() async throws {
        let rule = CustomRule(input: "a", action: .keystroke(key: "a"),
                              deviceOverrides: [DeviceKeyOverride(deviceHash: "1", output: .keystroke(key: "b"))])
        try await start(with: [], rules: [rule])
        let (vm, _) = mapper(0, "a")
        ask(.key, "a", vm)
        XCTAssertNil(vm.change)
    }

    func testASavedChangeOffersItsOwnUndoAndANewHoldOffersPractice() async throws {
        try await withBridge {
            for choice in [KeyChange.Ask.key, .hold] {
                try await start(with: [])
                let (vm, _) = mapper(3, "f")
                ask(choice, "f", vm)
                try await vm.finish(XCTUnwrap(vm.change), doing: .keystroke(key: "b"))
                XCTAssertNotNil(vm.statusUndo, vm.statusMessage ?? "")
                XCTAssertEqual(vm.tryIt != nil, choice == .hold)
                vm.statusMessage = "Something else"
                XCTAssertNil(vm.statusUndo, "Undo belongs to the message it came with")
            }
        }
    }

    func testTwoThingsOneKeyCannotDoAreRefused() {
        let dance = MappingBehavior.tapOrTapDance(.tapDance(TapDanceBehavior(windowMs: 200, steps: [
            TapDanceStep(label: "1", action: .keystroke(key: "f")), TapDanceStep(label: "2", action: .keystroke(key: "g")),
        ])))
        let id = UUID()
        let before = KeyAnswer(parts: KeyAnswer.parts(tap: .keystroke(key: "f"), behavior: dance), behavior: dance, source: .rule(id), reach: .rule(id))
        func change(_ ask: KeyChange.Ask) -> KeyChange {
            KeyChange(ask: ask, key: "f", keyCode: 3, keyLabel: "f", layer: .base, before: before)
        }
        XCTAssertNil(change(.hold).rule(doing: .keystroke(key: "b"), replacing: nil))
        XCTAssertEqual(change(.key).rule(doing: .keystroke(key: "b"), replacing: nil)?.behavior, dance.replacingTap(with: .keystroke(key: "b")))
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

    private func press(_ name: String, _ code: Int64, _ modifiers: ModifierSet = []) -> KeyPress {
        KeyPress(baseKey: name, modifiers: modifiers, keyCode: code)
    }

    private func settle(until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !done(), end > .now {
            await Task.yield()
        }
    }

    /// Let everything already started finish, to see that nothing was saved.
    private func drain(_ vm: MapperViewModel) async {
        for _ in 0 ..< 100 {
            await Task.yield()
        }
        while vm.isSaving {
            await Task.yield()
        }
    }

    func testTwoModifiersLetGoAreNotAnAnswer() {
        var capture = SingleKeyCapture()
        XCTAssertEqual(capture.pressed(press("lsft", 56)), .wait)
        XCTAssertEqual(capture.pressed(press("lmet", 55)), .wait)
        XCTAssertNil(capture.released(55))
        XCTAssertNil(capture.released(56))
        let shortcut = press("esc", 53, .shift)
        XCTAssertEqual(capture.pressed(shortcut), .take(shortcut))
    }

    func testAnotherHoldStyleReplacesTheSavedOne() {
        let saved = DualRoleBehavior(tapAction: .keystroke(key: "a"), holdAction: .keystroke(key: "lsft"), useOppositeHand: true)
        var edited = DualRoleBehavior(tapAction: .keystroke(key: "a"), holdAction: .keystroke(key: "lsft"), tapTimeout: 250)
        XCTAssertTrue(edited.keepingWhatIsNotShown(of: saved).useOppositeHand)
        XCTAssertEqual(edited.keepingWhatIsNotShown(of: saved).tapTimeout, 250)
        edited.quickTap = true
        XCTAssertEqual(edited.keepingWhatIsNotShown(of: saved), edited)
    }

    func testCancellingPutsBackEveryKindOfOutput() {
        let (vm, _) = mapper(3, "f")
        vm.outputLabel = "Folder"
        vm.output = .folder(path: "/tmp", name: "Folder")
        vm.startOutputRecording()
        XCTAssertNil(vm.selectedFolder)
        vm.endRecordings()
        XCTAssertEqual(vm.selectedFolder?.path, "/tmp")
        XCTAssertEqual(vm.outputLabel, "Folder")
    }

    func testAnotherKeyDoesNotKeepTheLastKeysFolder() async throws {
        try await start(with: [], rules: [CustomRule(input: "f", action: .openFolder(path: "/tmp", name: "Folder"))])
        let (vm, _) = mapper(3, "f")
        vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
        XCTAssertEqual(vm.selectedFolder?.path, "/tmp")
        vm.setInputFromKeyClick(keyCode: 5, inputLabel: "g", outputLabel: "g")
        vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
        XCTAssertNil(vm.selectedFolder)
    }

    /// More choices shows the pack's hold, also after the drawer refreshes the key.
    func testANewTapInMoreChoicesKeepsThePacksHold() async throws {
        try await withBridge {
            try await start(with: [mods])
            guard case let .dualRole(pack) = answer("a")?.behavior else { return XCTFail("A should have tap and hold") }
            let (vm, _) = mapper(0, "a")
            vm.showPack(answer("a"))
            vm.setInputFromKeyClick(keyCode: 0, inputLabel: "a", outputLabel: "a")
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            XCTAssertEqual(vm.holdAction, pack.holdActionString)
            vm.applyCapturedOutput(KeySequence(keys: [press("b", 11)], captureMode: .single))
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(answer("a")?.parts.map(\.action), [.keystroke(key: "b"), pack.holdAction], vm.statusMessage ?? "")
        }
    }

    // MARK: - Undo beside its message

    func testUndoBelongsToItsMessageAndWorksOnce() {
        let vm = MapperViewModel()
        var undone: [String] = []
        vm.undoLastRemap = PendingUndo { undone.append("first") }
        vm.showLastingStatus("First")
        // Something else changed since, such as two keys swapped.
        vm.undoLastRemap = PendingUndo { undone.append("second") }
        vm.undoFromStatus()
        XCTAssertNil(vm.statusMessage, "gone at the first click")
        vm.undoFromStatus()
        XCTAssertEqual(undone, ["first"])
    }

    func testAMessageWithoutItsOwnUndoOffersNone() async throws {
        try await withBridge {
            try await start(with: [])
            let (vm, _) = mapper(3, "f")
            vm.undoLastRemap = PendingUndo {}
            vm.onRemapApplied = nil
            vm.applyCapturedOutput(KeySequence(keys: [press("b", 11)], captureMode: .single))
            await vm.save(kanataManager: coordinator)
            vm.showLastingStatus("Saved. Turned off another")
            XCTAssertNil(vm.statusUndo)
        }
    }

    func testAnUndoRunsOnceWhereverItIsAskedFrom() {
        var count = 0, removed = 0
        let undo = PendingUndo { count += 1 }
        undo.willPerform = { _ in removed += 1 }
        undo.perform()
        undo.perform()
        XCTAssertEqual([count, removed], [1, 1])
    }

    // MARK: - Editing a saved rule

    func testEditingARuleSelectsItsOwnKeyAndLayer() {
        let one = MapperDrawerSelectionRequest.editing(input: "f", output: "b", layer: .navigation)
        XCTAssertEqual(one["keyCode"] as? UInt16, 3)
        XCTAssertEqual(one["layer"] as? String, RuleCollectionLayer.navigation.kanataName)
        XCTAssertEqual(MapperDrawerSelectionRequest.editing(input: "enter", output: "b")["keyCode"] as? UInt16, 36)
        XCTAssertNil(MapperDrawerSelectionRequest.editing(input: "lctl+c", output: "b")["keyCode"], "not one key, and never A")
        XCTAssertNil(one[MapperDrawerSelectionRequest.isClick])
    }

    func testAnInputThatIsNotOneKeyNeverReadsTheRuleForA() async throws {
        let onA = CustomRule(input: "a", action: .keystroke(key: "a"), behavior: .dualRole(
            DualRoleBehavior(tapAction: .keystroke(key: "a"), holdAction: .keystroke(key: "lctl"))
        ))
        try await start(with: [], rules: [onA])
        let vm = MapperViewModel()
        vm.setInputFromKeyClick(keyCode: nil, inputLabel: "lctl+c", outputLabel: "b")
        vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
        XCTAssertNil(vm.inputKeyCode)
        XCTAssertTrue(vm.holdAction.isEmpty)
        XCTAssertNil(vm.storedRule(kanataManager: coordinator))
    }

    func testARuleForOneKeyboardSaysSo() async throws {
        let rule = CustomRule(input: "a", action: .keystroke(key: "a"),
                              deviceOverrides: [DeviceKeyOverride(deviceHash: "1", output: .keystroke(key: "b"))])
        try await start(with: [], rules: [rule])
        let shown = try XCTUnwrap(answer("a"))
        XCTAssertTrue(shown.dependsOnKeyboard)
        XCTAssertNil(shown.behavior)
        XCTAssertEqual(shown.reach, .rule(rule.id))
    }

    // MARK: - Wording

    func testTheSentence() async throws {
        try await start(with: [mods])
        XCTAssertEqual(try KeyAnswerSentence.text(XCTUnwrap(answer("d"))), "When tapped D, when held Left Option")
        XCTAssertEqual(KeyAnswerSentence.action(.activateLayer(name: "nav")), "the \(LayerInfo.displayName(for: "nav")) layer")
        XCTAssertEqual(KeyAnswerSentence.action(.keystroke(key: "ret")), "Return")
    }
}
