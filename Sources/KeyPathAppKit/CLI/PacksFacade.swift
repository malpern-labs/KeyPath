import Foundation
import KeyPathCLISupport
import KeyPathCore
import KeyPathRulesCore

public struct PacksFacade: Sendable {
    /// Test seam: overrides the manager used by install/uninstall/configure so tests
    /// can inject temp-backed stores instead of the shared persistent ones (#953).
    /// Construct only; source hydration happens after admission.
    private let managerFactory: (@Sendable @MainActor () async -> RuleCollectionsManager)?

    private let installedPackTracker: InstalledPackTracker

    private let operation: CLIConfigurationOperation?

    init(operation: CLIConfigurationOperation) {
        managerFactory = nil
        installedPackTracker = operation.installedPackTracker
        self.operation = operation
    }

    public init() {
        managerFactory = nil
        installedPackTracker = .shared
        operation = nil
    }

    init(
        installedPackTracker: InstalledPackTracker,
        managerFactory: @escaping @Sendable @MainActor () async -> RuleCollectionsManager
    ) {
        self.installedPackTracker = installedPackTracker
        self.managerFactory = managerFactory
        operation = nil
    }

    // MARK: - Pack Management

    public func listPacks() async -> [CLIPack] {
        await CLIPackCatalog(installedPackTracker: installedPackTracker).listPacks()
    }

    public func showPack(nameOrId: String) async throws -> CLIPackDetail? {
        try await CLIPackCatalog(installedPackTracker: installedPackTracker).showPack(nameOrId: nameOrId)
    }

    @MainActor
    public func installPack(
        nameOrId: String,
        settingValues: [String: Int] = [:],
        options: [(name: String, value: String)] = [],
        resolving: CLIPackResolution = [],
        dryRun: Bool = false
    ) async throws -> CLIPackInstallResult {
        try await withPackOperation { manager, permit in
            guard let pack = try resolvePack(nameOrId: nameOrId) else {
                throw CLIPackNotFound(query: nameOrId)
            }

            let isAlready = await installedPackTracker.isInstalled(packID: pack.id)
            if isAlready {
                return await CLIPackInstallResult(
                    packID: pack.id,
                    packName: pack.name,
                    action: "already-installed",
                    warnings: installedPackTracker.packsOn().contains(pack.id) ? []
                        : ["Its rules are off. Uninstall it, then install it again to turn them on."],
                    quickSettingValues: [:]
                )
            }

            try validateQuickSettings(settingValues, for: pack)
            try await loadPackSources(into: manager, permit: permit)
            if !pack.managedDefaults.isEmpty, !resolving.contains(.keepSettings) {
                let catalog = RuleCollectionCatalog().defaultCollections()
                for managed in pack.managedDefaults {
                    guard let current = manager.ruleCollections.first(where: { $0.id == managed.collectionID }) else { continue }
                    let original = catalog.first { $0.id == managed.collectionID }?.configuration
                    if PackPlan.needsSettingsChoice(managed, current: current, catalogConfiguration: original) {
                        throw Self.settingsChoice(pack.name, details: [managed.displayName])
                    }
                }
            }
            let configured = try options.isEmpty ? nil : PackOptions.applying(options, to: collection(for: pack, in: manager))

            if dryRun {
                var warnings: [String] = []
                let installedIDs = await installedPackTracker.packsOn()
                let suggestions = PackDependencyChecker.suggestions(for: pack.id, installedPackIDs: installedIDs)
                for dep in suggestions {
                    let depName = PackRegistry.pack(id: dep.packID)?.name ?? dep.packID
                    warnings.append("Enhanced by '\(depName)' — install it for best results")
                }
                return CLIPackInstallResult(
                    packID: pack.id,
                    packName: pack.name,
                    action: "would-install",
                    warnings: warnings,
                    quickSettingValues: settingValues
                )
            }

            let original = configured.flatMap { proposed in manager.ruleCollections.first { $0.id == proposed.id } }
            if let configured {
                // An off pack keeps its options, so they are in place when it turns on.
                try await saveOptions(configured, manager: manager, permit: permit)
            }
            var configuration: RuleCollectionConfiguration?
            if pack.id == PackRegistry.homeRowMods.id, let timeout = settingValues["holdTimeout"] {
                guard let collection = manager.ruleCollections.first(where: { $0.id == pack.associatedCollectionID }),
                      case var .homeRowMods(config) = collection.configuration
                else {
                    throw PackInstaller.InstallError.saveFailed(String(localized: "The pack's timing collection is missing or cannot be edited. Your settings were not changed."))
                }
                config.timing.holdDelay = timeout
                configuration = .homeRowMods(config)
            }
            let record: InstalledPackRecord
            do {
                record = try await install(pack, settingValues: settingValues, configuration: configuration,
                                           resolving: resolving, manager: manager, permit: permit)
            } catch {
                if let original {
                    do {
                        try await saveOptions(original, manager: manager, permit: permit)
                    } catch let undo {
                        throw CLIPackOptionsLeft(packName: pack.name, reason: error.localizedDescription, undoReason: undo.localizedDescription)
                    }
                }
                throw error
            }

            var warnings: [String] = []
            let installedIDs = await installedPackTracker.packsOn()
            let suggestions = PackDependencyChecker.suggestions(for: pack.id, installedPackIDs: installedIDs)
            for dep in suggestions {
                let depName = PackRegistry.pack(id: dep.packID)?.name ?? dep.packID
                warnings.append("Enhanced by '\(depName)' — install it for best results")
            }

            return CLIPackInstallResult(
                packID: pack.id,
                packName: pack.name,
                action: "installed",
                warnings: warnings,
                quickSettingValues: record.quickSettingValues
            )
        }
    }

