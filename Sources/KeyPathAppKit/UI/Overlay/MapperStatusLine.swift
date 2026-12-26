import SwiftUI

/// The overlay Mapper's one line of status. The overlay saves on capture and
/// has no Save button, so a refusal, a declined save or "✓ Saved" must be said
/// here; without it a declined mapping just seems to vanish.
struct MapperStatusLine: View {
    let message: String?
    let isError: Bool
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
                if onUndo != nil || onDismiss != nil {
                    HStack(spacing: 8) {
                        if let onUndo {
                            Button(String(localized: "Undo"), action: onUndo)
                                .accessibilityIdentifier("overlay-mapper-status-undo")
                        }
                        if let onDismiss {
                            Button(String(localized: "Dismiss"), action: onDismiss)
                                .accessibilityIdentifier("overlay-mapper-status-dismiss")
                        }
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
}
