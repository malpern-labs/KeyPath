@testable import KeyPathAppKit
import XCTest

@MainActor
final class ApplicationTerminationCoordinatorTests: XCTestCase {
    func testCleanupPrecedesWindowsPluginsAndReplyAndCoalescesRepeatedQuit() async {
        let coordinator = ApplicationTerminationCoordinator()
        var phases: [String] = []
        var cleanup: CheckedContinuation<Bool, Never>?
        var flush: CheckedContinuation<Void, Never>?
        let request = {
            coordinator.request(
                suppressStarts: { phases.append("hold:\($0)") },
                stop: { phases.append("stop"); return await withCheckedContinuation { cleanup = $0 } },
                mayStayOpen: { false },
                cleanupRefused: { _ in XCTFail("unexpected refusal") },
                finish: {
                    phases.append("windows/plugins")
                    await withCheckedContinuation { flush = $0 }
                },
                reply: { phases.append("reply:\($0)") }
            )
        }
        request()
        XCTAssertEqual(phases, ["hold:true"], "Queued starts must be invalidated before the asynchronous hop")
        request()
        while cleanup == nil {
            await Task.yield()
        }
        XCTAssertEqual(phases, ["hold:true", "stop"])
        cleanup?.resume(returning: true)
        while flush == nil {
            await Task.yield()
        }
        request()
        XCTAssertTrue(coordinator.isPending)
        XCTAssertEqual(phases, ["hold:true", "stop", "windows/plugins"], "Keep the start hold and defer reply while plugins finish")
        flush?.resume()
        while !phases.contains("reply:true") {
            await Task.yield()
        }
        XCTAssertEqual(phases, ["hold:true", "stop", "windows/plugins", "reply:true"])
        XCTAssertTrue(coordinator.isPending, "Keep runtime admission held until process exit")
    }

    func testOrdinaryQuitRefusalPreservesEvidenceAndStillQuits() async {
        let coordinator = ApplicationTerminationCoordinator()
        var phases: [String] = []
        coordinator.request(
            suppressStarts: { phases.append("hold:\($0)") }, stop: { false }, mayStayOpen: { false },
            cleanupRefused: { phases.append("refused/cancel:\($0)") },
            finish: { XCTFail("refused ordinary cleanup must reply without another asynchronous preparation hop") },
            reply: { phases.append("reply:\($0)") }
        )
        while !phases.contains("reply:true") {
            await Task.yield()
        }
        XCTAssertEqual(phases, ["hold:true", "refused/cancel:false", "reply:true"])
    }

    func testUpdateBecomingExpectedDuringCleanupCancelsWithoutClosingUIAndAllowsRetry() async {
        let coordinator = ApplicationTerminationCoordinator()
        let expectation = UpdateTerminationExpectation()
        var cleanup: CheckedContinuation<Bool, Never>?
        var phases: [String] = []
        coordinator.request(
            suppressStarts: { phases.append("hold:\($0)") },
            stop: { await withCheckedContinuation { cleanup = $0 } },
            mayStayOpen: { expectation.isExpected },
            cleanupRefused: { phases.append("refused/cancel:\($0)") },
            finish: { XCTFail("cancelled update closed windows or flushed plugins") },
            reply: { phases.append("reply:\($0)") }
        )
        while cleanup == nil {
            await Task.yield()
        }
        expectation.willExtract()
        cleanup?.resume(returning: false)
        while !phases.contains("reply:false") {
            await Task.yield()
        }
        XCTAssertEqual(phases, ["hold:true", "refused/cancel:true", "hold:false", "reply:false"])
        XCTAssertFalse(coordinator.isPending)
        coordinator.request(
            suppressStarts: { phases.append("retry-hold:\($0)") }, stop: { true },
            mayStayOpen: { expectation.isExpected }, cleanupRefused: { _ in XCTFail() },
            finish: { phases.append("retry-finish") }, reply: { phases.append("retry-reply:\($0)") }
        )
        while !phases.contains("retry-reply:true") {
            await Task.yield()
        }
        XCTAssertEqual(Array(phases.suffix(3)), ["retry-hold:true", "retry-finish", "retry-reply:true"])
    }

