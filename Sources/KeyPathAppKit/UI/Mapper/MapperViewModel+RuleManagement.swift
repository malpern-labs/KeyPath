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
        // Saving over a pack's key turns the whole pack off, so don't do it for this.
        let packUsesKey = kanataManager.rulesManager.ruleCollections.contains { pack in
            pack.isEnabled && pack.targetLayer == layer && KanataConfiguration.effectiveMappings(for: pack)
                .contains { KanataKeyConverter.isSameKey($0.input, input) }
        }
        if packUsesKey {
            return String(localized: "This action comes from a pack. Change it in the pack's settings.")
        }
        guard layer == .base, storedRule(kanataManager: kanataManager)?.isEnabled != true else { return nil }
        return String(localized: "Nothing to save - input and output are the same")
    }

    func save(kanataManager: RuntimeCoordinator, keepingStoredTap: Bool = false) async {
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
        if inputKey == outputKey,
           selectedApp == nil,
           selectedSystemAction == nil,
           selectedURL == nil,
           !hasAdvancedBehavior,
           !hasShiftedOutput,
           !hasDeviceCondition,
           let refusal = identityRefusal(input: inputKey, kanataManager: kanataManager)
        {
            AppLogger.shared.pressedKey("🚫 [MapperViewModel] Save declined: '\(inputKey)' maps to itself")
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
            AppLogger.shared.log("🚫 [MapperViewModel] Save declined")
            AppLogger.shared.pressedKey("🚫 [MapperViewModel] Save declined: \(refusal)")
            statusMessage = refusal
            statusIsError = true
            return
        }

        isSaving = true
        statusMessage = nil

        // Check if this is an app-specific mapping
        if let appCondition = selectedAppCondition {
            let inputKanata = convertSequenceToKanataFormat(inputSeq)

            let success = await saveAppSpecificMapping(
                inputKey: inputKanata,
                outputAction: outputKanata,
                appCondition: appCondition,
                kanataManager: kanataManager
            )

            if success {
                showTransientStatus(String(localized: "✓ Saved"))
                SoundPlayer.shared.playSuccessSound()
                AppLogger.shared.pressedKey("✅ [MapperViewModel] Saved app-specific mapping: \(inputSeq.displayString) → \(outputKanata) [only in \(appCondition.displayName)]")
            } else {
                AppLogger.shared.log("🚫 [MapperViewModel] App-specific save failed for \(appCondition.bundleIdentifier)")
                AppLogger.shared.pressedKey("🚫 [MapperViewModel] App-specific save failed: \(inputKanata) → \(outputKanata) for \(appCondition.bundleIdentifier)")
                statusMessage = String(localized: "Failed to save app-specific rule")
                statusIsError = true
            }

            isSaving = false
            return
        }

        // Global mapping — save as CustomRule and let regenerateConfigFromCollections
        // build the full kanata config (handles forks, tap-hold, tap-dance, chords, macros, etc.)
        let inputKanata = convertSequenceToKanataFormat(inputSeq)
        let shiftedOutputKanata = canUseShiftedOutput ? currentShiftedOutputKanataString() : nil

        // Convert currentLayer string to RuleCollectionLayer
        let targetLayer = layerFromString(currentLayer)

        // Use makeCustomRule to reuse existing rule ID for the same input key
        // This prevents duplicate keys in defsrc which causes Kanata validation errors
        var customRule = kanataManager.makeCustomRule(input: inputKanata, output: outputKanata, layer: targetLayer)
        customRule.notes = "Created via Mapper [\(currentLayer) layer]"
        customRule.targetLayer = targetLayer
        customRule.shiftedOutput = shiftedOutputKanata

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
            AppLogger.shared.pressedKey("💾 [MapperViewModel] Adding chord behavior: keys=\(allKeys), output='\(chord.outputString)'")
        } else if !holdAction.isEmpty {
            var dualRole = DualRoleBehavior(
                tapAction: KanataBehaviorRenderer.parseActionString(outputKanata),
                holdAction: KanataBehaviorRenderer.parseActionString(holdAction),
                tapTimeout: tapTimeout,
                holdTimeout: holdTimeout,
                activateHoldOnOtherKey: holdBehavior == .triggerEarly,
                quickTap: holdBehavior == .quickTap,
                customTapKeys: holdBehavior == .customKeys ? customTapKeysText.split(separator: " ").map(String.init) : []
            )
            // What the editor does not show, such as same-hand protection, stays as it was.
            if let saved = savedDualRole(kanataManager: kanataManager) { dualRole = dualRole.keepingWhatIsNotShown(of: saved) }
            customRule.behavior = .dualRole(dualRole)
            AppLogger.shared.pressedKey("💾 [MapperViewModel] Adding dualRole behavior: tap='\(outputKanata)', hold='\(holdAction)'")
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
            AppLogger.shared.log("🚫 [MapperViewModel] Admission refused the rule")
            AppLogger.shared.pressedKey("🚫 [MapperViewModel] Admission refused '\(inputKanata)' → '\(outputKanata)': \(refusal)")
            isSaving = false
            return
        }

        AppLogger.shared.pressedKey("💾 [MapperViewModel] Saving '\(inputKanata)' → '\(outputKanata)' [layer: \(currentLayer)]")
        let ruleBefore = storedRule(kanataManager: kanataManager)
        let editedKey = inputKeyCode
        let editedLayer = currentLayer
        let (customRuleSaved, turnedOff, canUndo) = await commit(customRule, from: inputSeq, kanataManager: kanataManager)
        AppLogger.shared.log("💾 [MapperViewModel] saveCustomRule returned: \(customRuleSaved)")

        if customRuleSaved {
            // A key set back to itself on Base leaves no rule.
            lastSavedRuleID = kanataManager.rulesManager.customRules.contains { $0.id == customRule.id } ? customRule.id : nil
            // Another key may have been selected while this one was saving.
            let isStillSelected = inputKeyCode == editedKey && currentLayer == editedLayer
            let tryIt = editedKey.flatMap {
                isStillSelected ? MapperTryIt.added(by: customRule, to: ruleBefore, keyCode: $0, keyLabel: inputLabel) : nil
            }
            if !turnedOff.isEmpty {
                showSaved(Self.savedMessage(turningOff: turnedOff), offering: tryIt, needsAnswer: true)
            } else if let note = review.notes.first {
                showSaved(String(localized: "✓ Saved. \(note)"), offering: tryIt, duration: .seconds(6), canUndo: canUndo)
            } else {
                showSaved(String(localized: "✓ Saved"), offering: tryIt, canUndo: canUndo)
            }
            AppLogger.shared.pressedKey("✅ [MapperViewModel] Saved mapping: \(inputSeq.displayString) → \(outputKanata) [layer: \(currentLayer)] (ruleID: \(customRule.id))")
        } else {
            statusMessage = String(localized: "Rule save failed — config could not be applied")
            statusIsError = true
            AppLogger.shared.error("❌ [MapperViewModel] saveCustomRule returned false")
            AppLogger.shared.pressedKey("❌ [MapperViewModel] saveCustomRule returned false for input='\(inputKanata)', output='\(outputKanata)'")
        }

        isSaving = false
    }

    /// Save a rule with its Undo. A pack that can leave out one key keeps the rest;
    /// one that cannot is turned off, and is named in the result.
    func commit(
        _ rule: CustomRule, from input: KeySequence, kanataManager: RuntimeCoordinator
    ) async -> (saved: Bool, turnedOff: [String], canUndo: Bool) {
        let changing = packAnswer
        let packsBefore = kanataManager.rulesManager.ruleCollections.filter(\.isEnabled)
        let saved: Bool
        var canUndo = false
        if let onRemapApplied, let inputKeyCode, input.keys.count == 1, !advancedBehavior.hasValidCombo {
            let result = await kanataManager.rulesManager.saveRemap(rule)
            kanataManager.refreshRuleMappings()
            saved = result.saved
            if saved { SoundManager.shared.playGlassSound() }
            if let undo = result.undo {
                onRemapApplied(inputKeyCode, rule.targetLayer.kanataName, undo)
                canUndo = true
            }
        } else {
            saved = await kanataManager.saveCustomRule(rule, skipReload: false, autoResolveConflicts: true)
        }
        // Another key's change may have begun while this one was saving.
        if saved, packAnswer == changing { packAnswer = nil }
        let packsOn = Set(kanataManager.rulesManager.ruleCollections.filter(\.isEnabled).map(\.id))
        return (saved, saved ? packsBefore.filter { !packsOn.contains($0.id) }.map(\.name) : [], canUndo)
    }

    private static func savedMessage(turningOff names: [String]) -> String {
        let names = names.formatted(.list(type: .and))
        return String(localized: "✓ Saved. Turned off because it uses the same key: \(names)")
    }

    func showSaved(turningOff names: [String], canUndo: Bool) {
        statusIsError = false
        if names.isEmpty, canUndo, isQuickChange {
            showSaved(String(localized: "✓ Saved"), offering: nil, canUndo: true)
        } else if names.isEmpty {
            statusMessage = String(localized: "✓ Saved")
        } else {
            showSaved(Self.savedMessage(turningOff: names), offering: nil, needsAnswer: true)
        }
    }

    func reset() {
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
        inputLabel = "A"
        outputLabel = "A"
        clearShiftedOutput()
        inputKeyCode = 0 // Default to A key
        inputSequence = Self.defaultAKeySequence
        outputSequence = Self.defaultAKeySequence
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
        // Keep selectedAppCondition - don't reset it
        statusMessage = nil
    }

    /// A delayed reset must still target the mapping visible at the first click.
    func resetActionForCurrentMapping() -> @MainActor () -> Void {
        let layer = currentLayer
        let input = currentInputKanataString()
        let savedRuleID = lastSavedRuleID
        return { [weak self] in
            guard let self, currentLayer == layer,
                  currentInputKanataString() == input,
                  lastSavedRuleID == savedRuleID else { return }
            clear()
        }
    }

    /// Clear all values, delete the saved rule, and reset to original key context (or default)
    func clear() {
        stopRecording()
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil

        // Delete the saved rule if we have one, otherwise try to resolve by input
        if let manager = kanataManager {
            if let ruleID = lastSavedRuleID {
                Task {
                    await manager.removeCustomRule(withID: ruleID)
                    // Note: .kanataConfigChanged notification is posted by onRulesChanged callback
                    AppLogger.shared.log("🧹 [MapperViewModel] Deleted rule \(ruleID)")
                }
                lastSavedRuleID = nil
            } else if let inputKanata = currentInputKanataString() {
                // Use makeCustomRule to reuse existing rule ID for this input (if any)
                let probeRule = manager.makeCustomRule(input: inputKanata, output: "xx", layer: layerFromString(currentLayer))
                Task {
                    await manager.removeCustomRule(withID: probeRule.id)
                    AppLogger.shared.pressedKey("🧹 [MapperViewModel] Deleted rule by input \(inputKanata) (id: \(probeRule.id))")
                }
            }
        }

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
            AppLogger.shared.pressedKey("🧹 [MapperViewModel] Reset to original key: \(origInput) → \(origOutput)")
        } else {
            // No context - reset to default
            reset()
            AppLogger.shared.log("🧹 [MapperViewModel] Cleared mapping (no key context)")
        }
    }

    /// Revert to keystroke mode - clears any actions and resets output to match input
    /// Used when switching from system action/app/URL back to plain keystroke
    func revertToKeystroke() {
        stopRecording()

        // Clear all actions
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
        selectedFolder = nil
        selectedScript = nil
        clearShiftedOutput()

        // Reset output to match input (identity mapping: A→A)
        outputLabel = inputLabel
        outputSequence = inputSequence

        // Delete the saved rule if we have one
        if let manager = kanataManager {
            if let ruleID = lastSavedRuleID {
                AppLogger.shared.log("🧹 [MapperViewModel] revertToKeystroke: deleting by lastSavedRuleID=\(ruleID)")
                Task {
                    await manager.removeCustomRule(withID: ruleID)
                    NotificationCenter.default.post(name: .kanataConfigChanged, object: nil)
                    AppLogger.shared.log("🧹 [MapperViewModel] Reverted to keystroke, deleted rule \(ruleID)")
                }
                lastSavedRuleID = nil
            } else if let inputKanata = currentInputKanataString() {
                AppLogger.shared.pressedKey("🧹 [MapperViewModel] revertToKeystroke: no lastSavedRuleID, probing by input='\(inputKanata)'")
                let probeRule = manager.makeCustomRule(input: inputKanata, output: "xx", layer: layerFromString(currentLayer))
                AppLogger.shared.log("🧹 [MapperViewModel] revertToKeystroke: probeRule.id=\(probeRule.id)")
                Task {
                    await manager.removeCustomRule(withID: probeRule.id)
                    NotificationCenter.default.post(name: .kanataConfigChanged, object: nil)
                    AppLogger.shared.pressedKey("🧹 [MapperViewModel] Reverted to keystroke, deleted rule by input \(inputKanata)")
                }
            } else {
                AppLogger.shared.log("⚠️ [MapperViewModel] revertToKeystroke: no lastSavedRuleID and currentInputKanataString() is nil")
            }
        } else {
            AppLogger.shared.log("⚠️ [MapperViewModel] revertToKeystroke: kanataManager is nil — cannot delete rule")
        }

        statusMessage = String(localized: "✓ Reverted to keystroke")
    }

    /// Reset entire keyboard by clearing all custom rules (preserves rule collections)
    func resetAllToDefaults(kanataManager: RuntimeCoordinator) async {
        stopRecording()

        // Clear all custom rules but preserve rule collections
        await kanataManager.clearAllCustomRules()

        // Reset local state
        reset()
        lastSavedRuleID = nil
        originalInputKey = nil
        originalOutputKey = nil
        originalShiftedOutputKey = nil
        originalLayer = nil
        currentLayer = "base"

        // Post notification to update keyboard
        NotificationCenter.default.post(name: .kanataConfigChanged, object: nil)

        statusMessage = String(localized: "✓ Custom rules cleared")
        statusIsError = false
        AppLogger.shared.log("🔄 [MapperViewModel] Cleared all custom rules (collections preserved)")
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

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }

            Task { @MainActor in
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
        AppLogger.shared.pressedKey("📱 [MapperViewModel] kanataOutput will be: \(appInfo.kanataOutput)")

        // Auto-save if input is already set
        if let manager = kanataManager, inputSequence != nil {
            AppLogger.shared.log("📱 [MapperViewModel] Input already set, auto-saving...")
            Task {
                await saveAppLaunchMapping(kanataManager: manager)
            }
        } else {
            AppLogger.shared
                .pressedKey("📱 [MapperViewModel] Waiting for input to be recorded (inputSequence=\(inputSequence?.displayString ?? "nil"), manager=\(kanataManager != nil ? "set" : "nil"))")
        }
    }
}
