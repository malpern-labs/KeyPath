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
                        await turnOn(pack, turningOnFirst: unmet.compactMap { PackRegistry.pack(id: $0.dependency.packID) })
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

        pendingToggles[collection.id] = isOn
        if !isOn {
            pendingSelections.removeValue(forKey: collection.id)
        }
        Task {
            if let pack {
                if isOn { await turnOn(pack) } else { await kanataManager.turnOffPack(pack.id) }
            } else {
                await kanataManager.toggleRuleCollection(collection.id, enabled: isOn)
            }
            pendingToggles.removeValue(forKey: collection.id)
            refreshUnmetDependencies()
            if let note = review.notes.first, kanataManager.ruleCollections.first(where: { $0.id == collection.id })?.isEnabled == true {
                settingsToastManager.showSuccess(note)
            }
        }
    }

    private func turnOn(_ pack: Pack, turningOnFirst needed: [Pack] = []) async {
        guard case let .needsPage(packID, reason) = await kanataManager.turnOnPack(pack, turningOnFirst: needed) else { return }
        let pack = PackRegistry.pack(id: packID) ?? pack
        if pack.associatedCollectionID == RuleCollectionIdentifier.sequences {
            // Sequences has no page of its own: this row is where it is edited.
            settingsToastManager.showError(reason)
        } else {
            PackDetailWindowController.shared.showWindow(pack: pack, kanataManager: kanataManager, turningOn: true)
        }
    }

    /// A pack without rules of its own turns on and off as the others do. Its switch then shows what was saved.
    func switchVisualPack(_ pack: Pack, on: Bool) {
        let request = UUID()
        visualPackSwitch = request
        Task {
            if on { await turnOn(pack) } else { await kanataManager.turnOffPack(pack.id) }
            guard visualPackSwitch == request else { return }
            await refreshVisualPacks()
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
