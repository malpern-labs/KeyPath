import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore

// MARK: - Rule Management (Save / Clear / Reset / App Pick)

extension MapperViewModel {
    /// Why this combination of Hold and multi-tap actions cannot be saved, or nil.
    nonisolated static func multiTapRefusal(
        holdAction: String,
        doubleTapAction: String,
        laterTapActions: [String]
    ) -> String? {
        let hasLaterTap = laterTapActions.contains { !$0.isEmpty }
        if !holdAction.isEmpty, !doubleTapAction.isEmpty || hasLaterTap {
            return String(localized: "A key can have a Hold action or multi-tap actions, not both. Clear one to save.")
        }
        // Every tap count below the highest one set needs an action.
        var gapAllowed = true
        for action in ([doubleTapAction] + laterTapActions).reversed() {
            if action.isEmpty {
                if !gapAllowed { return String(localized: "A Triple Tap needs a Double Tap action too. Set one to save.") }
            } else {
                gapAllowed = false
            }
        }
        return nil
    }

    /// Why a key set to type itself is not saved, or nil when saving it matters:
    /// another layer falls through to Base or blocks the key, and a saved rule
    /// makes the key do something else.
    func identityRefusal(input: String, kanataManager: RuntimeCoordinator) -> String? {
        let layer = layerFromString(currentLayer)
        let key = KanataKeyConverter.convertToKanataKey(input)
        // Saving over a pack's key turns the whole pack off, so don't do it for this.
        let packUsesKey = kanataManager.rulesManager.ruleCollections.contains { pack in
            pack.isEnabled && pack.targetLayer == layer && KanataConfiguration.effectiveMappings(for: pack)
                .contains { KanataKeyConverter.convertToKanataKey($0.input) == key }
        }
        if packUsesKey {
            return String(localized: "This action comes from a pack. Change it in the pack's settings.")
        }
        guard layer == .base, storedRule(kanataManager: kanataManager)?.isEnabled != true else { return nil }
        return String(localized: "Nothing to save - input and output are the same")
    }

