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

    /// Keeps each open question alive until it is answered.
    private static var open: [FloatingQuestion] = []

    /// Shows the question; `onChoice` gets the index of the button pressed, once.
    @discardableResult
    static func show(title: String, message: String, choices: [Choice], onChoice: @escaping (Int) -> Void) -> FloatingQuestion {
        let question = FloatingQuestion(title: title, message: message, choices: choices, onChoice: onChoice)
        open.append(question)
        // Not key: a Return typed for the other app must never answer.
        question.panel.orderFrontRegardless()
        return question
    }

    private init(title: String, message: String, choices: [Choice], onChoice: @escaping (Int) -> Void) {
        self.onChoice = onChoice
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
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = FirstClickHostingView(rootView: FloatingQuestionView(title: title, message: message, choices: choices) { [weak self] in
            self?.choose($0)
        })
        // The title bar is see-through and empty.
        view.safeAreaRegions = []
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        panel.center()
    }

    func choose(_ index: Int) {
        guard let onChoice else { return }
        self.onChoice = nil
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            // A link can be of any length, and must not push the buttons off the screen.
            ViewThatFits(in: .vertical) {
                messageText
                ScrollView { messageText }
            }
            .frame(maxHeight: 320)
            VStack(spacing: 8) {
                ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                    Button {
                        onChoice(index)
                    } label: {
                        Text(verbatim: choice.title).frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier(choice.identifier)
                }
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 280)
    }

    private var messageText: some View {
        Text(verbatim: message)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
