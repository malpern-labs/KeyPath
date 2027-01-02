import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore

// MARK: - Rule Management (Save / Clear / Reset / App Pick)

extension MapperViewModel {
    nonisolated static var holdOrMultiTapRefusal: String {
        String(localized: "A key can have a Hold action or multi-tap actions, not both. Clear one to save.")
    }

    /// Why this combination of Hold and multi-tap actions cannot be saved, or nil.
    nonisolated static func multiTapRefusal(
        holdAction: String,
        doubleTapAction: String,
        laterTapActions: [String]
    ) -> String? {
        let hasLaterTap = laterTapActions.contains { !$0.isEmpty }
        if !holdAction.isEmpty, !doubleTapAction.isEmpty || hasLaterTap {
            return holdOrMultiTapRefusal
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
    static func identityRefusal(input: String, layer: RuleCollectionLayer, hasRule: Bool, rules: RuleCollectionsManager) -> String? {
        // Saving over a pack's key turns the whole pack off, so don't do it for this.
        let packUsesKey = rules.ruleCollections.contains { pack in
            pack.isEnabled && pack.targetLayer == layer && KanataConfiguration.effectiveMappings(for: pack)
                .contains { KanataKeyConverter.isSameKey($0.input, input) }
        }
        if packUsesKey {
            return String(localized: "This action comes from a pack. Change it in the pack's settings.")
        }
        guard layer == .base, !hasRule else { return nil }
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
           output.action == nil,
           !hasAdvancedBehavior,
           !hasShiftedOutput,
           !hasDeviceCondition,
           let refusal = Self.identityRefusal(
               input: inputKey, layer: layerFromString(currentLayer),
               hasRule: storedRule(kanataManager: kanataManager)?.isEnabled == true, rules: kanataManager.rulesManager
           )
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

        beginSaving()
        defer { endSaving() }
        statusMessage = nil

        // Check if this is an app-specific mapping
        if let appCondition = selectedAppCondition {
            return await saveScopedOutput(
                input: convertSequenceToKanataFormat(inputSeq),
                action: outputKanata.contains("(") ? .rawKanata(outputKanata) : .keystroke(key: outputKanata),
                condition: appCondition, kanataManager: kanataManager
            )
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

        limitToSelectedKeyboard(&customRule)

        // Ask admission before writing: a key this backend cannot send, or
        // Caps Lock held by another app, is refused with the reason; a rule
        // on the reserved Caps key is saved and the move is mentioned.
        let review = kanataManager.reviewAdmission(forProposed: customRule)
        if let refusal = review.refusal {
            statusMessage = refusal
            statusIsError = true
            AppLogger.shared.log("🚫 [MapperViewModel] Admission refused the rule")
            AppLogger.shared.pressedKey("🚫 [MapperViewModel] Admission refused '\(inputKanata)' → '\(outputKanata)': \(refusal)")
            return
        }

        AppLogger.shared.pressedKey("💾 [MapperViewModel] Saving '\(inputKanata)' → '\(outputKanata)' [layer: \(currentLayer)]")
        let ruleBefore = storedRule(kanataManager: kanataManager)
        let editedKey = inputKeyCode
        let editedLayer = currentLayer
        let (customRuleSaved, turnedOff) = await commit(customRule, from: inputSeq, kanataManager: kanataManager)
        AppLogger.shared.log("💾 [MapperViewModel] saveCustomRule returned: \(customRuleSaved)")

        if customRuleSaved {
            // Another key may have been selected while this one was saving.
            let isStillSelected = inputKeyCode == editedKey && currentLayer == editedLayer
            if isStillSelected {
                // A key set back to itself on Base leaves no rule.
                lastSavedRuleID = kanataManager.rulesManager.customRules.contains { $0.id == customRule.id } ? customRule.id : nil
            }
            let tryIt = editedKey.flatMap {
                isStillSelected ? MapperTryIt.added(by: customRule, to: ruleBefore, keyCode: $0, keyLabel: inputLabel) : nil
            }
            if !turnedOff.isEmpty {
                showSaved(Self.savedMessage(turningOff: turnedOff), offering: tryIt, needsAnswer: true)
            } else if let note = review.notes.first {
                showSaved(String(localized: "✓ Saved. \(note)"), offering: tryIt, duration: .seconds(6))
            } else {
                showSaved(String(localized: "✓ Saved"), offering: tryIt)
            }
            AppLogger.shared.pressedKey("✅ [MapperViewModel] Saved mapping: \(inputSeq.displayString) → \(outputKanata) [layer: \(currentLayer)] (ruleID: \(customRule.id))")
        } else {
            statusMessage = String(localized: "Rule save failed — config could not be applied")
            statusIsError = true
            AppLogger.shared.error("❌ [MapperViewModel] saveCustomRule returned false")
            AppLogger.shared.pressedKey("❌ [MapperViewModel] saveCustomRule returned false for input='\(inputKanata)', output='\(outputKanata)'")
        }
    }

    /// Save a rule with its Undo. A pack that can leave out one key keeps the rest;
    /// one that cannot is turned off, and is named in the result.
    func commit(
        _ rule: CustomRule, from input: KeySequence, kanataManager: RuntimeCoordinator
    ) async -> (saved: Bool, turnedOff: [String]) {
        let changing = packAnswer
        let packsBefore = kanataManager.rulesManager.ruleCollections.filter(\.isEnabled)
        let saved: Bool
        undoLastRemap = nil
        countSave(at: SavePlace(input: rule.input, layer: rule.targetLayer))
        if let onRemapApplied, let inputKeyCode, input.keys.count == 1, !advancedBehavior.hasValidCombo {
            let result = await kanataManager.rulesManager.saveRemap(rule)
            kanataManager.refreshRuleMappings()
            saved = result.saved
            if saved { SoundManager.shared.playGlassSound() }
            if let undo = result.undo { onRemapApplied(inputKeyCode, rule.targetLayer.kanataName, undo) }
        } else {
            saved = await kanataManager.saveCustomRule(rule, skipReload: false, autoResolveConflicts: true)
        }
        // Another key's change may have begun while this one was saving.
        if saved, packAnswer == changing { packAnswer = nil }
        let packsOn = Set(kanataManager.rulesManager.ruleCollections.filter(\.isEnabled).map(\.id))
        return (saved, saved ? packsBefore.filter { !packsOn.contains($0.id) }.map(\.name) : [])
    }

    static func savedMessage(turningOff names: [String]) -> String {
        let names = names.formatted(.list(type: .and))
        return String(localized: "✓ Saved. Turned off because it uses the same key: \(names)")
    }

    func showSaved(turningOff names: [String]) {
        statusIsError = false
        if names.isEmpty {
            statusMessage = String(localized: "✓ Saved")
        } else {
            showSaved(Self.savedMessage(turningOff: names), offering: nil, needsAnswer: true)
        }
    }

    func reset() {
        endRecordings()
        inputLabel = "A"
        outputLabel = "A"
        clearShiftedOutput()
        inputKeyCode = 0 // Default to A key
        // Reset to default A key sequences so save works without capturing input first
        inputSequence = Self.defaultAKeySequence
        outputSequence = Self.defaultAKeySequence
        selectedAppCondition = nil
        selectedDeviceCondition = nil
        statusMessage = nil
        // Reset all advanced behavior settings
        advancedBehavior.reset()
    }

    /// Start on the A key, as when nothing is selected yet.
    func resetForNewMapping() {
        endRecordings()
        inputLabel = "A"
        outputLabel = "A"
        clearShiftedOutput()
        inputKeyCode = 0
        inputSequence = Self.defaultAKeySequence
        outputSequence = Self.defaultAKeySequence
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

    /// Delete the chosen app's rule, then show what the key does there now. False when no app is chosen.
    private func removeAppRule() -> Bool {
        guard let app = selectedAppCondition else { return false }
        guard let input = currentInputKanataString(), kanataManager != nil else { return true }
        if let reason = reasonLayerCannotHoldAppRule {
            refuse(reason)
            return true
        }
        let shown = outputLabel
        removal = Task.immediate {
            guard await canRemove(at: SavePlace(input: input, layer: .base, app: app.bundleIdentifier)) else { return false }
            let removed = await removeAppSpecificMapping(inputKey: input, appCondition: app)
            guard let removed else { return false }
            guard isShowing(app, key: input, output: shown) else { return removed }
            limit(to: app)
            statusMessage = removed
                ? String(localized: "✓ Removed from \(app.displayName)")
                : String(localized: "\(app.displayName) has no rule of its own for this key.")
            statusIsError = false
            return removed
        }
        return true
    }

    /// Delete the rule for every app. `message` shows once it is gone; if it can't be, the key shows its rule again.
    private func removeSavedRule(saying message: String? = nil) {
        guard let manager = kanataManager, let input = currentInputKanataString() else { return }
        let lastSaved = lastSavedRuleID
        lastSavedRuleID = nil
        let place = SavePlace(input: input, layer: layerFromString(currentLayer))
        let shown = outputLabel
        removal = Task.immediate {
            guard await canRemove(at: place) else { return false }
            // Finds the rule already saved for this key, if there is one.
            let id = lastSaved ?? manager.makeCustomRule(input: input, output: "xx", layer: place.layer).id
            let removed = await manager.removeCustomRule(withID: id)
            let stillHere = isShowing(nil, key: input, output: shown) && layerFromString(currentLayer) == place.layer
            guard removed else {
                if stillHere, message != nil {
                    limit(to: nil, keepingKeyboard: true)
                    lastSavedRuleID = lastSaved
                }
                return false
            }
            NotificationCenter.default.post(name: .kanataConfigChanged, object: nil)
            AppLogger.shared.log("🧹 [MapperViewModel] Deleted rule \(id)")
            if lastSavedRuleID == id { lastSavedRuleID = nil }
            if stillHere, let message {
                statusMessage = message
                statusIsError = false
            }
            return true
        }
    }

    /// Delete the saved rule and start again on the A key.
    func clear() {
        endRecordings(replacing: [.output, .addedBehavior])
        statusMessage = nil
        removal = nil
        if removeAppRule() { return }

        removeSavedRule()

        reset()
        AppLogger.shared.log("🧹 [MapperViewModel] Cleared mapping")
    }

    /// Revert to keystroke mode - clears any actions and resets output to match input
    /// Used when switching from system action/app/URL back to plain keystroke
    func revertToKeystroke() {
        endRecordings(replacing: [.output, .addedBehavior])
        statusMessage = nil
        removal = nil
        if removeAppRule() { return }

        clearShiftedOutput()

        // Reset output to match input (identity mapping: A→A)
        outputLabel = inputLabel
        outputSequence = inputSequence

        removeSavedRule(saying: String(localized: "✓ Reverted to keystroke"))
    }

    /// Clear all of the person's own rules (preserves rule collections). False when they could not be cleared.
    func resetAllToDefaults(kanataManager: RuntimeCoordinator, appRules: AppKeymapStore) async -> Bool {
        endRecordings(replacing: [.output, .addedBehavior])
        statusMessage = nil

        guard await kanataManager.clearAllCustomRules(appRules: appRules) else { return false }

        // Reset local state
        reset()
        lastSavedRuleID = nil
        currentLayer = "base"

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
        choose(.app(appInfo))
    }
}