    func save(kanataManager: RuntimeCoordinator, keepingStoredTap: Bool = false, editingShift: Bool = false) async {
        guard let inputSeq = inputSequence, !inputSeq.isEmpty,
              let outputKanata = tapOutput(keepingStoredTap: keepingStoredTap, kanataManager: kanataManager)
        else {
            AppLogger.shared.log("🚫 [MapperViewModel] Save declined: input or output not captured")
            statusMessage = String(localized: "Capture both input and output first")
            statusIsError = true
            return
        }

        // Skip A→A where the key already types itself; elsewhere it is a real choice.
        // Exception: device-scoped mappings ARE identity for the default case but have overrides
        let inputKey = convertSequenceToKanataFormat(inputSeq).lowercased()
        let outputKey = outputKanata.lowercased()
        let hasAdvancedBehavior = advancedBehavior.hasAdvancedConfig
        let hasShiftedOutput = canUseShiftedOutput && currentShiftedOutputKanataString() != nil
        let hasDeviceCondition = selectedDeviceCondition != nil
        if hasAdvancedBehavior, currentShiftedOutputKanataString() != nil,
           storedRule(kanataManager: kanataManager)?.behavior == nil
        {
            AppLogger.shared.log("[MapperViewModel] Save declined to preserve the custom Shift action")
            statusMessage = String(localized: "Shift output isn't available with hold, combo, or multi-tap behaviors.")
            statusIsError = true
            return
        }
        if inputKey == outputKey,
           selectedApp == nil,
           selectedSystemAction == nil,
           selectedURL == nil,
           !hasAdvancedBehavior,
           !hasShiftedOutput,
           !hasDeviceCondition,
           let refusal = identityRefusal(input: inputKey, kanataManager: kanataManager)
        {
            AppLogger.shared.log("🚫 [MapperViewModel] Save declined: '\(inputKey)' maps to itself")
            statusMessage = refusal
            statusIsError = true
            return
        }

        // Two setups cannot be expressed as one rule. Say so instead of saving
        // something else: Hold used to win and drop the Double Tap, and a Triple
        // Tap with no Double Tap fired on the second tap.
        let savesMacroOrCombo = (macroBehavior?.isValid ?? false) || advancedBehavior.hasValidCombo
        if !savesMacroOrCombo,
           let refusal = Self.multiTapRefusal(
               holdAction: holdAction,
               doubleTapAction: doubleTapAction,
               laterTapActions: tapDanceSteps.map(\.action)
           )
        {
            AppLogger.shared.log("🚫 [MapperViewModel] Save declined: \(refusal)")
            statusMessage = refusal
            statusIsError = true
            return
        }

        isSaving = true
        statusMessage = nil

        // Check if this is an app-specific mapping
        if let appCondition = selectedAppCondition {
            let inputKanata = convertSequenceToKanataFormat(inputSeq)

            await saveScopedOutput(input: inputKanata, output: outputKanata, condition: appCondition, kanataManager: kanataManager)
        } else {
            // Global mapping — save as CustomRule and let regenerateConfigFromCollections
            // build the full kanata config (handles forks, tap-hold, tap-dance, chords, macros, etc.)
            let inputKanata = convertSequenceToKanataFormat(inputSeq)
            let shiftedOutputKanata = canUseShiftedOutput ? currentShiftedOutputKanataString() : nil

            // Convert currentLayer string to RuleCollectionLayer
            let targetLayer = layerFromString(currentLayer)

            // Use makeCustomRule to reuse existing rule ID for the same input key
            // This prevents duplicate keys in defsrc which causes Kanata validation errors
            guard var customRule = editingRule(kanataManager, input: inputKanata, output: outputKanata, layer: targetLayer) else { return }
            customRule.notes = "Created via Mapper [\(currentLayer) layer]"
            customRule.targetLayer = targetLayer
            customRule.shiftedOutput = shiftedOutputKanata
            // Editing a rule from Rules is distinct from assigning an unused key.
            if let stored = storedRule(kanataManager: kanataManager), stored.id == customRule.id {
                if customRule.id == presetRuleID { customRule.isEnabled = stored.isEnabled }
                if keepingStoredTap, selectedDeviceCondition == nil, stored.behavior == nil {
                    customRule.action = stored.action
                }
                if !editingShift, hasAdvancedBehavior, stored.behavior != nil, stored.isEnabled || stored.id == presetRuleID {
                    customRule.shiftedOutput = stored.shiftedOutput
                }
            }

            // Add behavior based on configured actions
            // Priority: macro → chord → dualRole → tap-dance
            // (UI should prevent conflicting behaviors from being set simultaneously)
            if let macroBehavior, macroBehavior.isValid {
                customRule.behavior = .macro(macroBehavior)
                AppLogger.shared.log("💾 [MapperViewModel] Adding macro behavior")
            } else if advancedBehavior.hasValidCombo {
                var allKeys = [inputKanata]
                allKeys.append(contentsOf: advancedBehavior.comboKeys)
                let chord = ChordBehavior(
                    keys: allKeys,
                    output: KanataBehaviorRenderer.parseActionString(advancedBehavior.comboOutput),
                    timeout: advancedBehavior.comboTimeout
                )
                customRule.behavior = .chord(chord)
                AppLogger.shared.log("💾 [MapperViewModel] Adding chord behavior: keys=\(allKeys), output='\(chord.outputString)'")
            } else if !holdAction.isEmpty {
                let dualRole = DualRoleBehavior(
                    tapAction: KanataBehaviorRenderer.parseActionString(outputKanata),
                    holdAction: KanataBehaviorRenderer.parseActionString(holdAction),
                    tapTimeout: tapTimeout,
                    holdTimeout: holdTimeout,
                    activateHoldOnOtherKey: holdBehavior == .triggerEarly,
                    quickTap: holdBehavior == .quickTap,
                    customTapKeys: holdBehavior == .customKeys ? customTapKeysText.split(separator: " ").map(String.init) : []
                )
                customRule.behavior = .dualRole(dualRole)
                AppLogger.shared.log("💾 [MapperViewModel] Adding dualRole behavior: tap='\(outputKanata)', hold='\(holdAction)'")
            } else if !doubleTapAction.isEmpty || tapDanceSteps.contains(where: { !$0.action.isEmpty }) {
                var steps = [
                    TapDanceStep(label: String(localized: "Single tap"), action: KanataBehaviorRenderer.parseActionString(outputKanata)),
                    TapDanceStep(label: String(localized: "Double tap"), action: KanataBehaviorRenderer.parseActionString(doubleTapAction))
                ]
                for step in advancedBehavior.tapDanceSteps where !step.action.isEmpty {
                    steps.append(TapDanceStep(label: step.label, action: KanataBehaviorRenderer.parseActionString(step.action)))
                }
                let tapDance = TapDanceBehavior(windowMs: tapTimeout, steps: steps)
                customRule.behavior = .tapOrTapDance(.tapDance(tapDance))
                AppLogger.shared.log("💾 [MapperViewModel] Adding tapDance behavior: \(steps.count) steps")
            }

            // Apply device condition: scoped output goes into deviceOverrides,
            // default output becomes identity (pass-through for other devices)
            if let deviceCondition = selectedDeviceCondition {
                let overrideAction = customRule.action
                customRule.deviceOverrides = [
                    DeviceKeyOverride(
                        deviceHash: deviceCondition.deviceHash,
                        output: overrideAction,
                        behavior: customRule.behavior
                    )
                ]
                customRule.action = .keystroke(key: inputKanata)
                customRule.behavior = nil
            }

            // Ask admission before writing: a key this backend cannot send, or
            // Caps Lock held by another app, is refused with the reason; a rule
            // on the reserved Caps key is saved and the move is mentioned.
            let review = kanataManager.reviewAdmission(forProposed: customRule)
            if let refusal = review.refusal {
                statusMessage = refusal
                statusIsError = true
                AppLogger.shared.log("🚫 [MapperViewModel] Admission refused '\(inputKanata)' → '\(outputKanata)': \(refusal)")
                isSaving = false
                return
            }

            AppLogger.shared.log("💾 [MapperViewModel] Saving '\(inputKanata)' → '\(outputKanata)' [layer: \(currentLayer)]")
            let ruleBefore = storedRule(kanataManager: kanataManager)
            let editedGeneration = captureGeneration
            let editedPreset = presetRuleID
            let editedKey = inputKeyCode
            let editedLayer = currentLayer
            let editedDevice = selectedDeviceCondition
            let packsBefore = kanataManager.rulesManager.ruleCollections.filter(\.isEnabled)
            let customRuleSaved: Bool
            if let onRemapApplied, let inputKeyCode, !hasSequenceInput, !advancedBehavior.hasValidCombo {
                let layer = targetLayer.kanataName
                let result = await kanataManager.rulesManager.saveRemap(customRule, expected: ruleBefore)
                kanataManager.refreshRuleMappings()
                customRuleSaved = result.saved
                if result.saved, customRule.isEnabled { SoundManager.shared.playGlassSound() }
                if let undo = result.undo {
                    onRemapApplied(customRule.isEnabled ? inputKeyCode : nil, layer, undo)
                }
            } else {
                customRuleSaved = await kanataManager.saveCustomRule(customRule, skipReload: false, autoResolveConflicts: true)
            }
            AppLogger.shared.log("💾 [MapperViewModel] saveCustomRule returned: \(customRuleSaved)")

            // Persistence finished. Show its result only in the originating editor.
            if editedGeneration == captureGeneration, editedPreset == presetRuleID, inputKeyCode == editedKey, currentLayer == editedLayer,
               currentInputKanataString() == inputKanata, selectedAppCondition == nil, selectedDeviceCondition == editedDevice
            {
                if customRuleSaved {
                    // A key set back to itself on Base leaves no rule.
                    if inputKeyCode == editedKey, currentLayer == editedLayer {
                        if kanataManager.rulesManager.customRules.contains(where: { $0.id == customRule.id }) {
                            loadedRule = customRule
                            lastSavedRuleID = customRule.id
                        } else {
                            forgetRemovedRule(customRule.id)
                            reloadAfterReset(kanataManager, code: editedKey)
                        }
                    }
                    // Saving over a pack's key turns the pack off, so say which one.
                    let packsOn = Set(kanataManager.rulesManager.ruleCollections.filter(\.isEnabled).map(\.id))
                    let turnedOff = packsBefore.filter { !packsOn.contains($0.id) }.map(\.name)
                    // Another key may have been selected while this one was saving.
                    let isStillSelected = inputKeyCode == editedKey && currentLayer == editedLayer
                    let tryIt = editedKey.flatMap {
                        isStillSelected && customRule.isEnabled ? MapperTryIt.added(by: customRule, to: ruleBefore, keyCode: $0, keyLabel: inputLabel) : nil
                    }
                    if !turnedOff.isEmpty {
                        let names = turnedOff.formatted(.list(type: .and))
                        showSaved(
                            String(localized: "✓ Saved. Turned off because it uses the same key: \(names)"),
                            offering: tryIt, needsAnswer: true
                        )
                    } else if let note = review.notes.first {
                        showSaved(String(localized: "✓ Saved. \(note)"), offering: tryIt, duration: .seconds(6))
                    } else {
                        showSaved(String(localized: "✓ Saved"), offering: tryIt)
                    }
                    AppLogger.shared.log("✅ [MapperViewModel] Saved mapping: \(inputSeq.displayString) → \(outputKanata) [layer: \(currentLayer)] (ruleID: \(customRule.id))")
                } else {
                    statusMessage = String(localized: "Rule save failed — config could not be applied")
                    statusIsError = true
                    AppLogger.shared.error("❌ [MapperViewModel] saveCustomRule returned false for input='\(inputKanata)', output='\(outputKanata)'")
                }
            }
        }
        isSaving = false
    }

