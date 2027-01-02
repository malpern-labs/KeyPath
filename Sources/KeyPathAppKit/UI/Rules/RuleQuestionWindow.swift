import AppKit
import KeyPathCore
import SwiftUI

/// How a rule change asks its questions and reports that it failed.
struct RuleQuestions {
    var ruleConflict: @MainActor (RuleConflictContext) async -> RuleConflictChoice?
    var mappingConflict: @MainActor (MappingConflictContext) async -> UUID?
    var prerequisite: @MainActor (RulePrerequisiteResolutionContext) async -> RulePrerequisiteResolutionChoice?
    var dependent: @MainActor (RuleDependentResolutionContext) async -> RuleDependentResolutionChoice?
    var showFailure: @MainActor (_ message: String, _ whileLoading: Bool) -> Void
    /// Answers what is being asked with no change, and everything asked until this is false again.
    var setQuitting: @MainActor (Bool) -> Void

    @MainActor static let windows = RuleQuestions(
        ruleConflict: RuleQuestionWindow.ruleConflict,
        mappingConflict: RuleQuestionWindow.mappingConflict,
        prerequisite: RuleQuestionWindow.prerequisite,
        dependent: RuleQuestionWindow.dependent,
        showFailure: RuleQuestionWindow.showFailure,
        setQuitting: { WaitingQuestions.shared.isQuitting = $0 }
    )

    /// Nobody is there to answer, so nothing is replaced.
    @MainActor static let unanswered = RuleQuestions(
        ruleConflict: { _ in nil }, mappingConflict: { _ in nil }, prerequisite: { _ in nil }, dependent: { _ in nil },
        showFailure: { _, _ in }, setQuitting: { _ in }
    )
}

/// The questions that rule changes are waiting for. Each holds the rule-write gate, so everything
/// that asks while holding it goes through here, and never blocks the main actor with a modal alert.
@MainActor
final class WaitingQuestions {
    static let shared = WaitingQuestions()
    private var cancels: [UUID: @MainActor () -> Void] = [:]

    /// Answers what is being asked with nil, and everything asked until this is false again.
    var isQuitting = false {
        didSet {
            if isQuitting { cancels.values.forEach { $0() } }
        }
    }

    func answer<Answer: Sendable>(to ask: @escaping @MainActor () async -> Answer?) async -> Answer? {
        guard !isQuitting else { return nil }
        let id = UUID()
        let question = Task { await ask() }
        cancels[id] = { question.cancel() }
        defer { cancels[id] = nil }
        return await withTaskCancellationHandler { await question.value } onCancel: { question.cancel() }
    }
}

/// Shows a question or a failure about a rule change in a window of its own.
///
/// A rule change can start in Settings, on a pack's page or on the on-screen
/// keyboard, and it holds the rule-write gate while it waits for an answer. A sheet
/// needs its parent window to be open, so the question could be asked where nobody
/// saw it, and every later save then waited behind it.
@MainActor
final class RuleQuestionWindow {
    typealias Present = @MainActor (NSPanel) -> Void

    private let panel: NSPanel

    private init(title: String, content: some View, present: Present) {
        panel = NSPanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = title
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .modalPanel
        panel.collectionBehavior = [.moveToActiveSpace]
        let host = NSHostingController(rootView: content)
        panel.contentViewController = host
        panel.setContentSize(host.view.fittingSize)
        panel.center()
        present(panel)
    }

