import Foundation
import KeyPathRulesCore

/// Only known exercise tokens ever enter a simulation. No free-form input or event log.
enum HomeRowExercise: CaseIterable, Sendable {
    case jet, air, copy, capital, mixed

    var keys: [String] {
        switch self {
        case .jet: ["j", "e", "t"]
        case .air: ["a", "i", "r"]
        case .copy: ["j", "c"]
        case .capital: ["a", "i"]
        case .mixed: ["i", "a", "p", "h", "o", "n", "e"]
        }
    }

    var output: [String] {
        switch self {
        case .copy: ["rmet", "c"]
        case .capital: ["lsft", "i"]
        case .mixed: ["i", "lsft", "p", "h", "o", "n", "e"]
        default: keys
        }
    }

    var isChord: Bool {
        self == .copy || self == .capital || self == .mixed
    }

    var chordIndex: Int {
        self == .mixed ? 1 : 0
    }
}

/// What went wrong in one attempt, so the practice can say how to recover.
enum HomeRowSlip: Equatable, Sendable {
    case wrongKey(got: String, expected: String)
    case extraKey(String)
    /// The key that should stay down came up before its partner went down.
    case letGoEarly(hold: String, tap: String)
    case heldTooLong(hold: String, next: String)
    case tooSlow
    /// A real modifier was used where a home row key should be held.
    case realModifier
    case capsLock
    case startAgain
}

struct HomeRowTrial: Sendable {
    let exercise: HomeRowExercise
    private(set) var held = Set<String>()
    private var start: TimeInterval?
    private var previous: TimeInterval?
    private var last = 0
    private(set) var count = 0
    private(set) var script = "t:500"
    var complete: Bool {
        count == exercise.keys.count && held.isEmpty
    }

    init(_ exercise: HomeRowExercise) {
        self.exercise = exercise
    }

    /// Reading and typing the long word takes longer than a short one.
    private var limit: Double {
        exercise == .mixed ? 8000 : 4000
    }

    /// The key to press next, or nil when only releases remain.
    var expected: String? {
        count < exercise.keys.count ? exercise.keys[count] : nil
    }

    mutating func accept(_ key: String, down: Bool, time: TimeInterval) -> Bool {
        attempt(key, down: down, time: time) == nil
    }

    /// Records the event, or returns why it does not fit the exercise.
    mutating func attempt(_ key: String, down: Bool, time: TimeInterval) -> HomeRowSlip? {
        guard !complete, time.isFinite else { return .startAgain }
        let elapsed = (time - (start ?? time)) * 1000
        guard time >= (previous ?? time) else { return .startAgain }
        guard elapsed <= limit else { return .tooSlow }
        if down {
            guard let expected else { return .extraKey(key) }
            guard expected == key else { return .wrongKey(got: key, expected: expected) }
            if exercise == .mixed, key == "h", held.contains("a") { return .heldTooLong(hold: "a", next: "h") }
            if exercise.isChord, count == exercise.chordIndex + 1 {
                let hold = exercise.keys[exercise.chordIndex]
                guard held.contains(hold) else { return .letGoEarly(hold: hold, tap: key) }
            }
            guard held.insert(key).inserted else { return .startAgain }
            count += 1
        } else {
            guard held.remove(key) != nil else { return .startAgain }
        }
        previous = time
        start = start ?? time
        let now = Int(elapsed.rounded())
        if now > last { script += " t:\(now - last)" }
        script += " \(down ? "d" : "u"):\(key)"
        last = now
        return nil
    }
}

enum HomeRowGoal: CaseIterable, Sendable {
    case accidents, shortcuts, capitals, delay, balance
}

struct HomeRowScore: Equatable, Sendable {
    var accidents = 0
    var missed = 0
    var capitals = 0
    var delay = 0
    var errors: Int {
        accidents + missed + capitals
    }

    func improves(_ base: Self, goal: HomeRowGoal) -> Bool {
        guard accidents <= base.accidents, missed <= base.missed, capitals <= base.capitals else { return false }
        switch goal {
        case .accidents: return accidents < base.accidents
        case .shortcuts: return missed < base.missed
        case .capitals: return capitals < base.capitals
        case .delay: return delay + 10 <= base.delay
        case .balance: return errors < base.errors || delay + 10 <= base.delay
        }
    }
}