    func reset() {
        stopRecording(replacingOutput: true)
        stopAllRecording()
        lastSavedRuleID = nil
        loadedRule = nil
        presetRuleID = nil
        originalSequenceInput = nil
        selectedFolder = nil
        selectedScript = nil
        selectedLayerOutput = nil
        statusIsError = false
        inputLabel = "A"
        outputLabel = "A"
        clearShiftedOutput()
        inputKeyCode = 0 // Default to A key
        // Reset to default A key sequences so save works without capturing input first
        inputSequence = Self.defaultAKeySequence
        outputSequence = Self.defaultAKeySequence
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
        selectedAppCondition = nil
        selectedDeviceCondition = nil
        statusMessage = nil
        // Reset all advanced behavior settings
        advancedBehavior.reset()
    }

    /// Reset for a new mapping but preserve selectedAppCondition
    /// Used when adding a new rule to a specific app
    func resetForNewMapping() {
        let app = selectedAppCondition
        reset()
        selectedAppCondition = app
    }

    /// A delayed reset must still target the mapping visible at the first click.
    func resetActionForCurrentMapping() -> @MainActor () -> Void {
        let editor = editorIdentity
        let savedRuleID = lastSavedRuleID
        let ruleID = kanataManager.flatMap { storedRule(kanataManager: $0)?.id }
        return { [weak self] in
            guard let self, editorIdentity == editor, lastSavedRuleID == savedRuleID,
                  kanataManager.flatMap({ storedRule(kanataManager: $0)?.id }) == ruleID else { return }
            clear()
        }
    }

