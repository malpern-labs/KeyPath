@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

@MainActor
final class AutoDetectKeyboardControllerTests: KeyPathAsyncTestCase {
    private var preferences: IsolatedPreferenceDefaults!
    private var controller: AutoDetectKeyboardController!
    private var tempDirectory: URL!
    private let notificationCenter = NotificationCenter()
    private var initialKeyboardEvents: [HIDDeviceMonitor.HIDKeyboardEvent] = []

    override func setUp() async throws {
        try await super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutoDetectKeyboardControllerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        preferences = try IsolatedPreferenceDefaults()
        configureController(index: KeyboardDetectionIndex(exactEntries: [
            .init(
                matchKey: "CB10:1256", matchType: .exactVIDPID, source: .via, confidence: .high,
                displayName: "Corne Keyboard", manufacturer: nil,
                qmkPath: "crkbd/rev4_0/standard", builtInLayoutId: "corne"
            )
        ]))
    }

    private func configureController(index: KeyboardDetectionIndex) {
        controller = AutoDetectKeyboardController(
            bindingStore: DeviceLayoutBindingStore.testStore(at: tempDirectory.appendingPathComponent("DeviceLayoutBindings.json")),
            recognitionService: DeviceRecognitionService(detectionIndex: index),
            defaults: preferences.defaults,
            notificationCenter: notificationCenter,
            initialKeyboardEventsProvider: { [weak self] in
                self?.initialKeyboardEvents ?? []
            }
        )
    }

    override func tearDown() async throws {
        controller.stopObserving()
        controller.dismissToast()
        controller = nil
        preferences = nil
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try await super.tearDown()
    }

    // MARK: - Lifecycle / Replay Prevention

    /// Verifies that restarting observation without a new plug-in event
    /// does not replay a stale connection and trigger a toast or auto-switch.
    func testRestartObservationDoesNotReplayStaleEvent() async {
        // Simulate a keyboard connect
        let event = HIDDeviceMonitor.HIDKeyboardEvent(
            vendorID: 0xCB10,
            productID: 0x1256,
            productName: "Corne Keyboard",
            isConnected: true
        )
        await controller.handleConnectedKeyboardForTesting(event)

        // Should have shown a toast for the detected keyboard
        XCTAssertTrue(controller.showingToast, "Toast should appear on first connect")

        // Dismiss and stop observing
        controller.dismissToast()
        controller.stopObserving()

        XCTAssertFalse(controller.showingToast)

        // Simulate disconnect so the VID:PID dedupe is cleared
        controller.handleDisconnectedKeyboardForTesting(event)

        // Restart observation — no new plug-in event occurs
        controller.startObserving()

        // Should NOT have replayed the old event
        XCTAssertFalse(controller.showingToast, "Toast should NOT appear on re-subscribe without new plug-in")
        XCTAssertNil(controller.pendingResult, "No pending result should exist from stale replay")
    }

    /// Verifies that duplicate connect notifications for the same device
    /// don't produce multiple toasts.
    func testDuplicateConnectDoesNotSpamToast() async {
        let event = HIDDeviceMonitor.HIDKeyboardEvent(
            vendorID: 0xCB10,
            productID: 0x1256,
            productName: "Corne Keyboard",
            isConnected: true
        )

        // Post the same connect event twice
        await controller.handleConnectedKeyboardForTesting(event)
        await controller.handleConnectedKeyboardForTesting(event)

        // Should show toast exactly once (connectedVIDPIDs deduplicates)
        XCTAssertTrue(controller.showingToast)
    }

