import Foundation
import KeyPathCore
import KeyPathPermissions
import KeyPathRulesCore
import SwiftUI

extension RuleCollectionsManager {
    // MARK: - Keymap Layout Management

    /// Set the active keyboard layout and regenerate the config.
    ///
    /// When a non-QWERTY layout is selected, this generates Kanata rules that
    /// remap physical QWERTY keys to output the target layout's characters.
    ///
    /// - Parameters:
    ///   - keymapId: The layout ID (e.g., "colemak-dh", "dvorak", or "qwerty-us" for none)
    ///   - includePunctuation: Whether to remap punctuation keys (relevant for Dvorak)
    ///   - onlyIfChanged: Do nothing when this layout is already in use. Decided once any
    ///     save in progress has finished, because that save can change the answer.
    /// - Returns: Array of conflicting custom rules, if any
    @discardableResult
    func setActiveKeymap(_ keymapId: String, includePunctuation: Bool, onlyIfChanged: Bool = false) async -> [RuleConflictInfo] {
        await withRuleMutation(failure: []) { [self] permit in
            if onlyIfChanged, activeKeymapId == keymapId, keymapIncludesPunctuation == includePunctuation { return [] }
            AppLogger.shared.log("⌨️ [RuleCollections] Setting active keymap to '\(keymapId)' (punctuation: \(includePunctuation))")

            do {
                try await recoverRuleState(mutationPermit: permit)
            } catch {
                if !(error is CancellationError) { onError?(error.localizedDescription) }
                return []
            }
            let keymapBefore = (id: activeKeymapId, includePunctuation: keymapIncludesPunctuation)
            let snapshot = snapshotRuleState()
            activeKeymapId = keymapId
            keymapIncludesPunctuation = includePunctuation

            // Check for conflicts with custom rules
            let conflicts = detectKeymapConflicts(keymapId: keymapId, includePunctuation: includePunctuation)

            if !conflicts.isEmpty {
                let conflictKeys = conflicts.flatMap(\.keys).joined(separator: ", ")
                onWarning?(
                    String(localized: "⚠️ Layout change affects custom rules on: \(conflictKeys). Custom rules will override layout mappings for those keys.")
                )
                AppLogger.shared.log("⚠️ [RuleCollections] Keymap conflicts with custom rules on: \(conflictKeys)")
            }

            // Remove any existing keymap collection
            ruleCollections.removeAll { $0.id == RuleCollectionIdentifier.keymapLayout }

            // Add new keymap collection if not QWERTY
            if let keymapCollection = KeymapMappingGenerator.generateCollection(
                for: keymapId,
                includePunctuation: includePunctuation
            ) {
                // Insert at the beginning so custom rules take priority
                ruleCollections.insert(keymapCollection, at: 0)
                AppLogger.shared.log("⌨️ [RuleCollections] Added keymap collection with \(keymapCollection.mappings.count) mappings")
            } else if keymapId == LogicalKeymap.defaultId {
                AppLogger.shared.log("⌨️ [RuleCollections] QWERTY selected - no keymap collection needed")
            }

            refreshLayerIndicatorState()
            if await commitRuleMutation(snapshot: snapshot, failureContext: "keyboard layout", keymapBefore: keymapBefore, mutationPermit: permit) {
                persistKeymapState()
            }

            return conflicts
        }
    }

    /// Detect conflicts between the keymap layout and existing custom rules.
    ///
    /// Returns information about which custom rules target keys that the keymap will remap.
    func detectKeymapConflicts(keymapId: String, includePunctuation: Bool) -> [RuleConflictInfo] {
        guard let keymap = LogicalKeymap.find(id: keymapId),
              keymapId != LogicalKeymap.qwertyUSId,
              keymapId != LogicalKeymap.systemId
        else {
            return []
        }

        let keymapMappings = KeymapMappingGenerator.generateMappings(
            to: keymap,
            includePunctuation: includePunctuation
        )

        let keymapKeys = Set(keymapMappings.map { KanataKeyConverter.convertToKanataKey($0.input) })

        var conflicts: [RuleConflictInfo] = []

        for rule in customRules where rule.isEnabled {
            let normalizedInput = KanataKeyConverter.convertToKanataKey(rule.input)
            if keymapKeys.contains(normalizedInput) {
                conflicts.append(RuleConflictInfo(source: .customRule(rule), keys: [normalizedInput]))
            }
        }

        return conflicts
    }

    /// The saved rules decide which layout is in use, and the saved choice follows them:
    /// a clash, Undo or a restored backup can change the rules without the picker.
    func followSavedLayout(missingMeansQWERTY: Bool = false) {
        let layout: KeymapMappingGenerator.Layout
        if let saved = ruleCollections.first(where: { $0.id == RuleCollectionIdentifier.keymapLayout }) {
            guard let found = saved.isEnabled ? KeymapMappingGenerator.layout(of: saved) : .init(id: LogicalKeymap.defaultId, includesPunctuation: false)
            else { return }
            layout = found
        } else {
            guard missingMeansQWERTY else { return }
            layout = .init(id: LogicalKeymap.defaultId, includesPunctuation: false)
        }
        let sameLayout = activeKeymapId == layout.id
        // Some layouts move no punctuation, so the rules cannot say.
        let includes = layout.includesPunctuation ?? (sameLayout ? keymapIncludesPunctuation
            : KeymapPreferences.includePunctuation(for: layout.id, userDefaults: keymapPreferences))
        guard !sameLayout || keymapIncludesPunctuation != includes else { return }
        activeKeymapId = layout.id
        keymapIncludesPunctuation = includes
        persistKeymapState()
    }

