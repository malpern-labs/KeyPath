import Foundation

/// An immutable view of the rules an editor loaded. Selection identifies a
/// record to edit. It never removes its aliases or decides which owners win.
package struct RuleBook: Sendable {
    package let rules: [CustomRule]

    package init(_ rules: [CustomRule]) {
        self.rules = rules
    }

    package struct Entry: Sendable {
        package let index: Int
        package let rule: CustomRule
    }

    package struct Selection: Sendable {
        package let matches: [Entry]
        package let selected: Entry?
        package let malformedInput: Bool

        /// A pack can be displayed and can conflict, but never silently becomes
        /// a user rule just because an editor reused its ID.
        package var editable: Entry? {
            guard let selected, selected.rule.packSource == nil else { return nil }
            return selected
        }
    }

    /// Reuse identity and metadata for simple changes in both editors.
    /// An explicit change to the tap action replaces the previous behavior.
    package static func remap(input: String, action: KeyAction, layer: RuleCollectionLayer,
                              existing: CustomRule?) -> CustomRule
    {
        guard var result = existing else { return CustomRule(input: input, action: action, targetLayer: layer) }
        result.isEnabled = true
        result.action = action
        result.behavior = nil
        return result
    }

    /// The codec normalizes layer names on disk, including navigation → nav.
    package static func layerName(_ layer: RuleCollectionLayer) -> String {
        RuleCollectionLayer(kanataName: layer.kanataName).kanataName
    }

    static func hasCleanEdges(_ input: String) -> Bool {
        input == input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Validate before using the renderer. Its lossy fallback maps any
    /// token containing a parenthesis to a literal paren key. A selector
    /// must never acquire an alias that way. Preserve unknown plain names
    /// for exact lookup and removal of legacy rules.
    static func isKeySpelling(_ token: String) -> Bool {
        !token.isEmpty && hasCleanEdges(token)
            && (token.count == 1 || !token.contains(where: { $0 == "(" || $0 == ")" }))
    }

    /// Admission identifies a chord by a set. Check multiplicity first so
    /// two spellings of one key cannot select a shorter assignment.
    static func hasRepeatedMember(_ keys: [String]) -> Bool {
        Set(keys.map(KanataKeyConverter.convertToKanataKey)).count != keys.count
    }

    /// Only custom-rule bindings enter this lookup. Ordered sequences live in
    /// SequencesConfig and must never pass through chord normalization.
    package func resolve(_ input: String, layer: RuleCollectionLayer? = nil, repairing: Bool = false) -> Selection {
        let name = layer.map(Self.layerName)
        let keys = KanataKeyConverter.chordKeys(in: input)
        let requested = keys ?? [input]
        let malformed = !Self.hasCleanEdges(input) || !requested.allSatisfy(Self.isKeySpelling) || keys.map(Self.hasRepeatedMember) == true
        // A legacy record with a malformed input has no canonical identity.
        // Only offline removal and disable may address its exact spelling.
        let binding = malformed ? nil : AdmissionEngine.bindingInput(input)
        let matches = rules.enumerated().compactMap { index, rule -> Entry? in
            guard name == nil || Self.layerName(rule.targetLayer) == name else { return nil }
            if let binding {
                let members = KanataKeyConverter.chordKeys(in: rule.input) ?? [rule.input]
                guard Self.hasCleanEdges(rule.input), members.count == requested.count, members.allSatisfy(Self.isKeySpelling),
                      AdmissionEngine.bindingInput(rule.input) == binding else { return nil }
            } else {
                guard repairing, rule.input.utf8.elementsEqual(input.utf8) else { return nil }
            }
            return Entry(index: index, rule: rule)
        }
        // Without a layer, prefer Base, then keep the first available layer.
        // A disabled exact match stays addressable even beside an active alias.
        let scoped = name ?? (matches.contains { Self.layerName($0.rule.targetLayer) == "base" }
            ? "base" : matches.first.map { Self.layerName($0.rule.targetLayer) })
        let candidates = matches.filter { Self.layerName($0.rule.targetLayer) == scoped }
        let authored = candidates.filter { $0.rule.packSource == nil }
        let preferred = authored.isEmpty ? candidates : authored
        let exact = preferred.first { $0.rule.input.caseInsensitiveCompare(input) == .orderedSame }
        return Selection(matches: matches, selected: exact ?? preferred.first, malformedInput: malformed && matches.isEmpty)
    }
}
