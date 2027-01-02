import KeyPathCore
import KeyPathRulesCore
import SwiftUI

// MARK: - Install / uninstall / apply actions

extension PackDetailView {
    func handleToggle(to newValue: Bool) {
        guard newValue != isInstalled else { return }
        if newValue, pack.id == PackRegistry.keystrokeHistory.id {
            isInstalled = true
            showKeystrokeHistoryConsent = true
            return
        }
        inTurn {
            // Set here, not on the click: an option chosen before it must still see the pack as it was.
            guard newValue != isInstalled else { return }
            isInstalled = newValue
            newValue ? await install() : await uninstall()
        }
    }

    /// Everything on this page that changes rules goes through here, so each change finishes
    /// before the next one looks at whether the pack is on.
    func inTurn(_ change: @escaping @MainActor () async -> Void) {
        packSwitch.queue.add(change)
    }

    /// Install through admission (decision 4): one click when nothing the user
    /// has would change; the preview sheet only when a verdict needs a choice or
    /// blocks; automatic resolutions become a one-line note afterwards.
    func install(
        skipFinalReload: Bool = false, admission: PackInstallAdmission = .checked,
        managedSettingDecisions: [UUID: PackInstallPreview.ManagedSettingDecision] = [:]
    ) async {
        isWorking = true
        undoBanner.current = nil
        errorMessage = nil
        let reported = kanataManager.ruleFailure
        do {
            let manager = kanataManager.underlyingManager.ruleCollectionsManager
            let summary = await PackInstaller.shared.admissionPreview(for: pack, manager: manager, installedPackTracker: packsOn).summaryLines
            let change = try await PackInstaller.shared.recordingChange(to: pack.id, manager: manager, installedPackTracker: packsOn) { [pack, quickSettingValues, packsOn] permit in
                _ = try await PackInstaller.shared.install(
                    pack,
                    quickSettingValues: quickSettingValues,
                    manager: manager,
                    skipFinalReload: skipFinalReload,
                    installedPackTracker: packsOn,
                    mutationPermit: permit,
                    admission: admission,
                    managedSettingDecisions: managedSettingDecisions
                )
            }
            let wholeChange = packSwitch.finish(change)
            await refreshInstallState()
            offerUndo(of: wholeChange, turnedOn: true, note: summary.first)
        } catch let PackInstaller.InstallError.needsReview(preview) {
            await refreshInstallState()
            if let message = await packSwitch.ask({ installPreview = PackInstallPreviewState(pack: pack, preview: preview) }) {
                showTemporaryError(message)
            }
        } catch {
            await putBack()
            await refreshInstallState()
            if case let PackInstaller.InstallError.mutuallyExclusive(conflicts) = error {
                // Nothing is turned off yet, so a page that has closed has nothing to put back.
                _ = await packSwitch.ask { packConflict = PackConflictState(packToInstall: pack, conflictingPacks: conflicts) }
            } else {
                showRefusal(error, unlessReportedSince: reported)
            }
        }
        isWorking = false
    }

    /// The packs turned off to make room come back when this one isn't turned on after all.
    func putBack() async {
        if let message = await packSwitch.cancel() { showTemporaryError(message) }
    }

    func uninstall() async {
        isWorking = true
        undoBanner.current = nil
        errorMessage = nil
        let reported = kanataManager.ruleFailure
        do {
            let manager = kanataManager.underlyingManager.ruleCollectionsManager
            var notice: String?
            let change = try await PackInstaller.shared.recordingChange(to: pack.id, turningOff: true, manager: manager, installedPackTracker: packsOn) { [pack, packsOn] permit in
                notice = try await PackInstaller.shared.uninstall(packID: pack.id, manager: manager, installedPackTracker: packsOn, mutationPermit: permit)
            }
            await refreshInstallState()
            offerUndo(of: change, turnedOn: false)
            if let notice { showTemporaryError(notice) }
        } catch {
            await refreshInstallState()
            showRefusal(error, unlessReportedSince: reported)
        }
        isWorking = false
    }

