import Foundation
import KeyPathCore

extension KanataConfiguration {
    static let sequenceHeading = ";; KeyPath sequence actions "

    /// Kanata taps the virtual destination. A momentary layer would disappear
    /// immediately. Consume it on the next press, with a finite escape timeout.
    static func renderSequenceActions(_ config: SequencesConfig?) -> String {
        guard let config, config.hasTrigger, !config.sequences.isEmpty, config.sequences.allSatisfy(\.isValid) else { return "" }
        let destinations = config.sequences.map {
            "  \($0.virtualKey) (one-shot-press 5000 (layer-while-held \($0.targetLayer.kanataName)))"
        }
        let paths = config.sequences.map {
            "  \($0.virtualKey) (\($0.kanataKeys.joined(separator: " ")))"
        }
        let body = (["(defvirtualkeys"] + destinations + [")", "(defseq"] + paths + [")"]).joined(separator: "\n")
        return sequenceHeading + managedFingerprint(body) + "\n" + body
    }

    package static func sequenceLayers(in collections: [RuleCollection]) -> Set<RuleCollectionLayer> {
        Set(collections.compactMap { collection in
            guard collection.isEnabled, collection.targetLayer != .base, collection.id != RuleCollectionIdentifier.neovimTerminal,
                  !effectiveMappings(for: collection).isEmpty else { return nil }
            return RuleCollectionLayer(kanataName: collection.targetLayer.kanataName)
        })
    }

    /// The editor handles exact paths only. The session parser remains the
    /// authority for handwritten groups, aliases and conflicts in the shared trie.
    static func validateSequences(_ collections: [RuleCollection], appSpecificKeys: Set<String>) throws {
        let enabled = collections.filter(\.isEnabled)
        let owners = enabled.filter { $0.configuration.sequencesConfig != nil }
        guard let owner = owners.first, let config = owner.configuration.sequencesConfig else { return }
        guard owners.count == 1 else {
            throw sequenceError(String(localized: "Only one Sequences collection can be active."))
        }
        // Presets without a trigger are unbound. As in rendering and
        // dependency discovery, they neither claim a key nor require a layer.
        guard config.triggerKey != nil, !config.sequences.isEmpty else { return }
        guard owner.targetLayer == .base, let trigger = config.triggerMapping(id: owner.id)?.input else {
            throw sequenceError(String(localized: "Choose a dedicated trigger key in Sequences."))
        }
        guard !appSpecificKeys.contains(where: { KanataKeyConverter.convertToKanataKey($0) == trigger }),
              !owner.mappings.contains(where: { KanataKeyConverter.convertToKanataKey($0.input) == trigger }),
              !enabled.flatMap({ effectiveMappings(for: $0) }).contains(where: {
                  KanataKeyConverter.chordKeys(in: $0.input)?.map(KanataKeyConverter.convertToKanataKey).contains(trigger) == true
              })
        else {
            throw sequenceError(String(localized: "The sequence trigger is already used by a shortcut or chord. Choose another key."))
        }
        guard config.sequences.allSatisfy(\.isValid),
              Set(config.sequences.map(\.id)).count == config.sequences.count, !config.hasConflicts
        else {
            throw sequenceError(String(localized: "Check sequence names, keys and layers. Each path must be unique and cannot start with another complete path."))
        }
        let layers = sequenceLayers(in: enabled)
        for sequence in config.sequences {
            let layer = sequence.targetLayer
            guard layers.contains(layer) else {
                throw sequenceError(String(localized: "Enable mappings on the \(layer.displayName) layer before using it in a sequence."))
            }
        }
    }

    static func sequenceError(_ reason: String) -> KeyPathError {
        .configuration(.validationFailed(errors: [reason]))
    }
}