    /// Somebody who chose Quit Anyway must not wait for the cleanup that is stuck.
    func testRunningOutOfPatienceQuitsOnceWithoutCleanup() async {
        let coordinator = ApplicationTerminationCoordinator()
        var cleanup: CheckedContinuation<Bool, Never>?
        var phases: [String] = []
        let replied = XCTestExpectation(description: "Quit")
        coordinator.request(
            .mustQuit(within: .milliseconds(1)),
            suppressStarts: { _ in }, stop: { await withCheckedContinuation { cleanup = $0 } },
            mayStayOpen: { true },
            cleanupRefused: { phases.append("refused/open:\($0)") },
            finish: { XCTFail("Cleanup did not succeed") },
            reply: { phases.append("reply:\($0)"); replied.fulfill() }
        )
        await fulfillment(of: [replied], timeout: hangLimit)
        while cleanup == nil {
            await Task.yield()
        }
        cleanup?.resume(returning: true)
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        XCTAssertEqual(phases, ["refused/open:false", "reply:true"])
    }

    /// Restart arrived while an ordinary Quit was cleaning up, was ignored, and the Quit then stayed open.
    func testARestartDuringAPendingQuitMakesItQuit() async {
        let coordinator = ApplicationTerminationCoordinator()
        var cleanup: CheckedContinuation<Bool, Never>?
        var phases: [String] = []
        let replied = XCTestExpectation(description: "Answered")
        func request(_ urgency: ApplicationTerminationCoordinator.Urgency) {
            coordinator.request(
                urgency, suppressStarts: { _ in }, stop: { await withCheckedContinuation { cleanup = $0 } },
                mayStayOpen: { true }, cleanupRefused: { phases.append("refused/open:\($0)") },
                finish: { XCTFail("Cleanup did not succeed") },
                reply: { phases.append("reply:\($0)"); replied.fulfill() }
            )
        }
        request(.ordinary)
        while cleanup == nil {
            await Task.yield()
        }
        request(.mustQuit(within: .seconds(60)))
        cleanup?.resume(returning: false)
        await fulfillment(of: [replied], timeout: hangLimit)
        XCTAssertEqual(phases, ["refused/open:false", "reply:true"])
    }

    /// KeyPath asked for a restart to put Caps Lock back, and then cancelled the restart.
    func testLoggingOutOrRestartingIsToldApartFromQuit() {
        let event = NSAppleEventDescriptor(
            eventClass: kCoreEventClass, eventID: kAEQuitApplication, targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        XCTAssertFalse(AppDelegate.systemIsEnding(quitEvent: nil), "Quit from the menu")
        XCTAssertFalse(AppDelegate.systemIsEnding(quitEvent: event), "Quit from the Dock or another app")
        event.setAttribute(NSAppleEventDescriptor(enumCode: kAERestart), forKeyword: AEKeyword(kAEQuitReason))
        XCTAssertTrue(AppDelegate.systemIsEnding(quitEvent: event))
        event.setAttribute(NSAppleEventDescriptor(enumCode: OSType(kAEQuitAll)), forKeyword: AEKeyword(kAEQuitReason))
        XCTAssertFalse(AppDelegate.systemIsEnding(quitEvent: event), "Quitting every app leaves the Mac on")
    }

    func testAbortedExtractionClearsExpectationButStagedInstallerSurvivesLaterAbort() {
        let expectation = UpdateTerminationExpectation()
        XCTAssertFalse(expectation.isExpected)
        expectation.willExtract()
        XCTAssertTrue(expectation.isExpected)
        expectation.didAbort()
        XCTAssertFalse(expectation.isExpected)
        expectation.willInstall()
        expectation.didFinishCycle(errorOccurred: false)
        XCTAssertTrue(expectation.isExpected, "A successful cycle can leave installation scheduled for Quit")
        expectation.didAbort()
        XCTAssertTrue(expectation.isExpected, "A later check error cannot prove an external staged installer was cancelled")
    }
}
