import AppKit
import KeyPathCore
import KeyPathRulesCore

// MARK: - App Keymap Integration

/// Extension to integrate MapperViewModel with the per-app keymap system
extension MapperViewModel {
    /// No override in the editor means the input was vacant. A later
    /// refresh of the app indicators cannot authorize replacing a new rule.
    var expectedAppOverrides: [AppKeyOverride] {
        appPresetOverride.map { [$0] } ?? []
    }

    nonisolated static func replaceOverride(_ input: String, action: KeyAction, expected: [AppKeyOverride], in map: inout AppKeymap, id: UUID = UUID()) throws {
        guard map.overrides.filter({ KanataKeyConverter.isSameKey($0.inputKey, input) }) == expected else {
            throw AppConfigError.validationUnavailable
        }
        setOverride(input, action: action, in: &map, id: id)
    }

    nonisolated static func setOverride(_ inputKey: String, action: KeyAction, in keymap: inout AppKeymap, id: UUID = UUID()) {
        let spelling = keymap.overrides.first { KanataKeyConverter.isSameKey($0.inputKey, inputKey) }?.inputKey ?? inputKey.lowercased()
        keymap.overrides.removeAll { KanataKeyConverter.isSameKey($0.inputKey, inputKey) }
        keymap.overrides.append(AppKeyOverride(id: id, inputKey: spelling, action: action, description: "Created via Mapper"))
    }

    /// Finish a Mapper save without widening the selected app scope.
    func saveScopedOutput(input: String, output: String, condition: AppConditionInfo, kanataManager: RuntimeCoordinator) async {
        let layer = currentLayer
        let device = selectedDeviceCondition
        let savingPreset = presetRuleID
        let savingGeneration = captureGeneration
        let written = await saveAppSpecificMapping(
            inputKey: input,
            outputAction: output,
            appCondition: condition,
            kanataManager: kanataManager
        )
        defer { isSaving = false }
        guard savingPreset == presetRuleID, savingGeneration == captureGeneration,
              currentInputKanataString() == input, currentLayer == layer, selectedDeviceCondition == device,
              selectedAppCondition?.bundleIdentifier == condition.bundleIdentifier else { return }
        if let written {
            appPresetOverride = written
            await updateAppsWithMapping()
            guard savingGeneration == captureGeneration, selectedAppCondition?.bundleIdentifier == condition.bundleIdentifier else { return }
            showTransientStatus(String(localized: "✓ Saved"))
            SoundPlayer.shared.playSuccessSound()
            AppLogger.shared.log("✅ [MapperViewModel] Saved app-specific mapping in \(condition.displayName)")
        } else {
            statusMessage = String(localized: "Failed to save app-specific rule")
            statusIsError = true
        }
    }

    /// Save a mapping that only applies when a specific app is active.
    /// Returns exactly the revision committed by this editor.
    func saveAppSpecificMapping(
        inputKey: String,
        outputAction: String,
        appCondition: AppConditionInfo,
        kanataManager: RuntimeCoordinator
    ) async -> AppKeyOverride? {
        let action: KeyAction = outputAction.contains("(") ? .rawKanata(outputAction) : .keystroke(key: outputAction)
        AppLogger.shared.log("🎯 [MapperViewModel] Saving app-specific mapping: \(inputKey) → \(outputAction) [only in \(appCondition.displayName)]")

        let expected = expectedAppOverrides
        let replacement = AppKeyOverride(inputKey: expected.first?.inputKey ?? inputKey.lowercased(),
                                         action: action, description: "Created via Mapper")
        do {
            try await kanataManager.mutateAppKeymaps { keymaps in
                let index = keymaps.firstIndex { $0.mapping.bundleIdentifier == appCondition.bundleIdentifier }
                var keymap = index.map { keymaps[$0] } ?? AppKeymap(
                    bundleIdentifier: appCondition.bundleIdentifier,
                    displayName: appCondition.displayName,
                    overrides: []
                )
                try Self.replaceOverride(inputKey, action: action, expected: expected, in: &keymap, id: replacement.id)
                AppKeymapStore.upsert(keymap, in: &keymaps)
            }

            AppLogger.shared.log("✅ [MapperViewModel] App-specific mapping saved")
            return replacement
        } catch {
            AppLogger.shared.error("❌ [MapperViewModel] Failed to save app-specific mapping: \(error)")
            return nil
        }
    }

    /// Remove the mapping for a specific app for the given input key.
    func removeAppSpecificMapping(
        inputKey: String,
        appCondition: AppConditionInfo
    ) async {
        do {
            guard let kanataManager else { throw AppConfigError.validationUnavailable }
            try await kanataManager.mutateAppKeymaps { keymaps in
                guard let index = keymaps.firstIndex(where: { $0.mapping.bundleIdentifier == appCondition.bundleIdentifier }) else { return }
                keymaps[index].overrides.removeAll { KanataKeyConverter.isSameKey($0.inputKey, inputKey) }
                if keymaps[index].overrides.isEmpty { keymaps.remove(at: index) }
            }

            await updateAppsWithMapping()
            AppLogger.shared.log("✅ [MapperViewModel] Removed app-specific mapping")
        } catch {
            AppLogger.shared.error("❌ [MapperViewModel] Failed to remove app-specific mapping: \(error)")
            statusMessage = error.localizedDescription
            statusIsError = true
        }
    }
}