    /// Verifies that disconnecting then reconnecting the same keyboard
    /// triggers detection again (connectedVIDPIDs cleared on disconnect).
    func testReconnectAfterDisconnectTriggersDetection() async {
        let event = HIDDeviceMonitor.HIDKeyboardEvent(
            vendorID: 0xCB10,
            productID: 0x1256,
            productName: "Corne Keyboard",
            isConnected: true
        )

        // First connect
        await controller.handleConnectedKeyboardForTesting(event)
        XCTAssertTrue(controller.showingToast, "Toast should appear on first connect")

        // Dismiss and disconnect
        controller.dismissToast()
        controller.handleDisconnectedKeyboardForTesting(event)

        // Reconnect
        await controller.handleConnectedKeyboardForTesting(event)

        XCTAssertTrue(controller.showingToast, "Toast should appear again after disconnect + reconnect")
    }

    /// Verifies that an unrecognized keyboard (no VID:PID match) does not show a toast.
    func testUnrecognizedKeyboardDoesNotShowToast() async {
        let event = HIDDeviceMonitor.HIDKeyboardEvent(
            vendorID: 0x1337,
            productID: 0xBEEF,
            productName: "Mystery Board",
            isConnected: true
        )
        await controller.handleConnectedKeyboardForTesting(event)

        XCTAssertFalse(controller.showingToast, "No toast for unrecognized keyboards")
        XCTAssertNil(controller.pendingResult)
        XCTAssertEqual(controller.connectedKeyboards.count, 1)
        XCTAssertEqual(controller.connectedKeyboards.first?.status, .unrecognized)
        XCTAssertEqual(controller.activeKeyboard?.keyboardName, "Mystery Board")
    }

    func testRecognizedKeyboardBecomesActiveConnectedKeyboard() async {
        let event = HIDDeviceMonitor.HIDKeyboardEvent(
            vendorID: 0xCB10,
            productID: 0x1256,
            productName: "Corne Keyboard",
            isConnected: true
        )
        await controller.handleConnectedKeyboardForTesting(event)

        XCTAssertEqual(controller.connectedKeyboards.count, 1)
        XCTAssertEqual(controller.activeKeyboard?.id, event.id)
        XCTAssertEqual(controller.activeKeyboard?.layoutId, "corne")
        XCTAssertEqual(controller.activeKeyboard?.status, .suggested)
    }

    private func corneEvent() -> HIDDeviceMonitor.HIDKeyboardEvent {
        HIDDeviceMonitor.HIDKeyboardEvent(
            vendorID: 0xCB10, productID: 0x1256, productName: "Corne Keyboard", isConnected: true
        )
    }

    private func postConnected(_ event: HIDDeviceMonitor.HIDKeyboardEvent) async throws {
        notificationCenter.post(name: .hidKeyboardConnected, object: nil, userInfo: ["event": event])
        for _ in 0 ..< 10000 where controller.connectedKeyboards.isEmpty {
            await Task.yield()
        }
    }

    /// Settings reads connected keyboards, so tracking runs from launch even
    /// while the overlay (which owns the plug-in toast) has never appeared.
    func testPlugInWhileOverlayHiddenIsTrackedWithoutToast() async throws {
        controller.startObserving()
        try await postConnected(corneEvent())

        XCTAssertEqual(controller.connectedKeyboards.count, 1)
        XCTAssertEqual(controller.activeKeyboard?.keyboardName, "Corne Keyboard")
        XCTAssertFalse(controller.showingToast, "No toast while the overlay is not on screen")
    }

    func testPlugInWhileOverlayVisibleShowsToast() async throws {
        controller.startObserving()
        controller.startObserving() // the overlay calls it again; must not double-subscribe
        controller.setFeedbackVisible(true)
        try await postConnected(corneEvent())

        XCTAssertEqual(controller.connectedKeyboards.count, 1)
        XCTAssertTrue(controller.showingToast)
    }

