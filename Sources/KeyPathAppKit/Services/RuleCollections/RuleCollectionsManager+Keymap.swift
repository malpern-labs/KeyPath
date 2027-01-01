import Foundation
import KeyPathCore
import KeyPathPermissions
import KeyPathRulesCore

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

            let shownBefore = shownKeymapId
            do {
                try await recoverRuleState(mutationPermit: permit)
            } catch {
                KeymapPreferences.restoreFailedSelection(
                    attemptedID: keymapId, attemptedPunctuation: includePunctuation,
                    previousID: activeKeymapId, previousPunctuation: keymapIncludesPunctuation,
                    userDefaults: keymapPreferences
                )
                if !(error is CancellationError) { onError?(error.localizedDescription) }
                return []
            }
            // Recovery can change the layout in use, which is the one a failure returns to.
            if shownBefore == keymapId, shownKeymapId != keymapId { showKeymap(keymapId, includePunctuation: includePunctuation) }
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
                // A command changes the picker only afterwards, and settling a clash can turn the new layout off.
                if activeKeymapId != keymapId, shownBefore != keymapId, shownKeymapId == shownBefore {
                    showKeymap(activeKeymapId, includePunctuation: keymapIncludesPunctuation)
                }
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

    /// The saved rules decide which layout is in use, and the two preferences follow
    /// them: a clash, Undo or a restored backup can change the rules without the picker.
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
        // A layout picked while this was saving is kept: its own save comes next.
        if shownKeymapId == activeKeymapId { showKeymap(layout.id, includePunctuation: includes) }
        activeKeymapId = layout.id
        keymapIncludesPunctuation = includes
        persistKeymapState()
    }

    /// The saved rules can lack the chosen layout after they were repaired or reset. Every
    /// change must see it, or saving would drop it without a word. Launch also rebuilds
    /// it, so an update to KeyPath's layouts takes effect.
    func bringBackChosenLayout(rebuilding: Bool = false) {
        followSavedLayout()
        // Nothing is being picked at launch, so a picker that disagrees is left over, for
        // example from quitting during a save.
        if rebuilding, shownKeymapId != activeKeymapId { showKeymap(activeKeymapId, includePunctuation: keymapIncludesPunctuation) }
        guard rebuilding || !ruleCollections.contains(where: { $0.id == RuleCollectionIdentifier.keymapLayout }),
              let layout = KeymapMappingGenerator.generateCollection(for: activeKeymapId, includePunctuation: keymapIncludesPunctuation)
        else { return }
        ruleCollections.removeAll { $0.id == RuleCollectionIdentifier.keymapLayout }
        // At the beginning, so custom rules take priority
        ruleCollections.insert(layout, at: 0)
        AppLogger.shared.log("⌨️ [RuleCollections] Restored keymap collection for \(activeKeymapId)")
    }

    private var shownKeymapId: String {
        keymapPreferences.string(forKey: KeymapPreferences.keymapIdKey) ?? LogicalKeymap.defaultId
    }

    /// The punctuation first: the picker's observer reads both when the layout changes.
    private func showKeymap(_ id: String, includePunctuation: Bool) {
        let store = keymapPreferences.string(forKey: KeymapPreferences.includePunctuationStoreKey) ?? "{}"
        keymapPreferences.set(
            KeymapPreferences.updatedIncludePunctuationStore(from: store, keymapId: id, includePunctuation: includePunctuation),
            forKey: KeymapPreferences.includePunctuationStoreKey
        )
        keymapPreferences.set(id, forKey: KeymapPreferences.keymapIdKey)
    }

    /// Persist the current keymap state to UserDefaults
    func persistKeymapState() {
        keymapPreferences.set(activeKeymapId, forKey: "activeKeymapId")
        keymapPreferences.set(keymapIncludesPunctuation, forKey: "keymapIncludesPunctuation")
        AppLogger.shared.log("💾 [RuleCollections] Persisted keymap state: \(activeKeymapId)")
    }

    /// Restore keymap state from UserDefaults (called during bootstrap)
    func restoreKeymapState() {
        if let storedKeymapId = keymapPreferences.string(forKey: "activeKeymapId") {
            activeKeymapId = storedKeymapId
        }
        keymapIncludesPunctuation = keymapPreferences.bool(forKey: "keymapIncludesPunctuation")
        AppLogger.shared.log("📂 [RuleCollections] Restored keymap state: \(activeKeymapId) (punctuation: \(keymapIncludesPunctuation))")
    }
}
