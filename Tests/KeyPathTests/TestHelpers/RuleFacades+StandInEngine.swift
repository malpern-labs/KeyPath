import Foundation
import KeyPathCore
@testable import KeyPathRulesCore

/// Focused tests have no engine library, so facades made here ask this instead.
/// `RuleSetCheckTests` compares its answers with the real engine when there is one.
enum StandInEngine {
    /// Keys the real engine refuses too, as an input and on hold.
    static let refusedKeys = ["capps", "cappz", "bogus"]
    static let refusal = "configuration could not be parsed by Kanata"

    static let answer: RuleSetCheck.Engine = { content in
        let words = content.split(separator: "\n").filter { !$0.hasPrefix(";;") }
            .flatMap { $0.split(whereSeparator: { " ()".contains($0) }) }
        return words.contains { refusedKeys.contains(String($0)) } ? .invalid(reason: refusal) : .valid
    }

    static let missing: RuleSetCheck.Engine = { _ in
        .unavailable(reason: "library not found at /KeyPath.app/Contents/Library/KeyPath/libkeypath_kanata_host_bridge.dylib")
    }
}

extension RulesFacade {
    init(
        store: CustomRulesStore, collectionLoader: @escaping @Sendable () async -> [RuleCollection] = { [] },
        engine: @escaping RuleSetCheck.Engine = StandInEngine.answer
    ) {
        self.init(store: store, check: RuleSetCheck(
            directory: store.fileURL.deletingLastPathComponent(), collections: collectionLoader,
            leader: { .default }, engine: engine
        ))
    }
}

extension CollectionsFacade {
    init(store: RuleCollectionStore, engine: @escaping RuleSetCheck.Engine = StandInEngine.answer) {
        self.init(store: store, check: RuleSetCheck(
            directory: store.fileURL.deletingLastPathComponent(), leader: { .default }, engine: engine
        ))
    }
}
