@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

/// Opening the launcher can show a hidden keyboard and bring KeyPath forward. Letting go without
/// choosing once left both that way.
@MainActor
final class LauncherSessionTests: XCTestCase {
    /// The other apps on the Mac, as the launcher sees and changes them.
    @MainActor
    private final class Apps {
        var isHidden: Bool
        var inFront: String
        var changes: [String] = []

        init(isHidden: Bool, inFront: String) {
            self.isHidden = isHidden
            self.inFront = inFront
        }

        var presence: AppPresence {
            AppPresence(
                isHidden: { self.isHidden },
                isInFront: { self.inFront == "KeyPath" },
                hide: {
                    self.isHidden = true
                    self.changes.append("hide")
                },
                comeForward: {
                    self.isHidden = false
                    self.inFront = "KeyPath"
                    self.changes.append("forward")
                },
                returnToOtherApp: {
                    let before = self.inFront
                    guard before != "KeyPath" else { return nil }
                    return {
                        self.inFront = before
                        self.changes.append("back to \(before)")
                    }
                }
            )
        }
    }

    private func launcher(showing: Bool, appHidden: Bool = false, inFront: String = "Safari") throws -> (LiveKeyboardOverlayController, Apps) {
        let keyboard = try OffscreenKeyboard(showing: showing)
        addTeardownBlock { @MainActor in keyboard.stop() }
        let apps = Apps(isHidden: appHidden, inFront: inFront)
        keyboard.overlay.appPresence = apps.presence
        return (keyboard.overlay, apps)
    }

    func testLettingGoWithoutChoosingPutsTheKeyboardAndTheOtherAppBack() throws {
        let (overlay, apps) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        XCTAssertTrue(overlay.isVisible)
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertFalse(overlay.isVisible)
        XCTAssertEqual(apps.changes, ["forward", "back to Safari"])
        XCTAssertNil(overlay.launcherSession)
    }

    func testLettingGoWithoutChoosingHidesKeyPathAgain() throws {
        let (overlay, apps) = try launcher(showing: false, appHidden: true)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertFalse(overlay.isVisible)
        XCTAssertEqual(apps.changes, ["forward", "hide"])
    }

    func testAChoicePutsTheKeyboardBackOnceWhicheverMessageComesFirst() throws {
        let action = { (overlay: LiveKeyboardOverlayController) in overlay.noteLauncherActionDispatched() }
        let layer = { (overlay: LiveKeyboardOverlayController) in overlay.handleLauncherLayerTransition(normalizedLayer: "base") }
        for (order, steps) in [("action first", [action, layer]), ("layer first", [layer, action])] {
            let (overlay, apps) = try launcher(showing: false, appHidden: true)
            overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
            for step in steps {
                step(overlay)
                XCTAssertFalse(overlay.isVisible, order)
                XCTAssertEqual(apps.changes, ["forward", "hide"], order)
            }
        }
    }

    /// The chosen app comes forward by itself. Going back to the old one could land on top of it.
    func testAChoiceLeavesTheFrontToWhatWasChosen() throws {
        let (overlay, apps) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.noteLauncherActionDispatched()
        XCTAssertFalse(overlay.isVisible)
        XCTAssertEqual(apps.changes, ["forward"])
    }

    func testAScriptGivesTheFrontBack() throws {
        let (overlay, apps) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.noteLauncherActionDispatched(opensSomething: false)
        XCTAssertEqual(apps.changes, ["forward", "back to Safari"])
    }

    /// The engine and KeyPath both report the layer, so the same one can arrive again.
    func testAnEndedLauncherDoesNotStartAgainUntilItsLayerIsLeft() throws {
        let (overlay, apps) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.noteLauncherActionDispatched()
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        XCTAssertFalse(overlay.isVisible)
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertEqual(apps.changes, ["forward"])
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        XCTAssertTrue(overlay.isVisible)
    }

    func testAKeyboardAlreadyShowingStays() throws {
        let (overlay, apps) = try launcher(showing: true)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertTrue(overlay.isVisible)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.noteLauncherActionDispatched()
        XCTAssertTrue(overlay.isVisible)
        XCTAssertEqual(apps.changes, [])
    }

    func testTurningTheKeyboardOnOrOffMeanwhileWins() throws {
        for appHidden in [false, true] {
            let (on, apps) = try launcher(showing: false, appHidden: appHidden)
            on.handleLauncherLayerTransition(normalizedLayer: "launcher")
            on.hideExplicitly()
            on.isVisible = true
            on.handleLauncherLayerTransition(normalizedLayer: "base")
            XCTAssertTrue(on.isVisible)
            XCTAssertFalse(apps.changes.contains("hide"), "Hiding KeyPath would hide the keyboard too.")
        }
        let (off, _) = try launcher(showing: true)
        off.handleLauncherLayerTransition(normalizedLayer: "launcher")
        off.hideExplicitly()
        off.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertFalse(off.isVisible)
        XCTAssertFalse(off.canAutoShow)
    }

