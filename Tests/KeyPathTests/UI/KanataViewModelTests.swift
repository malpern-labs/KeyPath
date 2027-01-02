import AppKit
@testable import KeyPathAppKit
import KeyPathRulesCore
import Observation
import SwiftUI
@preconcurrency import XCTest

@MainActor
final class KanataViewModelTests: KeyPathTestCase {
    func testRuntimeStatusIsAvailableImmediatelyAndObservedFromItsOwners() {
        let manager = RuntimeCoordinator()
        manager.lastError = "Runtime stopped"
        let viewModel = KanataViewModel(manager: manager)

        assertObserved({ viewModel.lastError }, changing: { manager.lastError = nil },
                       from: "Runtime stopped", to: nil)
        assertObserved({ viewModel.currentLayerName }, changing: {
            manager.ruleCollectionsManager.onLayerChanged?("nav")
        }, from: RuleCollectionLayer.base.displayName, to: "nav")
        assertObserved({ viewModel.capsPausedMessage }, changing: {
            manager.serviceLifecycleCoordinator.sessionCapsPaused = "Selected keyboard disconnected"
        }, from: nil, to: "Selected keyboard disconnected")
        assertObserved({ viewModel.capsPausedMessage }, changing: {
            manager.serviceLifecycleCoordinator.sessionCapsPaused = nil
        }, from: "Selected keyboard disconnected", to: nil)
        let recovery = UUID()
        assertObserved({ viewModel.isPausedByMacOS }, changing: {
            manager.serviceLifecycleCoordinator.setSecureInputPause(true, recovery: recovery)
        }, from: false, to: true)
        assertObserved({ viewModel.isPausedByMacOS }, changing: {
            manager.serviceLifecycleCoordinator.setSecureInputPause(false, recovery: recovery)
        }, from: true, to: false)
    }