struct HomeRowComparison: Sendable {
    let config: HomeRowModsConfig
    let score: HomeRowScore
}

enum HomeRowReplay {
    enum Failure: Error { case invalid }

    static func supports(_ config: HomeRowModsConfig) -> Bool {
        config.holdMode == .modifiers && config.oppositeHandMode.isEnabled &&
            config.enabledKeys.isSuperset(of: ["a", "j"]) &&
            config.modifierAssignments["a"] == "lsft" && config.modifierAssignments["j"] == "rmet" &&
            config.timing.holdOffsets.isEmpty &&
            config.enabledKeys.isDisjoint(with: ["c", "e", "i", "r", "t", "p", "h", "o", "n"])
    }

    static func candidates(_ config: HomeRowModsConfig) -> [HomeRowModsConfig] {
        var result = [config]
        for (mode, delay) in [(OppositeHandMode.press, 150), (.release, 150), (.release, 250), (.press, 120)] {
            var next = config
            next.oppositeHandMode = mode
            next.timing.holdDelay = delay
            if !result.contains(next) { result.append(next) }
        }
        return result
    }

    /// Replay a single pack, never the user's scripts or other mappings.
    static func compare(_ config: HomeRowModsConfig, trials: [HomeRowTrial], goal: HomeRowGoal,
                        simulator: SimulatorService = SimulatorService()) async throws -> (HomeRowComparison, HomeRowComparison?)
    {
        guard supports(config), trials.allSatisfy(\.complete),
              trials.map(\.exercise) == HomeRowExercise.allCases + HomeRowExercise.allCases,
              var collection = RuleCollectionCatalog().defaultCollections().first(where: { $0.id == RuleCollectionIdentifier.homeRowMods })
        else { throw Failure.invalid }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("exercise.kbd")
        var results: [HomeRowComparison] = []
        for option in candidates(config) {
            collection.isEnabled = true
            collection.configuration = .homeRowMods(option)
            try KanataConfiguration.generateFromCollections([collection], inputs: .empty).write(to: file, atomically: true, encoding: .utf8)
            var score = HomeRowScore()
            var delays: [Int] = []
            for trial in trials {
                try Task.checkCancellation()
                let simulation = try await simulator.simulateRaw(simContent: trial.script + " t:500", configPath: file.path)
                var downs: [String] = []
                var held = Set<String>()
                var downAt: UInt64?
                var inputAt: UInt64?
                var chord = false
                for event in simulation.events {
                    switch event {
                    case let .input(t, .press, _): inputAt = inputAt ?? t
                    case let .output(t, .press, key):
                        let index = trial.exercise.chordIndex
                        if trial.exercise.isChord, held.contains(trial.exercise.output[index]) {
                            if key == trial.exercise.output[index + 1] { chord = true }
                            else { chord = false }
                        }
                        guard held.insert(key).inserted else { throw Failure.invalid }
                        downs.append(key)
                        downAt = downAt ?? t
                    case let .output(_, .release, key):
                        guard held.remove(key) != nil else { throw Failure.invalid }
                    case .input: break
                    default: throw Failure.invalid
                    }
                }
                guard held.isEmpty, let downAt, let inputAt, downAt >= inputAt else { throw Failure.invalid }
                if trial.exercise.isChord {
                    if downs != trial.exercise.output || !chord {
                        if trial.exercise != .copy { score.capitals += 1 } else { score.missed += 1 }
                    }
                } else {
                    if downs != trial.exercise.output { score.accidents += 1 }
                    delays.append(Int(downAt - inputAt))
                }
            }
            score.delay = delays.reduce(0,+) / delays.count
            results.append(HomeRowComparison(config: option, score: score))
        }
        let base = results[0]
        let best = results.dropFirst().filter { $0.score.improves(base.score, goal: goal) }
            .min { ($0.score.errors, $0.score.delay) < ($1.score.errors, $1.score.delay) }
        return (base, best)
    }
}
