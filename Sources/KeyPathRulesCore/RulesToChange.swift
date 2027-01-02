import KeyPathCore

/// Loading saved rules in order to change them. Each asks for a permit, which only `ConfigurationOperationGate` gives, so
/// code has to take its turn before it reads what it will change. The permit is a reminder, not a check: nothing here
/// notices one that has ended. To show rules, use `SavedRules`, which reads a damaged file as the defaults: never save those.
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

package extension AppKeymapStore {
    /// Refuses a damaged file, which saving would replace.
    func loadForMutation(_: ConfigurationOperationGate.Permit) throws -> [AppKeymap] {
        try loadForMutation()
    }

    /// To decide whether something else can change. Never save these back.
    func loadToCheck() throws -> [AppKeymap] {
        try loadForMutation()
    }
}