    private static func settingsChoice(_ name: String, details: [String] = []) -> CLIPackNeedsChoice {
        CLIPackNeedsChoice(message: "“\(name)” needs a decision about customized settings.", details: details, fix: .keepSettings)
    }

    /// Commands have no window. Always keep the current settings once the
    /// caller has made that choice, including during a pack replacement.
    @MainActor
    private static func commandInstaller(keepSettings: Bool) -> PackInstaller {
        PackInstaller(applyManagedDefault: { false }, restoreManagedDefaults: { name in
            guard keepSettings else { throw settingsChoice(name) }
            return false
        })
    }

    @MainActor
    public func uninstallPack(
        nameOrId: String,
        keepSettings: Bool = false,
        dryRun: Bool = false
    ) async throws -> CLIPackInstallResult {
        try await withPackOperation(turningOff: true) { manager, permit in
            guard let pack = try resolvePack(nameOrId: nameOrId) else {
                throw CLIPackNotFound(query: nameOrId)
            }

            try await refuseIfManagedByAnother(pack)
            // A pack whose rules are off can still hold the settings it replaced.
            let isRecorded = await installedPackTracker.isInstalled(packID: pack.id)
            let isOn = await installedPackTracker.packsOn().contains(pack.id)
            let listIsReadable = await (try? installedPackTracker.validateForMutation()) != nil
            guard isRecorded || isOn else {
                // Without the list, a pack that has no rules on may still be installed.
                guard listIsReadable else {
                    try await loadPackSources(into: manager, permit: permit)
                    throw PackInstaller.InstallError.saveFailed(
                        String(localized: "The list of installed packs is damaged, so KeyPath can't tell whether \(pack.name) is on.")
                    )
                }
                return CLIPackInstallResult(
                    packID: pack.id,
                    packName: pack.name,
                    action: "not-installed",
                    warnings: [],
                    quickSettingValues: [:]
                )
            }

            let installer = Self.commandInstaller(keepSettings: keepSettings)
            if dryRun {
                var notice: String?
                if pack.isSystemPack {
                    try await loadPackSources(into: manager, permit: permit)
                    let record = await installedPackTracker.record(for: pack.id)
                    notice = try await installer.previewManagedRemoval(
                        pack: pack, manager: manager, installed: record, listIsReadable: listIsReadable
                    )
                }
                return CLIPackInstallResult(
                    packID: pack.id,
                    packName: pack.name,
                    action: "would-uninstall",
                    warnings: notice.map { [$0] } ?? [],
                    quickSettingValues: [:]
                )
            }

            try await loadPackSources(into: manager, permit: permit)
            _ = try await installer.reconcileInstallRecord(
                for: pack, manager: manager, installedPackTracker: installedPackTracker, mutationPermit: permit
            )
            let notice = try await installer.uninstall(packID: pack.id, manager: manager, installedPackTracker: installedPackTracker, mutationPermit: permit)

            return CLIPackInstallResult(
                packID: pack.id,
                packName: pack.name,
                action: "uninstalled",
                warnings: notice.map { [$0] } ?? [],
                quickSettingValues: [:]
            )
        }
    }

