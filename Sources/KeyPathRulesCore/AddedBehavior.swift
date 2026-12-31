import Foundation

/// A behavior added on top of what a key does when tapped once.
public enum AddedBehavior: Hashable, Sendable {
    case hold
    /// Two or more taps. `.multiTap(2)` is Double Tap.
    case multiTap(Int)
}

/// What a rule becomes when one added behavior is taken away.
public enum BehaviorRemoval: Equatable, Sendable {
    /// The rule without the behavior. Tap and every other behavior are unchanged.
    case update(CustomRule)
    /// Only the key itself is left on Base, so the rule has nothing more to do.
    case delete
    /// The rule has no such behavior.
    case notPresent
    /// A higher tap count is still set. Removing this one would renumber it.
    case blockedByLaterTap
    /// The rule belongs to a pack or varies by keyboard; edit it there.
    case managedElsewhere
}

public extension CustomRule {
    /// Take away one added behavior and keep the rest exactly as saved.
    func removing(_ added: AddedBehavior) -> BehaviorRemoval {
        var result = self
        switch (added, behavior) {
        case let (.hold, .dualRole(dualRole)):
            result.behavior = nil
            if !dualRole.tapAction.isEmpty { result.action = dualRole.tapAction }

        case let (.multiTap(count), .tapOrTapDance(.tapDance(dance))):
            guard count >= 2, count <= dance.steps.count, !dance.steps[count - 1].action.isEmpty else {
                return .notPresent
            }
            guard dance.steps.dropFirst(count).allSatisfy(\.action.isEmpty) else { return .blockedByLaterTap }
            var steps = Array(dance.steps.prefix(count - 1))
            while steps.count > 1, steps.last?.action.isEmpty == true {
                steps.removeLast()
            }
            if steps.count > 1 {
                result.behavior = .tapOrTapDance(.tapDance(TapDanceBehavior(windowMs: dance.windowMs, steps: steps)))
            } else {
                result.behavior = nil
                if let tap = steps.first?.action, !tap.isEmpty { result.action = tap }
            }

        default:
            return .notPresent
        }

        guard packSource == nil, deviceOverrides?.isEmpty != false else { return .managedElsewhere }
        // On another layer a missing rule means the Base mapping, or nothing at all,
        // so a key that sends itself there still needs its rule.
        return targetLayer == .base && result.onlySendsItself ? .delete : .update(result)
    }

    /// Without this rule the key would do the same, so it need not be stored.
    package var isRedundantOnBase: Bool {
        packSource == nil && deviceOverrides?.isEmpty != false && targetLayer == .base && onlySendsItself
    }

    private var onlySendsItself: Bool {
        guard behavior == nil, shiftedOutput == nil, case let .keystroke(key) = action else { return false }
        // Keys typed one after another have an order, so "k j" is not what pressing J and K together types.
        return KanataKeyConverter.chordKeys(in: input) == nil && KanataKeyConverter.isSameKey(key, input)
    }
}

public extension MappingBehavior {
    /// The single tap of a Hold or multi-tap behavior; nil for macros and combos.
    var tapAction: KeyAction? {
        switch self {
        case let .dualRole(dualRole): dualRole.tapAction
        case let .tapOrTapDance(.tapDance(dance)): dance.steps.first?.action
        default: nil
        }
    }

    /// The same Hold or multi-tap behavior with another single tap; nil for macros and combos.
    func replacingTap(with action: KeyAction) -> MappingBehavior? {
        switch self {
        case var .dualRole(dualRole):
            dualRole.tapAction = action
            return .dualRole(dualRole)
        case let .tapOrTapDance(.tapDance(dance)):
            guard let first = dance.steps.first else { return nil }
            let steps = [TapDanceStep(label: first.label, action: action)] + dance.steps.dropFirst()
            return .tapOrTapDance(.tapDance(TapDanceBehavior(windowMs: dance.windowMs, steps: steps)))
        default:
            return nil
        }
    }
}
