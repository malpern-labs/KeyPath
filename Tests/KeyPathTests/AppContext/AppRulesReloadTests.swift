@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

/// Saves, Reset, the file watcher and the command line all reload through one coordinator.
/// Its news of a reload must reach the app rules, because the engine lets go of the app's key.
@MainActor
final class AppRulesReloadTests: KeyPathTestCase {
    func testAReloadPressesTheCurrentAppsKeyAgain() async throws {
        try await assertPressedAgain { $0.configReloadCoordinator.onReloadSuccess?() }
    }

    /// While a key is held, the engine answers a reload before it has happened. Its later news counts too.
    func testTheEnginesOwnNewsOfAReloadPressesTheKeyAgain() async throws {
        try await assertPressedAgain { $0.ruleCollectionsManager.onEngineReloaded?() }
    }

    private func assertPressedAgain(_ reload: (RuntimeCoordinator) -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppKeymapStore.testStore(at: directory.appendingPathComponent("AppKeymaps.json"))
        try await store.saveKeymaps([AppKeymap(bundleIdentifier: "test.app", displayName: "Test App", overrides: [])])

        let pressedTwice = expectation(description: "the key is pressed again")
        pressedTwice.expectedFulfillmentCount = 2
        let service = AppContextService(appKeymapStore: store) { _, action in
            if action == .press { pressedTwice.fulfill() }
            return true
        }
        await service.reloadMappings()
        await service.simulateAppActivation(bundleIdentifier: "test.app")

        let coordinator = RuntimeCoordinator(appContextService: service)
        reload(coordinator)
        await fulfillment(of: [pressedTwice], timeout: hangLimit)
    }
}
