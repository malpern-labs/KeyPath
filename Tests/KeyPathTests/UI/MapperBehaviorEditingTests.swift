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

    func testPickedScriptWaitsUntilScriptsAreAllowed() throws {
        let suite = "mapper-scripts-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let security = ScriptSecurityService(defaults: defaults, approvals: InMemoryScriptApprovalStore())
        let script = MapperViewModel.PickedScript(path: "~/bin/deploy.sh", name: "deploy")
        let vm = MapperViewModel()

        XCTAssertTrue(vm.holdUntilScriptsAllowed(script, security: security))
        XCTAssertEqual(vm.scriptAwaitingPermission, script)

        vm.scriptAwaitingPermission = nil
        security.isScriptExecutionEnabled = true
        XCTAssertFalse(vm.holdUntilScriptsAllowed(script, security: security))
        XCTAssertNil(vm.scriptAwaitingPermission)
    }

    private var appRules: AppKeymapStore {
        .testStore(at: directory.appendingPathComponent("AppKeymaps.json"))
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
            vm.tapDanceSteps = [(label: "Triple Tap", action: "ret")]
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
        vm.toggleMultiTapRecording(for: 2)
        await tab(capture)
        XCTAssertEqual(vm.doubleTapAction, "tab")

        vm.cancelRecordings()

        XCTAssertEqual(vm.doubleTapAction, "ret")
        XCTAssertFalse(vm.isRecordingMultiTap(for: 2))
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
            vm.endRecordings()
            XCTAssertEqual(vm.multiTapAction(for: count), "tab")
            XCTAssertEqual(vm.committedBehaviorCaptures, commits + 1)
        }
    }

    func testAHoldCaptureEndsWhenAnotherKeyIsSelected() {
        let vm = mapper()
        vm.startHoldCapture()
        vm.setInputFromKeyClick(keyCode: 38, inputLabel: "j", outputLabel: "j")

        XCTAssertFalse(vm.isRecordingHold)
        XCTAssertNil(vm.oneKeyRecording)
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
        vm.tapDanceSteps = [(label: "Triple Tap", action: "ret")]
        vm.setInputFromKeyClick(keyCode: 38, inputLabel: "j", outputLabel: "j")
        XCTAssertTrue(vm.tapDanceSteps.isEmpty)
        XCTAssertNil(vm.multiTapAction(for: 2))
    }

    // MARK: - Choosing an action from the picker

    func testAPickedHoldActionLeavesTapAloneAndReloads() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let open = KeyAction.openURL("https://example.com").kanataOutput

            vm.setAddedAction(open, for: .hold)
            XCTAssertEqual(vm.committedBehaviorCaptures, 1)
            await vm.save(kanataManager: coordinator, keepingStoredTap: true)

            XCTAssertEqual(rules.count, 1, vm.statusMessage ?? "")
            XCTAssertEqual(rules.first?.action, .keystroke(key: "esc"))
            XCTAssertTrue(config.contains(open), config)
            vm.holdAction = ""
            vm.reloadStoredBehavior(kanataManager: coordinator)
            XCTAssertEqual(vm.holdAction, open)
        }
    }

    func testAPickedURLGoesToTheRowThePickerWasOpenedFor() {
        let vm = mapper()
        vm.outputPickerTarget = .multiTap(2)
        vm.showURLInputDialog()
        vm.urlInputText = "https://example.com"
        vm.submitURL()

        XCTAssertFalse(vm.showingURLDialog)
        XCTAssertNil(vm.selectedURL)
        XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc")
        XCTAssertEqual(vm.addedAction(for: .multiTap(2)), KeyAction.openURL("https://example.com").kanataOutput)
    }

    func testAnActionTapKeepsItsActionWhenHoldIsAdded() async throws {
        try await withBridge {
            let vm = mapper()
            vm.output = .folder(path: "/Applications", name: nil)
            await vm.saveChosenAction(kanataManager: coordinator)
            let open = KeyAction.openFolder(path: "/Applications", name: nil).kanataOutput

            vm.setAddedAction("lctl", for: .hold)
            await vm.save(kanataManager: coordinator, keepingStoredTap: true)

            guard case let .dualRole(dualRole) = rules.first?.behavior else {
                return XCTFail(vm.statusMessage ?? "no hold saved")
            }
            XCTAssertEqual(dualRole.tapAction.kanataOutput, open)
            XCTAssertEqual(dualRole.holdAction, .keystroke(key: "lctl"))
        }
    }

    func testChangingTapToAnActionKeepsHoldAndMultiTap() async throws {
        try await withBridge {
            for behavior in [AddedBehavior.hold, .multiTap(2)] {
                let vm = mapper()
                vm.setAddedAction(behavior == .hold ? "lctl" : "tab", for: behavior)
                await vm.save(kanataManager: coordinator)
                XCTAssertNotNil(rules.first?.behavior, vm.statusMessage ?? "")

                vm.output = .url("https://example.com")
                await vm.saveChosenAction(kanataManager: coordinator)

                XCTAssertEqual(rules.count, 1)
                let saved = try XCTUnwrap(rules.first?.behavior)
                XCTAssertEqual(saved.tapAction, .openURL("https://example.com"))
                vm.reloadStoredBehavior(kanataManager: coordinator)
                XCTAssertEqual(vm.addedAction(for: behavior), behavior == .hold ? "lctl" : "tab")
                _ = await coordinator.clearAllCustomRules(appRules: appRules)
            }
        }
    }

    private var everyAction: [ChosenOutput] {
        get throws {
            try [
                .app(AppLaunchInfo(name: "Finder", bundleIdentifier: "com.apple.finder", icon: NSImage())),
                .systemAction(XCTUnwrap(SystemActionInfo.allActions.first { $0.id == "spotlight" })),
                .url("https://example.com"),
                .folder(path: "/Applications", name: nil),
                .script(path: "/tmp/a.sh", name: nil),
                .layer("nav")
            ]
        }
    }

    /// Websites, folders, scripts and layers chosen for one app used to change the key in every app.
    func testAnActionForOneAppIsNotSavedForEveryApp() async throws {
        try await withBridge {
            let store = AppKeymapStore.testStore(at: directory.appendingPathComponent("AppKeymaps.json"))
            for chosen in try everyAction.dropLast() + [.layer("base")] {
                let vm = mapper()
                vm.appKeymapStore = store
                vm.selectedAppCondition = AppConditionInfo(
                    bundleIdentifier: "com.example.app", displayName: "Example", icon: NSImage()
                )
                vm.choose(chosen)
                await vm.autosave?.value
                XCTAssertTrue(rules.isEmpty, chosen.label)
                let saved = await store.loadKeymaps()
                XCTAssertEqual(saved.first?.overrides.first?.action.kanataOutput, chosen.action?.kanataOutput, vm.statusMessage ?? "")
            }
        }
    }

    /// The layer save ignored the chosen keyboard.
    func testAnActionForOneKeyboardLeavesTheOthersAlone() throws {
        for chosen in try everyAction {
            let vm = mapper()
            vm.selectedDeviceCondition = DeviceConditionInfo(deviceHash: "0x1", displayName: "Desk", sfSymbolName: "keyboard")
            var rule = try CustomRule(input: "f", action: XCTUnwrap(chosen.action))
            vm.limitToSelectedKeyboard(&rule)
            XCTAssertEqual(rule.action, .keystroke(key: "f"), chosen.label)
            XCTAssertEqual(rule.deviceOverrides?.first?.output, chosen.action, chosen.label)
        }
    }

    /// This engine has no per-keyboard rules, so every kind is refused with the reason, not saved for all keyboards.
    func testAnActionForOneKeyboardIsRefusedRatherThanWidened() async throws {
        try await withBridge {
            for chosen in try everyAction {
                let vm = mapper()
                vm.selectedDeviceCondition = DeviceConditionInfo(deviceHash: "0x1", displayName: "Desk", sfSymbolName: "keyboard")
                vm.choose(chosen)
                await vm.autosave?.value
                XCTAssertTrue(rules.isEmpty, chosen.label)
                XCTAssertTrue(vm.statusIsError, chosen.label)
                XCTAssertNotEqual(vm.statusMessage, "Failed to save", "The review gives the reason before anything is written.")
            }
        }
    }

    private func safari(_ store: AppKeymapStore, output: String = "esc") -> MapperViewModel {
        let vm = mapper(output: output)
        vm.appKeymapStore = store
        vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "com.apple.Safari", displayName: "Safari", icon: NSImage())
        return vm
    }

    private func appStore() -> AppKeymapStore {
        AppKeymapStore.testStore(at: directory.appendingPathComponent("AppKeymaps.json"))
    }

    /// The rule was looked for before the removal had its turn, so one still being saved was missed.
    func testRemovingAnAppsRuleWaitsForASaveMadeElsewhere() async throws {
        try await withBridge {
            let store = appStore()
            let (saving, started) = AsyncStream.makeStream(of: Void.self)
            let (finishing, finish) = AsyncStream.makeStream(of: Void.self)
            let gate = service.operationGate
            let held = Task {
                try await gate.withOperation { _ in
                    started.finish()
                    for await _ in finishing {}
                }
            }
            for await _ in saving {}
            let elsewhere = safari(store)
            elsewhere.choose(.url("https://example.com"))
            while await gate.placesTaken < 2 {
                await Task.yield()
            }
            let vm = safari(store)
            vm.clear()
            while await gate.placesTaken < 3 {
                await Task.yield()
            }
            finish.finish()
            try await held.value
            await elsewhere.autosave?.value
            _ = await vm.removal?.value
            let saved = await store.loadKeymaps()
            XCTAssertTrue(saved.isEmpty, "\(saved)")
            XCTAssertEqual(vm.statusMessage, "✓ Removed from Safari")
        }
    }

    /// Going back to the plain key in one app used to delete the rule for every app.
    func testRemovingAnAppsActionKeepsTheRuleForEveryApp() async throws {
        try await withBridge {
            for remove in [{ $0.revertToKeystroke() }, { $0.clear() }] as [(MapperViewModel) -> Void] {
                let everywhere = mapper()
                await everywhere.save(kanataManager: coordinator)
                XCTAssertEqual(rules.count, 1, everywhere.statusMessage ?? "")
                let store = appStore()
                let vm = safari(store)
                vm.choose(.url("https://example.com"))
                await vm.autosave?.value
                var saved = await store.loadKeymaps()
                XCTAssertEqual(saved.count, 1, vm.statusMessage ?? "")

                remove(vm)
                _ = await vm.removal?.value
                saved = await store.loadKeymaps()
                XCTAssertTrue(saved.isEmpty)
                XCTAssertEqual(rules.first?.action, .keystroke(key: "esc"))
                XCTAssertEqual(vm.statusMessage, "✓ Removed from Safari")
                XCTAssertNotNil(vm.selectedAppCondition, "The next key pressed is still for Safari.")
                XCTAssertEqual(vm.output.action?.kanataOutput ?? vm.outputSequence?.keys.first?.baseKey, "esc", "The editor shows what the key does now.")
            }
        }
    }

    /// Switching between an app and every app shows, and so saves, only what belongs to each.
    func testSwitchingAppsLoadsWhatIsSavedForEach() async throws {
        try await withBridge {
            let hold = MappingBehavior.dualRole(DualRoleBehavior(tapAction: .keystroke(key: "esc"), holdAction: .keystroke(key: "lctl")))
            _ = await coordinator.saveCustomRule(CustomRule(input: "f", action: .keystroke(key: "esc"), behavior: hold))
            let vm = safari(appStore())
            let app = try XCTUnwrap(vm.selectedAppCondition)
            vm.choose(.url("https://example.com"))
            await vm.autosave?.value
            XCTAssertEqual(vm.appsWithCurrentKeyMapping.count, 1, "The app's icon shows once its rule is saved.")

            vm.limit(to: nil)
            XCTAssertNil(vm.output.action)
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc")
            XCTAssertEqual(vm.holdAction, "lctl")
            vm.limit(to: app)
            await vm.appRuleLoad?.value
            XCTAssertEqual(vm.output.action, .openURL("https://example.com"))
            XCTAssertEqual(vm.holdAction, "")

            vm.clear()
            _ = await vm.removal?.value
            vm.limit(to: nil)
            vm.selectOutputKeystroke("tab")
            await vm.save(kanataManager: coordinator)
            guard case let .dualRole(saved) = rules.first?.behavior else { return XCTFail("The Hold was lost.") }
            XCTAssertEqual(saved.holdAction, .keystroke(key: "lctl"))
            XCTAssertEqual(saved.tapAction, .keystroke(key: "tab"))
        }
    }

    /// With no rule for every app, going back to it shows the plain key, not the app's output.
    func testAnAppsOutputDoesNotFollowToEveryApp() async throws {
        try await withBridge {
            let vm = safari(appStore())
            await vm.save(kanataManager: coordinator)
            vm.limit(to: nil)
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "f")
            XCTAssertTrue(rules.isEmpty)
        }
    }

    func testClearingRemovesOnlyARuleThatIsOnScreen() async throws {
        try await withBridge {
            let store = appStore()
            let vm = safari(store)
            vm.clear()
            _ = await vm.removal?.value
            XCTAssertEqual(vm.statusMessage, "Safari has no rule of its own for this key.")

            vm.choose(.url("https://example.com"))
            await vm.autosave?.value
            vm.setLayer("nav")
            vm.revertToKeystroke()
            _ = await vm.removal?.value
            XCTAssertEqual(vm.statusMessage, "This key is on the Nav layer. Rules for one app work on Base only.")
            let saved = await store.loadKeymaps()
            XCTAssertEqual(saved.count, 1)
        }
    }

    /// A recording ended by choosing something else is saved for the key and app it was made for.
    func testARecordingIsSavedWhereItWasMade() async throws {
        try await withBridge {
            let store = appStore()
            let vm = safari(store)
            let app = try XCTUnwrap(vm.selectedAppCondition)
            vm.choose(.url("https://example.com"))
            await vm.autosave?.value

            let leave: [(MapperViewModel) -> Void] = [
                { $0.limit(to: app) },
                { $0.setInputFromKeyClick(keyCode: 5, inputLabel: "g", outputLabel: "g") },
                { $0.setLayer("nav") },
                { $0.resetForNewMapping() },
                { $0.limit(toKeyboard: DeviceConditionInfo(deviceHash: "0x1", displayName: "Desk", sfSymbolName: "keyboard")) },
            ]
            for (key, leave) in zip(["tab", "ret", "spc", "del", "up"], leave) {
                vm.setLayer("base")
                vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f")
                vm.begin(.output)
                vm.outputSequence = MapperViewModel.sequence(of: key)
                leave(vm)
                await vm.autosave?.value
                await vm.appRuleLoad?.value
                XCTAssertEqual(rules.map(\.input), ["f"])
                XCTAssertEqual(rules.first?.action, .keystroke(key: key))
                XCTAssertEqual(rules.first?.targetLayer, .base)
            }
            let saved = await store.loadKeymaps()
            XCTAssertEqual(saved.first?.overrides.map(\.action), [.openURL("https://example.com")])
        }
    }

    func testRecordingAKeyToChangeShowsWhatIsSavedAndSavesNothing() async throws {
        try await withBridge {
            let hold = MappingBehavior.dualRole(DualRoleBehavior(tapAction: .keystroke(key: "esc"), holdAction: .keystroke(key: "lctl")))
            _ = await coordinator.saveCustomRule(CustomRule(input: "f", action: .keystroke(key: "esc"), behavior: hold))
            let store = appStore()
            let vm = safari(store)
            let app = try XCTUnwrap(vm.selectedAppCondition)
            vm.choose(.url("https://example.com"))
            await vm.autosave?.value
            let before = rules

            for finish in [{ $0.endRecordings() }] as [(MapperViewModel) -> Void] {
                for condition in [app, nil] {
                    vm.setInputFromKeyClick(keyCode: 5, inputLabel: "g", outputLabel: "g")
                    vm.limit(to: condition)
                    await vm.appRuleLoad?.value
                    vm.begin(.input)
                    vm.inputKeyCode = nil
                    vm.inputSequence = MapperViewModel.sequence(of: "f", keyCode: 3)
                    finish(vm)
                    await vm.autosave?.value
                    await vm.appRuleLoad?.value
                    XCTAssertEqual(vm.output.action, condition == nil ? nil : .openURL("https://example.com"))
                    XCTAssertEqual(vm.holdAction, condition == nil ? "lctl" : "")
                }
            }
            XCTAssertEqual(rules, before)
            let saved = await store.loadKeymaps()
            XCTAssertEqual(saved.first?.overrides.map(\.action), [.openURL("https://example.com")])
        }
    }

    /// The app was chosen for F, and the rule was then limited on whichever key was selected by then.
    func testAnAppIsOnlyChosenForTheKeyItWasAskedFor() {
        let vm = mapper()
        let app = AppConditionInfo(bundleIdentifier: "com.apple.Safari", displayName: "Safari", icon: NSImage())
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f")
        let choice = vm.askForApp()
        vm.setInputFromKeyClick(keyCode: 5, inputLabel: "g", outputLabel: "g")
        choice.choose(app)
        XCTAssertNil(vm.selectedAppCondition)
        XCTAssertTrue(vm.statusIsError)
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f")
        choice.choose(app)
        XCTAssertEqual(vm.selectedAppCondition, app)

        vm.limit(to: nil)
        vm.toggleInputRecording()
        XCTAssertTrue(vm.isRecordingInput)
        let whileRecording = vm.askForApp()
        XCTAssertFalse(vm.isRecordingInput)
        whileRecording.choose(app)
        XCTAssertEqual(vm.selectedAppCondition, app, "The same key")
    }

    func testARecordedCombinationSurvivesChoosingAnApp() {
        let vm = mapper()
        vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "k", modifiers: .command, keyCode: 40)], captureMode: .single)
        vm.inputKeyCode = nil
        let input = vm.currentInputKanataString()
        vm.limit(to: AppConditionInfo(bundleIdentifier: "com.apple.Safari", displayName: "Safari", icon: NSImage()))
        XCTAssertEqual(vm.currentInputKanataString(), input)
        vm.limit(to: nil)
        XCTAssertEqual(vm.currentInputKanataString(), input)
    }

    func testARecordingBegunWhileClearingGoesOn() async throws {
        try await withBridge {
            let vm = safari(appStore())
            vm.choose(.url("https://example.com"))
            await vm.autosave?.value
            vm.clear()
            vm.begin(.output)
            _ = await vm.removal?.value
            XCTAssertTrue(vm.isRecordingOutput)
        }
    }

    func testRecordingAKeyKeepsTheKeyboardItIsFor() async throws {
        try await withBridge {
            let vm = mapper()
            vm.limit(toKeyboard: DeviceConditionInfo(deviceHash: "0x1", displayName: "Desk", sfSymbolName: "keyboard"))
            vm.begin(.input)
            vm.inputKeyCode = nil
            vm.inputSequence = MapperViewModel.sequence(of: "j", keyCode: 38)
            vm.endRecordings()
            XCTAssertEqual(vm.inputKeyCode, 38)
            vm.selectOutputKeystroke("esc")
            await vm.autosave?.value
            XCTAssertNotNil(vm.selectedDeviceCondition)
            XCTAssertTrue(vm.statusIsError, "This engine has no per-keyboard rules, and says so.")
            XCTAssertTrue(rules.isEmpty, "It must not be saved for every keyboard instead.")
        }
    }

    func testCancellingARecordedKeyPutsTheOldOneBack() {
        let vm = mapper()
        vm.savedInput = (vm.inputLabel, vm.inputSequence, vm.inputKeyCode)
        vm.begin(.input)
        (vm.inputLabel, vm.inputSequence, vm.inputKeyCode) = ("...", nil, nil)
        XCTAssertNil(vm.currentInputKanataString())
        vm.endRecordings()
        XCTAssertEqual(vm.currentInputKanataString(), "f")
        XCTAssertEqual(vm.inputKeyCode, 3)
        XCTAssertEqual(vm.inputLabel, "F")
    }

    /// Clearing a key while its rule is still being saved deletes that rule too.
    func testClearingWhileSavingLeavesNoRule() async throws {
        try await withBridge {
            let store = appStore()
            let forSafari = safari(store)
            forSafari.choose(.url("https://example.com"))
            XCTAssertTrue(forSafari.isSaving)
            forSafari.clear()
            _ = await forSafari.removal?.value
            await forSafari.autosave?.value
            let saved = await store.loadKeymaps()
            XCTAssertEqual(saved.count, 0)
            XCTAssertEqual(forSafari.statusMessage, "✓ Removed from Safari")

            let everywhere = mapper()
            everywhere.choose(.url("https://example.com"))
            XCTAssertTrue(everywhere.isSaving)
            everywhere.revertToKeystroke()
            await everywhere.autosave?.value
            _ = await everywhere.removal?.value
            XCTAssertTrue(rules.isEmpty)
            XCTAssertEqual(everywhere.statusMessage, "✓ Reverted to keystroke")

            // Something new chosen after the clear is kept.
            everywhere.choose(.url("https://example.com"))
            everywhere.revertToKeystroke()
            everywhere.choose(.url("https://example.org"))
            await everywhere.autosave?.value
            _ = await everywhere.removal?.value
            XCTAssertEqual(rules.map(\.action), [.openURL("https://example.org")])
        }
    }

    /// It said "Reverted", with the sound, when the rule could not be removed.
    func testARefusedRevertDoesNotSayItWorked() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            reloadSucceeds = false
            vm.revertToKeystroke()
            let refused = await vm.removal?.value
            XCTAssertEqual(refused, false)
            XCTAssertNil(vm.statusMessage)
            XCTAssertEqual(rules.first?.action, .keystroke(key: "esc"))
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc", "The editor shows what the key still does.")

            reloadSucceeds = true
            vm.revertToKeystroke()
            let removed = await vm.removal?.value
            XCTAssertEqual(removed, true)
            XCTAssertEqual(vm.statusMessage, "✓ Reverted to keystroke")
            XCTAssertTrue(rules.isEmpty)
        }
    }

    /// Choosing an app while any save runs still shows that app's rule once it has finished.
    func testAnAppsRuleLoadsAfterAnySave() async throws {
        try await withBridge {
            let vm = safari(appStore())
            let app = try XCTUnwrap(vm.selectedAppCondition)
            vm.choose(.url("https://example.com"))
            await vm.autosave?.value
            vm.limit(to: nil)
            vm.beginSaving()
            vm.beginSaving()
            vm.limit(to: app)
            // Let it start waiting.
            for _ in 0 ..< 5 {
                await Task.yield()
            }
            vm.endSaving()
            XCTAssertTrue(vm.isSaving)
            vm.endSaving()
            await vm.appRuleLoad?.value
            XCTAssertEqual(vm.output.action, .openURL("https://example.com"))
        }
    }

    /// A website saved as text by 1.7 opens as the website, in its own capitals.
    func testAnOlderTextRuleOpensAsWhatItDoes() async throws {
        try await withBridge {
            let url = KeyAction.openURL("https://example.com/Path")
            _ = await coordinator.saveCustomRule(CustomRule(input: "f", action: .rawKanata(url.kanataOutput)))
            let vm = mapper()
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            XCTAssertEqual(vm.output.action, url)
        }
    }

    func testATypedSequenceForAnAppReadsBackAsTheSameKeys() async throws {
        try await withBridge {
            let vm = safari(appStore())
            let app = try XCTUnwrap(vm.selectedAppCondition)
            vm.outputSequence = MapperViewModel.sequence(of: "a b")
            await vm.save(kanataManager: coordinator)
            let typed = vm.outputSequence.map(vm.convertSequenceToKanataFormat)
            vm.limit(to: nil)
            vm.limit(to: app)
            await vm.appRuleLoad?.value
            XCTAssertEqual(vm.outputSequence.map(vm.convertSequenceToKanataFormat), typed)
        }
    }

    /// An app's action reads back as what was chosen, in the form saved now and before 1.8.
    func testAnAppsActionReadsBackAsWhatWasChosen() throws {
        for chosen in try everyAction {
            let action = try XCTUnwrap(chosen.action)
            for stored in [action, .rawKanata(action.kanataOutput)] {
                let vm = mapper()
                vm.show(stored)
                XCTAssertEqual(vm.output.action?.kanataOutput, action.kanataOutput, chosen.label)
                XCTAssertEqual(vm.outputLabel, chosen.label)
            }
        }
    }

    func testAnAppRuleSaysWhatItCannotHold() async throws {
        try await withBridge {
            let store = appStore()
            let onNav = safari(store)
            onNav.currentLayer = "nav"
            let forDesk = safari(store)
            forDesk.selectedDeviceCondition = DeviceConditionInfo(deviceHash: "0x1", displayName: "Desk", sfSymbolName: "keyboard")
            for (vm, reason) in [(onNav, "This key is on the Nav layer. Rules for one app work on Base only."), (forDesk, "Choose one app or one keyboard, not both.")] {
                vm.choose(.url("https://example.com"))
                await vm.autosave?.value
                XCTAssertEqual(vm.statusMessage, reason)
                await vm.save(kanataManager: coordinator)
            }
            let toEmptyLayer = safari(store)
            toEmptyLayer.choose(.layer("nav"))
            await toEmptyLayer.autosave?.value
            XCTAssertEqual(toEmptyLayer.statusMessage, "The Nav layer has no keys yet. Add one first.")
            var saved = await store.loadKeymaps()
            XCTAssertTrue(saved.isEmpty)

            _ = await coordinator.saveCustomRule(CustomRule(input: "j", action: .keystroke(key: "down"), targetLayer: .navigation))
            toEmptyLayer.choose(.layer("nav"))
            await toEmptyLayer.autosave?.value
            saved = await store.loadKeymaps()
            XCTAssertEqual(saved.first?.overrides.first?.action, .activateLayer(name: "nav"), toEmptyLayer.statusMessage ?? "")
        }
    }

    func testAWebsitesIconLeavesWithTheWebsite() {
        let vm = mapper()
        vm.output.kind = .url("https://example.com", icon: NSImage())
        XCTAssertNotNil(vm.selectedURLIcon)
        vm.selectOutputKeystroke("ret")
        XCTAssertNil(vm.selectedURLIcon)
    }

    func testEverySystemActionIsRecognisedOnceSaved() {
        for action in SystemActionInfo.allActions {
            let saved = ChosenOutput.systemAction(action).action?.kanataOutput
            XCTAssertEqual(saved.flatMap(SystemActionInfo.find(byOutput:))?.id, action.id)
        }
    }

    /// A save that lands after another key is selected must not hand that key this rule to delete.
    func testASaveThatLandsLateLeavesTheNextKeyAlone() async throws {
        try await withBridge {
            let vm = mapper()
            vm.choose(.url("https://example.com"))
            while !vm.isSaving {
                await Task.yield()
            }
            vm.setInputFromKeyClick(keyCode: 5, inputLabel: "g", outputLabel: "g")
            await vm.autosave?.value
            XCTAssertEqual(rules.map(\.input), ["f"])
            vm.clear()
            _ = await vm.removal?.value
            XCTAssertEqual(rules.map(\.input), ["f"])
        }
    }

    /// A Shift output belongs to the key the rule typed before.
    func testAnActionDropsTheShiftOutputOfTheOldKey() async throws {
        try await withBridge {
            for chosen in try everyAction {
                let vm = mapper()
                vm.shiftedOutputSequence = MapperViewModel.sequence(of: "b")
                await vm.save(kanataManager: coordinator)
                XCTAssertEqual(rules.first?.shiftedOutput, "b", vm.statusMessage ?? "")
                vm.choose(chosen)
                await vm.autosave?.value
                XCTAssertEqual(rules.first?.action, chosen.action, vm.statusMessage ?? "")
                XCTAssertNil(rules.first?.shiftedOutput, chosen.label)
                _ = await coordinator.clearAllCustomRules(appRules: appRules)
            }
        }
    }

    func testPickedActionsReadByName() {
        XCTAssertEqual(MapperBehaviorRows.label(for: ""), "")
        XCTAssertEqual(MapperBehaviorRows.label(for: "lctl"), "⌃")
        XCTAssertFalse(MapperBehaviorRows.label(for: KeyAction.openURL("https://example.com").kanataOutput).contains("push-msg"))
    }

    /// Finder is on every Mac; an app that is gone keeps its saved name.
    func testPickedAppsReadByNameWithTheirIcon() {
        let finder = "(push-msg \"launch:com.apple.finder\")"
        XCTAssertEqual(MapperBehaviorRows.label(for: finder), "Finder")
        XCTAssertNotNil(MapperBehaviorRows.appIcon(for: finder))
        XCTAssertNil(MapperBehaviorRows.appIcon(for: "lctl"))
        XCTAssertEqual(KeyAction.rawKanata(finder).ruleListLabel, "Finder")
        let legend = KeycapActionLegend(trigger: .hold, action: .launchApp(name: "com.apple.finder", bundleId: "com.apple.finder"))
        XCTAssertTrue(legend.hoverLine.hasSuffix("Finder"))
        XCTAssertEqual(KeyAction.keystroke(key: "a").ruleListLabel, "A", "a key reads as its keycap does")
        XCTAssertEqual(MapperBehaviorRows.label(for: "(push-msg \"launch:com.example.gone\")"), "com.example.gone")
    }

    func testEscapeCancelsAMultiTapCapture() async {
        let vm = mapper()
        let capture = StubCapture()
        vm.keyboardCapture = capture
        vm.doubleTapAction = "tab"
        vm.toggleMultiTapRecording(for: 2)
        XCTAssertTrue(vm.isRecordingMultiTap(for: 2))

        capture.deliver?(KeySequence(keys: [KeyPress(baseKey: "escape", modifiers: [], keyCode: 53)], captureMode: .single))
        for _ in 0 ..< 100 where vm.isRecordingMultiTap(for: 2) {
            await Task.yield()
        }

        XCTAssertFalse(vm.isRecordingMultiTap(for: 2))
        XCTAssertEqual(vm.doubleTapAction, "tab")
        XCTAssertEqual(vm.committedBehaviorCaptures, 0)
    }
}
