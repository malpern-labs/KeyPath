import Foundation
@testable import KeyPathRulesCore

/// Fixtures put rules on disk directly. The app and the command line cannot:
/// they save through an owner that checks the edit first.
extension CustomRulesStore {
    func saveRules(_ rules: [CustomRule]) throws {
        try DurableRuleFile.write(encodedRules(rules), persistenceURL)
    }
}

extension RuleCollectionStore {
    func saveCollections(_ collections: [RuleCollection]) throws {
        try DurableRuleFile.write(encodedCollections(collections), persistenceURL)
    }
}
