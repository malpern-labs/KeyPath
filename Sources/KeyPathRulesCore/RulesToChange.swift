import KeyPathCore

/// Loading saved rules in order to change them. Each needs the permit of the operation that will save the change, which
/// only `ConfigurationOperationGate` can give, so nobody can change rules they read before it was their turn.
package extension RuleCollectionStore {
    /// The file exactly as it is, without KeyPath's own collections added.
    func loadForMutation(_: ConfigurationOperationGate.Permit) throws -> [RuleCollection] {
        try loadForMutation()
    }

    /// With KeyPath's own collections added. Refuses a damaged file, which saving would replace.
    func loadCollectionsForEditing(_: ConfigurationOperationGate.Permit) throws -> [RuleCollection] {
        try loadCollectionsForEditing()
    }

    /// What can be read, and what was lost.
    func loadCollectionsDetailed(_: ConfigurationOperationGate.Permit) -> LoadResult {
        loadCollectionsDetailed()
    }
}

package extension CustomRulesStore {
    func loadForMutation(_: ConfigurationOperationGate.Permit) throws -> [CustomRule] {
        try loadForMutation()
    }

    /// What can be read. A damaged file gives none.
    func loadRules(_: ConfigurationOperationGate.Permit) -> [CustomRule] {
        loadRules()
    }
}