    /// The saved rules can lack the chosen layout after they were repaired or reset. Every
    /// change must see it, or saving would drop it without a word. Launch also rebuilds
    /// it, so an update to KeyPath's layouts takes effect.
    func bringBackChosenLayout(rebuilding: Bool = false) {
        followSavedLayout()
        guard rebuilding || !ruleCollections.contains(where: { $0.id == RuleCollectionIdentifier.keymapLayout }),
              let layout = KeymapMappingGenerator.generateCollection(for: activeKeymapId, includePunctuation: keymapIncludesPunctuation)
        else { return }
        ruleCollections.removeAll { $0.id == RuleCollectionIdentifier.keymapLayout }
        // At the beginning, so custom rules take priority
        ruleCollections.insert(layout, at: 0)
        AppLogger.shared.log("⌨️ [RuleCollections] Restored keymap collection for \(activeKeymapId)")
    }

    private func persistKeymapState() {
        KeymapPreferences.save(activeKeymapId, includePunctuation: keymapIncludesPunctuation, to: keymapPreferences)
        AppLogger.shared.log("💾 [RuleCollections] Persisted keymap state: \(activeKeymapId)")
    }

    /// Read the saved layout at launch.
    func restoreKeymapState() {
        KeymapPreferences.dropPickersCopy(in: keymapPreferences)
        activeKeymapId = KeymapPreferences.savedLayout(in: keymapPreferences)
        keymapIncludesPunctuation = KeymapPreferences.includePunctuation(for: activeKeymapId, userDefaults: keymapPreferences)
        AppLogger.shared.log("📂 [RuleCollections] Restored keymap state: \(activeKeymapId) (punctuation: \(keymapIncludesPunctuation))")
    }
}

// MARK: - The saved letter layout

/// The letter layout in use. Here, and not with the layouts, so that only the rules can change it: the compiler refuses
/// anyone else.
enum KeymapPreferences {
    fileprivate static let idKey = "activeKeymapId"
    fileprivate static let punctuationKey = "overlayKeymapIncludePunctuation"

    static func includePunctuation(for keymapId: String, store: String) -> Bool {
        decodeIncludeMap(from: store)[keymapId] ?? false
    }

    static func includePunctuation(for keymapId: String, userDefaults: UserDefaults) -> Bool {
        includePunctuation(for: keymapId, store: userDefaults.string(forKey: punctuationKey) ?? "{}")
    }

    static func savedLayout(in defaults: UserDefaults) -> String {
        defaults.string(forKey: idKey) ?? LogicalKeymap.defaultId
    }

    /// Only the rules do this, once a change is saved, so the letters shown are the ones the keys type.
    /// The punctuation goes first, for a view that redraws on each.
    fileprivate static func save(_ id: String, includePunctuation includes: Bool, to defaults: UserDefaults) {
        if includePunctuation(for: id, userDefaults: defaults) != includes {
            var map = decodeIncludeMap(from: defaults.string(forKey: punctuationKey) ?? "{}")
            map[id] = includes
            defaults.set(encodeIncludeMap(map), forKey: punctuationKey)
        }
        if savedLayout(in: defaults) != id { defaults.set(id, forKey: idKey) }
    }

    /// 1.8.0 kept the picker's own choice beside the layout in use. Only the one in use is read,
    /// so drop the other, and keep the punctuation that was in use with it.
    fileprivate static func dropPickersCopy(in defaults: UserDefaults) {
        defaults.removeObject(forKey: "overlayKeymapId")
        guard defaults.object(forKey: "keymapIncludesPunctuation") != nil else { return }
        save(savedLayout(in: defaults), includePunctuation: defaults.bool(forKey: "keymapIncludesPunctuation"), to: defaults)
        defaults.removeObject(forKey: "keymapIncludesPunctuation")
    }

    private static func decodeIncludeMap(from store: String) -> [String: Bool] {
        let normalized = store.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              let data = normalized.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: Bool].self, from: data)
        else {
            return [:]
        }
        return decoded
    }

    private static func encodeIncludeMap(_ map: [String: Bool]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(map),
              let encoded = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return encoded
    }
}

// MARK: - Reading them in a view

// Read only: a picker asks for a change, and shows it once it is saved.

/// The letter layout in use.
@propertyWrapper
struct SavedLetterLayout: DynamicProperty {
    @AppStorage(KeymapPreferences.idKey) private var id = LogicalKeymap.defaultId
    var wrappedValue: String {
        id
    }
}

/// Which letter layouts move the punctuation too, for `KeymapPreferences.includePunctuation`.
@propertyWrapper
struct SavedLetterLayoutPunctuation: DynamicProperty {
    @AppStorage(KeymapPreferences.punctuationKey) private var store = "{}"
    var wrappedValue: String {
        store
    }
}
