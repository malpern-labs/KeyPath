import KeyPathCore
import KeyPathRulesCore

enum CapsWordEdit: Sendable {
    case capsLockTap(Bool)
    case bothShiftKeys(Bool, replaceBackup: Bool)
    case timeout(Int)
    case underscoreForHyphen(Bool)
}

extension RuleCollectionsManager {
    func editCapsWord(_ edit: CapsWordEdit) async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return false }
            let id = RuleCollectionIdentifier.capsLockRemap
            let index = ruleCollections.firstIndex { $0.id == id }
            let saved = index.map { ruleCollections[$0] }
            guard var collection = saved ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id }),
                  var config = collection.configuration.tapHoldPickerConfig
            else { return false }

            var options = config.capsWord ?? CapsWordOptions()
            var packRecord: InstalledPackTracker.RecordChange?
            switch edit {
            case let .capsLockTap(enabled):
                if enabled {
                    if !collection.isEnabled || config.selectedTapOutput != CapsWordOptions.tapOutput {
                        options.tapRestoration = .init(output: config.selectedTapOutput, wasEnabled: collection.isEnabled)
                    }
                    config.selectedTapOutput = CapsWordOptions.tapOutput
                } else {
                    let fallbackTap = config.tapOptions.first { $0.output != CapsWordOptions.tapOutput }?.output
                    config.selectedTapOutput = options.tapRestoration.map(\.output) ?? fallbackTap
                    if options.tapRestoration?.wasEnabled == false {
                        collection.isEnabled = false
                        // Opening the pack while Caps Word was on may have
                        // reconciled an install record for this temporary remap.
                        packRecord = .init(tracker: installedPackTracker, removing: PackRegistry.capsLockToEscape.id)
                    }
                    options.tapRestoration = nil
                }
                config.capsWord = options
                return await toggleCollectionResult(
                    id: id,
                    isEnabled: enabled || collection.isEnabled,
                    bypassOwnershipCheck: true,
                    configurationOverride: .tapHoldPicker(config),
                    packRecord: packRecord,
                    mutationPermit: permit
                ).success
            case let .bothShiftKeys(enabled, replaceBackup):
                if enabled, let backup = ruleCollections.firstIndex(where: { $0.id == RuleCollectionIdentifier.backupCapsLock && $0.isEnabled }) {
                    guard replaceBackup else { return false }
                    ruleCollections[backup].isEnabled = false
                    packRecord = .init(tracker: installedPackTracker, removing: PackRegistry.backupCapsLock.id)
                }
                options.bothShiftTrigger = enabled
            case let .timeout(milliseconds):
                options.timeoutMs = milliseconds
            case let .underscoreForHyphen(enabled):
                options.underscoreForHyphen = enabled
            }

            config.capsWord = options
            collection.configuration = .tapHoldPicker(config)
            if let index {
                ruleCollections[index] = collection
            } else {
                ruleCollections.append(collection)
            }
            return await commitRuleMutationResult(snapshot: snapshot, failureContext: String(localized: "Caps Word"),
                                                  packRecord: packRecord, mutationPermit: permit).success
        }
    }
}
