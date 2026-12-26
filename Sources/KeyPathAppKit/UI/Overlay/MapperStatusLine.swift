import SwiftUI

/// The overlay Mapper's one line of status. The overlay saves on capture and
/// has no Save button, so a refusal, a declined save or "✓ Saved" must be said
/// here; without it a declined mapping just seems to vanish. Practice for a new
/// behavior is offered and done here too, so there is never a second prompt.
struct MapperStatusLine: View {
    let message: String?
    let isError: Bool
    /// Set while the practice key is showing.
    var practice: MapperTryIt?
    var onTryIt: (() -> Void)?
    /// Set for a message that waits for an answer.
    var onUndo: (() -> Void)?
    var onDismiss: (() -> Void)?

    var body: some View {
        if let message {
            VStack(spacing: 6) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(isError ? Color.red : Color.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("overlay-mapper-status")
                if let practice {
                    MapperPracticeKey(practice)
                        .id(practice)
                }
                if onTryIt != nil || onUndo != nil || onDismiss != nil {
                    // Longer languages stack instead of cutting a button short.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { buttons }
                        VStack(spacing: 4) { buttons }
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .frame(maxWidth: .infinity)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if let onTryIt {
            Button(String(localized: "Try It"), action: onTryIt)
                .fixedSize()
                .accessibilityIdentifier("overlay-mapper-status-try-it")
        }
        if let onUndo {
            Button(String(localized: "Undo"), action: onUndo)
                .fixedSize()
                .accessibilityIdentifier("overlay-mapper-status-undo")
        }
        if let onDismiss {
            Button(practice == nil ? String(localized: "Dismiss") : String(localized: "Done"), action: onDismiss)
                .fixedSize()
                .accessibilityIdentifier("overlay-mapper-status-dismiss")
        }
    }
}