    @MainActor
    public func configurePack(
        nameOrId: String,
        settingValues: [String: Int],
        dryRun: Bool = false
    ) async throws -> CLIPackInstallResult {
        try await withPackOperation { manager, permit in
            guard let pack = try resolvePack(nameOrId: nameOrId) else {
                throw CLIPackNotFound(query: nameOrId)
            }

            try await refuseIfManagedByAnother(pack)
            let isInstalled = await installedPackTracker.packsOn().contains(pack.id)
            guard isInstalled else {
                return CLIPackInstallResult(
                    packID: pack.id,
                    packName: pack.name,
                    action: "not-installed",
                    warnings: ["Pack must be installed before configuring settings."],
                    quickSettingValues: [:]
                )
            }

            guard !pack.quickSettings.isEmpty else {
                throw CLIPackSettingError(
                    packName: pack.name,
                    settingKey: settingValues.keys.first ?? "",
                    validKeys: []
                )
            }

            try validateQuickSettings(settingValues, for: pack)

            if dryRun {
                let current = await installedPackTracker.record(for: pack.id)?.quickSettingValues ?? [:]
                var merged = current
                for (k, v) in settingValues {
                    merged[k] = v
                }
                return CLIPackInstallResult(
                    packID: pack.id,
                    packName: pack.name,
                    action: "would-configure",
                    warnings: [],
                    quickSettingValues: merged
                )
            }

            try await loadPackSources(into: manager, permit: permit)
            _ = try await PackInstaller.shared.reconcileInstallRecord(
                for: pack, manager: manager, installedPackTracker: installedPackTracker, mutationPermit: permit
            )
            try await PackInstaller.shared.updateQuickSettings(
                packID: pack.id,
                newValues: settingValues,
                manager: manager,
                installedPackTracker: installedPackTracker,
                mutationPermit: permit
            )

            let updatedSettings = await installedPackTracker.record(for: pack.id)?.quickSettingValues ?? [:]

            return CLIPackInstallResult(
                packID: pack.id,
                packName: pack.name,
                action: "configured",
                warnings: [],
                quickSettingValues: updatedSettings
            )
        }
    }

    /// Another installed pack set these rules up and will put them back, so the change belongs there.
    private func refuseIfManagedByAnother(_ pack: Pack) async throws {
        guard let own = pack.associatedCollectionID, let owner = await installedPackTracker.packManagingCollection(own),
              owner.packID != pack.id else { return }
        throw PackManagedCollectionError(collectionName: pack.name, packName: owner.packName, packID: owner.packID)
    }

    @MainActor
    private func install(
        _ pack: Pack, settingValues: [String: Int], configuration: RuleCollectionConfiguration?,
        resolving: CLIPackResolution, manager: RuleCollectionsManager, permit: ConfigurationOperationGate.Permit
    ) async throws -> InstalledPackRecord {
        let questions = Questions(resolving: resolving)
        questions.answer(for: manager)
        func attempt(_ admission: PackInstallAdmission) async throws -> InstalledPackRecord {
            do {
                return try await Self.commandInstaller(keepSettings: resolving.contains(.keepSettings)).install(
                    pack, quickSettingValues: settingValues, collectionConfiguration: configuration, manager: manager,
                    installedPackTracker: installedPackTracker, mutationPermit: permit, admission: admission
                )
            } catch PackInstaller.InstallError.saveFailed(_) where questions.problem != nil {
                throw questions.problem!
            } catch is CancellationError where questions.problem != nil {
                throw questions.problem!
            }
        }
        do {
            return try await attempt(.checked)
        } catch let PackInstaller.InstallError.needsReview(preview) where resolving.contains(.replaceClashes) {
            func ids(_ matches: (AdmissionSubject) -> Bool) -> Set<UUID> {
                Set(preview.disableOptions.filter { matches($0.subject) }.map(\.id))
            }
            return try await attempt(.confirmed(
                disablingCollections: ids { if case .collection = $0 { true } else { false } },
                disablingRules: ids { if case .customRule = $0 { true } else { false } },
                removingPacks: Set(preview.removeOptions.map(\.packID) + (preview.replacement.map { [$0.packID] } ?? []))
            ))
        } catch let PackInstaller.InstallError.needsReview(preview) {
            throw CLIPackNeedsChoice(message: PackInstaller.InstallError.needsReview(preview).localizedDescription,
                                     details: preview.items.map(\.presentation.explanation), fix: .replaceClashes)
        }
    }