    /// Clear all values, delete the saved rule, and reset to original key context (or default)
    @discardableResult
    func clear() -> Task<Bool, Never>? {
        guard !isSaving, canClearGlobalMapping else { return nil }
        if kanataManager != nil { return revertToKeystroke() }
        stopRecording(replacingOutput: true)
        restoreOriginalContext()
        return nil
    }

    private func restoreOriginalContext() {
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
        selectedFolder = nil
        selectedScript = nil
        selectedLayerOutput = nil
        advancedBehavior.reset()
        // Reset to original key context if opened from overlay, otherwise default
        if let origInput = originalInputKey, let origOutput = originalOutputKey {
            // Re-apply the original presets
            inputLabel = formatKeyForDisplay(origInput)
            inputSequence = KeySequence(
                keys: [KeyPress(baseKey: origInput, modifiers: [], keyCode: 0)],
                captureMode: .single
            )

            if let appIdentifier = originalAppIdentifier,
               let appInfo = appLaunchInfo(for: appIdentifier)
            {
                selectedApp = appInfo
                outputLabel = appInfo.name
                outputSequence = nil
            } else if let url = originalURL {
                selectedURL = url
                outputLabel = extractDomain(from: url)
                outputSequence = nil
            } else if let systemActionId = originalSystemActionIdentifier,
                      let systemAction = SystemActionInfo.find(byOutput: systemActionId)
            {
                selectedSystemAction = systemAction
                outputLabel = systemAction.name
                outputSequence = nil
            } else if let systemAction = SystemActionInfo.find(byOutput: origOutput) {
                selectedSystemAction = systemAction
                outputLabel = systemAction.name
                outputSequence = nil
            } else {
                outputLabel = formatKeyForDisplay(origOutput)
                outputSequence = KeySequence(
                    keys: [KeyPress(baseKey: origOutput, modifiers: [], keyCode: 0)],
                    captureMode: .single
                )
            }
            applyShiftedOutputPreset(originalShiftedOutputKey)

            statusMessage = nil
            AppLogger.shared.log("🧹 [MapperViewModel] Reset to original key: \(origInput) → \(origOutput)")
        } else {
            // No context - reset to default
            reset()
            AppLogger.shared.log("🧹 [MapperViewModel] Cleared mapping (no key context)")
        }
    }

