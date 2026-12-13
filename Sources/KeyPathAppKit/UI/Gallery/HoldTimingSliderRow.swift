import KeyPathRulesCore
import SwiftUI

#if os(macOS)
    import AppKit
#endif

struct HoldTimingSliderRow: View {
    @Binding var value: Int
    let mode: OppositeHandMode
    let range: ClosedRange<Double>
    let step: Double
    let suffix: String
    var onSliderReleased: (() -> Void)?

    @State private var isEditing = false

    /// Debounces `onSliderReleased` for accessibility Increment/Decrement
    /// actions. Unlike a mouse drag — which updates the binding
    /// continuously but `onSliderReleased` exactly once, on release — each
    /// VoiceOver arrow-key press is its own discrete gesture, so without
    /// debouncing, a user pressing Increment several times in a row would
    /// trigger a full config write + TCP reload + timing-preview animation
    /// restart (see `onSliderReleased` callers) after *every* keypress
    /// instead of once the value settles.
    @State private var axReleaseTask: Task<Void, Never>?

    /// Raw values in Rules can exceed the catalog slider's range.
    private var displayedHold: Double {
        min(range.upperBound, max(range.lowerBound, Double(value)))
    }

    /// Converts either way between milliseconds and track position.
    /// Expiry emits a letter in opposite-hand modes and a modifier in Off.
    nonisolated static func project(_ value: Double, mode: OppositeHandMode, range: ClosedRange<Double>) -> Double {
        mode.isEnabled ? value : range.upperBound + range.lowerBound - value
    }

    private var trackBinding: Binding<Double> {
        Binding(
            get: { Self.project(displayedHold, mode: mode, range: range) },
            set: { value = Int(Self.project($0, mode: mode, range: range).rounded()) }
        )
    }

    nonisolated static func adjustedValue(
        current value: Double,
        direction: AccessibilityAdjustmentDirection,
        range: ClosedRange<Double>,
        step: Double,
        mode: OppositeHandMode = .off
    ) -> Double {
        let displayedDelta: Double = switch direction {
        case .increment: step
        case .decrement: -step
        @unknown default: 0
        }
        let currentDisplayed = project(value, mode: mode, range: range)
        let newDisplayed = min(max(currentDisplayed + displayedDelta, range.lowerBound), range.upperBound)
        return project(newDisplayed, mode: mode, range: range)
    }

    var body: some View {
        HStack(spacing: 8) {
            Label("Prefer letters", systemImage: "character.cursor.ibeam")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Slider(value: trackBinding, in: range, step: step) { editing in
                isEditing = editing
                if !editing {
                    onSliderReleased?()
                }
            }
            .frame(maxWidth: 200)
            .accessibilityIdentifier("pack-detail-hold-timing-slider")
            .accessibilityLabel("Hold timing")
            .accessibilityValue("\(value)\(suffix)")
            .accessibilityAdjustableAction { direction in
                let newValue = Self.adjustedValue(current: displayedHold, direction: direction, range: range, step: step, mode: mode)
                guard newValue != displayedHold else { return }
                value = Int(newValue)

                // Debounce: wait for a pause in Increment/Decrement actions
                // before treating the adjustment as "released", so rapid
                // VoiceOver keypresses coalesce into a single persist/reload
                // instead of one per keypress.
                axReleaseTask?.cancel()
                axReleaseTask = Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled else { return }
                    onSliderReleased?()
                }
            }
            .overlay(alignment: .top) {
                if isEditing {
                    GeometryReader { geo in
                        let fraction = (trackBinding.wrappedValue - range.lowerBound) / (range.upperBound - range.lowerBound)
                        let trackInset: CGFloat = 10
                        let trackWidth = geo.size.width - trackInset * 2
                        let thumbX = trackInset + trackWidth * fraction

                        Text("\(value) ms")
                            .font(.caption.weight(.semibold).width(.condensed))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor))
                            .fixedSize()
                            .position(x: thumbX, y: -14)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }

            Label("Prefer modifiers", systemImage: "command")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .animation(.easeInOut(duration: 0.15), value: isEditing)
    }
}
