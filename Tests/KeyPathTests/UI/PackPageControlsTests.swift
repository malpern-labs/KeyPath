import AppKit
@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
import SwiftUI
import XCTest

/// Presses what a person presses on a pack's page: its switch, its question and its options, with real
/// rules underneath. Each part was tested alone, and the faults were in how they met.
@MainActor
final class PackPageControlsTests: KeyPathAsyncTestCase {
    /// Only how long to wait before failing. Rules are really validated here, which is slow on a busy Mac.
    private static let patience: TimeInterval = 60

    private var directory: URL!
    private var preferences: IsolatedPreferenceDefaults!
    private var manager: RuleCollectionsManager!
    private var model: KanataViewModel!
    private var window: OffscreenWindow!

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        nameControls(true)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        preferences = try IsolatedPreferenceDefaults()
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(
            configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules
        )
        manager = RuleCollectionsManager(
            ruleCollectionStore: collections, customRulesStore: rules, configurationService: service,
            keymapPreferences: preferences.defaults,
            preferencesService: PreferencesService(leaderDefaults: preferences.defaults, defaults: preferences.defaults),
            installedPackTracker: InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        )
        manager.ruleCollections = RuleCollectionCatalog().defaultCollections()
        manager.customRules = []
        try await service.saveRuleState(
            ruleCollections: manager.ruleCollections, customRules: [], collectionStore: collections, customStore: rules
        )
        manager.ruleCollections = try await collections.loadForMutation()
        model = KanataViewModel(manager: RuntimeCoordinator(
            injectedConfigurationService: service, injectedRuleCollectionsManager: manager
        ))
        manager.onRulesChanged = { ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied) }
    }

    override func tearDown() async throws {
        window?.contentView = nil
        nameControls(false)
        window = nil
        model = nil
        manager = nil
        preferences = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    // MARK: - The page

    /// SwiftUI names its controls only when something like VoiceOver asks, in this older way.
    private func nameControls(_ on: Bool) {
        NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: on), with: "AXEnhancedUserInterface"
        )
    }

    private var packSwitch: PackSwitch!
    private let pack = PackRegistry.capsLockToEscape
    private let control = "rules-summary-segment-button-⌃-control"

    private func openPage() {
        let manager = manager!
        packSwitch = PackSwitch(undo: {
            try await PackInstaller.shared.undo($0, manager: manager, installedPackTracker: manager.installedPackTracker)
        }, tellWithoutPage: { XCTFail($0) })
        window = OffscreenWindow()
        window.contentView = NSHostingView(rootView: PackDetailView(pack: pack, packSwitch: packSwitch).environment(model))
        window.setContentSize(NSSize(width: 900, height: 1400))
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// A control by the name that VoiceOver and the trials on a virtual Mac use.
    private func find(_ identifier: String, in window: NSWindow) -> NSObject? {
        func look(_ element: Any) -> NSObject? {
            guard let element = element as? NSObject else { return nil }
            if (element as? NSAccessibilityElementProtocol)?.accessibilityIdentifier?() == identifier { return element }
            let children = element.perform(#selector(NSView.accessibilityChildren))?.takeUnretainedValue() as? [Any]
            return children?.lazy.compactMap(look).first
        }
        window.contentView?.layoutSubtreeIfNeeded()
        return window.contentView.flatMap(look)
    }

    private func press(_ identifier: String, in window: NSWindow? = nil) throws {
        let control = try XCTUnwrap(find(identifier, in: window ?? self.window), "no \(identifier)")
        _ = control.perform(#selector(NSView.accessibilityPerformPress))
    }

    /// Press something that asks, and return the question.
    private func ask(by identifier: String) async throws -> NSWindow {
        let asked = expectation(description: "the page asks")
        window.sheetChanged = { asked.fulfill() }
        try press(identifier)
        await fulfillment(of: [asked], timeout: Self.patience)
        window.sheetChanged = {}
        return try XCTUnwrap(window.attachedSheet)
    }

    private func answer(_ identifier: String, in question: NSWindow) async throws {
        let closed = expectation(description: "the question closes")
        window.sheetChanged = { closed.fulfill() }
        try press(identifier, in: question)
        await fulfillment(of: [closed], timeout: Self.patience)
        window.sheetChanged = {}
        await packSwitch.queue.run {}
    }

    /// A rule of the person's own on the pack's key, so that turning the pack on has to ask.
    private func haveARuleOnCapsLock() async {
        let saved = await manager.saveCustomRule(CustomRule(input: "caps", action: .keystroke(key: "b")))
        XCTAssertTrue(saved)
    }

    private func isOn() async -> Bool {
        await manager.installedPackTracker.isInstalled(packID: pack.id)
    }

    private var hold: String? {
        manager.ruleCollections.first { $0.id == pack.associatedCollectionID }?.configuration.tapHoldPickerConfig?.selectedHoldOutput
    }

    private var myRuleIsOn: Bool? {
        manager.customRules.first { $0.input == "caps" }?.isEnabled
    }

    // MARK: - Tests

    func testTheSwitchTurnsThePackOnAndOff() async throws {
        openPage()
        try press("pack-detail-toggle")
        await packSwitch.queue.run {}
        let turnedOn = await isOn()
        XCTAssertTrue(turnedOn)
        try press("pack-detail-toggle")
        await packSwitch.queue.run {}
        let stillOn = await isOn()
        XCTAssertFalse(stillOn)
        XCTAssertNil(window.attachedSheet)
    }

    func testCancelLeavesEverythingAsItWas() async throws {
        await haveARuleOnCapsLock()
        openPage()
        let question = try await ask(by: "pack-detail-toggle")
        try await answer("pack-install-preview-cancel", in: question)
        let on = await isOn()
        XCTAssertFalse(on)
        XCTAssertEqual(myRuleIsOn, true)
        XCTAssertFalse(packSwitch.isAsking)
        // The switch went back too: pressing it asks again, where a switch left on would turn off.
        _ = try await ask(by: "pack-detail-toggle")
    }

    func testAnOptionWaitsForTheAnswerAndIsSavedWithYes() async throws {
        await haveARuleOnCapsLock()
        openPage()
        let question = try await ask(by: control)
        XCTAssertNotEqual(hold, "lctl", "nothing is saved before the answer")
        try await answer("pack-install-preview-confirm", in: question)
        let on = await isOn()
        XCTAssertTrue(on)
        XCTAssertEqual(hold, "lctl")
        XCTAssertNotEqual(myRuleIsOn, true)
    }

    func testAnOptionIsDroppedWithNo() async throws {
        await haveARuleOnCapsLock()
        openPage()
        let before = hold
        let question = try await ask(by: control)
        try await answer("pack-install-preview-cancel", in: question)
        let on = await isOn()
        XCTAssertFalse(on)
        XCTAssertEqual(hold, before)
        XCTAssertEqual(myRuleIsOn, true)
        // Turning the pack on afterwards must not bring the dropped option with it.
        let again = try await ask(by: "pack-detail-toggle")
        try await answer("pack-install-preview-confirm", in: again)
        XCTAssertEqual(hold, before)
    }
}
