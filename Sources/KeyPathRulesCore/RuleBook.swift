import Foundation

/// Finds the saved custom rule that a key refers to. The app and the command
/// line both ask here, so the rule one of them shows is the rule either will change.
///
/// This only selects a rule to show or edit. AdmissionEngine decides conflicts.
package struct RuleBook: Sendable {
    package let rules: [CustomRule]

    package init(_ rules: [CustomRule]) {
        self.rules = rules
    }

    /// Without a layer, Base comes first, then the layer of the first match.
    /// On that layer a rule that is on comes first, because it is what the key does.
    /// Then a rule saved under the name asked for, before one under the key's other name.
    package func index(of input: String, layer: RuleCollectionLayer? = nil) -> Int? {
        let matches = rules.indices.filter { rules[$0].isForKey(input) }
        let base = RuleCollectionLayer.base.kanataName
        let names = matches.map { rules[$0].targetLayer.kanataName }
        guard let name = layer?.kanataName ?? (names.contains(base) ? base : names.first) else { return nil }
        let onLayer = matches.filter { rules[$0].targetLayer.kanataName == name }
        let on = onLayer.filter { rules[$0].isEnabled }
        let candidates = on.isEmpty ? onLayer : on
        return candidates.first { rules[$0].input.caseInsensitiveCompare(input) == .orderedSame } ?? candidates.first
    }

    package func rule(for input: String, layer: RuleCollectionLayer? = nil) -> CustomRule? {
        index(of: input, layer: layer).map { rules[$0] }
    }

    /// Every layer where the key has a rule, on or off, in name order.
    package func layers(for input: String) -> [String] {
        Set(rules.filter { $0.isForKey(input) }.map(\.targetLayer.kanataName)).sorted()
    }

    /// The rules left after freeing the key on one layer. Its rules on other layers stay.
    package func removing(_ input: String, on layer: RuleCollectionLayer) -> [CustomRule] {
        rules.filter { !($0.isForKey(input) && $0.targetLayer.kanataName == layer.kanataName) }
    }
}