    /// A layer opened from the launcher is still part of it, and another held layer is where it began.
    func testItEndsWhereItBegan() throws {
        let (overlay, _) = try launcher(showing: false)
        overlay.viewModel.liveLayerName = "nav"
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.handleLauncherLayerTransition(normalizedLayer: "window")
        XCTAssertTrue(overlay.isVisible)
        overlay.handleLauncherLayerTransition(normalizedLayer: "nav")
        XCTAssertFalse(overlay.isVisible)
    }

    func testAWindowOpenedMeanwhileDoesNotKeepTheLaunchersKeyboard() throws {
        for appHidden in [false, true] {
            let (overlay, apps) = try launcher(showing: false, appHidden: appHidden)
            overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
            overlay.hide(for: .settings)
            overlay.handleLauncherLayerTransition(normalizedLayer: "base")
            XCTAssertEqual(apps.changes, ["forward"], "Settings stays in front.")
            overlay.restore(after: .settings)
            XCTAssertFalse(overlay.isVisible)
        }
    }

    /// Settings that is already open behind another app has no new hold to take.
    func testSettingsAlreadyOpenStaysInFront() throws {
        let (overlay, apps) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        SettingsNavigationCoordinator(overlay: overlay).store(notification: .openSettingsRules)
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertFalse(overlay.isVisible)
        XCTAssertEqual(apps.changes, ["forward"])
    }

    /// "Run this script?" and the questions about links open here. Letting go put another app over them.
    func testAQuestionStaysInFront() throws {
        for appHidden in [false, true] {
            let (overlay, apps) = try launcher(showing: false, appHidden: appHidden)
            overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
            var asked = 0
            ActionConfirmationPrompts.present(onBusy: { XCTFail("Nothing else is asking.") }, over: overlay) { asked += 1 }
            overlay.handleLauncherLayerTransition(normalizedLayer: "base")
            XCTAssertEqual(asked, 1)
            XCTAssertFalse(overlay.isVisible)
            XCTAssertEqual(apps.changes, ["forward", "forward"])
            XCTAssertEqual(apps.inFront, "KeyPath")
            XCTAssertFalse(apps.isHidden)
            ActionConfirmationPrompts.close()
            XCTAssertEqual(apps.changes.last, appHidden ? "hide" : "back to Safari", "Typing goes where it did before")
        }
    }

    /// The launcher's own app is only the right one while nothing else has come forward.
    func testAQuestionGoesBackToWhatWasInFrontOfIt() throws {
        let (overlay, apps) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.noteLauncherActionDispatched()
        apps.inFront = "Mail"
        ActionConfirmationPrompts.present(onBusy: {}, over: overlay) {}
        var frontAtAnswer: String?
        ActionConfirmationPrompts.close { frontAtAnswer = apps.inFront }
        XCTAssertEqual(frontAtAnswer, "Mail", "Given back before the answer runs")

        let (settings, others) = try launcher(showing: false)
        settings.handleLauncherLayerTransition(normalizedLayer: "launcher")
        settings.comeForwardForWindow()
        ActionConfirmationPrompts.present(onBusy: {}, over: settings) {}
        ActionConfirmationPrompts.close()
        XCTAssertEqual(others.inFront, "KeyPath", "Settings was in front")
    }

    func testAWindowOpenedDuringAQuestionStays() throws {
        let (overlay, apps) = try launcher(showing: false)
        ActionConfirmationPrompts.present(onBusy: {}, over: overlay) {}
        overlay.comeForwardForWindow()
        ActionConfirmationPrompts.close()
        XCTAssertEqual(apps.inFront, "KeyPath")
    }

    func testAnAppAskedToComeForwardCountsAsInFront() {
        var coming = ComingForward<String>()
        let now = ContinuousClock.now
        XCTAssertNil(coming.other(frontmost: "KeyPath", own: "KeyPath", now: now))
        coming.ask("Safari", now: now)
        XCTAssertEqual(coming.other(frontmost: "KeyPath", own: "KeyPath", now: now), "Safari")
        XCTAssertEqual(coming.other(frontmost: "Mail", own: "KeyPath", now: now), "Mail")
        XCTAssertNil(coming.other(frontmost: "KeyPath", own: "KeyPath", now: now + .seconds(2)))
    }