    /// Revert to keystroke mode - clears any actions and resets output to match input
    /// Used when switching from system action/app/URL back to plain keystroke
    /// App overrides live in AppKeymap. Global-only actions must never fall
    /// through to the rule for the same key in every app.
    func allowsUnscopedOutput() -> Bool {
        guard selectedAppCondition == nil else {
            statusMessage = String(localized: "Failed to save app-specific rule")
            statusIsError = true
            return false
        }
        return true
    }

    func resetSelectedRule(_ id: UUID, manager: RuntimeCoordinator) async {
        guard !isSaving, canClearGlobalMapping,
              storedRule(kanataManager: manager)?.id == id else { return }
        isSaving = true
        let code = inputKeyCode
        let layer = currentLayer
        let generation = captureGeneration
        let input = currentInputKanataString()
        guard await deleteValidatedRule(id, manager: manager), generation == captureGeneration, input == currentInputKanataString(),
              code == inputKeyCode, layer == currentLayer, selectedAppCondition == nil,
              selectedDeviceCondition == nil else { return }
        reloadAfterReset(manager, code: code)
    }

    func reloadAfterReset(_ manager: RuntimeCoordinator, code: UInt16?) {
        let layer = currentLayer
        guard let key = layerRefreshInput else { return }
        advancedBehavior.reset()
        let survivor = manager.rulesManager.customRules.first { $0.isEnabled && $0.isForKey(key) && $0.targetLayer == layerFromString(layer) }
        setInputFromKeyClick(keyCode: code, inputLabel: key, outputLabel: survivor?.action.outputString ?? key)
        presetRuleID = survivor?.id
        applyExistingBehavior(survivor, for: key)
    }