    func testStartupSeedAddsAppleInternalKeyboardWithoutToast() async {
        initialKeyboardEvents = [
            HIDDeviceMonitor.HIDKeyboardEvent(
                vendorID: 0x05AC,
                productID: 0x0342,
                productName: "Apple Internal Keyboard / Trackpad",
                isConnected: true
            )
        ]

        await controller.handleConnectedKeyboardForTesting(initialKeyboardEvents[0], showFeedback: false)

        XCTAssertFalse(controller.showingToast)
        XCTAssertEqual(controller.connectedKeyboards.count, 1)
        XCTAssertEqual(controller.connectedKeyboards.first?.keyboardName, "MacBook Keyboard")
        XCTAssertNotNil(controller.connectedKeyboards.first?.layoutId)
        XCTAssertEqual(controller.activeKeyboard?.id, initialKeyboardEvents.first?.id)
    }

    /// Settings' layout dropdown applies the layout and binds it to the keyboard.
    func testSelectLayoutAppliesAndRemembersLayoutForActiveKeyboard() async throws {
        let event = HIDDeviceMonitor.HIDKeyboardEvent(
            vendorID: 0x05AC, productID: 0x0342,
            productName: "Apple Internal Keyboard / Trackpad", isConnected: true
        )
        await controller.handleConnectedKeyboardForTesting(event, showFeedback: false)
        let target = try XCTUnwrap(PhysicalLayout.all.first { $0.id != controller.activeKeyboard?.layoutId })

        controller.selectLayout(target.id)

        XCTAssertEqual(preferences.defaults.string(forKey: LayoutPreferences.layoutIdKey), target.id)
        XCTAssertEqual(controller.activeKeyboard?.layoutId, target.id)
        XCTAssertEqual(controller.activeKeyboard?.status, .remembered)
    }

    func testSelectLayoutIgnoresUnknownLayout() {
        let baseline = LayoutPreferences.defaultLayoutId
        preferences.defaults.set(baseline, forKey: LayoutPreferences.layoutIdKey)
        controller.selectLayout("no-such-layout")
        XCTAssertEqual(preferences.defaults.string(forKey: LayoutPreferences.layoutIdKey), baseline)
    }

    func testLowConfidenceVendorFallbackRequiresReviewInsteadOfAutoActivation() async {
        configureController(index: KeyboardDetectionIndex(
            exactEntries: [],
            vendorFallbackEntries: [
                .init(
                    matchKey: "29EA",
                    matchType: .vendorOnly,
                    source: .qmk,
                    confidence: .low,
                    displayName: "Kinesis Advantage 360",
                    manufacturer: "Kinesis",
                    qmkPath: "kinesis/advantage360",
                    builtInLayoutId: "kinesis-360"
                )
            ]
        ))

        let event = HIDDeviceMonitor.HIDKeyboardEvent(
            vendorID: 0x29EA,
            productID: 0x1001,
            productName: "mWave",
            isConnected: true
        )
        await controller.handleConnectedKeyboardForTesting(event)

        XCTAssertFalse(controller.showingToast, "Low-confidence matches should not present an auto-detect toast")
        XCTAssertEqual(controller.connectedKeyboards.count, 1)
        XCTAssertEqual(controller.connectedKeyboards.first?.status, .possibleMatch)
        XCTAssertEqual(controller.connectedKeyboards.first?.detectedKeyboardName, "Kinesis Advantage 360")
        XCTAssertNil(controller.activeKeyboard?.layoutId, "Possible matches should not activate a layout")
    }

    /// The keyboard shown follows the one in use, and goes back when it is unplugged.
    func testUnpluggingShowsTheKeyboardShownBefore() async {
        controller.selectLayout("macbook-iso")
        let corne = HIDDeviceMonitor.HIDKeyboardEvent(vendorID: 0xCB10, productID: 0x1256, productName: "Corne", isConnected: true)
        await controller.handleConnectedKeyboardForTesting(corne, showFeedback: false)
        controller.selectLayout("sofle")
        XCTAssertEqual(shown, "sofle")
        let store = DeviceLayoutBindingStore.testStore(at: tempDirectory.appendingPathComponent("DeviceLayoutBindings.json"))
        while await store.binding(vendorID: 0xCB10, productID: 0x1256)?.layoutId != "sofle" {
            await Task.yield()
        }

        controller.handleDisconnectedKeyboardForTesting(corne)
        XCTAssertEqual(shown, "macbook-iso")
        await controller.handleConnectedKeyboardForTesting(corne, showFeedback: false)
        XCTAssertEqual(shown, "sofle", "remembered for the Corne alone")

        controller.forgetKeyboard(corne.id)
        XCTAssertEqual(shown, "macbook-iso", "forgotten, so it no longer has a picture")
    }

