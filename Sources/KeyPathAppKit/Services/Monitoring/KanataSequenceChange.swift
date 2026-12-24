import Foundation

/// A display snapshot from the matcher. Only Kanata consumes input and performs actions.
enum KanataSequenceChange: NotificationCenter.MainActorMessage, Sendable, Equatable {
    typealias Subject = NSObject

    struct Menu: Sendable, Equatable, Decodable {
        var selected: Int?
        var branches: [Int]
        var layer: String?
    }

    struct Hint: Sendable, Equatable {
        let id: UInt64
        let prefix: String
        let nextKeys: [String]
        let remainingMs: UInt16
        let observedAt: ContinuousClock.Instant
        var menu: Menu?
    }

    case progress(Hint)
    case completed
    case timedOut
    case cleared

    var hint: Hint? {
        guard case let .progress(hint) = self else { return nil }
        return hint
    }
}

/// SeqState is an optional, ordered stream. A reconnect or a dropped start must
/// not let the tail of a previous sequence open a new shortcut list.
struct KanataSequenceStream {
    static let capability = "seq-state-next-keys-v1"
    static let browseCapability = "seq-browse-v1"

    private struct Message: Decodable {
        struct State: Decodable {
            enum Phase: String, Decodable {
                case started = "Started"
                case advanced = "Advanced"
                case completed = "Completed"
                case cancelled = "Cancelled"
                case timedOut = "TimedOut"
            }

            let sequenceId: UInt64
            let prefix: String
            let nextKeys: [String]
            let remainingMs: UInt16
            let phase: Phase
            let menu: KanataSequenceChange.Menu?
        }

        let state: State
        enum CodingKeys: String, CodingKey { case state = "SeqState" }
    }

    private var activeID: UInt64?

    mutating func reset() -> KanataSequenceChange? {
        guard activeID != nil else { return nil }
        activeID = nil
        return .cleared
    }

    mutating func receive(_ data: Data, at now: ContinuousClock.Instant = .now) -> KanataSequenceChange? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let state = try? decoder.decode(Message.self, from: data).state,
              state.sequenceId > 0
        else { return reset() }

        if state.phase == .started {
            activeID = state.sequenceId
        }
        guard activeID == state.sequenceId else { return nil }

        switch state.phase {
        case .completed:
            activeID = nil
            return .completed
        case .timedOut:
            activeID = nil
            return .timedOut
        case .cancelled:
            return reset()
        case .started, .advanced:
            guard state.remainingMs > 0,
                  !state.prefix.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  state.nextKeys.allSatisfy(Self.isKey)
            else { return reset() }
            if let menu = state.menu {
                let valid = state.nextKeys.indices
                guard menu.selected.map(valid.contains) ?? true,
                      menu.branches.allSatisfy(valid.contains),
                      menu.layer.map(Self.isKey) ?? true
                else { return reset() }
            }
            // An empty choice set can mean a chord is waiting for a release.
            // Keep the session alive until the engine sends a terminal event.
            return .progress(.init(
                id: state.sequenceId, prefix: state.prefix, nextKeys: state.nextKeys,
                remainingMs: state.remainingMs, observedAt: now, menu: state.menu
            ))
        }
    }

    private static func isKey(_ key: String) -> Bool {
        !key.isEmpty && !key.contains(where: \.isWhitespace) &&
            !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}