    @discardableResult
    private func deleteValidatedRule(_ id: UUID, manager: RuntimeCoordinator) async -> Bool {
        defer { isSaving = false }
        guard loadedRuleIsCurrent(manager), canClearGlobalMapping, let expected = storedRule(kanataManager: manager), expected.id == id else { return false }
        let editor = editorIdentity
        await manager.removeCustomRule(withID: id, expected: expected)
        guard editor == editorIdentity else { return false }
        guard !manager.rulesManager.customRules.contains(where: { $0.id == id }) else {
            statusIsError = true
            statusMessage = String(localized: "Could not remove this action. Your current assignment was kept.")
            return false
        }
        forgetRemovedRule(id)
        return true
    }

    func forgetRemovedRule(_ id: UUID) {
        if loadedRule?.id == id { loadedRule = nil }
        if presetRuleID == id { presetRuleID = nil }
        if lastSavedRuleID == id { lastSavedRuleID = nil }
    }

    var canClearGlobalMapping: Bool {
        guard !isRecordingInput, selectedAppCondition == nil, selectedDeviceCondition == nil else { return false }
        guard let kanataManager else { return presetRuleID == nil }
        guard let rule = storedRule(kanataManager: kanataManager) else { return false }
        return (rule.isEnabled || presetRuleID == rule.id) && rule.deviceOverrides?.isEmpty != false && rule.packSource == nil &&
            (presetRuleID == nil || rule.id == presetRuleID) &&
            (lastSavedRuleID == nil || rule.id == lastSavedRuleID)
    }

    func removeCombo() -> Task<Bool, Never>? {
        guard !isSaving, canClearGlobalMapping, let manager = kanataManager,
              loadedRuleIsCurrent(manager), let original = storedRule(kanataManager: manager) else { return nil }
        stopRecording(replacingOutput: true)
        guard case .chord = original.behavior else {
            comboKeys = []
            comboOutput = ""
            return Task { true }
        }
        var tap = original
        tap.behavior = nil
        let editor = editorIdentity
        isSaving = true
        return Task {
            defer { isSaving = false }
            let result = await manager.rulesManager.saveRemap(tap, expected: original)
            manager.refreshRuleMappings()
            guard editorIdentity == editor else { return false }
            guard result.saved else {
                statusMessage = String(localized: "Could not remove this action. Your current assignment was kept.")
                statusIsError = true
                return false
            }
            comboKeys = []
            comboOutput = ""
            if let saved = manager.rulesManager.customRules.first(where: { $0.id == original.id }) {
                applyExistingBehavior(saved, for: saved.input)
            } else {
                forgetRemovedRule(original.id)
                reloadAfterReset(manager, code: inputKeyCode)
            }
            if let undo = result.undo { onRemapApplied?(tap.isEnabled ? inputKeyCode : nil, tap.targetLayer.kanataName, undo) }
            return true
        }
    }

    @discardableResult
    func revertToKeystroke() -> Task<Bool, Never>? {
        guard !isSaving, allowsUnscopedOutput(), canClearGlobalMapping else { return nil }
        stopRecording(replacingOutput: true)
        guard canClearGlobalMapping else { return nil }
        if let manager = kanataManager, let rule = storedRule(kanataManager: manager) {
            let key = inputKeyCode
            let generation = captureGeneration
            let layer = currentLayer
            isSaving = true
            return Task {
                guard await deleteValidatedRule(rule.id, manager: manager) else { return false }
                guard generation == captureGeneration, key == inputKeyCode, layer == currentLayer,
                      selectedAppCondition == nil, selectedDeviceCondition == nil else { return false }
                reloadAfterReset(manager, code: key)
                return true
            }
        }
        restoreIdentity()
        return Task { true }
    }

    private func restoreIdentity() {
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
        selectedFolder = nil
        selectedScript = nil
        selectedLayerOutput = nil
        advancedBehavior.reset()
        clearShiftedOutput()
        outputLabel = inputLabel
        outputSequence = inputSequence
    }

