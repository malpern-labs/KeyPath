@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathInstallationWizard
@testable import KeyPathWizardCore
import XCTest

/// The wizard "Start"/"Fix" buttons, Settings "Fix it", the CLI and RuntimeControl
/// all reach the session runtime through these two single actions.
@MainActor
final class InstallerEngineSingleActionRoutingTests: KeyPathAsyncTestCase {
    private func engine(finalContext: SystemContext, runtime: any RuntimeCoordinating) -> InstallerEngine {
        InstallerEngine(services: InstallerServices(
            systemValidator: StubSystemValidator(context: finalContext),
            runtime: runtime
        ))
    }

    func testStartActionRunsSessionStartRecipe() async {
        let runtime = SessionStartStub(startSucceeds: true)
        let ready = SystemContextBuilder(servicesHealthy: true, componentsInstalled: true).build()

        let report = await engine(finalContext: ready, runtime: runtime).runSingleAction(.startSessionRuntime)

        XCTAssertTrue(report.success, report.failureReason ?? "")
        XCTAssertEqual(report.executedRecipes.map(\.recipeID), [InstallerRecipeID.startSessionRuntime])
        XCTAssertEqual(runtime.starts, 1)
    }

    func testStartActionFailsWhenSessionRuntimeDoesNotStart() async {
        let runtime = SessionStartStub(startSucceeds: false)
        let stopped = SystemContextBuilder.cleanInstall()

        let report = await engine(finalContext: stopped, runtime: runtime).runSingleAction(.startSessionRuntime)

        XCTAssertFalse(report.success)
        XCTAssertEqual(report.executedRecipes.map(\.recipeID), [InstallerRecipeID.startSessionRuntime])
        XCTAssertEqual(report.executedRecipes.first?.success, false)
        XCTAssertEqual(runtime.starts, 1)
    }

    /// Escape, and the time limit on a fix, cancelled the start, and a cancelled start leaves remapping off.
    func testClosingSetupDoesNotCancelTheStartItAskedFor() async {
        let ready = SystemContextBuilder(servicesHealthy: true, componentsInstalled: true).build()
        let asks: [(SessionStartStub) async -> Void] = [
            { _ = try? await WizardOperations.startService(kanataManager: $0).execute { _ in } },
            { [self] in _ = await engine(finalContext: ready, runtime: $0).runSingleAction(.startSessionRuntime) }
        ]
        for (index, ask) in asks.enumerated() {
            let runtime = SessionStartStub(startSucceeds: true)
            let started = XCTestExpectation(description: "Start \(index) reached the runtime")
            let (closed, close) = AsyncStream<Void>.makeStream()
            runtime.whileStarting = {
                started.fulfill()
                // Cancelling the start ends this wait early.
                for await _ in closed {
                    break
                }
            }
            let setup = Task { await ask(runtime) }
            await fulfillment(of: [started], timeout: 10)
            setup.cancel()
            close.yield()
            await setup.value
            XCTAssertEqual(runtime.cancelledStarts, 0, "Start \(index)")
        }
    }
}

@MainActor
private final class SessionStartStub: RuntimeCoordinating {
    let startSucceeds: Bool
    var starts = 0
    var cancelledStarts = 0
    var whileStarting: () async -> Void = {}
    var lastError: String?
    var isTurnedOff = false

    init(startSucceeds: Bool) {
        self.startSucceeds = startSucceeds
    }

    func startKanata(reason _: String) async -> Bool {
        starts += 1
        await whileStarting()
        if Task.isCancelled { cancelledStarts += 1 }
        return startSucceeds
    }

    func stopKanata(reason _: String) async -> Bool {
        true
    }

    func turnOff(reason _: String) async -> Bool {
        true
    }

    func restartKanata(reason _: String) async -> Bool {
        true
    }

    func currentRuntimeStatus() async -> RuntimeStatus {
        .stopped
    }

    func isInTransientRuntimeStartupWindow() async -> Bool {
        false
    }

    func openAccessibilitySettings() {}
}
