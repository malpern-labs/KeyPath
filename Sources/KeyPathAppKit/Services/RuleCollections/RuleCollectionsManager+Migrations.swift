import Foundation
import KeyPathCore
import KeyPathPermissions
import KeyPathRulesCore

extension RuleCollectionsManager {
    func refreshLayerIndicatorState() {
        let hasLayered = ruleCollections.contains { $0.isEnabled && $0.targetLayer != .base }
        if !hasLayered {
            setDisplayedLayerName(RuleCollectionLayer.base.kanataName)
        }
    }

    func updateActiveLayerName(_ rawName: String) {
        // Only runtime observations provide heartbeat evidence, including an
        // unchanged layer. Local rule edits and rollback refreshes do not.
        notificationCenter.post(KanataHeartbeat())
        let reported = rawName.isEmpty ? RuleCollectionLayer.base.kanataName : rawName.lowercased()
        if reported == awaitedLayer { awaitedLayer = nil }
        // While a switch is on its way, Base is an older answer and doesn't end it.
        if reported == RuleCollectionLayer.base.kanataName, awaitedLayer == nil { isOnSwitchedLayer = false }
        setDisplayedLayerName(rawName)
    }

    /// Every layer change KeyPath asks the engine for goes through here, so the overlay knows of it.
    func switchLayer(
        to name: String, send: (String) async -> KanataTCPClient.ChangeLayerResult
    ) async -> KanataTCPClient.ChangeLayerResult {
        // An overlapping switch may be refused too, so go back to before the first of them.
        if layerSwitchesUnderWay == 0 { wasOnSwitchedLayer = isOnSwitchedLayer }
        layerSwitchesUnderWay += 1
        defer { layerSwitchesUnderWay -= 1 }
        layerSwitches += 1
        let thisSwitch = layerSwitches
        // The engine can report the new layer before it answers, so this comes first.
        let layer = name.lowercased()
        isOnSwitchedLayer = layer != RuleCollectionLayer.base.kanataName
        awaitedLayer = isOnSwitchedLayer ? layer : nil
        let result = await send(name)
        if thisSwitch == layerSwitches { awaitedLayer = nil }
        // A network error doesn't mean the engine missed it. If it did, its next report of Base ends this.
        // A later switch has already said where it is going, so leave that alone.
        if case .error = result {
            if thisSwitch == layerSwitches { isOnSwitchedLayer = wasOnSwitchedLayer }
        } else {
            wasOnSwitchedLayer = layer != RuleCollectionLayer.base.kanataName
        }
        return result
    }

    private func setDisplayedLayerName(_ rawName: String) {
        let normalized = rawName.isEmpty ? RuleCollectionLayer.base.kanataName : rawName
        let display = normalized.capitalized

        if currentLayerName == display {
            return
        }

        currentLayerName = display
        onLayerChanged?(display)

        // Show visual layer indicator
        AppLogger.shared.log("🎯 [RuleCollectionsManager] Calling LayerIndicatorManager.showLayer('\(display)')")
        LayerIndicatorManager.shared.showLayer(display)
    }

    /// Regenerates the Kanata configuration from collections and custom rules.
    /// Compatibility API: `true` means persistence completed, not engine application.
    /// Keep this meaning until callers participate in the multi-store transaction.
    @discardableResult
    func regenerateConfigFromCollections(skipReload: Bool = false, conflictResolutionDepth: Int = 0, mutationPermit: ConfigurationOperationGate.Permit? = nil) async -> Bool {
        await persistRules(skipReload: skipReload, conflictResolutionDepth: conflictResolutionDepth, mutationPermit: mutationPermit).didPersist
    }