    // MARK: - Options

    /// A pack's options, or those of a rule collection that isn't a pack.
    @MainActor
    public func options(nameOrId: String) async throws -> CLIPackOptions {
        try await withPackOperation { manager, permit in
            try await loadPackSources(into: manager, permit: permit)
            return try await target(nameOrId, in: manager).result()
        }
    }

    /// Change any of a pack's options, exactly as its page in the app does.
    @MainActor
    public func configurePack(
        nameOrId: String, options: [(name: String, value: String)],
        resolving: CLIPackResolution = [], dryRun: Bool = false
    ) async throws -> CLIPackOptions {
        try await withPackOperation { manager, permit in
            try await loadPackSources(into: manager, permit: permit)
            var target = try await target(nameOrId, in: manager)
            guard target.isOn else { throw CLIPackNotInstalled(packName: target.name) }
            guard let current = target.collection else { throw PackOptions.Problem(message: "\(target.name) has no options.") }
            if let owner = await installedPackTracker.packManagingCollection(current.id), owner.packID != target.id {
                throw PackManagedCollectionError(collectionName: current.name, packName: owner.packName, packID: owner.packID)
            }
            let proposed = try PackOptions.applying(options, to: current)
            if !dryRun {
                try await apply(proposed, enabled: true, resolving: resolving, manager: manager, permit: permit)
            }
            target.collection = proposed
            return try target.result()
        }
    }

    private struct Target {
        let id: String
        let name: String
        let isOn: Bool
        var collection: RuleCollection?

        func result() throws -> CLIPackOptions {
            try CLIPackOptions(packID: id, packName: name, isInstalled: isOn, options: collection.map(PackOptions.list) ?? [])
        }
    }

    @MainActor
    private func target(_ nameOrId: String, in manager: RuleCollectionsManager) async throws -> Target {
        if let pack = try resolvePack(nameOrId: nameOrId) {
            return try await Target(id: pack.id, name: pack.name, isOn: installedPackTracker.packsOn().contains(pack.id),
                                    collection: pack.associatedCollectionID == nil ? nil : collection(for: pack, in: manager))
        }
        guard let index = try RuleCollectionLookup.index(nameOrId: nameOrId, in: manager.ruleCollections) else {
            throw CLIPackNotFound(query: nameOrId)
        }
        let collection = manager.ruleCollections[index]
        // The rule a pack turned on goes by its pack, whichever name was given.
        if let owner = await installedPackTracker.packManagingCollection(collection.id),
           PackRegistry.pack(id: owner.packID)?.associatedCollectionID == collection.id
        {
            return Target(id: owner.packID, name: owner.packName, isOn: true, collection: collection)
        }
        return Target(id: collection.id.uuidString, name: collection.name, isOn: collection.isEnabled, collection: collection)
    }

    /// Turn a collection on or off with the same checks as its switch in the app.
    @MainActor
    public func setCollection(nameOrId: String, enabled: Bool, resolving: CLIPackResolution = []) async throws -> CLICollectionSwitch? {
        try await withPackOperation { manager, permit in
            try await loadPackSources(into: manager, permit: permit)
            guard let index = try RuleCollectionLookup.index(nameOrId: nameOrId, in: manager.ruleCollections) else { return nil }
            let collection = manager.ruleCollections[index]
            if let owner = await installedPackTracker.packManagingCollection(collection.id) {
                throw PackManagedCollectionError(collectionName: collection.name, packName: owner.packName, packID: owner.packID)
            }
            var turnedOff: [String] = []
            if collection.isEnabled != enabled {
                turnedOff = try await apply(collection, enabled: enabled, resolving: resolving, manager: manager, permit: permit)
            }
            return CLICollectionSwitch(name: collection.name, turnedOff: turnedOff)
        }
    }

