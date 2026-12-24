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
    var isActive: Bool {
        waiting != nil || revealed != nil
    }

    var destination: String? {
        (waiting ?? revealed)?.menu?.layer?.lowercased()
    }

    mutating func receive(_ change: KanataSequenceChange, delayMs: Int, now: ContinuousClock.Instant) {
        let previous = revealed?.id
        self = Self()
        guard let hint = change.hint else { return }

        // The first arrow is a request to browse. Only typing waits for a
        // pause, with at least half the engine timeout left for reading.
        let immediate = previous == hint.id || hint.menu?.selected != nil
        let delay = immediate ? 0 : min(delayMs, Int(hint.remainingMs) / 2)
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
    func handleSequenceChange(_ change: KanataSequenceChange, now: ContinuousClock.Instant = .now) {
        guard canShowSequenceHints else {
            clearSequenceHints()
            return
        }
        // When a sequence starts the engine can already accept arrows.
        // Retire competing hints before the first selection can arrive.
        if change.hint != nil, !sequenceHints.isActive {
            stopLayerHints()
            dismissCheatSheet()
        }
        sequenceHints.receive(change, delayMs: preferences.hintDelay.rawValue, now: now)
        updateSequenceHints(timedOut: change == .timedOut)
    }

    func clearSequenceHints() {
        guard sequenceHints.isActive || sequenceHintTask != nil else { return }
        sequenceHints = SequenceHintTimeline()
        updateSequenceHints()
    }

    private func updateSequenceHints(timedOut: Bool = false) {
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
                updateSequenceHints(timedOut: !sequenceHints.isActive)
            }
        }

        if let hint = sequenceHints.visible {
            presentHint(hint)
        } else if viewModel.sequenceHint != nil, !isDismissing {
            fadeOut(timedOut: timedOut)
        }
    }

    func presentHint(_ hint: KanataSequenceChange.Hint, refreshLabels: Bool = false) {
        let isCursorChange = !isDismissing && viewModel.sequenceHint?.id == hint.id &&
            viewModel.sequenceHint?.prefix == hint.prefix &&
            viewModel.sequenceHint?.nextKeys == hint.nextKeys &&
            viewModel.sequenceHint?.menu?.layer == hint.menu?.layer
        if isCursorChange, !refreshLabels {
            viewModel.sequenceHint = hint
            viewModel.page.selection = hint.menu?.selected
            return
        }
        let inTerminal = hint.menu?.layer != nil &&
            NeovimTerminalScope.isApprovedTerminal(bundleIdentifier: frontmostBundleID())
        viewModel.present(hint, catalog: shortcutCatalog, inTerminal: inTerminal)
        showWindow()
    }
}