    func testChoosingAPossibleMatchAsksWhichKeyboardItIs() async {
        configureController(index: KeyboardDetectionIndex(exactEntries: [], vendorFallbackEntries: [
            .init(matchKey: "29EA", matchType: .vendorOnly, source: .qmk, confidence: .low, displayName: "Kinesis Advantage 360",
                  manufacturer: "Kinesis", qmkPath: "kinesis/advantage360", builtInLayoutId: "kinesis-360")
        ]))
        let event = HIDDeviceMonitor.HIDKeyboardEvent(vendorID: 0x29EA, productID: 0x1001, productName: "mWave", isConnected: true)
        await controller.handleConnectedKeyboardForTesting(event)
        controller.selectKeyboard(event.id)
        XCTAssertTrue(controller.isKeyboardSearchPresented)
        XCTAssertNotEqual(shown, "kinesis-360")
    }

    func testTheBuiltInKeyboardIsChosenOnceAndNeverOverAChoice() {
        controller.chooseBuiltInLayoutOnce(recommended: "macbook-jis")
        XCTAssertEqual(shown, "macbook-jis")
        controller.selectLayout("macbook-iso")
        controller.chooseBuiltInLayoutOnce(recommended: "macbook-jis")
        XCTAssertEqual(shown, "macbook-iso")
    }

    private var shown: String? {
        preferences.defaults.string(forKey: LayoutPreferences.layoutIdKey)
    }

    func testKeyboardsRememberedOnlyByTheOldDisplayFileAreKept() async throws {
        let old = tempDirectory.appendingPathComponent("KeyboardDisplayContexts.json")
        try Data(#"[{"vendorProductKey":"29EA:1001","layoutId":"kinesis-360","keymapId":"colemak","includePunctuationStore":"{}","keyboardName":"Kinesis","updatedAt":"2026-12-01T00:00:00Z"}]"#.utf8)
            .write(to: old)
        let store = DeviceLayoutBindingStore.testStore(at: tempDirectory.appendingPathComponent("DeviceLayoutBindings.json"))
        let binding = await store.binding(vendorID: 0x29EA, productID: 0x1001)
        XCTAssertEqual(binding?.layoutId, "kinesis-360")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    /// 1.8.0 showed the last one chosen, whichever file it was in.
    func testTheLastKeyboardChosenIn180IsKept() async throws {
        let old = tempDirectory.appendingPathComponent("KeyboardDisplayContexts.json")
        let bindings = tempDirectory.appendingPathComponent("DeviceLayoutBindings.json")
        for (shownAt, expected) in [("2026-12-02", "sofle"), ("2026-11-30", "corne")] {
            try Data(#"[{"vendorProductKey":"CB10:1256","layoutId":"corne","keyboardName":"Corne","acceptedAt":"2026-12-01T00:00:00Z"}]"#.utf8).write(to: bindings)
            try Data("""
            [{"vendorProductKey":"CB10:1256","layoutId":"sofle","keymapId":"colemak","includePunctuationStore":"{}","keyboardName":"Corne","updatedAt":"\(shownAt)T00:00:00Z"}]
            """.utf8).write(to: old)
            let binding = await DeviceLayoutBindingStore.testStore(at: bindings).binding(vendorID: 0xCB10, productID: 0x1256)
            XCTAssertEqual(binding?.layoutId, expected)
        }
    }
}
