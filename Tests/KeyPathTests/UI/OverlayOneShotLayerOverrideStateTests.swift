@testable import KeyPathAppKit
import XCTest

@MainActor
final class OverlayOneShotLayerOverrideStateTests: XCTestCase {
    func testActivateKeepsLayerUntilCleared() {
        let state = OneShotLayerOverrideState(timeoutDuration: .seconds(1), sleep: Self.cancelAwareSleep)

        state.activate("nav")
        XCTAssertEqual(state.currentLayer, "nav")

        state.clear()
        XCTAssertNil(state.currentLayer)
    }

    func testClearOnKeyPressIgnoresModifierKeys() {
        let state = OneShotLayerOverrideState(timeoutDuration: .seconds(1), sleep: Self.cancelAwareSleep)

        state.activate("nav")
        let cleared = state.clearOnKeyPress("leftshift")

        XCTAssertNil(cleared)
        XCTAssertEqual(state.currentLayer, "nav")

        state.clear()
    }

    func testClearOnKeyPressReturnsLayerForNonModifier() {
        let state = OneShotLayerOverrideState(timeoutDuration: .seconds(1), sleep: Self.cancelAwareSleep)

        state.activate("nav")
        let cleared = state.clearOnKeyPress("a")

        XCTAssertEqual(cleared, "nav")
        XCTAssertNil(state.currentLayer)
    }

    func testImmediateTimeoutClearsLayer() async {
        let state = OneShotLayerOverrideState(timeoutDuration: .nanoseconds(1), sleep: { _ in })

        state.activate("nav")
        await waitUntil { state.currentLayer == nil }

        XCTAssertNil(state.currentLayer)
    }

    nonisolated static let cancelAwareSleep: @Sendable (Duration) async -> Void = { _ in
        while !Task.isCancelled {
            await Task.yield()
        }
    }
}