    /// - Returns: The name of the deleted collection, or nil when there is none.
    @MainActor
    public func deleteCollection(nameOrId: String) async throws -> String? {
        try await withPackOperation { manager, permit in
            let files = await ruleFiles(manager)
            try await loadPackSources(into: manager, permit: permit)
            let before = manager.snapshotRuleState()
            guard let index = try RuleCollectionLookup.index(nameOrId: nameOrId, in: manager.ruleCollections) else { return nil }
            let removed = manager.ruleCollections.remove(at: index)
            do {
                try await manager.checkCollectionCanBeDeleted(removed, after: manager.ruleCollections)
            } catch let problem as LayerEdit.Problem {
                throw Self.refusal(problem, layer: removed.targetLayer.kanataName)
            }
            try await save(manager, before: before, files: files, context: removed.name, permit: permit)
            return removed.name
        }
    }

    /// Delete a layer with its collections and custom rules, as the app does.
    @MainActor
    public func deleteLayer(_ name: String) async throws -> CLILayerChange {
        try await changeLayer(name) { manager in
            try LayerEdit.remove(name, collections: &manager.ruleCollections, rules: &manager.customRules)
        }
    }

    @MainActor
    public func renameLayer(_ name: String, to newName: String) async throws -> CLILayerChange {
        try await changeLayer(name) { manager in
            try LayerEdit.rename(name, to: newName, collections: &manager.ruleCollections, rules: &manager.customRules)
        }
    }

    @MainActor
    private func changeLayer(
        _ name: String, _ change: @escaping @MainActor @Sendable (RuleCollectionsManager) throws -> LayerEdit.Counts
    ) async throws -> CLILayerChange {
        try await withPackOperation { manager, permit in
            let files = await ruleFiles(manager)
            try await loadPackSources(into: manager, permit: permit)
            let before = manager.snapshotRuleState()
            let counts = try change(manager)
            let result = CLILayerChange(collections: counts.collections, rules: counts.rules)
            guard !counts.isEmpty, manager.ruleCollections != before.collections || manager.customRules != before.customRules
            else { return result }
            do {
                try await manager.checkLayerCanChange(name, before: (before.collections, before.customRules),
                                                      after: (manager.ruleCollections, manager.customRules))
            } catch let problem as LayerEdit.Problem {
                throw Self.refusal(problem, layer: name)
            }
            try await save(manager, before: before, files: files, context: name, permit: permit)
            return result
        }
    }

    private func ruleFiles(_ manager: RuleCollectionsManager) async -> [Data?] {
        let urls = await [manager.ruleCollectionStore.persistenceURL, manager.customRulesStore.persistenceURL]
        return urls.map { try? Data(contentsOf: $0) }
    }

    /// Saves, unless the files are no longer those the change was made from.
    @MainActor
    private func save(
        _ manager: RuleCollectionsManager, before: RuleCollectionsManager.RuleStateSnapshot, files: [Data?],
        context: String, permit: ConfigurationOperationGate.Permit
    ) async throws {
        guard await ruleFiles(manager) == files else { throw RulesChangedDuringEditError() }
        // Renaming or deleting leaves any other clash, and only the app can ask about those.
        let questions = Questions(resolving: [], turningOff: true)
        questions.answer(for: manager)
        let saved = await manager.commitRuleMutationResult(
            snapshot: before, skipReload: true, failureContext: context, mutationPermit: permit
        )
        if saved.success { return }
        if case .changedFile? = saved.error as? RecoverableRuleWrite.Failure { throw RulesChangedDuringEditError() }
        throw questions.problem ?? CLIPackSaveFailed(message: saved.error?.localizedDescription)
    }

