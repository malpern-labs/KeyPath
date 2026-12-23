import AppKit
import SwiftUI

/// Delay the first hint until typing pauses. A visible list follows the
/// current prefix immediately and expires even if the last packet is lost.
struct SequenceHintTimeline {
    private var waiting: KanataSequenceChange.Hint?
    private var revealed: KanataSequenceChange.Hint?
    /// A chord can wait for a release with no keys to show. The first
    /// reveal delay has already elapsed if more choices follow.
    var visible: KanataSequenceChange.Hint? {
        guard let revealed, !revealed.nextKeys.isEmpty else { return nil }
        return revealed
    }

    private(set) var nextUpdate: ContinuousClock.Instant?
    private(set) var layerRevealAt: ContinuousClock.Instant?

    mutating func receive(_ change: KanataSequenceChange, delayMs: Int, now: ContinuousClock.Instant) {
        let previous = revealed?.id
        let finishedBeforeReveal = change == .completed && waiting != nil
        self = Self()
        if finishedBeforeReveal {
            // A one-shot layer can be used within the same burst of typing.
            // Delay only its shortcut list. A return to base cancels that task.
            layerRevealAt = now + .milliseconds(delayMs)
        }
        guard let hint = change.hint else { return }

        // Leave at least half the engine's pause limit for reading the hint.
        let delay = previous == hint.id ? 0 : min(delayMs, Int(hint.remainingMs) / 2)
        waiting = hint
        nextUpdate = hint.observedAt + .milliseconds(delay)
        advance(to: now)
    }

    mutating func advance(to now: ContinuousClock.Instant) {
        guard let nextUpdate, now >= nextUpdate else { return }
        guard let hint = waiting else {
            self = Self()
            return
        }
        let expiry = hint.observedAt + .milliseconds(hint.remainingMs)
        waiting = nil
        revealed = now < expiry ? hint : nil
        self.nextUpdate = revealed == nil ? nil : expiry
    }
}

extension ContextHUDController {
    func handleSequenceChange(_ change: KanataSequenceChange) {
        guard canShowSequenceHints else {
            clearSequenceHints()
            return
        }
        sequenceHints.receive(change, delayMs: preferences.contextHUDHoldDelayMs, now: .now)
        updateSequenceHints()
    }

    func clearSequenceHints() {
        sequenceHints = SequenceHintTimeline()
        updateSequenceHints()
    }

    private func updateSequenceHints() {
        sequenceHintTask?.cancel()
        sequenceHintTask = nil
        if let deadline = sequenceHints.nextUpdate {
            sequenceHintTask = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                guard canShowSequenceHints else {
                    clearSequenceHints()
                    return
                }
                sequenceHints.advance(to: .now)
                updateSequenceHints()
            }
        }

        guard viewModel.sequenceHint != sequenceHints.visible else { return }
        // A delayed layer animation must never hide a newer sequence. Only
        // remove the shared window when it is actually presenting our hint.
        presentationGeneration &+= 1
        viewModel.sequenceHint = sequenceHints.visible
        guard sequenceHints.visible != nil else {
            window?.orderOut(nil)
            return
        }
        if window == nil { createWindow() }
        hostingView?.rootView = ContextHUDView(viewModel: viewModel)
        hostingView?.layer?.removeAllAnimations()
        hostingView?.layer?.transform = CATransform3DIdentity
        hostingView?.alphaValue = 1
        positionWindow()
        window?.orderFront(nil)
    }
}