    /// The whole way from a script's key to the app that was in front.
    func testRunningAScriptGivesTheFrontBack() async throws {
        let suite = "LauncherSessionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let security = ScriptSecurityService(defaults: defaults, approvals: InMemoryScriptApprovalStore())
        security.isScriptExecutionEnabled = true
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("front-\(UUID().uuidString).sh")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        defer { try? FileManager.default.removeItem(at: script) }
        let (overlay, apps) = try launcher(showing: false)
        let dispatcher = ActionDispatcher(scriptSecurityService: security, scriptExecutor: { _ in }, launcherKeyboard: { overlay })
        dispatcher.onScriptConfirmationNeeded = { $0.runOnce() }
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + script.path)))
        await dispatcher.scriptTask?.value
        XCTAssertEqual(apps.inFront, "Safari")
    }

    /// The layer's message can come first. KeyPath is hidden by then, and comes back for the question.
    func testAQuestionAfterTheLauncherEndedComesForward() throws {
        let (overlay, apps) = try launcher(showing: false, appHidden: true)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertTrue(apps.isHidden)
        ActionConfirmationPrompts.present(onBusy: {}, over: overlay) {}
        defer { ActionConfirmationPrompts.close() }
        XCTAssertFalse(apps.isHidden)
        XCTAssertEqual(apps.inFront, "KeyPath")
        XCTAssertFalse(overlay.isVisible)
    }

    func testAPackPageStaysInFront() throws {
        for alreadyOpen in [false, true] {
            let (overlay, apps) = try launcher(showing: false)
            let controller = PackDetailWindowController(overlay: overlay)
            let window = OffscreenWindow()
            let place = {
                controller.place(NSView(), for: PackRegistry.launcher, packSwitch: PackSwitch(undo: { _ in nil }, tellWithoutPage: { _ in }),
                                 fromOverlay: false) { window }
            }
            if alreadyOpen { place() }
            overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
            let broughtBack = controller.bringBackCurrentPage(for: PackRegistry.launcher, turningOn: false)
            XCTAssertEqual(broughtBack, alreadyOpen)
            if !broughtBack { place() }
            overlay.handleLauncherLayerTransition(normalizedLayer: "base")
            XCTAssertEqual(apps.changes, ["forward"])
        }
    }

    /// The editor is part of the keyboard, so opening it there keeps both.
    func testOpeningTheEditorKeepsTheKeyboard() throws {
        let (overlay, apps) = try launcher(showing: false, appHidden: true)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.openInspector(animated: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertTrue(overlay.isVisible)
        XCTAssertFalse(apps.isHidden)
        XCTAssertEqual(apps.inFront, "KeyPath")
    }

    /// Spotlight and Mission Control close again when another app comes forward.
    func testWhatMacOSShowsOverEveryAppIsLeftAlone() throws {
        for action in ActionDispatcher.opensOverEveryApp {
            let (overlay, apps) = try launcher(showing: false)
            let dispatcher = ActionDispatcher(launcherKeyboard: { overlay })
            overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
            dispatcher.dispatch(message: "system:\(action)", origin: .engine)
            overlay.handleLauncherLayerTransition(normalizedLayer: "base")
            XCTAssertFalse(overlay.isVisible)
            XCTAssertEqual(apps.changes, ["forward"], action)
        }
    }

    /// Going back to the old app first must not undo the choice that follows.
    func testAChosenAppEndsUpInFrontWhicheverMessageComesFirst() throws {
        for layerFirst in [true, false] {
            let (overlay, apps) = try launcher(showing: false)
            let open = {
                apps.inFront = "Mail"
                overlay.noteLauncherActionDispatched()
            }
            overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
            if !layerFirst { open() }
            overlay.handleLauncherLayerTransition(normalizedLayer: "base")
            if layerFirst { open() }
            XCTAssertEqual(apps.inFront, "Mail")
            XCTAssertFalse(overlay.isVisible)
        }
    }

    private func makeManager() throws -> RuleCollectionsManager {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("launcher-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        let defaultsSuite = "KeyPathTests.launcher-session.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
        addTeardownBlock { defaults.removePersistentDomain(forName: defaultsSuite) }
        let collectionStore = RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json"))
        let customRulesStore = CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))

        return RuleCollectionsManager(
            ruleCollectionStore: collectionStore,
            customRulesStore: customRulesStore,
            configurationService: ConfigurationService.sessionTestService(
                configDirectory: directory.path,
                ruleCollectionStore: collectionStore,
                customRulesStore: customRulesStore
            ),
            keymapPreferences: defaults,
            preferencesService: PreferencesService(leaderDefaults: defaults, defaults: defaults),
            installedPackTracker: InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json")),
            notificationCenter: NotificationCenter()
        )
    }

    /// Only a held layer comes back to the launcher. After a switch there is nothing to wait for.
    func testSwitchingToAnotherLayerEndsIt() async throws {
        let (overlay, apps) = try launcher(showing: false)
        let manager = try makeManager()
        overlay.ruleCollectionsManager = manager
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.handleLauncherLayerTransition(normalizedLayer: "window")
        XCTAssertNotNil(overlay.launcherSession, "A held layer is still the launcher's.")
        _ = await manager.switchLayer(to: "nav") { _ in .success }
        overlay.handleLauncherLayerTransition(normalizedLayer: "nav")
        XCTAssertNil(overlay.launcherSession)
        XCTAssertFalse(overlay.isVisible)
        XCTAssertEqual(apps.changes, ["forward", "back to Safari"])
    }
}
