import Foundation
import KeyPathRulesCore

/// A starting point selects physical positions. Assignments remain independent.
enum HomeRowSetup: CaseIterable {
    case command, shortcuts, full

    var keys: [String] {
        switch self {
        case .command: ["f", "j"]
        case .shortcuts: ["s", "d", "f", "j", "k", "l"]
        case .full: HomeRowModsConfig.allKeys
        }
    }

    static func supports(_ config: HomeRowModsConfig) -> Bool {
        config.holdMode == .modifiers && config.enabledKeys.isSubset(of: HomeRowModsConfig.allKeys)
    }

    func applying(to config: HomeRowModsConfig) -> HomeRowModsConfig {
        var result = config
        result.enabledKeys = []
        for key in keys {
            result.enableKeyPreservingAssignment(key)
        }
        if self == .full { result.keySelection = .both }
        return result
    }

    func title(for config: HomeRowModsConfig) -> String {
        switch self {
        case .command:
            // Custom layouts can put a different modifier on the index fingers.
            let assignments = applying(to: config).modifierAssignments
            return keys.allSatisfy { ["lmet", "rmet"].contains(assignments[$0] ?? "") }
                ? String(localized: "Just Command") : String(localized: "Index Fingers")
        case .shortcuts: return String(localized: "Shortcuts")
        case .full: return String(localized: "Full Home Row")
        }
    }

    func labels(in layout: LogicalKeymap) -> String {
        keys.map { layout.homeRowLabel(for: $0) }.joined(separator: " ")
    }
}

extension LogicalKeymap {
    func homeRowLabel(for key: String) -> String {
        guard let code = Self.keyCode(forQwertyLabel: key) else { return key.uppercased() }
        return (label(for: code, includeExtraKeys: false) ?? key).uppercased()
    }
}