/// Handwritten definitions are opaque source, never regenerated from the
/// editor's projection. Only a complete, unchanged pair belongs to KeyPath.
package struct HandwrittenSequences: Sendable {
    /// Keep the original range so the save guard can also verify the rest
    /// of the file without reconstructing it from individual declarations.
    let source: Substring

    var containsDefinitions: Bool {
        !source.base.isEmpty
    }

    var managedPrefix: Substring {
        source.base[..<source.startIndex]
    }

    package static let empty = Self(source: "")

    func appended(to generated: String) -> String {
        guard !source.isEmpty else { return generated }
        if source.startIndex == source.base.startIndex { return generated + "\n" + source }
        var result = generated
        while result.last?.isNewline == true {
            result.removeLast()
        }
        return result + source
    }

    static var unsafeWrite: KeyPathError {
        KanataConfiguration.sequenceError(
            String(localized: "Your configuration was preserved. KeyPath cannot safely regenerate these sequences or includes. Edit them in the configuration file.")
        )
    }

    package static func read(_ content: String) throws -> Self {
        let heading = KanataConfiguration.sequenceHeading
        guard content.contains("defseq") || content.contains("include") || content.contains(heading) else { return .empty }
        let unsafe = unsafeWrite
        guard let tokens = KanataConfigTokenizer.expressions(in: content[...], keepingComments: true) else { throw unsafe }
        var manual: [Substring] = []
        var destinations: [Substring] = []
        var managed = false
        var index = 0
        while index < tokens.count {
            let form = tokens[index]
            guard form.first == "(" || form.hasPrefix(";;") || form.hasPrefix("#|") else { throw unsafe }
            if form.hasPrefix(heading) {
                guard !managed, ConfigurationService.hasGeneratedPreamble(content), index + 2 < tokens.count,
                      KanataConfigTokenizer.head(of: tokens[index + 1]) == "defvirtualkeys",
                      KanataConfigTokenizer.head(of: tokens[index + 2]) == "defseq"
                else { throw unsafe }
                let body = content[tokens[index + 1].startIndex ..< tokens[index + 2].endIndex]
                guard form == heading + KanataConfiguration.managedFingerprint(String(body)) else { throw unsafe }
                managed = true
                index += 3
                continue
            }
            switch KanataConfigTokenizer.head(of: form) {
            case "defseq":
                manual.append(form)
            case "defvirtualkeys", "deffakekeys":
                destinations.append(form)
            case "include":
                guard form == "(include keypath-apps.kbd)", ConfigurationService.hasGeneratedPreamble(content) else { throw unsafe }
            case "deftemplate", "platform", "environment":
                if form.contains("defseq") || form.contains("include") { throw unsafe }
            default: break
            }
            index += 1
        }
        guard !manual.isEmpty else {
            // A purely managed section has an empty suffix at the end of its file.
            return managed ? Self(source: content.suffix(0)) : .empty
        }
        let rows = try manual.flatMap { form in
            guard let rows = KanataDefseqParser.rows(in: form) else { throw unsafe }
            return rows
        }
        let names = Set(rows.map(\.name))
        let dependencies = destinations.filter { form in
            guard let fields = KanataConfigTokenizer.expressions(in: form.dropFirst().dropLast()) else { return false }
            return stride(from: 1, to: fields.count, by: 2).contains { names.contains(String(fields[$0])) }
        }
        let blocks = (manual + dependencies).sorted { $0.startIndex < $1.startIndex }
        // Keep comments, whitespace and order, including comments between
        // declarations. Refuse interleaved rules instead of copying them twice.
        let forms = tokens.filter { $0.first == "(" }
        guard forms.suffix(blocks.count).map(\.startIndex) == blocks.map(\.startIndex),
              let lastRule = forms.dropLast(blocks.count).last
        else {
            guard forms.count == blocks.count else { throw unsafe }
            return Self(source: content[...])
        }
        guard ConfigurationService.hasGeneratedPreamble(content) else { throw unsafe }
        return Self(source: content[lastRule.endIndex...])
    }
}
