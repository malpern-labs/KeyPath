import AppKit
import SwiftUI

/// A question that floats over the app in front. That app keeps the front and the keyboard, even while a
/// button is clicked.
///
/// Coming forward and going back again can't be relied on: macOS can refuse the first, and a click that is
/// still bringing KeyPath forward undoes the second. An `NSAlert` can't do this. macOS only honours
/// `.nonactivatingPanel` in a panel created with it, and the alert has made its window already.
@MainActor
final class FloatingQuestion {
    struct Choice {
        let title: String
        let identifier: String
    }

    let panel: NSPanel
    private var onChoice: ((Int) -> Void)?
    private let shownAt: ContinuousClock.Instant
    private var comesForward: NSObjectProtocol?

    /// Keeps each open question alive until it is answered.
    private static var open: [FloatingQuestion] = []

    /// Shows the question; `onChoice` gets the index of the button pressed, once. The last choice is the
    /// one that refuses: Escape presses it, and it has the keyboard focus first.
    @discardableResult
    static func show(
        title: String, message: String, choices: [Choice], at time: ContinuousClock.Instant = .now,
        onChoice: @escaping (Int) -> Void
    ) -> FloatingQuestion {
        let question = FloatingQuestion(title: title, message: message, choices: choices, shownAt: time, onChoice: onChoice)
        open.append(question)
        question.panel.orderFrontRegardless()
        if NSApp.isActive, NSWorkspace.shared.frontmostApplication == .current { question.panel.makeKey() }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: title, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        return question
    }

    private init(
        title: String, message: String, choices: [Choice], shownAt: ContinuousClock.Instant,
        onChoice: @escaping (Int) -> Void
    ) {
        self.onChoice = onChoice
        self.shownAt = shownAt
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        // The launcher can hide KeyPath while the question is open.
        panel.canHide = false
        panel.hidesOnDeactivate = false
        // Above the on-screen keyboard, which floats too and would cover it.
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = FirstClickHostingView(rootView: FloatingQuestionView(title: title, message: message, choices: choices) { [weak self] in
            self?.press($0)
        })
        // The title bar is see-through and empty.
        view.safeAreaRegions = []
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        panel.center()
        // KeyPath in front has the keyboard, and the question comes before its other windows. Choosing KeyPath
        // with Command-Tab is how to answer without a mouse.
        comesForward = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel.makeKey() }
        }
    }

    /// The question can appear under the pointer, so a click meant for something else must not answer it.
    func press(_ index: Int, at time: ContinuousClock.Instant = .now) {
        guard time - shownAt >= .milliseconds(500) else { return }
        choose(index)
    }

    func choose(_ index: Int) {
        guard let onChoice else { return }
        self.onChoice = nil
        if let comesForward { NotificationCenter.default.removeObserver(comesForward) }
        panel.orderOut(nil)
        Self.open.removeAll { $0 === self }
        onChoice(index)
    }
}

/// KeyPath isn't the app in front, so the first click has to press the button.
private final class FirstClickHostingView: NSHostingView<FloatingQuestionView> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }
}

private struct FloatingQuestionView: View {
    let title: String
    let message: String
    let choices: [FloatingQuestion.Choice]
    let onChoice: (Int) -> Void
    @FocusState private var focused: Int?
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            // A link chooses how long these are, and must not push the buttons off the screen.
            Text(verbatim: title)
                .font(.headline)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView { FloatingQuestionMessage(text: message) }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(onAppear: true)
                .frame(height: messageHeight)
            VStack(spacing: 8) {
                ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                    Button {
                        onChoice(index)
                    } label: {
                        Text(verbatim: choice.title).frame(maxWidth: .infinity)
                    }
                    .keyboardShortcut(index == choices.count - 1 ? .cancelAction : nil)
                    .focused($focused, equals: index)
                    .accessibilityIdentifier(choice.identifier)
                }
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 280)
        // With keyboard navigation on, Space presses the focused button, and the first one would get it.
        .onChange(of: appearsActive, initial: true) {
            if appearsActive { focused = choices.count - 1 }
        }
    }

    /// As high as the text, up to a limit. A flexible height would take all the room it is offered.
    private var messageHeight: CGFloat {
        min(240, NSHostingView(rootView: FloatingQuestionMessage(text: message)).fittingSize.height)
    }
}

private struct FloatingQuestionMessage: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 240, alignment: .leading)
    }
}