    func testRepeatedRuleFailureIsReportedAgain() throws {
        let manager = RuntimeCoordinator()
        let viewModel = KanataViewModel(manager: manager)
        let message = "Could not write configuration"

        manager.ruleCollectionsManager.onError?(message)
        let first = try XCTUnwrap(viewModel.ruleFailure)
        XCTAssertEqual(first.message, message)

        let changed = observeChange { viewModel.ruleFailure }
        manager.ruleCollectionsManager.onError?(message)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 0), .completed)
        let retry = try XCTUnwrap(viewModel.ruleFailure)
        XCTAssertNotEqual(retry, first)
        XCTAssertEqual(retry.message, message)
    }

    func testWarningsReachToastOncePerChangeAndCanRepeatAfterClear() {
        let manager = RuntimeCoordinator()
        let viewModel = KanataViewModel(manager: manager)
        let lifecycle = manager.serviceLifecycleCoordinator
        let warning = "Caps Lock rules are off"

        lifecycle.onWarning?(warning)
        XCTAssertEqual(viewModel.toastMessage, warning)
        XCTAssertEqual(viewModel.toastType, .warning)

        viewModel.toastMessage = nil
        lifecycle.onWarning?(warning)
        manager.lastError = "Runtime stopped"
        XCTAssertNil(viewModel.toastMessage)

        lifecycle.onWarning?(nil)
        lifecycle.onWarning?(warning)
        XCTAssertEqual(viewModel.toastMessage, warning)
    }

    /// The question used to be a sheet on the launch window, which is closed by then.
    func testQuestionsAndFailuresOpenTheirOwnWindow() async throws {
        let context = RuleConflictContext(
            newRule: .init(name: "New", icon: "keyboard", summary: "", mappings: []),
            existingRule: .init(name: "Existing", icon: "keyboard", summary: "", mappings: []),
            conflictingKeys: ["a"]
        )
        var failures: [String] = []
        var questions = RuleQuestions.unanswered.failing { failures.append($1 ? "Loading: \($0)" : $0) }
        questions.ruleConflict = { $0 == context ? .keepNew : nil }
        let manager = RuntimeCoordinator(ruleQuestions: questions)
        let choice = await manager.ruleCollectionsManager.onConflictResolution?(context)
        XCTAssertEqual(choice, .keepNew)
        manager.ruleCollectionsManager.onError?("Disk full")
        XCTAssertEqual(failures, ["Disk full"])
        XCTAssertNil(manager.lastError, "A refused edit isn't why remapping stopped")
        let shown = manager.ruleFailure
        manager.lastError = "The engine stopped"
        XCTAssertEqual(manager.ruleFailure, shown, "A service error must not pass for a rule failure somebody saw")
        manager.ruleCollectionsManager.isLoadingRules = true
        manager.ruleCollectionsManager.onError?("Unreadable")
        XCTAssertEqual(failures, ["Disk full", "Loading: Unreadable"])

        _ = NSApplication.shared
        var panel: NSPanel?
        var reply: (@MainActor (Bool?) -> Void)?
        let opened = XCTestExpectation(description: "Window opened")
        let question = Task {
            await RuleQuestionWindow.ask(title: "Question", present: { panel = $0; opened.fulfill() }) { answer in
                let _ = reply = answer
                Text("Which one?")
            }
        }
        await fulfillment(of: [opened], timeout: hangLimit)
        let window = try XCTUnwrap(panel)
        XCTAssertNil(window.parent)
        XCTAssertGreaterThan(window.frame.height, 0)
        reply?(true)
        let answer = await question.value
        XCTAssertEqual(answer, true)
    }

    func testRuleSetupSessionIsObservedAndCancellationReturnsToSave() async throws {
        _ = NSApplication.shared
        var requestedSettingsTab: Notification.Name?
        let manager = RuntimeCoordinator { name, _ in requestedSettingsTab = name }
        let viewModel = KanataViewModel(manager: manager)
        let presentSetup = try XCTUnwrap(manager.ruleCollectionsManager.onPrerequisiteSetup)
        let context = RulePrerequisiteResolutionContext(
            operation: .enable,
            candidate: RuleCollection(
                id: UUID(), name: "Quick Launcher", summary: "", category: .custom,
                mappings: [], isEnabled: false
            ),
            prerequisites: [], affectedConsumers: [], availableProviders: []
        )
        let opened = observeChange { viewModel.pendingRuleSetup?.id }
        let request = Task {
            let result = await presentSetup(context) { _ in
                XCTFail("Cancelling rule setup must not apply any changes")
                return .failure(CancellationError())
            }
            return !result.success && result.error is CancellationError
        }
        let presentation = await XCTWaiter.fulfillment(of: [opened], timeout: 120)
        guard presentation == .completed else { return XCTFail("Rule setup did not present") }
        let session = try XCTUnwrap(viewModel.pendingRuleSetup)
        XCTAssertEqual(session.context, context)
        XCTAssertEqual(requestedSettingsTab, .openSettingsRules)

        assertObserved({ viewModel.pendingRuleSetup?.id }, changing: {
            session.finish(.failure(CancellationError()))
        }, from: session.id, to: nil)
        guard viewModel.pendingRuleSetup == nil else { return XCTFail("Rule setup was not cancelled") }
        let cancelled = await request.value
        XCTAssertTrue(cancelled)
    }

    /// Both were sheets in Settings, so nobody saw them when it was closed or behind.
    func testQuestionsAboutOtherRulesDoNotNeedSettings() async {
        let leader = UUID()
        let needed = RulePrerequisiteResolutionContext(
            operation: .enable,
            candidate: RuleCollection(id: leader, name: "Launcher", summary: "", category: .custom, mappings: [], isEnabled: false),
            prerequisites: [], affectedConsumers: [], availableProviders: []
        )
        let used = RuleDependentResolutionContext(
            providerID: leader, providerName: "Leader Key", dependents: [], affectedConsumers: [], availableProviders: []
        )
        var questions = RuleQuestions.unanswered
        questions.prerequisite = { $0 == needed ? .enableRequiredProvidersAndApply : nil }
        questions.dependent = { $0 == used ? .disableAnyway : nil }
        let manager = RuntimeCoordinator(
            preferencesTabOpener: { name, _ in XCTFail("Opened Settings: \(name)") }, ruleQuestions: questions
        )
        let first = await manager.ruleCollectionsManager.onPrerequisiteResolution?(needed)
        XCTAssertEqual(first, .enableRequiredProvidersAndApply)
        let second = await manager.ruleCollectionsManager.onDependentResolution?(used)
        XCTAssertEqual(second, .disableAnyway)
    }

    /// A question holds the rule-write gate, and quitting waited with it until somebody answered.
    func testQuittingAnswersEveryQuestionWithNoChange() async {
        _ = NSApplication.shared
        let waiting = WaitingQuestions()
        var panel: NSPanel?
        let opened = XCTestExpectation(description: "Window opened")
        let ask: @MainActor () async -> Bool? = {
            await RuleQuestionWindow.askForChange(title: "Question", waiting: waiting, present: { panel = $0; opened.fulfill() }) { (_: @escaping @MainActor (Bool?) -> Void) in
                Text("Which one?")
            }
        }
        let asking = Task { await ask() }
        await fulfillment(of: [opened], timeout: hangLimit)
        waiting.isQuitting = true
        let answer = await asking.value
        XCTAssertNil(answer)
        panel = nil
        let next = await ask()
        XCTAssertNil(next)
        XCTAssertNil(panel, "Nothing more is asked")

        waiting.isQuitting = false
        let again = await waiting.answer { true }
        XCTAssertEqual(again, true, "KeyPath stayed open, so it asks again")
    }

    /// The pack questions were modal alerts, and nothing on the main actor ran until they were answered.
    func testQuittingAnswersAnAlertWithNoChange() async {
        _ = NSApplication.shared
        let waiting = WaitingQuestions()
        let alert = NSAlert()
        alert.addButton(withTitle: "Restore Previous")
        let asking = Task { await RuleQuestionWindow.askForChange(alert, waiting: waiting) }
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { alert.window.isVisible } }, object: nil)
        await fulfillment(of: [shown], timeout: hangLimit)
        waiting.isQuitting = true
        let answer = await asking.value
        XCTAssertNil(answer)
        XCTAssertFalse(alert.window.isVisible)
    }

    func testQuittingCancelsASetupThatIsWaiting() async throws {
        var quitting: [Bool] = []
        var questions = RuleQuestions.unanswered
        questions.setQuitting = { quitting.append($0) }
        let manager = RuntimeCoordinator(preferencesTabOpener: { _, _ in }, ruleQuestions: questions)
        let presentSetup = try XCTUnwrap(manager.ruleCollectionsManager.onPrerequisiteSetup)
        let context = RulePrerequisiteResolutionContext(
            operation: .enable,
            candidate: RuleCollection(id: UUID(), name: "Launcher", summary: "", category: .custom, mappings: [], isEnabled: false),
            prerequisites: [], affectedConsumers: [], availableProviders: []
        )
        let opened = observeChange { manager.pendingRuleSetup?.id }
        let request = Task { await presentSetup(context) { _ in .failure(CancellationError()) }.success }
        await fulfillment(of: [opened], timeout: hangLimit)
        manager.setQuitting(true)
        let first = await request.value
        XCTAssertFalse(first)
        let second = await presentSetup(context) { _ in .failure(CancellationError()) }.success
        XCTAssertFalse(second, "Not asked while quitting")
        XCTAssertNil(manager.pendingRuleSetup)
        manager.setQuitting(false)
        XCTAssertEqual(quitting, [true, false])
    }

    private func observeChange(_ read: () -> some Any) -> XCTestExpectation {
        let changed = XCTestExpectation(description: "Observed UI state changed")
        _ = withObservationTracking(read, onChange: { changed.fulfill() })
        return changed
    }

    private func assertObserved<Value: Equatable>(
        _ read: () -> Value, changing mutate: () -> Void, from old: Value, to new: Value,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(read(), old, file: file, line: line)
        let changed = observeChange(read)
        mutate()
        XCTAssertEqual(read(), new, file: file, line: line)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 0), .completed, file: file, line: line)
    }
}
