import Foundation
import KeyPathCore
import KeyPathRulesCore

/// A row item in the categorized rules list: either a section header or a collection row
enum CategorizedItem: Identifiable {
    case header(RuleCollectionCategory)
    case collection(RuleCollection)
    case capsWord
    case kindaVim

    /// Caps Word stores its settings with Caps Lock Remap, but can run on
    /// both Shift keys even when that collection is off or filtered out. KindaVim has no rules of its own, so it sits
    /// beside Vim Navigation but is found by its own name.
    static func catalog(_ collections: [RuleCollection], includeCapsWord: Bool, includeKindaVim: Bool) -> [Self] {
        var grouped = Dictionary(grouping: collections, by: \.category)
        if includeCapsWord, grouped[.productivity] == nil { grouped[.productivity] = [] }
        if includeKindaVim, grouped[.navigation] == nil { grouped[.navigation] = [] }
        var items: [Self] = []
        for category in grouped.keys.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            items.append(.header(category))
            let collections = grouped[category] ?? []
            for collection in collections {
                items.append(.collection(collection))
                if includeKindaVim, collection.id == RuleCollectionIdentifier.vimNavigation { items.append(.kindaVim) }
            }
            if includeKindaVim, category == .navigation,
               !collections.contains(where: { $0.id == RuleCollectionIdentifier.vimNavigation })
            {
                items.append(.kindaVim)
            }
            if includeCapsWord, category == .productivity { items.append(.capsWord) }
        }
        return items
    }

    var id: String {
        switch self {
        case .capsWord: "caps-word"
        case .kindaVim: "kindavim"
        case let .header(category): "header-\(category.rawValue)"
        case let .collection(collection): "collection-\(collection.id.uuidString)"
        }
    }
}

/// State for home row mods editing modal
struct HomeRowModsEditState: Identifiable {
    let id = UUID()
    let collection: RuleCollection
    let selectedKey: String?
}

/// State for home row layer toggles editing modal
struct HomeRowLayerTogglesEditState: Identifiable {
    let id = UUID()
    let collection: RuleCollection
    let selectedKey: String?
}

/// State for chord groups editing modal
struct ChordGroupsEditState: Identifiable {
    let id = UUID()
    let collection: RuleCollection
}

/// State for sequences editing modal
struct SequencesEditState: Identifiable {
    static let navigationTarget = "leader-shortcuts"

    /// A pack or a direct settings link can arrive before the Rules tab appears.
    static func requested(from userInfo: [AnyHashable: Any]?, collections: [RuleCollection]) -> Self? {
        guard userInfo?[SettingsNavigationUserInfo.ruleCollectionTarget] as? String == navigationTarget else { return nil }
        let id = RuleCollectionIdentifier.sequences
        let collection = collections.first { $0.id == id } ?? RuleCollectionCatalog().defaultCollections().first { $0.id == id }
        return collection.map { Self(collection: $0) }
    }

    let id = UUID()
    let collection: RuleCollection
    var draft: SequencesConfig?
}
