import SwiftUI

/// The key to practise on and what the real one would do. Nothing here is sent anywhere.
struct MapperPracticeKey: View {
    @State private var rehearsal: MapperRehearsal
    @GestureState private var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ tryIt: MapperTryIt) {
        _rehearsal = State(initialValue: MapperRehearsal(tryIt))
    }

    private var tryIt: MapperTryIt {
        rehearsal.tryIt
    }

    var body: some View {
        HStack(spacing: 10) {
            key
            VStack(alignment: .leading, spacing: 2) {
                if let step = rehearsal.step {
                    Label {
                        Text(tryIt.result(step))
                    } icon: {
                        Image(systemName: rehearsal.reachedGoal ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(rehearsal.reachedGoal ? Color.green : Color.secondary)
                    }
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                    .accessibilityIdentifier("overlay-mapper-try-it-result")
                }
                Text("Practice only. Nothing is sent.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 48)
        .task(id: rehearsal.revision) {
            guard let pending = rehearsal.pending else { return }
            try? await Task.sleep(for: pending)
            guard !Task.isCancelled else { return }
            rehearsal.timeUp()
        }
        .onChange(of: rehearsal.revision) {
            guard let step = rehearsal.step else { return }
            AccessibilityNotification.Announcement(tryIt.result(step)).post()
        }
    }

    private var key: some View {
        Text(tryIt.keyLabel)
            .font(.system(size: 15, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(4)
            .frame(width: 44, height: 44)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(rehearsal.isDown ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.2))
            )
            // The key goes down at once under the pointer; Reduce Motion keeps the colour alone.
            .scaleEffect(rehearsal.isDown && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 1), value: rehearsal.isDown)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($isPressed) { _, pressed, _ in pressed = true })
            // Gesture state also resets when a press is cancelled, so the key cannot stick.
            .onChange(of: isPressed) { _, pressed in
                if pressed { rehearsal.press() } else { rehearsal.release() }
            }
            .accessibilityElement()
            .accessibilityLabel(String(localized: "Practice key \(tryIt.keyLabel)"))
            .accessibilityHint(tryIt.stepName(tryIt.goal))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { rehearsal.perform(tryIt.goal) }
            .accessibilityActions {
                ForEach(tryIt.actions.indices, id: \.self) { step in
                    Button(tryIt.stepName(step)) { rehearsal.perform(step) }
                        .accessibilityIdentifier("overlay-mapper-try-it-step-\(step)")
                }
            }
            .accessibilityIdentifier("overlay-mapper-try-it-key")
    }
}