    private static func refusal(_ problem: LayerEdit.Problem, layer: String) -> Error {
        func off(_ isOn: Bool) -> String {
            isOn ? "" : " (off)"
        }
        switch problem {
        case let .partOfKeyPath(collection):
            return LayerEdit.Refusal(message: "The layer '\(layer)' belongs to KeyPath's '\(collection)' collection. Use 'keypath-cli collection disable' to turn that off.")
        case let .collectionInPack(collection, pack, packID):
            return PackManagedCollectionError(collectionName: collection, packName: pack, packID: packID)
        case let .ruleInPack(input, pack):
            return LayerEdit.Refusal(message: "The rule for '\(input)' on '\(layer)' belongs to the pack '\(pack)'. Turn that pack off first.")
        case let .stillUsed(users):
            let names = users.map { user in
                switch user {
                case let .collection(name, isOn): "the collection '\(name)'\(off(isOn))"
                case let .rule(input, isOn): "the custom rule for '\(input)'\(off(isOn))"
                case let .appRules(app): "the app rules for '\(app)'"
                case .leaderKey: "the Leader key"
                case let .pack(pack): "settings that the pack '\(pack)' will put back"
                }
            }
            let name = RuleCollectionLayer(kanataName: layer).kanataName
            return LayerEdit.Refusal(message: "The layer '\(name)' is still used by \(names.joined(separator: ", ")). Change that first.")
        }
    }

