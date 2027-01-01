import AppKit
import KeyPathCore
import KeyPathRulesCore

// MARK: - App Keymap Integration

/// Extension to integrate MapperViewModel with the per-app keymap system
extension MapperViewModel {
    /// Finish a Mapper save without widening the selected app scope.
    func saveScopedOutput(input: String, action: KeyAction, condition: AppConditionInfo, kanataManager: RuntimeCoordinator) async {
        if let reason = reasonAppRuleCannotHold(action, kanataManager: kanataManager) {
            return refuse(reason)
        }
        countSave(at: SavePlace(input: input, layer: .base, app: condition.bundleIdentifier))
        let success = await saveAppSpecificMapping(
            inputKey: input,
            action: action,
            appCondition: condition,
            kanataManager: kanataManager
        )
        if success {
            showTransientStatus(String(localized: "✓ Saved"))
            SoundPlayer.shared.playSuccessSound()
            AppLogger.shared.log("✅ [MapperViewModel] Saved app-specific mapping in \(condition.displayName)")
        }
    }

    /// Rules for one app exist on Base only.
    var reasonLayerCannotHoldAppRule: String? {
        guard layerFromString(currentLayer) != .base else { return nil }
        return String(localized: "This key is on the \(LayerInfo.displayName(for: currentLayer)) layer. Rules for one app work on Base only.")
    }

    /// A rule for one app is for the Base layer and every keyboard. Say so rather than save something wider.
    private func reasonAppRuleCannotHold(_ action: KeyAction, kanataManager: RuntimeCoordinator) -> String? {
        if let reasonLayerCannotHoldAppRule { return reasonLayerCannotHoldAppRule }
        if selectedDeviceCondition != nil {
            return String(localized: "Choose one app or one keyboard, not both.")
        }
        guard case let .activateLayer(name) = action else { return nil }
        let layer = layerFromString(name), rules = kanataManager.rulesManager
        let hasKeys = layer == .base
            || rules.ruleCollections.contains { $0.isEnabled && $0.targetLayer == layer }
            || rules.customRules.contains { $0.isEnabled && $0.targetLayer == layer }
        return hasKeys ? nil : String(localized: "The \(name.capitalized) layer has no keys yet. Add one first.")
    }

    /// Save a mapping that only applies when a specific app is active.
    /// - Returns: `true` if successful, `false` if failed. On failure, `statusMessage` is set with details.
    func saveAppSpecificMapping(
        inputKey: String,
        action: KeyAction,
        appCondition: AppConditionInfo,
        kanataManager: RuntimeCoordinator
    ) async -> Bool {
        AppLogger.shared.pressedKey("🎯 [MapperViewModel] Saving app-specific mapping: \(inputKey) → \(action.kanataOutput) [only in \(appCondition.displayName)]")

        do {
            try await kanataManager.mutateAppKeymaps(store: appKeymapStore) { keymaps in
                let index = keymaps.firstIndex { $0.mapping.bundleIdentifier == appCondition.bundleIdentifier }
                var keymap = index.map { keymaps[$0] } ?? AppKeymap(
                    bundleIdentifier: appCondition.bundleIdentifier,
                    displayName: appCondition.displayName,
                    overrides: []
                )
                keymap.overrides.removeAll { $0.isForKey(inputKey) }
                keymap.overrides.append(AppKeyOverride(inputKey: inputKey.lowercased(), action: action, description: "Created via Mapper"))
                AppKeymapStore.upsert(keymap, in: &keymaps)
            }

            await updateAppsWithMapping()
            AppLogger.shared.log("✅ [MapperViewModel] App-specific mapping saved")
            return true
        } catch {
            AppLogger.shared.error("❌ [MapperViewModel] Failed to save app-specific mapping: \(error)")
            statusMessage = String(localized: "Failed to save: \(error.localizedDescription)")
            statusIsError = true
            return false
        }
    }

    /// Remove the mapping for a specific app for the given input key.
    /// - Returns: whether there was one, or nil if it could not be removed.
    func removeAppSpecificMapping(
        inputKey: String,
        appCondition: AppConditionInfo
    ) async -> Bool? {
        do {
            guard let kanataManager else { throw AppConfigError.validationUnavailable }
            try await kanataManager.mutateAppKeymaps(store: appKeymapStore) { keymaps in
                // Looked at here, once it is this change's turn: a save before it may have added the rule.
                guard let index = keymaps.firstIndex(where: { $0.mapping.bundleIdentifier == appCondition.bundleIdentifier }),
                      keymaps[index].overrides.contains(where: { $0.isForKey(inputKey) })
                else { throw CancellationError() }
                keymaps[index].overrides.removeAll { $0.isForKey(inputKey) }
                if keymaps[index].overrides.isEmpty { keymaps.remove(at: index) }
            }

            await updateAppsWithMapping()
            AppLogger.shared.log("✅ [MapperViewModel] Removed app-specific mapping")
            return true
        } catch is CancellationError {
            return Task.isCancelled ? nil : false
        } catch {
            AppLogger.shared.error("❌ [MapperViewModel] Failed to remove app-specific mapping: \(error)")
            statusMessage = error.localizedDescription
            statusIsError = true
            return nil
        }
    }
}