    /// Reset entire keyboard by clearing all custom rules (preserves rule collections)
    @discardableResult
    func resetAllToDefaults(kanataManager: RuntimeCoordinator) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        stopRecording(replacingOutput: true)
        stopAllRecording()

        // Clear all custom rules but preserve rule collections
        let editor = editorIdentity
        await kanataManager.clearAllCustomRules()
        guard kanataManager.rulesManager.customRules.isEmpty else {
            statusIsError = true
            statusMessage = String(localized: "Failed to save")
            return false
        }

        guard editor == editorIdentity else { return true }
        // Reset local state
        reset()
        loadedVacancy = true
        lastSavedRuleID = nil
        originalInputKey = nil
        originalOutputKey = nil
        originalShiftedOutputKey = nil
        originalLayer = nil

        // Post notification to update keyboard
        NotificationCenter.default.post(name: .kanataConfigChanged, object: nil)

        statusMessage = String(localized: "✓ Custom rules cleared")
        statusIsError = false
        AppLogger.shared.log("🔄 [MapperViewModel] Cleared all custom rules (collections preserved)")
        return true
    }

    /// Open file picker to select an app for launch action
    func pickAppForOutput() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = String(localized: "Select an application to launch")
        panel.prompt = String(localized: "Select")

        let editor = editorIdentity
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }

            Task { @MainActor in
                guard self?.editorIdentity == editor else { return }
                self?.handleSelectedApp(at: url)
            }
        }
    }

    func appLaunchInfo(for identifier: String) -> AppLaunchInfo? {
        let workspace = NSWorkspace.shared
        if let url = workspace.urlForApplication(withBundleIdentifier: identifier) {
            return buildAppLaunchInfo(from: url)
        }

        // Fallback: treat identifier as an app name and look in common locations.
        let candidates = [
            URL(fileURLWithPath: "/Applications/\(identifier).app"),
            URL(fileURLWithPath: "/System/Applications/\(identifier).app")
        ]

        for url in candidates where Foundation.FileManager().fileExists(atPath: url.path) {
            return buildAppLaunchInfo(from: url)
        }

        return nil
    }

    func buildAppLaunchInfo(from url: URL) -> AppLaunchInfo {
        let appName = url.deletingPathExtension().lastPathComponent
        let bundle = Bundle(url: url)
        let bundleIdentifier = bundle?.bundleIdentifier

        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 64, height: 64) // Reasonable size for display

        return AppLaunchInfo(
            name: appName,
            bundleIdentifier: bundleIdentifier,
            icon: icon
        )
    }

    /// Process the selected app and update output
    func handleSelectedApp(at url: URL) {
        selectOutputApp(buildAppLaunchInfo(from: url))
    }

    func selectOutputApp(_ appInfo: AppLaunchInfo) {
        stopRecording(replacingOutput: true)
        selectedApp = appInfo
        selectedSystemAction = nil
        selectedURL = nil
        selectedFolder = nil
        selectedScript = nil
        selectedLayerOutput = nil
        clearShiftedOutput()
        outputLabel = appInfo.name
        outputSequence = nil // Clear any key sequence output

        AppLogger.shared.log("📱 [MapperViewModel] Selected app: \(appInfo.name) (\(appInfo.bundleIdentifier ?? "no bundle ID"))")
        AppLogger.shared.log("📱 [MapperViewModel] kanataOutput will be: \(appInfo.kanataOutput)")

        // Auto-save if input is already set
        if let manager = kanataManager, inputSequence != nil {
            AppLogger.shared.log("📱 [MapperViewModel] Input already set, auto-saving...")
            let editor = editorIdentity
            Task {
                guard editorIdentity == editor else { return }
                await saveAppLaunchMapping(kanataManager: manager)
            }
        } else {
            AppLogger.shared.log("📱 [MapperViewModel] Waiting for input to be recorded (inputSequence=\(inputSequence?.displayString ?? "nil"), manager=\(kanataManager != nil ? "set" : "nil"))")
        }
    }
}
