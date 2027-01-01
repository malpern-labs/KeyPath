import Foundation
import KeyPathCore
import KeyPathRulesCore

/// Practice for one added behavior, on a key drawn in the Mapper. It holds what the
/// saved rule says and nothing that could act on it: no executor, engine or key capture.
/// The real key is not used, because pressing it would run the real action.
struct MapperTryIt: Hashable {
    let keyCode: UInt16
    let keyLabel: String
    let behavior: AddedBehavior
    /// Tap first, then Hold, or each further tap count in order.
    let actions: [KeyAction]
    /// How long a hold takes, or how long to wait for another tap.
    let wait: Duration

    /// The step in `actions` this practice is about.
    var goal: Int {
        switch behavior {
        case .hold: 1
        case let .multiTap(count): count - 1
        }
    }

    /// A mouse clicks more slowly than a finger taps, so further taps get at least this long.
    static let shortestTapWait = 400

    /// Nil when the saved rule does not have this behavior.
    init?(rule: CustomRule, behavior: AddedBehavior, keyCode: UInt16, keyLabel: String) {
        switch (behavior, rule.behavior) {
        case let (.hold, .dualRole(dualRole)):
            actions = [dualRole.tapAction, dualRole.holdAction]
            wait = .milliseconds(dualRole.holdTimeout)
        case let (.multiTap(count), .tapOrTapDance(.tapDance(dance))):
            guard count >= 2, count <= dance.steps.count, !dance.steps[count - 1].action.isEmpty else { return nil }
            actions = dance.steps.map(\.action)
            wait = .milliseconds(max(dance.windowMs, Self.shortestTapWait))
        default:
            return nil
        }
        self.behavior = behavior
        self.keyCode = keyCode
        self.keyLabel = keyLabel
    }

    /// The behavior a save added, or nil when it only changed what was already there.
    static func added(by rule: CustomRule, to before: CustomRule?, keyCode: UInt16, keyLabel: String) -> MapperTryIt? {
        [AddedBehavior.multiTap(3), .multiTap(2), .hold].lazy
            .filter { behavior in
                before.flatMap { MapperTryIt(rule: $0, behavior: behavior, keyCode: keyCode, keyLabel: keyLabel) } == nil
            }
            .compactMap { MapperTryIt(rule: rule, behavior: $0, keyCode: keyCode, keyLabel: keyLabel) }
            .first
    }

    var instruction: String {
        switch behavior {
        case .hold: String(localized: "Press and hold this key. Then try a quick tap.")
        case .multiTap(2): String(localized: "Tap this key twice, quickly. Then try one tap.")
        case let .multiTap(count): String(localized: "Tap this key \(count) times, quickly. Then try one tap.")
        }
    }

    func stepName(_ step: Int) -> String {
        guard step > 0 else { return MapperBehaviorRows.Kind.tap.label }
        return behavior == .hold ? MapperBehaviorRows.Kind.hold.label : MapperBehaviorRows.Kind.multiTap(step + 1).label
    }

    /// What the real key would do, said in words.
    @MainActor
    func result(_ step: Int) -> String {
        let action = actions[step]
        if let layer = KeycapActionLegend(trigger: .tap, action: action).targetLayer {
            return String(localized: "Turns on the \(LayerInfo.displayName(for: layer)) layer")
        }
        let name = MapperBehaviorRows.label(for: action.kanataOutput)
        switch action {
        case .keystroke, .hyper, .meh:
            return behavior == .hold && step == 1
                ? String(localized: "Holds down \(name)")
                : String(localized: "Sends \(name)")
        case .launchApp, .openURL, .openFolder:
            return String(localized: "Would open \(name)")
        case .runScript:
            return String(localized: "Would run \(name)")
        default:
            return String(localized: "Would do: \(name)")
        }
    }
}

/// Turns presses of the practice key into the step they reach, as the engine would.
struct MapperRehearsal: Equatable {
    let tryIt: MapperTryIt
    /// The step just reached; nil while a press is undecided.
    private(set) var step: Int?
    private(set) var isDown = false
    private var taps = 0
    /// Call `timeUp` after this long, unless `revision` has changed.
    private(set) var pending: Duration?
    private(set) var revision = 0

    init(_ tryIt: MapperTryIt) {
        self.tryIt = tryIt
    }

    var reachedGoal: Bool {
        step == tryIt.goal
    }

    mutating func press() {
        guard !isDown else { return }
        isDown = true
        step = nil
        settle(waiting: tryIt.behavior == .hold)
    }

    mutating func release() {
        guard isDown else { return }
        isDown = false
        if tryIt.behavior == .hold {
            if step == nil { step = 0 }
            settle(waiting: false)
        } else {
            taps += 1
            if taps == tryIt.actions.count { finishTaps() } else { settle(waiting: true) }
        }
    }

    mutating func timeUp() {
        guard pending != nil else { return }
        if tryIt.behavior == .hold {
            step = 1
            settle(waiting: false)
        } else {
            finishTaps()
        }
    }

    /// Reach a step without timing it, for VoiceOver.
    mutating func perform(_ step: Int) {
        taps = 0
        isDown = false
        self.step = step
        settle(waiting: false)
    }

    private mutating func finishTaps() {
        step = taps - 1
        taps = 0
        settle(waiting: false)
    }

    private mutating func settle(waiting: Bool) {
        pending = waiting ? tryIt.wait : nil
        revision += 1
    }
}

// MARK: - Offering practice

extension MapperViewModel {
    /// Say a save worked. A newly added behavior also offers practice, and then the
    /// message waits, as it does when `needsAnswer`.
    func showSaved(
        _ message: String, offering tryIt: MapperTryIt?, needsAnswer: Bool = false, duration: Duration = .seconds(2), canUndo: Bool = false
    ) {
        if needsAnswer || tryIt != nil {
            showLastingStatus(message, tryIt: tryIt)
        } else if canUndo, isQuickChange {
            showTransientStatus(message, duration: .seconds(8), offersUndo: true)
        } else {
            showTransientStatus(message, duration: duration)
        }
    }

    /// Practice for a behavior that is already saved, or nil when a pack owns it.
    func savedTryIt(_ behavior: AddedBehavior, kanataManager: RuntimeCoordinator) -> MapperTryIt? {
        guard selectedAppCondition == nil, let inputKeyCode, let rule = storedRule(kanataManager: kanataManager) else { return nil }
        return MapperTryIt(rule: rule, behavior: behavior, keyCode: inputKeyCode, keyLabel: inputLabel)
    }

    /// Practice must match what is saved. Anything else that changes the key ends it.
    func dropStaleTryIt(kanataManager: RuntimeCoordinator) {
        guard let tryIt else { return }
        let saved = storedRule(kanataManager: kanataManager).flatMap {
            MapperTryIt(rule: $0, behavior: tryIt.behavior, keyCode: tryIt.keyCode, keyLabel: tryIt.keyLabel)
        }
        if saved != tryIt { dismissStatus() }
    }
}