    /// Returns persistence failure or the actual reload result after persistence.
    /// Nil reload means explicitly skipped or no callback, never presumed applied.
    /// - Parameter asksAboutClashes: false when nobody asked for a change. The question
    ///   holds the configuration until it is answered, which would hold up remapping.
    func persistRules(skipReload: Bool = false, conflictResolutionDepth: Int = 0, asksAboutClashes: Bool = true,
                      mutationPermit: ConfigurationOperationGate.Permit? = nil) async -> RulePersistenceResult
    {
        do {
            return try await withStagedRuleMutation(using: mutationPermit) { @MainActor [self] permit in
                AppLogger.shared.log("🔄 [RuleCollections] regenerateConfigFromCollections: \(ruleCollections.count) collections, \(customRules.count) custom rules")

                // INVARIANT: In production, ruleCollections should never be empty (at minimum, macOS Function Keys)
                // Tests may create isolated scenarios with empty collections, so only warn in debug builds
                if ruleCollections.isEmpty {
                    AppLogger.shared.log("⚠️ [RuleCollections] regenerateConfigFromCollections called with empty collections")
                }

                // INVARIANT: At least one collection should be enabled (macOS Function Keys is system default)
                // Log warning instead of assert to avoid crashing in edge cases
                if !ruleCollections.contains(where: \.isEnabled), !ruleCollections.isEmpty {
                    AppLogger.shared.log("⚠️ [RuleCollections] No enabled collections - config will only have defaults")
                }

                do {
                    // Suppress file watcher before saving to prevent double-reload race condition
                    // Without this, the file watcher detects our write and tries to reload,
                    // which can race with onRulesChanged reload and cause an error beep
                    onBeforeSave?()

                    AppLogger.shared.log("🔄 [RuleCollections] Calling configurationService.saveRuleState...")
                    AppLogger.shared.log("🔄 [RuleCollections] Custom rules to save: \(customRules.map { "'\($0.input)' → '\($0.action.displayName)'" }.joined(separator: ", "))")
                    // Validate before replacing the generated file and both source stores.
                    // The write journal restores the prior set if a persistence stage fails.
                    // A refusal is shown below, in this save's own alert.
                    try await ConfigurationService.$callerShowsValidationFailure.withValue(true) {
                        try await configurationService.saveRuleState(
                            ruleCollections: ruleCollections,
                            customRules: customRules,
                            collectionStore: ruleCollectionStore,
                            customStore: customRulesStore,
                            mutationPermit: permit
                        )
                    }
                    AppLogger.shared.log("✅ [RuleCollections] configurationService.saveRuleState succeeded")

                    // The generated file and both stores are committed before notification.
                    AppLogger.shared.log("✅ [RuleCollections] Stores persisted")

                    // Notify observers and play success sound
                    await MainActor.run {
                        NotificationCenter.default.post(name: .ruleCollectionsChanged, object: nil)
                        SoundManager.shared.playTinkSound()
                    }

                    let reloadResult = skipReload ? nil : await onRulesChanged?()
                    return .persisted(reloadResult: reloadResult)
                } catch let error as CancellationError {
                    // Task was cancelled (e.g., view disappeared mid-save) — silently ignore
                    // rather than showing a misleading "validation failed" dialog
                    AppLogger.shared.log("⚠️ [RuleCollections] Config save cancelled (task cancellation)")
                    return .failed(error)
                } catch {
                    // #460: if the failure is a mapping conflict between real collections,
                    // offer to disable one inline and retry, instead of just showing an error.
                    if asksAboutClashes, let resolved = await tryResolveMappingConflict(
                        error, skipReload: skipReload, depth: conflictResolutionDepth,
                        mutationPermit: permit
                    ) {
                        return resolved
                    }

                    AppLogger.shared.log("❌ [RuleCollections] Failed to regenerate config: \(error)")
                    AppLogger.shared.log("❌ [RuleCollections] Error details: \(String(describing: error))")

                    // Detect validation cancellation (propagated through KeyPathError wrapper)
                    if let keyPathError = error as? KeyPathError,
                       case let .configuration(configError) = keyPathError,
                       case let .validationFailed(errors) = configError,
                       errors.contains(where: { $0.contains("cancelled") })
                    {
                        AppLogger.shared.log("⚠️ [RuleCollections] Config validation was cancelled — not showing error dialog")
                        return .failed(error)
                    }

                    // Extract user-friendly error message
                    let userMessage: String = if let keyPathError = error as? KeyPathError,
                                                 case let .configuration(configError) = keyPathError,
                                                 case let .validationFailed(errors) = configError
                    {
                        String(localized: "Configuration validation failed:\n\n\(errors.joined(separator: "\n"))")
                    } else if let keyPathError = error as? KeyPathError,
                              case let .configuration(configError) = keyPathError,
                              case let .mappingConflicts(conflicts) = configError
                    {
                        // Non-actionable (or cancelled) mapping conflict — explain it (#460).
                        conflicts.map(\.userExplanation).joined(separator: "\n\n")
                    } else {
                        String(localized: "Failed to save configuration: \(error.localizedDescription)")
                    }

                    // Notify user via callback
                    AppLogger.shared.debug("🚨 [RuleCollectionsManager] About to call onError, callback is \(onError == nil ? "nil" : "set"): \(userMessage)")
                    onError?(userMessage)

                    await MainActor.run {
                        SoundManager.shared.playErrorSound()
                    }

                    return .failed(error)
                }
            }
        } catch {
            if !(error is CancellationError) { onError?(error.localizedDescription) }
            return .failed(error)
        }
    }
}