    @MainActor
    private func collection(for pack: Pack, in manager: RuleCollectionsManager) throws -> RuleCollection {
        guard let id = pack.associatedCollectionID,
              let collection = manager.ruleCollections.first(where: { $0.id == id })
              ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id })
        else { throw PackOptions.Problem(message: "\(pack.name) has no options.") }
        return collection
    }

    @MainActor
    private func saveOptions(_ collection: RuleCollection, manager: RuleCollectionsManager,
                             permit: ConfigurationOperationGate.Permit) async throws
    {
        let snapshot = manager.snapshotRuleState()
        if let index = manager.ruleCollections.firstIndex(where: { $0.id == collection.id }) {
            manager.ruleCollections[index] = collection
        } else {
            manager.ruleCollections.append(collection)
        }
        let result = await manager.commitRuleMutationResult(snapshot: snapshot, skipReload: true, failureContext: collection.name, mutationPermit: permit)
        guard result.success else { throw CLIPackSaveFailed(message: result.error?.localizedDescription) }
    }

    /// - Returns: The names of the other collections and rules this turned off.
    @MainActor @discardableResult
    private func apply(_ proposed: RuleCollection, enabled: Bool, resolving: CLIPackResolution,
                       manager: RuleCollectionsManager, permit: ConfigurationOperationGate.Permit) async throws -> [String]
    {
        let before = manager.snapshotRuleState()
        let questions = Questions(resolving: resolving, turningOff: !enabled)
        questions.answer(for: manager)
        var replaced: Set<UUID> = []
        var record: InstalledPackTracker.RecordChange?
        // Both Shifts can start Caps Word or press Caps Lock, not both.
        if enabled, proposed.configuration.tapHoldPickerConfig?.capsWord?.bothShiftTrigger == true,
           let backup = manager.ruleCollections.first(where: \.turnsOnCapsLockWithBothShifts)
        {
            guard resolving.contains(.replaceClashes) else {
                throw CLIPackNeedsChoice(message: "\(backup.name) already uses both Shift keys.", details: [], fix: .replaceClashes)
            }
            replaced = [backup.id]
            record = .init(tracker: installedPackTracker, removing: PackRegistry.backupCapsLock.id)
        }
        let result = await manager.toggleCollectionResult(
            id: proposed.id, isEnabled: enabled, bypassOwnershipCheck: true, proposed: proposed,
            additionalCollectionIDsToDisable: replaced, packRecord: record, mutationPermit: permit
        )
        guard result.success else { throw questions.problem ?? CLIPackSaveFailed(message: result.error?.localizedDescription) }
        let collectionsOn = Set(manager.ruleCollections.filter(\.isEnabled).map(\.id))
        let rulesOn = Set(manager.customRules.filter(\.isEnabled).map(\.id))
        return before.collections.filter { $0.isEnabled && $0.id != proposed.id && !collectionsOn.contains($0.id) }.map(\.name)
            + before.customRules.filter { $0.isEnabled && !rulesOn.contains($0.id) }.map(\.displayTitle)
    }

    /// Answers the app's questions from the command's flags, and remembers the
    /// first one that has no answer, so the command can say what to decide.
    @MainActor
    private final class Questions {
        private(set) var problem: CLIPackNeedsChoice?
        let resolving: CLIPackResolution
        private let turningOff: Bool

        init(resolving: CLIPackResolution, turningOff: Bool = false) {
            self.resolving = resolving
            self.turningOff = turningOff
        }

        func answer(for manager: RuleCollectionsManager) {
            manager.onConflictResolution = { [self] context in
                if resolving.contains(.replaceClashes) { return .keepNew }
                ask("\(context.newRule.name) and \(context.existingRule.name) both use: \(context.conflictingKeys.joined(separator: ", ")).", .replaceClashes)
                return nil
            }
            manager.onMappingConflictResolution = { [self] context in
                // Which of several rules to turn off is never guessed.
                // Turning one off was just tried: these are other rules, and every clash must go at once.
                let next = turningOff ? "These saved rules clash too. Open KeyPath and change any rule: it asks which ones to keep."
                    : "Turn one of them off first."
                ask("\(context.explanation) \(next)", nil)
                return nil
            }
            manager.onPrerequisiteResolution = { [self] context in
                if resolving.contains(.enableRequired), context.recommendedProviderIDs != nil { return .enableRequiredProvidersAndApply }
                let missing = context.candidate.name
                guard let ids = context.recommendedProviderIDs else {
                    let names = context.availableProviders.map(\.name)
                    ask(names.isEmpty ? "\(missing) needs a layer that no rule provides."
                        : "\(missing) needs one of these turned on first: \(names.joined(separator: ", ")).", nil)
                    return nil
                }
                let names = context.availableProviders.filter { ids.contains($0.id) }.map(\.name)
                ask("\(missing) needs \(names.joined(separator: " and ")) turned on too.", .enableRequired)
                return nil
            }
            manager.onDependentResolution = { [self] context in
                if resolving.contains(.replaceClashes) { return .disableAnyway }
                ask("\(context.affectedConsumers.map(\.name).joined(separator: ", ")) needs \(context.providerName).", .replaceClashes)
                return nil
            }
        }

        private func ask(_ message: String, _ fix: CLIPackResolution?) {
            problem = problem ?? CLIPackNeedsChoice(message: message, details: [], fix: fix)
        }
    }

    func resolvePack(nameOrId: String) throws -> Pack? {
        try CLIPackCatalog.resolvePack(nameOrId: nameOrId)
    }

    @MainActor
    private func withPackOperation<Result: Sendable>(
        turningOff: Bool = false,
        _ operation: @MainActor @Sendable (RuleCollectionsManager, ConfigurationOperationGate.Permit) async throws -> Result
    ) async throws -> Result {
        let manager = await makePackManager()
        return try await manager.configurationService.operationGate.withOperation(using: self.operation?.permit) { @MainActor permit in
            do {
                if turningOff {
                    // As in the app, this works even when the list of installed packs is damaged.
                    _ = try await PackInstaller.shared.recoverForTurningOff(manager: manager, tracker: installedPackTracker, permit: permit)
                } else {
                    try await PackInstaller.shared.recoverAndValidateState(manager: manager, tracker: installedPackTracker, permit: permit)
                }
            } catch let error as DecodingError {
                // Reading the rules again says which file is damaged.
                try await loadPackSources(into: manager, permit: permit)
                throw error
            }
            return try await operation(manager, permit)
        }
    }

    /// Load source state only after admission, immediately before a real mutation.
    /// Previews also read sources when needed to surface a settings decision.
    @MainActor
    private func loadPackSources(into manager: RuleCollectionsManager, permit: ConfigurationOperationGate.Permit) async throws {
        // A pack change saves both files back, so an unreadable one stops it here.
        manager.ruleCollections = try await manager.ruleCollectionStore.loadCollectionsForEditing(permit)
        do {
            manager.customRules = try await manager.customRulesStore.loadForMutation(permit)
        } catch {
            let url = await manager.customRulesStore.persistenceURL
            throw RuleSourceUnreadableError(fileURL: url, reason: error.localizedDescription)
        }
    }

    @MainActor
    func makePackManager() async -> RuleCollectionsManager {
        if let managerFactory {
            return await managerFactory()
        }

        if let operation {
            let directory = URL(fileURLWithPath: operation.directory)
            return RuleCollectionsManager(
                ruleCollectionStore: RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")),
                customRulesStore: CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json")),
                configurationService: operation.service, installedPackTracker: installedPackTracker
            )
        }
        let configService = ConfigurationService.forApp()
        return RuleCollectionsManager(
            ruleCollectionStore: .shared,
            customRulesStore: .shared,
            configurationService: configService, installedPackTracker: installedPackTracker
        )
    }

    private func validateQuickSettings(_ values: [String: Int], for pack: Pack) throws {
        let settingsByID = Dictionary(uniqueKeysWithValues: pack.quickSettings.map { ($0.id, $0) })
        for (key, value) in values {
            guard let setting = settingsByID[key] else {
                throw CLIPackSettingError(
                    packName: pack.name,
                    settingKey: key,
                    validKeys: pack.quickSettings.map(\.id)
                )
            }
            try validateQuickSettingValue(value, setting: setting, packName: pack.name)
        }
    }

    private func validateQuickSettingValue(_ value: Int, setting: PackQuickSetting, packName: String) throws {
        switch setting.kind {
        case let .slider(_, min, max, _, unitSuffix):
            guard value >= min, value <= max else {
                throw CLIPackSettingValueError(
                    packName: packName,
                    settingKey: setting.id,
                    value: value,
                    reason: "must be between \(min)\(unitSuffix) and \(max)\(unitSuffix)"
                )
            }
        }
    }
}

