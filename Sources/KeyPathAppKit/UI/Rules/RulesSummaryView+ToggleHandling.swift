import KeyPathCore
import KeyPathRulesCore
import SwiftUI

// MARK: - Dependency-Aware Toggle Handling

extension RulesTabView {
    /// An edit has finished saving. Keeps a switch turned off while it was saving.
    func settlePendingEdit(_ id: UUID) {
        if pendingToggles[id] == true { pendingToggles.removeValue(forKey: id) }
    }

    func handleCollectionToggle(collection: RuleCollection, isOn: Bool) {
        // The engine's answer for turning this on: a backend limit or a foreign
        // Caps owner refuses here; a reserved Caps key is moved and mentioned.
        let review = isOn ? kanataManager.underlyingManager.reviewAdmission(forEnabling: collection) : .clear
        if let refusal = review.refusal {
            settingsToastManager.showError(refusal)
            kanataManager.resetRefusedControls()
            return
        }

        AppLogger.shared.log("🎚️ [Rules] handleCollectionToggle: '\(collection.name)' isOn=\(isOn) pack=\(packForCollection(collection)?.name ?? "nil") collectionID=\(collection.id)")
        if let owner = collectionOwnershipMap[collection.id] {
            settingsToastManager.showError(
                String(localized: "Part of \(owner.packName) — turn off the pack to change this")
            )
            pendingToggles.removeValue(forKey: collection.id)
            kanataManager.resetRefusedControls()
            return
        }

        let pack = packForCollection(collection)

        if isOn, let pack {
            let unmet = PackDependencyChecker.unmetRequirements(
                for: pack.id,
                enabledCollections: kanataManager.ruleCollections,
                installedPackIDs: []
            )

            if !unmet.isEmpty {
                let allAutoResolvable = unmet.allSatisfy { $0.reason == .notEnabled }

                if allAutoResolvable {
                    pendingToggles[collection.id] = true
                    Task {
                        for dep in unmet {
                            if let depPack = PackRegistry.pack(id: dep.dependency.packID) {
                                guard await toggleViaPack(depPack, isOn: true) else {
                                    pendingToggles.removeValue(forKey: collection.id)
                                    refreshUnmetDependencies()
                                    return
                                }
                            }
                        }
                        await toggleViaPack(pack, isOn: true)
                        pendingToggles.removeValue(forKey: collection.id)
                        refreshUnmetDependencies()
                        guard kanataManager.ruleCollections.first(where: { $0.id == collection.id })?.isEnabled == true else { return }
                        let depNames = unmet.map { PackRegistry.pack(id: $0.dependency.packID)?.name ?? $0.dependency.packID }
                        settingsToastManager.showSuccess(String(localized: "Also enabled \(depNames.joined(separator: ", "))"))
                    }
                    return
                } else {
                    pendingEnablePack = pack
                    pendingEnableUnmetDeps = unmet
                    return
                }
            }
        }

        if !isOn, let pack {
            let dependents = PackDependencyChecker.dependents(
                of: pack.id,
                enabledCollections: kanataManager.ruleCollections,
                installedPackIDs: []
            )

            if !dependents.isEmpty {
                pendingDisablePack = pack
                pendingDisableDependents = dependents
                return
            }
        }

        pendingToggles[collection.id] = isOn
        if !isOn {
            pendingSelections.removeValue(forKey: collection.id)
        }
        Task {
            if let pack {
                AppLogger.shared.log("🎚️ [Rules] toggleViaPack path for '\(pack.name)' (collectionID=\(collection.id), packAssoc=\(pack.associatedCollectionID?.uuidString ?? "nil"))")
                await toggleViaPack(pack, isOn: isOn)
            } else {
                AppLogger.shared.log("🎚️ [Rules] direct toggleRuleCollection for '\(collection.name)' (id=\(collection.id))")
                await kanataManager.toggleRuleCollection(collection.id, enabled: isOn)
            }
            pendingToggles.removeValue(forKey: collection.id)
            refreshUnmetDependencies()
            if let note = review.notes.first, kanataManager.ruleCollections.first(where: { $0.id == collection.id })?.isEnabled == true {
                settingsToastManager.showSuccess(note)
            }
        }
    }

    /// False when the pack's page has taken over, or the pack could not be turned on.
    @discardableResult
    func toggleViaPack(_ pack: Pack, isOn: Bool) async -> Bool {
        let manager = kanataManager.underlyingManager.ruleCollectionsManager
        do {
            if isOn {
                if case let .needsPage(reason) = try await PackInstaller.shared.turnOnFromSwitch(pack, manager: manager) {
                    if pack.associatedCollectionID == RuleCollectionIdentifier.sequences {
                        // Sequences has no page of its own: this row is where it is edited.
                        settingsToastManager.showError(reason)
                    } else {
                        PackDetailWindowController.shared.showWindow(pack: pack, kanataManager: kanataManager, turningOn: true)
                    }
                    return false
                }
            } else {
                try await PackInstaller.shared.uninstall(packID: pack.id, manager: manager)
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            AppLogger.shared.log("⚠️ [Rules] Pack toggle failed for '\(pack.name)': \(error.localizedDescription)")
            if let collectionID = pack.associatedCollectionID {
                await kanataManager.toggleRuleCollection(collectionID, enabled: isOn)
                return kanataManager.ruleCollections.first { $0.id == collectionID }?.isEnabled == isOn
            } else {
                settingsToastManager.showError(error.localizedDescription)
                return false
            }
        }
    }

    /// These packs have no rules of their own, and their page can change them too.
    func refreshVisualPacks() async {
        isKindaVimInstalled = await InstalledPackTracker.shared.isInstalled(packID: PackRegistry.kindaVim.id)
        isKeystrokeHistoryInstalled = await InstalledPackTracker.shared.isInstalled(packID: PackRegistry.keystrokeHistory.id)
    }

    func refreshCollectionOwnership() async {
        var map: [UUID: (packID: String, packName: String)] = [:]
        for collection in allCollections {
            if let owner = await InstalledPackTracker.shared.packManagingCollection(collection.id) {
                let pack = PackRegistry.pack(id: owner.packID)
                let isSelfManaged = pack?.associatedCollectionID == collection.id
                if !isSelfManaged {
                    map[collection.id] = (packID: owner.packID, packName: owner.packName)
                }
            }
        }
        collectionOwnershipMap = map
    }

    func refreshUnmetDependencies() {
        unmetDependencyMap = PackDependencyChecker.allUnmetRequirements(
            enabledCollections: kanataManager.ruleCollections,
            installedPackIDs: []
        )
    }

    func availableHomeRowLayers(for _: RuleCollection) -> [String] {
        SavedRules(collections: kanataManager.ruleCollections, customRules: kanataManager.customRules).allLayers
            .subtracting([RuleCollectionLayer.base.kanataName]).sorted()
    }
}
