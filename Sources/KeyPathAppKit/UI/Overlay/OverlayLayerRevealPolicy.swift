import Foundation
import KeyPathRulesCore

/// Decides when the keyboard overlay appears on its own because a layer is active.
///
/// Pure state machine: the controller feeds it events and carries out the effects
/// (timers, showing, hiding), so the rules are testable without windows.
///
/// Wait for a pause on a held or one-shot layer. Never acquire a keyboard
/// that the user already opened, or let an automatic reveal persist as one.
struct OverlayLayerRevealPolicy: Equatable {
    struct Configuration: Equatable {
        var isEnabled: Bool
        var revealDelay: TimeInterval
        var concealDelay: TimeInterval = 0.15

        static let disabled = Configuration(isEnabled: false, revealDelay: 0)

        static func make(displayMode: ContextHUDDisplayMode, delay: HintDelay = .standard) -> Configuration {
            Configuration(isEnabled: displayMode.showsKeyboard, revealDelay: Double(delay.rawValue) / 1000)
        }
    }

    enum State: Equatable {
        case idle
        /// A layer is active; waiting to see whether the user pauses.
        case pending
        /// A key was pressed before the reveal, so stay hidden until the layer ends.
        case declined
        /// The overlay is showing because of the layer.
        case revealed
    }

    enum Effect: Equatable {
        case scheduleReveal(after: TimeInterval)
        case cancelReveal
        case show
        case scheduleConceal(after: TimeInterval)
        case cancelConceal
        case hide
    }

    private(set) var state: State = .idle
    var configuration: Configuration

    /// A layer change. `isBase` is true when no layer is active.
    /// `overlayAlreadyVisible` is true when the user opened the overlay themselves.
    mutating func layerChanged(isBase: Bool, overlayAlreadyVisible: Bool) -> [Effect] {
        if isBase {
            switch state {
            case .pending:
                state = .idle
                return [.cancelReveal]
            case .declined:
                state = .idle
                return []
            case .revealed:
                return [.scheduleConceal(after: configuration.concealDelay)]
            case .idle:
                return []
            }
        }

        switch state {
        case .revealed:
            // Moving between layers (or back before the conceal fired) keeps it up.
            return [.cancelConceal]
        case .pending, .declined:
            return []
        case .idle:
            guard configuration.isEnabled, !overlayAlreadyVisible else { return [] }
            if configuration.revealDelay <= 0 {
                state = .revealed
                return [.show]
            }
            state = .pending
            return [.scheduleReveal(after: configuration.revealDelay)]
        }
    }

    mutating func keyPressed(_ key: String) -> [Effect] {
        if KanataKeyCodeMap.keyCode(for: key) == 53 { return stopAutomaticReveal() }
        guard !KanataKeyCodeMap.isModifier(key) else { return [] }
        guard state == .pending else { return [] }
        state = .declined
        return [.cancelReveal]
    }

    mutating func revealTimerFired() -> [Effect] {
        guard state == .pending else { return [] }
        state = .revealed
        return [.show]
    }

    mutating func concealTimerFired() -> [Effect] {
        guard state == .revealed else { return [] }
        state = .idle
        return [.hide]
    }

    mutating func stopAutomaticReveal() -> [Effect] {
        let wasRevealed = state == .revealed
        let effects = userTookControl()
        return wasRevealed ? effects + [.hide] : effects
    }

    /// The user showed or hid the overlay themselves; it is theirs again.
    mutating func userTookControl() -> [Effect] {
        let previous = state
        state = .idle
        switch previous {
        case .pending: return [.cancelReveal]
        case .revealed: return [.cancelConceal]
        case .idle, .declined: return []
        }
    }
}