// MARK: - Pack CLI Types

/// A collection that a command turned on or off, and what it turned off to do so.
public struct CLICollectionSwitch: Equatable, Sendable {
    public let name: String
    public let turnedOff: [String]
}

/// What a command may decide for the person, from its flags. Nothing by default.
public struct CLIPackResolution: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// The new choice wins, and what it clashes with is turned off.
    public static let replaceClashes = CLIPackResolution(rawValue: 1)
    /// Turn on what the pack needs.
    public static let enableRequired = CLIPackResolution(rawValue: 2)
    public static let keepSettings = CLIPackResolution(rawValue: 4)
}

public struct CLIPackOptions: Codable, Sendable {
    public let packID: String
    public let packName: String
    public let isInstalled: Bool
    public let options: [PackOptions.Option]
}

/// Something only the person can decide. Nothing was changed.
public struct CLIPackNeedsChoice: LocalizedError, Sendable {
    public let message: String
    public let details: [String]
    /// The flag that decides it, if there is one.
    public let fix: CLIPackResolution?
    public var errorDescription: String? {
        message
    }
}

public struct CLIPackNotInstalled: LocalizedError, Sendable {
    public let packName: String
    public var errorDescription: String? {
        "\(packName) is off."
    }
}

/// The pack stayed off, but its new options could not be taken back.
public struct CLIPackOptionsLeft: LocalizedError, Sendable {
    public let packName: String
    public let reason: String
    public let undoReason: String
    public var errorDescription: String? {
        "\(packName) was not turned on: \(reason) Its new options were saved and could not be undone: \(undoReason)"
    }
}

/// What belonged to a deleted or renamed layer.
public struct CLILayerChange: Equatable, Sendable {
    public let collections: Int
    public let rules: Int
}

public struct CLIPackSaveFailed: LocalizedError, Sendable {
    public let message: String?
    public var errorDescription: String? {
        "Nothing was changed: \(message ?? "the rules could not be saved")"
    }
}

public struct CLIPackInstallResult: Codable, Sendable {
    public let packID: String
    public let packName: String
    public let action: String
    public let warnings: [String]
    public let quickSettingValues: [String: Int]
}

public struct CLIPackNotFound: Error, CustomStringConvertible {
    public let query: String
    public var description: String {
        "No pack found matching \"\(query)\""
    }
}

public struct CLIPackSettingError: Error, CustomStringConvertible {
    public let packName: String
    public let settingKey: String
    public let validKeys: [String]
    public var description: String {
        if validKeys.isEmpty {
            return "Pack '\(packName)' has no quick settings, but --setting \(settingKey) was provided"
        }
        return "Unknown setting '\(settingKey)' for pack '\(packName)'. Valid keys: \(validKeys.joined(separator: ", "))"
    }
}

public struct CLIPackSettingValueError: Error, CustomStringConvertible {
    public let packName: String
    public let settingKey: String
    public let value: Int
    public let reason: String

    public var description: String {
        "Invalid value \(value) for setting '\(settingKey)' on pack '\(packName)': \(reason)"
    }
}

public extension CLIConfigurationOperation {
    var packs: PacksFacade {
        PacksFacade(operation: self)
    }
}