    private func offerUndo(of change: PackChange, turnedOn: Bool, note: String? = nil) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            undoBanner.current = .init(change: change, expectsInstalled: turnedOn, note: note)
        }
    }

    func undoChange(id: UUID) async {
        guard let change = undoBanner.take(id: id, isInstalled: isInstalled), managingPackName == nil else { return }
        isWorking = true
        errorMessage = nil
        let reported = kanataManager.ruleFailure
        do {
            let manager = kanataManager.underlyingManager.ruleCollectionsManager
            let undone = try await PackInstaller.shared.undo(change, manager: manager, installedPackTracker: packsOn)
            await refreshInstallState()
            if let undone {
                offerUndo(of: undone, turnedOn: isInstalled)
            } else {
                showTemporaryError(String(localized: "Could not undo this change. Your current rules were kept."))
            }
        } catch {
            await refreshInstallState()
            showRefusal(error, unlessReportedSince: reported)
        }
        isWorking = false
    }

    func resolveConflictAndInstall(_ conflict: PackConflictState) async {
        let manager = kanataManager.underlyingManager.ruleCollectionsManager
        let reported = kanataManager.ruleFailure
        isWorking = true
        do {
            try await PackInstaller.shared.makeRoom(
                for: pack.id, turningOff: conflict.conflictingPacks.map(\.id), manager: manager,
                installedPackTracker: packsOn, madeRoom: packSwitch.madeRoom
            )
            await install()
        } catch {
            await putBack()
            await dropWaitingOptions()
            showRefusal(error, unlessReportedSince: reported)
            isWorking = false
        }
    }

    /// Every option on this page saves through here. The first one chosen turns the pack on,
    /// with its reload left to the save that follows. If that first needs an answer, the
    /// option waits for it, and is dropped if the answer is no.
    func edit(_ save: @escaping @MainActor () async -> Void) async {
        let option = PackOption(packWasOn: isInstalled, rulesWereOn: liveAssociatedCollection?.isEnabled == true)
        await packSwitch.queue.run {
            if !packSwitch.isAsking, option.turnsPackOn(isOn: isInstalled) { await install(skipFinalReload: true) }
            await finish(save, needing: option.rulesThatMustBeOn(pack.associatedCollectionID))
        }
    }

    /// Save an option once its pack is on. While a question is open it waits for the answer,
    /// and when the pack stays off the editor goes back to what is saved.
    func finish(_ save: @escaping @MainActor () async -> Void, needing rules: UUID?) async {
        switch packSwitch.settle(isOn: isInstalled, save) {
        case .waits: break
        case .save:
            await RuleCollectionsManager.$collectionThatMustBeOn.withValue(rules) { await saveEdit(save) }
            // Switched off elsewhere while this waited: nothing was saved, so show what is.
            if let rules, liveCollection(for: rules)?.isEnabled != true { editorReloads += 1 }
        case .drop: await resetEditors()
        }
    }

    /// The one way a question on this page ends with yes. The options that waited are saved once the pack
    /// is on, or wait again if it asks something else.
    func accept(_ turnOn: @escaping @MainActor () async -> Void) {
        closeQuestion()
        inTurn {
            await turnOn()
            guard let options = packSwitch.takeWaitingOptions() else { return }
            await finish(options, needing: pack.associatedCollectionID)
        }
    }

    /// The one way it ends with no: everything goes back to how it was.
    func refuse() {
        closeQuestion()
        inTurn {
            isWorking = true
            await putBack()
            await refreshInstallState()
            await dropWaitingOptions()
            isWorking = false
        }
    }

    private func closeQuestion() {
        packSwitch.answered()
        installPreview = nil
        packConflict = nil
    }

    private func dropWaitingOptions() async {
        if packSwitch.takeWaitingOptions() != nil { await resetEditors() }
    }

    /// Back to what the page opened with, including the hold time that turning the pack on would use.
    private func resetEditors() async {
        if let timing = holdTimingQuickSetting { quickSettingValues[timing.id] = nil }
        await refreshInstallState()
        loadDefaultQuickSettings()
        editorReloads += 1
    }

    /// An option saved while Undo is showing can turn other rules off, so Undo learns of it.
    func saveEdit(_ save: @escaping @MainActor () async -> Void) async {
        guard let entry = undoBanner.current, entry.expectsInstalled else { return await save() }
        let manager = kanataManager.underlyingManager.ruleCollectionsManager
        let before = try? await PackInstaller.shared.currentState(manager: manager, installedPackTracker: packsOn)
        await save()
        guard let before, let after = try? await PackInstaller.shared.currentState(manager: manager, installedPackTracker: packsOn) else { return }
        undoBanner.extend(id: entry.id, with: PackChange(packID: pack.id, before: before, after: after))
    }

    /// Apply a picker-driven edit to the installed rule / collection. If
    /// the pack isn't installed yet, install it first (which for
    /// collection-backed packs toggles the collection, for rule-based
    /// packs creates tagged CustomRules). Install's reload is suppressed
    /// so the follow-up tap/hold update fires exactly one reload.
    /// Caps Word settings live on the associated tap-hold collection.
    func applyPickerEdit(tap: String?, hold: String?) async {
        AppLogger.shared
            .log("📦 [PackDetail] applyPickerEdit called: tap=\(tap ?? "nil"), hold=\(hold ?? "nil"), isInstalled=\(isInstalled), collectionID=\(pack.associatedCollectionID?.uuidString ?? "nil")")
        await edit { await savePickerEdit(tap: tap, hold: hold) }
    }

    private func savePickerEdit(tap: String?, hold: String?) async {
        if let collectionID = pack.associatedCollectionID {
            // Collection-backed: edits go through the same API Rules uses,
            // modifying the collection's TapHoldPickerConfig selections.
            if let tap {
                AppLogger.shared.log("📦 [PackDetail] Calling updateCollectionTapOutput(\(collectionID), tapOutput: \(tap))")
                await kanataManager.updateCollectionTapOutput(collectionID, tapOutput: tap)
            }
            if let hold {
                await kanataManager.updateCollectionHoldOutput(collectionID, holdOutput: hold)
            }
        } else {
            // Rule-based: the pack owns its own CustomRule tagged with
            // packSource; rewrite that rule's dual-role behavior.
            guard let input = pack.bindings.first?.input else { return }
            let manager = kanataManager.underlyingManager.ruleCollectionsManager
            let ok = await PackInstaller.shared.updateTapHold(
                packID: pack.id,
                input: input,
                tap: tap,
                hold: hold,
                manager: manager
            )
            if !ok {
                await MainActor.run {
                    withAnimation {
                        errorMessage = String(localized: "Couldn't save the change. Another rule may be conflicting on \(input.uppercased()).")
                    }
                }
                Task {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    await MainActor.run {
                        withAnimation(.easeOut(duration: 0.3)) { errorMessage = nil }
                    }
                }
            }
        }
    }

    /// Apply a single-key-picker edit. Collection-backed only — the
    /// collection's `selectedOutput` is persisted via the same VM API the
    /// Rules tab uses.
    func applySingleKeyEdit(output: String) async {
        guard let collectionID = pack.associatedCollectionID else { return }
        let editID = UUID()
        singleKeyEditID = editID
        singleKeySelection = output
        await edit { await kanataManager.updateCollectionOutput(collectionID, output: output) }
        let persistedSelection = await liveSingleKeySelection()
        guard singleKeyEditID == editID else { return }
        singleKeyEditID = nil
        singleKeySelection = persistedSelection
    }

    /// Apply a Home Row Mods edit — analogous to the tap-hold `updateTapHold`
    /// path: if the pack isn't installed yet, install it first (which
    /// toggles the collection on), then persist the new config. Install's
    /// reload is suppressed so the config save is the only reload.
    func applyHomeRowEdit(_ newConfig: HomeRowModsConfig, collectionID: UUID) async {
        homeRowModsConfig = newConfig
        if holdTimingQuickSetting != nil {
            quickSettingValues["holdTimeout"] = newConfig.timing.holdDelay
        }
        await edit {
            homeRowModsConfig = await kanataManager.updateHomeRowModsConfig(collectionId: collectionID, config: newConfig)
        }
    }

    /// Mirror of `applyHomeRowEdit` for Auto Shift Symbols.
    func applyAutoShiftEdit(_ newConfig: AutoShiftSymbolsConfig, collectionID: UUID) async {
        autoShiftConfig = newConfig
        await edit {
            await kanataManager.updateAutoShiftSymbolsConfig(
                collectionId: collectionID,
                config: newConfig
            )
        }
    }

    /// Mirror of `applyHomeRowEdit` for Window Snapping's convention picker
    /// (Standard L/R/U/I/J/K vs Vim H/L/Y/U/B/N).
    func applyWindowConventionEdit(_ convention: WindowKeyConvention, collectionID: UUID) async {
        await packSwitch.queue.run {
            await saveEdit { await kanataManager.updateWindowKeyConvention(collectionID, convention: convention) }
        }
    }

    /// Mirror of `applyHomeRowEdit` for layer-preset packs (Symbol, Fun).
    /// Installs the pack on first touch, then switches the collection's
    /// selected preset so the generated kanata config rebinds the layer.
    func applyLayerPresetEdit(presetId: String, collectionID: UUID) async {
        selectedLayerPresetId = presetId
        await edit {
            await kanataManager.updateCollectionLayerPreset(collectionID, presetId: presetId)
        }
    }

    /// Mirror of `applyHomeRowEdit` for the Key Repeat Control pack.
    func applyKeyRepeatEdit(_ newConfig: KeyRepeatControlConfig, collectionID: UUID) async {
        keyRepeatConfig = newConfig
        await edit {
            await kanataManager.updateKeyRepeatControlConfig(
                collectionId: collectionID,
                config: newConfig
            )
        }
    }

    /// Mirror of `applyHomeRowEdit` for the Quick Launcher pack. Persists
    /// activation-mode + key mappings via the same VM hook Rules uses.
    func applyLauncherEdit(_ newConfig: LauncherGridConfig, collectionID: UUID) async {
        launcherConfig = newConfig
        await edit {
            await kanataManager.updateLauncherConfig(collectionID, config: newConfig)
        }
    }

    /// Mirror of `applyHomeRowEdit` for Chord Groups. Persists
    /// chord definitions and group settings.
    func applyChordGroupsEdit(_ newConfig: ChordGroupsConfig, collectionID: UUID) async {
        chordGroupsConfig = newConfig
        await edit {
            await kanataManager.updateChordGroupsConfig(collectionId: collectionID, config: newConfig)
        }
    }
}