    private static func bringForward(_ panel: NSPanel) {
        LiveKeyboardOverlayController.shared.comeForwardForWindow()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Asks and waits. Cancelling the task closes the window and answers nil.
    static func ask<Answer: Sendable>(
        title: String,
        present: Present = bringForward,
        @ViewBuilder content: (@escaping @MainActor (Answer?) -> Void) -> some View
    ) async -> Answer? {
        let (answers, answer) = AsyncStream.makeStream(of: Answer?.self)
        let window = RuleQuestionWindow(title: title, content: content { answer.yield($0) }, present: present)
        defer { window.panel.close() }
        for await given in answers {
            return given
        }
        return nil
    }

    /// A question that a rule change waits for. Quitting answers nil, which changes nothing.
    static func askForChange<Answer: Sendable>(
        title: String,
        waiting: WaitingQuestions = .shared,
        present: @escaping Present = bringForward,
        @ViewBuilder content: @escaping (@escaping @MainActor (Answer?) -> Void) -> some View
    ) async -> Answer? {
        await waiting.answer { await ask(title: title, present: present, content: content) }
    }

    /// The same, for an alert. Answers the index of the button pressed.
    static func askForChange(_ alert: NSAlert, waiting: WaitingQuestions = .shared) async -> Int? {
        await waiting.answer {
            let (presses, pressed) = AsyncStream.makeStream(of: Int.self)
            LiveKeyboardOverlayController.shared.comeForwardForWindow()
            let shown = NonModalAlertPresenter.present(alert) { pressed.yield($0) }
            for await button in presses {
                return button
            }
            shown.dismiss(asButton: -1)
            return nil
        }
    }

    static func prerequisite(_ context: RulePrerequisiteResolutionContext) async -> RulePrerequisiteResolutionChoice? {
        let model = RulePrerequisiteDialogModel(context: context)
        return await askForChange(title: String(localized: "Other rules needed")) { answer in
            RulePrerequisiteResolutionDialog(model: model, onChoice: { answer($0) }, onCancel: { answer(nil) })
        }
    }

    static func dependent(_ context: RuleDependentResolutionContext) async -> RuleDependentResolutionChoice? {
        let model = RuleDependentResolutionDialogModel(context: context)
        return await askForChange(title: String(localized: "Other rules use this")) { answer in
            RuleDependentResolutionDialog(model: model, onKeepEnabled: { answer(nil) }, onDisableAnyway: { answer(.disableAnyway) })
        }
    }

    static func ruleConflict(_ context: RuleConflictContext) async -> RuleConflictChoice? {
        await askForChange(title: String(localized: "Rule Conflict")) { answer in
            RuleConflictResolutionDialog(context: context, onChoice: { answer($0) }, onCancel: { answer(nil) })
        }
    }

    static func mappingConflict(_ context: MappingConflictContext) async -> UUID? {
        await askForChange(title: String(localized: "Rule Conflict")) { answer in
            MappingConflictResolutionDialog(context: context, onChoice: { answer($0) }, onCancel: { answer(nil) })
        }
    }

    private static var failure: Task<Void, Never>?

    /// A newer failure replaces the one on screen.
    static func showFailure(_ message: String, whileLoading: Bool) {
        showFailure(message, title: whileLoading ? String(localized: "KeyPath couldn’t apply your saved rules") : String(localized: "Your change wasn’t saved"))
    }

    static func showFailure(_ message: String, title: String) {
        failure?.cancel()
        failure = Task {
            _ = await ask(title: title) { answer in
                RuleFailureView(title: title, message: message) { answer(true) }
            }
        }
    }

    private static var quitQuestion: Task<Void, Never>?

    /// KeyPath has already stayed open, so nothing waits for the answer.
    static func offerToQuitAnyway(present: @escaping Present = bringForward, quit: @escaping @MainActor () -> Void) {
        quitQuestion?.cancel()
        quitQuestion = Task {
            let title = String(localized: "KeyPath couldn’t put your keyboard back to normal")
            let quits = await ask(title: title, present: present) { answer in
                RuleFailureView(
                    title: title,
                    message: String(localized: "If you quit now, Caps Lock may not work until you restart your Mac."),
                    dismissTitle: String(localized: "Keep KeyPath Open"),
                    onProceed: { answer(true) },
                    onDismiss: { answer(false) }
                )
            }
            if quits == true, !Task.isCancelled { quit() }
        }
    }
}

/// Says that a rule change didn't happen, and why.
struct RuleFailureView: View {
    let title: String
    let message: String
    var dismissTitle = String(localized: "OK")
    /// Quits although it isn't safe. Nil when there is nothing to choose.
    var onProceed: (() -> Void)?
    let onDismiss: () -> Void
    @FocusState private var dismissIsFocused: Bool
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityIdentifier("rule-failure-message")
            HStack {
                if let onProceed {
                    Button("Quit Anyway", action: onProceed)
                        .accessibilityIdentifier("quit-anyway-button")
                }
                Button(dismissTitle, action: onDismiss)
                    .keyboardShortcut(.defaultAction)
                    .focused($dismissIsFocused)
                    .accessibilityIdentifier("rule-failure-ok-button")
            }
            .controlSize(.large)
            .background {
                // A button has one shortcut, and Return is taken.
                Button("", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("rule-failure-escape-button")
                    .opacity(0)
                    .accessibilityHidden(true)
                    .focusable(false)
            }
        }
        .padding(24)
        .frame(width: 360)
        // With keyboard navigation on, Space presses the focused button, and the first one would get it.
        // `defaultFocus` does nothing in this window.
        .onChange(of: appearsActive, initial: true) {
            if appearsActive { dismissIsFocused = true }
        }
    }
}
