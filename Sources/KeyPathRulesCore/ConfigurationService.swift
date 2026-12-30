import CryptoKit
import Foundation
import KeyPathCore

// MARK: - Configuration Service

/// Centralized configuration management service for Kanata
///
/// This service handles all configuration-related operations:
/// - Loading and saving configuration files
/// - Session admission and CLI validation
/// - Key mapping generation and conversion
@MainActor
public final class ConfigurationService {
    public typealias Config = KanataConfiguration

    // MARK: - Properties

    public let configurationPath: String

    /// The running window manager's menu. Only this process knows it, and it goes
    /// into the generated config alone, never into the saved rules.
    package var windowManagerMenu: WindowManagerMenu?
    public let configDirectory: String
    public let configFileName = KeyPathConstants.Config.fileName

    private struct CachedConfiguration {
        let configuration: KanataConfiguration
        let reloadedContentHash: String?
    }

    private var currentConfiguration: CachedConfiguration?
    private var observers: [UUID: @Sendable (Config) async -> Void] = [:]
    @MainActor package var onDidStageConfigurationWrite: (() -> Void)?
    @MainActor package var onWillStageConfigurationWrite: ((String) -> Void)?

    /// The admission engine's blocking sentences for the rules being written
    /// (phase 4e), so a refused save names the rule. Wired by `RuntimeCoordinator`.
    @MainActor package var sessionRefusalAttribution: (() -> [String])?

    /// Tells the person about a refused configuration when the caller does not.
    @MainActor package var announceValidationFailure: @MainActor ([String], String) -> Void = ConfigurationService.postValidationFailure

    private let ruleCollectionStore: RuleCollectionStore
    private let customRulesStore: CustomRulesStore
    let sessionValidationRuntimeHost: KanataRuntimeHost
    private let deviceSelectionStore: DeviceSelectionStore
    private let fallbackLeaderPreference: (@MainActor () -> LeaderKeyPreference)?
    private let synchronizePreferences: @Sendable (RecoverableRuleWrite.PreferenceDefaults) -> Bool

    @MainActor private var needsRecoveredRuntimeRefresh = false
    @MainActor private var needsRecoveredDeviceRuntimeRestart = false
    @MainActor package private(set) var ruleRecoveryRevision: UInt64 = 0

    package nonisolated let operationGate: ConfigurationOperationGate

    /// Perform blocking file I/O off the main actor
    private let ioQueue = DispatchQueue(label: "com.keypath.configservice.io", qos: .utility)
    /// Protect shared state when accessed from multiple threads
    private let stateLock = NSLock()

    private static func defaultSessionValidationRuntimeHost() -> KanataRuntimeHost {
        #if DEBUG
            // The safe test runner supplies the parser explicitly. An invalid
            // path still fails admission, and release builds use the bundled host.
            if TestEnvironment.isRunningTests,
               let bridgePath = ProcessInfo.processInfo.environment["KEYPATH_SESSION_TEST_BRIDGE_PATH"]
            {
                let current = KanataRuntimeHost.current()
                return KanataRuntimeHost(
                    bridgeLibraryPath: bridgePath,
                    bundledCorePath: current.bundledCorePath,
                    kanataEngineBundlePath: current.kanataEngineBundlePath
                )
            }
        #endif
        return .current()
    }

    // MARK: - Initialization

    public convenience init(configDirectory: String? = nil) {
        self.init(configDirectory: configDirectory, fallbackLeaderPreference: nil)
    }

    package convenience init(
        configDirectory: String?,
        fallbackLeaderPreference: (@MainActor () -> LeaderKeyPreference)?
    ) {
        if let configDirectory, configDirectory != KeyPathConstants.Config.directory {
            let directory = URL(fileURLWithPath: configDirectory, isDirectory: true)
            self.init(
                configDirectory: configDirectory,
                ruleCollectionStore: RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")),
                customRulesStore: CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json")),
                fallbackLeaderPreference: fallbackLeaderPreference
            )
        } else {
            self.init(
                configDirectory: configDirectory,
                ruleCollectionStore: .shared,
                customRulesStore: .shared,
                fallbackLeaderPreference: fallbackLeaderPreference
            )
        }
    }

    /// Injectable stores keep tests hermetic: the shared stores read the real user
    /// data directories even under XCTest, so tests must pass temp-backed stores.
    package init(
        configDirectory: String?,
        ruleCollectionStore: RuleCollectionStore,
        customRulesStore: CustomRulesStore,
        operationGate: ConfigurationOperationGate? = nil,
        deviceSelectionStore: DeviceSelectionStore? = nil,
        sessionValidationRuntimeHost: KanataRuntimeHost? = nil,
        fallbackLeaderPreference: (@MainActor () -> LeaderKeyPreference)? = nil,
        synchronizePreferences: @escaping @Sendable (RecoverableRuleWrite.PreferenceDefaults) -> Bool = { $0.value.synchronize() }
    ) {
        self.ruleCollectionStore = ruleCollectionStore
        self.customRulesStore = customRulesStore
        self.sessionValidationRuntimeHost = sessionValidationRuntimeHost ?? Self.defaultSessionValidationRuntimeHost()
        self.fallbackLeaderPreference = fallbackLeaderPreference
        self.synchronizePreferences = synchronizePreferences
        self.configDirectory = configDirectory ?? KeyPathConstants.Config.directory
        let directory = URL(fileURLWithPath: self.configDirectory, isDirectory: true)
        configurationPath = "\(self.configDirectory)/\(configFileName)"
        self.operationGate = operationGate ?? ConfigurationOperationGate(configurationDirectory: directory)
        if let deviceSelectionStore {
            self.deviceSelectionStore = deviceSelectionStore
        } else if self.configDirectory == KeyPathConstants.Config.directory {
            self.deviceSelectionStore = .shared
        } else {
            self.deviceSelectionStore = DeviceSelectionStore(
                fileURL: directory.appendingPathComponent("DeviceSelection.json"),
                cache: DeviceSelectionCache()
            )
        }
    }

    // MARK: - Configuration Loading

    public func current() async -> KanataConfiguration {
        await current(mutationPermit: nil)
    }

    package func current(mutationPermit: ConfigurationOperationGate.Permit?) async -> KanataConfiguration {
        // Fast path: return cached config if available
        if let cached = withLockedCurrentConfig() { return cached }

        // Try to load existing configuration, fallback to empty if not found
        do {
            return try await reload(mutationPermit: mutationPermit)
        } catch {
            AppLogger.shared.log("⚠️ [ConfigService] Failed to load current config, using empty: \(error)")
            let emptyConfig = KanataConfiguration(
                content: KanataConfiguration.generateFromMappings([]),
                keyMappings: [],
                lastModified: Date(),
                path: configurationPath
            )
            setCurrentConfiguration(emptyConfig)
            return emptyConfig
        }
    }

    public func reload() async throws -> KanataConfiguration {
        try await reload(mutationPermit: nil)
    }

    package func reload(mutationPermit: ConfigurationOperationGate.Permit?) async throws -> KanataConfiguration {
        var exists = await fileExistsAsync(path: configurationPath)
        // Same semantics as createInitialConfigIfNeeded: a truncated/empty
        // config is as unparseable as a missing one, so let the self-heal
        // path rewrite it too (#929).
        let effectivelyEmpty: Bool = if exists {
            await fileIsEffectivelyEmptyAsync(path: configurationPath)
        } else {
            false
        }

        if !exists || effectivelyEmpty {
            AppLogger.shared.log(
                "⚠️ [ConfigService] Config missing or empty at \(configurationPath) – creating default before reload"
            )
            do {
                try await createInitialConfigIfNeeded(mutationPermit: mutationPermit)
                exists = await fileExistsAsync(path: configurationPath)
            } catch {
                AppLogger.shared.log(
                    "❌ [ConfigService] Failed to create default config during reload: \(error)"
                )
            }
        }

        guard exists else {
            throw KeyPathError.configuration(.fileNotFound(path: configurationPath))
        }

        do {
            let content = try await readFileAsync(path: configurationPath)

            let contentHash = SHA256.hash(data: Data(content.utf8))
                .map { String(format: "%02x", $0) }.joined()
            let cached = stateLock.withLock {
                currentConfiguration?.reloadedContentHash == contentHash ? currentConfiguration?.configuration : nil
            }
            if let cached {
                AppLogger.shared.debug("⏭️ [ConfigService] Content unchanged, skipping re-parse")
                return cached
            }

            let config = try validate(content: content)
            setCurrentConfiguration(config, reloadedContentHash: contentHash)

            // Notify observers on main actor
            let snapshot = observersSnapshot()
            let tasks = snapshot.map { observer in
                Task { @MainActor in await observer(config) }
            }
            for t in tasks {
                await t.value
            }

            return config
        } catch let error as KeyPathError {
            throw error
        } catch {
            throw KeyPathError.configuration(.loadFailed(reason: error.localizedDescription))
        }
    }

    public func observe(_ onChange: @Sendable @escaping (Config) async -> Void)
        -> ConfigurationObservationToken
    {
        let id = UUID()
        stateLock.lock()
        observers[id] = onChange
        stateLock.unlock()

        return ConfigurationObservationToken {
            self.stateLock.lock()
            self.observers.removeValue(forKey: id)
            self.stateLock.unlock()
        }
    }

    // MARK: - Configuration Parsing

    public func validate(content: String) throws -> KanataConfiguration {
        let attributes = try? Foundation.FileManager().attributesOfItem(atPath: configurationPath)
        let lastModified = (attributes?[FileAttributeKey.modificationDate] as? Date) ?? Date()
        return try KanataConfiguration.parse(content, path: configurationPath, lastModified: lastModified)
    }

    // MARK: - Configuration Management

    /// Create the configuration directory and initial config if needed
    public func createInitialConfigIfNeeded() async throws {
        try await createInitialConfigIfNeeded(mutationPermit: nil)
    }

    package func createInitialConfigIfNeeded(mutationPermit: ConfigurationOperationGate.Permit?) async throws {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] permit in
            // Create config directory if it doesn't exist (off-main)
            try await createDirectoryAsync(path: configDirectory)
            AppLogger.shared.log("✅ [ConfigService] Config directory created at \(configDirectory)")

            // Check if config file exists. A 0-byte/whitespace-only file counts as
            // missing: legacy helper scaffolding used to `touch` an empty keypath.kbd
            // (#929), which kanata can't parse and which blocked this path from ever
            // writing the default template.
            let exists = await fileExistsAsync(path: configurationPath)
            let effectivelyEmpty: Bool = if exists {
                await fileIsEffectivelyEmptyAsync(path: configurationPath)
            } else {
                false
            }
            if !exists || effectivelyEmpty {
                if effectivelyEmpty {
                    AppLogger.shared.log(
                        "⚠️ [ConfigService] Config at \(configurationPath) exists but is empty — rewriting default"
                    )
                } else {
                    AppLogger.shared.log("⚠️ [ConfigService] No existing config found at \(configurationPath)")
                }

                // Rehydrate from persisted rule/custom stores so user state survives file deletion/reset
                let storedCollections = await ruleCollectionStore.loadCollections()
                let storedCustomRules = await customRulesStore.loadRules()
                let collectionsToSave = storedCollections.isEmpty
                    ? RuleCollectionCatalog().defaultCollections()
                    : storedCollections

                AppLogger.shared.log(
                    "🆕 [ConfigService] Creating initial config from stores: \(collectionsToSave.count) collections, \(storedCustomRules.count) custom rules"
                )

                try await saveConfiguration(
                    ruleCollections: collectionsToSave,
                    customRules: storedCustomRules,
                    mutationPermit: permit
                )
                AppLogger.shared.log(
                    "✅ [ConfigService] Created initial configuration with \(collectionsToSave.count) collections"
                )
            } else {
                AppLogger.shared.log("✅ [ConfigService] Existing config found at \(configurationPath)")
            }
        }
    }

    /// Save configuration using rule collections.
    /// IMPORTANT: Validates config before saving - will throw on invalid config
    public func saveConfiguration(
        ruleCollections: [RuleCollection],
        customRules: [CustomRule] = []
    ) async throws {
        try await saveConfiguration(ruleCollections: ruleCollections, customRules: customRules, mutationPermit: nil)
    }

    /// Direct regeneration and CLI leader reconciliation share one checked
    /// write. Snapshot before reading sequences so an external edit during
    /// validation cannot be overwritten by the earlier candidate.
    @discardableResult
    package func saveConfiguration(
        ruleCollections: [RuleCollection], customRules: [CustomRule] = [],
        mutationPermit: ConfigurationOperationGate.Permit?,
        preferenceDefaults: UserDefaults = RecoverableRuleWrite.PreferenceDefaults.canonical,
        leaderKeyPreference: LeaderKeyPreference? = nil,
        preferenceChanges: [RecoverableRuleWrite.PreferenceChange] = []
    ) async throws -> RuleBook.Revision? {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] permit in
            try await recoverPendingRuleWrite(mutationPermit: permit, preferenceDefaults: preferenceDefaults)
            let files = ["config": URL(fileURLWithPath: configurationPath), "fingerprint": managedConfigFingerprintURL]
            let before = try await snapshotRuleFiles(files)
            let revision = validatedCLIConfig
            try revision?.requireCurrent()
            // A CLI receipt already verified the exact pre-edit rendering,
            // including a reproducible sequence suffix on a legacy file.
            if revision == nil { try verifySequenceSourceWithoutStores() }
            let newConfig = try await preparedConfiguration(
                ruleCollections: ruleCollections,
                customRules: customRules,
                leaderKeyPreference: leaderKeyPreference ?? persistedLeaderPreference(in: preferenceDefaults),
                preferenceDefaults: preferenceDefaults
            )
            let sendablePreferences = RecoverableRuleWrite.PreferenceDefaults(preferenceDefaults)
            let directory = URL(fileURLWithPath: configDirectory)
            let content = Data(newConfig.content.utf8)
            let proof = try Data(Self.generatedFingerprint(newConfig.content).utf8)
            let staged = try revision?.staging(config: content, changes: preferenceChanges).published(fingerprint: proof)
            onWillStageConfigurationWrite?(newConfig.content)
            let pending = try await performRuleFileOperation {
                try revision?.requireCurrent()
                return try RecoverableRuleWrite.stage(
                    files: files, contents: ["config": content, "fingerprint": proof],
                    directory: directory, scope: .rawConfig, expectedBefore: before,
                    preferences: sendablePreferences.value, preferenceChanges: preferenceChanges,
                    synchronizePreferences: self.synchronizePreferences
                )
            }
            onDidStageConfigurationWrite?()
            do {
                try await performRuleFileOperation {
                    // The journal protects keypath.kbd, but an app include or
                    // another source can change while that file is staged.
                    try staged?.requireCurrent()
                    try RecoverableRuleWrite.commit(pending)
                }
            } catch {
                let cause = error
                do { try await performRuleFileOperation { try RecoverableRuleWrite.rollback(pending) } }
                catch { throw RecoverableRuleWrite.WriteFailure(cause: cause, recoveryError: error) }
                throw cause
            }
            validatedCLIConfig = nil
            await publishSavedConfiguration(newConfig, fingerprintRecorded: true)
            return staged
        }
    }

    /// Persist the generated file and its two source stores as one recoverable
    /// write set. The manager supplies its actual stores, which can differ from
    /// this service's defaults in tests and isolated CLI workflows.
    @MainActor
    package func saveRuleState(
        ruleCollections: [RuleCollection], customRules: [CustomRule],
        collectionStore: RuleCollectionStore, customStore: CustomRulesStore,
        mutationPermit: ConfigurationOperationGate.Permit? = nil,
        preferenceDefaults: UserDefaults = RecoverableRuleWrite.PreferenceDefaults.canonical
    ) async throws {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] permit in
            let write = try await stageRuleState(
                ruleCollections: ruleCollections, customRules: customRules,
                collectionStore: collectionStore, customStore: customStore, mutationPermit: permit,
                preferenceDefaults: preferenceDefaults
            )
            do {
                try Task.checkCancellation()
                try await settleRuleWrite(write, commit: true, mutationPermit: permit)
            } catch {
                let cause = error
                do { try await settleRuleWrite(write, commit: false, mutationPermit: permit) }
                catch { throw RecoverableRuleWrite.WriteFailure(cause: cause, recoveryError: error) }
                throw cause
            }
        }
    }

    package struct RuleWrite: Sendable {
        let appSources: RuleBook.AppSources
        let pending: RecoverableRuleWrite.PendingWrite
        let configuration: KanataConfiguration
        let packUpdate: InstalledPackTracker.PreparedRecordUpdate?
        let deviceSelections: [DeviceSelection]?
    }

    /// Stage the generated configuration and both source stores without notifying
    /// observers. The caller must retain admission through commit or recovery.
    package func stageRuleState(
        ruleCollections: [RuleCollection], customRules: [CustomRule],
        collectionStore: RuleCollectionStore, customStore: CustomRulesStore,
        mutationPermit: ConfigurationOperationGate.Permit,
        packRecord: InstalledPackTracker.RecordChange? = nil,
        preferenceDefaults: UserDefaults? = RecoverableRuleWrite.PreferenceDefaults.canonical,
        preferenceChanges: [RecoverableRuleWrite.PreferenceChange] = [],
        leaderKeyPreference: LeaderKeyPreference? = nil,
        shortcutListGenerationInput: ShortcutListGenerationInput? = nil,
        deviceSelections: [DeviceSelection]? = nil,
        restoringBackupContent: String? = nil,
        restoringManagedBackup: Bool = false,
        keepsBackup: Bool = true
    ) async throws -> RuleWrite {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] permit in
            guard packRecord == nil || deviceSelections == nil else {
                throw RecoverableRuleWrite.Failure.invalidJournal
            }
            try await recoverPendingRuleWrite(
                collectionStore: collectionStore,
                customStore: customStore,
                mutationPermit: permit,
                installedPackTracker: packRecord?.tracker,
                preferenceDefaults: preferenceDefaults
            )
            try await recoverPendingAppKeymapWrite(mutationPermit: permit)
            let expectedApps = try RuleBook.AppSources(directory: URL(fileURLWithPath: configDirectory))
            try expectedApps.requireCurrent()
            var targets = await ruleWriteFiles(collectionStore: collectionStore, customStore: customStore)
            if deviceSelections != nil { targets["deviceSelection"] = await deviceSelectionStore.persistenceURL }
            if let packRecord { targets["installedPacks"] = await packRecord.tracker.persistenceURL }
            let files = targets
            let before = try await snapshotRuleFiles(files)
            let packUpdate: InstalledPackTracker.PreparedRecordUpdate?
            if let packRecord {
                packUpdate = try await packRecord.tracker.prepareUpdate(packRecord)
                guard packUpdate?.before == before["installedPacks"] else { throw RecoverableRuleWrite.Failure.changedFile("installedPacks") }
            } else { packUpdate = nil }
            let persistedInputs = try await persistedGlobalRuleGenerationInputs(preferenceDefaults: preferenceDefaults)
            // Every global write, including restore and pack changes, shares
            // this check. Compare with committed sources before publication.
            if !persistedInputs.appSpecificKeys.isEmpty {
                let previousLeader = persistedLeaderPreference(in: preferenceDefaults) ?? .default
                try await RuleBook.validateOwnerChange(from: collectionStore.loadForMutation(), to: ruleCollections,
                                                       previousRules: customStore.loadForMutation(), rules: customRules,
                                                       previousLeader: previousLeader, leader: leaderKeyPreference ?? previousLeader,
                                                       directory: URL(fileURLWithPath: configDirectory))
            }
            let deviceGenerationInput: DeviceGenerationInput = if let deviceSelections {
                await deviceSelectionStore.generationInput(for: deviceSelections)
            } else {
                persistedInputs.device
            }
            try await ensureExistingGlobalConfigurationIsReproducible(
                collectionStore: collectionStore,
                customStore: customStore,
                preferenceDefaults: preferenceDefaults,
                inputs: persistedInputs
            )
            if ruleCollections.contains(where: \.turnsOnCapsLockWithBothShifts),
               ruleCollections.first(where: { $0.id == RuleCollectionIdentifier.capsLockRemap })?
               .configuration.tapHoldPickerConfig?.capsWord?.bothShiftTrigger == true
            {
                throw KeyPathError.configuration(.validationFailed(errors: [
                    String(localized: "Both Shift keys already trigger Caps Word. Turn off Both Shift keys in Settings → Rules → Caps Word before enabling Backup Caps Lock.")
                ]))
            }
            let newConfig = try await preparedConfiguration(
                ruleCollections: ruleCollections, customRules: customRules,
                leaderKeyPreference: leaderKeyPreference ?? persistedLeaderPreference(in: preferenceDefaults),
                shortcutListGenerationInput: shortcutListGenerationInput ?? persistedInputs.shortcut,
                deviceGenerationInput: deviceGenerationInput
            )
            // A backup of KeyPath's own write is restored from its rules even if
            // the generator has changed since; anything else must match exactly.
            if let restoringBackupContent, !restoringManagedBackup,
               !AppConfigGenerator.matchesManagedContent(restoringBackupContent, expected: newConfig.content)
            {
                throw RuleBackupSnapshot.Failure.inconsistentSnapshot
            }
            // Capture a coherent source/config revision while holding the operation lease.
            // A requested restore must have a safety backup before replacing current rules.
            let backedUp = keepsBackup && ConfigBackupManager(configPath: configurationPath).createPreEditBackup(
                generationPreferences: RuleBackupPreferences(defaults: preferenceDefaults ?? RecoverableRuleWrite.PreferenceDefaults.canonical)
            )
            if restoringBackupContent != nil, !backedUp {
                throw RuleBackupSnapshot.Failure.inconsistentSnapshot
            }
            var payload = try await [
                "config": Data(newConfig.content.utf8),
                "collections": collectionStore.encodedCollections(ruleCollections),
                "customRules": customStore.checkedEncoding(customRules).bytes,
                "deviceTargetingManifest": Data(deviceTargetingRegion(from: newConfig.content).utf8)
            ]
            if let packUpdate { payload["installedPacks"] = packUpdate.contents }
            if let deviceSelections { payload["deviceSelection"] = try await deviceSelectionStore.encodedSelections(deviceSelections) }
            let contents = payload
            let sendablePreferences = preferenceDefaults.map(RecoverableRuleWrite.PreferenceDefaults.init)
            try Task.checkCancellation()
            let directory = URL(fileURLWithPath: configDirectory)
            onWillStageConfigurationWrite?(newConfig.content)
            let pending = try await performRuleFileOperation {
                try expectedApps.requireCurrent()
                return try RecoverableRuleWrite.stage(files: files, contents: contents, directory: directory,
                                                      scope: deviceSelections != nil ? .deviceRules : (packUpdate == nil ? .rules : .packRules), expectedBefore: before,
                                                      preferences: sendablePreferences?.value, preferenceChanges: preferenceChanges,
                                                      synchronizePreferences: self.synchronizePreferences,
                                                      packWriter: packUpdate?.writeFile)
            }
            do { try expectedApps.requireCurrent() } catch {
                try await performRuleFileOperation { try RecoverableRuleWrite.rollback(pending) }
                throw error
            }
            return RuleWrite(appSources: expectedApps, pending: pending, configuration: newConfig, packUpdate: packUpdate, deviceSelections: deviceSelections)
        }
    }

    package func settleRuleWrite(_ write: RuleWrite, commit: Bool, mutationPermit: ConfigurationOperationGate.Permit) async throws {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] _ in
            try await performRuleFileOperation {
                if commit {
                    try write.appSources.requireCurrent()
                    try RecoverableRuleWrite.commit(write.pending)
                } else { try RecoverableRuleWrite.rollback(write.pending) }
            }
            if commit {
                await publishSavedConfiguration(write.configuration)
                if let update = write.packUpdate { await update.tracker.publishCommittedUpdate(update) }
                if let deviceSelections = write.deviceSelections { await deviceSelectionStore.publishSelectionsToCache(deviceSelections) }
            } else {
                stateLock.withLock { currentConfiguration = nil }
                if let update = write.packUpdate { await update.tracker.restorePublishedUpdate(update) }
                if write.deviceSelections != nil {
                    try await deviceSelectionStore.publishSelectionsToCache(deviceSelectionStore.loadForMutation())
                }
            }
        }
    }

    private func snapshotRuleFiles(_ files: [String: URL]) async throws -> [String: Data] {
        try await performRuleFileOperation {
            var snapshot: [String: Data] = [:]
            for (role, url) in files {
                do { snapshot[role] = try Data(contentsOf: url) }
                catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {}
            }
            return snapshot
        }
    }

    /// Run before loading source stores on startup. Refuse further rule writes
    /// when recovery detects a corrupt journal or an unrelated external edit.
    @discardableResult
    package func recoverPendingRuleWrite(
        collectionStore: RuleCollectionStore? = nil,
        customStore: CustomRulesStore? = nil,
        mutationPermit: ConfigurationOperationGate.Permit? = nil,
        installedPackTracker: InstalledPackTracker? = nil,
        preferenceDefaults: UserDefaults? = RecoverableRuleWrite.PreferenceDefaults.canonical
    ) async throws -> Bool {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] _ in
            let files = await ruleWriteFiles(collectionStore: collectionStore ?? ruleCollectionStore, customStore: customStore ?? customRulesStore)
            let directory = URL(fileURLWithPath: configDirectory)
            var packTargets = files
            if let installedPackTracker {
                packTargets["installedPacks"] = await installedPackTracker.persistenceURL
            } else {
                packTargets["installedPacks"] = directory.appendingPathComponent("installed-packs.json")
            }
            let packFiles = packTargets
            let rawFiles = ["config": URL(fileURLWithPath: configurationPath), "fingerprint": managedConfigFingerprintURL]
            let deviceFiles = await files.merging([
                "deviceSelection": deviceSelectionStore.persistenceURL
            ], uniquingKeysWith: { _, deviceSelectionURL in deviceSelectionURL })
            let sendablePreferences = preferenceDefaults.map(RecoverableRuleWrite.PreferenceDefaults.init)
            let recovered = try await performRuleFileOperation {
                let rawRecovered = try RecoverableRuleWrite.recover(
                    files: rawFiles, directory: directory, scope: .rawConfig,
                    preferences: sendablePreferences?.value
                )
                let packRecovered = try RecoverableRuleWrite.recover(files: packFiles, directory: directory, scope: .packRules, preferences: sendablePreferences?.value)
                let rulesRecovered = try RecoverableRuleWrite.recover(files: files, directory: directory, preferences: sendablePreferences?.value)
                let deviceRecovered = try RecoverableRuleWrite.recover(files: deviceFiles, directory: directory, scope: .deviceRules, preferences: sendablePreferences?.value)
                return (raw: rawRecovered, rules: packRecovered || rulesRecovered, device: deviceRecovered)
            }
            if recovered.raw || recovered.rules || recovered.device {
                stateLock.withLock { currentConfiguration = nil }
                needsRecoveredRuntimeRefresh = true
            }
            if recovered.rules { ruleRecoveryRevision &+= 1 }
            if recovered.device {
                try await deviceSelectionStore.publishSelectionsToCache(deviceSelectionStore.loadForMutation())
                needsRecoveredDeviceRuntimeRestart = true
            }
            return recovered.rules || recovered.device
        }
    }

    package struct RawConfigurationWrite: Sendable {
        let pending: RecoverableRuleWrite.PendingWrite
    }

    /// Raw editing owns only the main file. Sidecars and handwritten syntax are
    /// preserved; the expected original detects edits during validation/preparation.
    package func stageRawConfiguration(content: String, expectedContent: String,
                                       mutationPermit: ConfigurationOperationGate.Permit) async throws -> RawConfigurationWrite
    {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] _ in
            try await requireSessionEligibleConfiguration(content)
            let files = ["config": URL(fileURLWithPath: configurationPath)]
            let directory = URL(fileURLWithPath: configDirectory)
            try Task.checkCancellation()
            onWillStageConfigurationWrite?(content)
            let pending = try await performRuleFileOperation {
                try RecoverableRuleWrite.stage(files: files, contents: ["config": Data(content.utf8)],
                                               directory: directory, scope: .rawConfig,
                                               expectedBefore: ["config": Data(expectedContent.utf8)])
            }
            return RawConfigurationWrite(pending: pending)
        }
    }

    package func settleRawConfiguration(_ write: RawConfigurationWrite, commit: Bool,
                                        requireRuntimeRecovery: Bool = false,
                                        mutationPermit: ConfigurationOperationGate.Permit) async throws
    {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] _ in
            try await performRuleFileOperation {
                if commit { try RecoverableRuleWrite.commit(write.pending) }
                else { try RecoverableRuleWrite.rollback(write.pending) }
            }
            stateLock.withLock { currentConfiguration = nil }
            if commit { needsRecoveredRuntimeRefresh = false }
            else if requireRuntimeRecovery { needsRecoveredRuntimeRefresh = true }
        }
    }

    package struct AppKeymapWrite: Sendable {
        let expected: RuleBook.Revision
        let pending: RecoverableRuleWrite.PendingWrite
        let previousKeymaps: [AppKeymap]
        let keymaps: [AppKeymap]
        package let configuration: KanataConfiguration
        let store: AppKeymapStore
    }

    /// The generator and the include agree on these spellings. Canonical key
    /// names are for comparing owners, not for naming aliases in the file.
    nonisolated static func appAliasKeys(_ keymaps: [AppKeymap]) -> Set<String> {
        Set(keymaps.filter(\.mapping.isEnabled).flatMap { $0.overrides.map { $0.inputKey.lowercased() } })
    }

    /// Preview and save check the same intermediate app-only change before
    /// an import can replace collections. This step does not publish files.
    @MainActor
    func checkedAppChange(previous: [AppKeymap], keymaps: [AppKeymap], preferenceDefaults: UserDefaults) async throws -> (KanataConfiguration, String) {
        let duplicates = AppConfigGenerator.detectDuplicateKeys(in: keymaps)
        guard duplicates.isEmpty else { throw AppConfigError.duplicateKeys(duplicates: duplicates) }
        let appContent = AppConfigGenerator.generate(from: keymaps)
        let appKeys = Self.appAliasKeys(keymaps)
        let collections = await ruleCollectionStore.loadCollectionsDetailed()
        guard !collections.wasFullReset, collections.failedCollectionNames.isEmpty else {
            throw AppConfigError.validationFailed(errors: [String(localized: "Rule collections could not be read completely; repair them before saving app-specific rules")])
        }
        let rules = try await customRulesStore.loadForMutation()
        let leaderKeyPreference = persistedLeaderPreference(in: preferenceDefaults)
        // The CLI preview may predate another writer. Recheck newly claimed
        // aliases against the current owners under the same permit as the write.
        let owners = RuleBook.Owners(collections: collections.collections, currentLeader: leaderKeyPreference ?? .default, apps: keymaps)
        try owners.validateNewAppClaims(previous: previous, rules: rules)
        let persistedInputs = try await persistedGlobalRuleGenerationInputs(
            preferenceDefaults: preferenceDefaults
        )
        // Refuse a lossy regeneration, including manual edits to a generated file.
        // A generated header alone does not prove that the visual editor owns it.
        let previousKeys = Self.appAliasKeys(previous)
        let expected = try await generateConfiguration(
            ruleCollections: owners.collections, customRules: rules,
            appSpecificKeys: previousKeys, leaderKeyPreference: owners.leader,
            shortcutListGenerationInput: persistedInputs.shortcut,
            deviceGenerationInput: persistedInputs.device
        )
        for (name, content) in [("keypath.kbd", expected.content), ("keypath-apps.kbd", AppConfigGenerator.generate(from: previous))] {
            let url = URL(fileURLWithPath: configDirectory).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                let existing = try String(contentsOf: url, encoding: .utf8)
                var matches = name == "keypath.kbd"
                    ? matchesGlobalManagedContent(existing, expected: content)
                    : AppConfigGenerator.matchesManagedContent(existing, expected: content)
                // Older managed files were generated before Leader reconciliation.
                if !matches, name == "keypath.kbd", owners.leader != leaderKeyPreference || owners.collections != collections.collections {
                    let legacy = try await generateConfiguration(ruleCollections: collections.collections, customRules: rules,
                                                                 appSpecificKeys: previousKeys, leaderKeyPreference: leaderKeyPreference, shortcutListGenerationInput: persistedInputs.shortcut,
                                                                 deviceGenerationInput: persistedInputs.device)
                    matches = matchesGlobalManagedContent(existing, expected: legacy.content)
                }
                guard matches else {
                    throw AppConfigError
                        .validationFailed(
                            errors: [
                                String(
                                    localized: "Your configuration was preserved. The visual editor cannot safely reproduce \(name). App-specific editing requires an explicit conversion with a backup first."
                                )
                            ]
                        )
                }
            }
        }
        let configuration = try await generateConfiguration(
            ruleCollections: owners.collections, customRules: rules,
            appSpecificKeys: appKeys, leaderKeyPreference: owners.leader,
            shortcutListGenerationInput: persistedInputs.shortcut,
            deviceGenerationInput: persistedInputs.device
        )
        // Validate the exact new include with the new main config before either
        // replaces its committed file. The engine receives the normal include.
        guard appKeys.isEmpty || configuration.content.contains("(include keypath-apps.kbd)") else {
            throw AppConfigError.validationFailed(errors: [String(localized: "Generated app-specific include is missing; no files were changed")])
        }
        let validationContent = configuration.content.replacingOccurrences(of: "(include keypath-apps.kbd)", with: appContent)
        let validation = await validateConfiguration(validationContent)
        guard validation.isValid else { throw AppConfigError.validationFailed(errors: validation.errors) }
        return (configuration, appContent)
    }

    /// Called inside the existing save owner. No observers see the staged revision.
    @MainActor
    package func stageAppKeymapChange(
        store: AppKeymapStore,
        preferenceDefaults: UserDefaults = RecoverableRuleWrite.PreferenceDefaults.canonical,
        mutationPermit: ConfigurationOperationGate.Permit,
        mutate: @MainActor @Sendable (inout [AppKeymap]) throws -> Void
    ) async throws -> AppKeymapWrite {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] permit in
            try await recoverPendingRuleWrite(collectionStore: ruleCollectionStore, customStore: customRulesStore, mutationPermit: permit, preferenceDefaults: preferenceDefaults)
            try await recoverPendingAppKeymapWrite(store: store, mutationPermit: permit)
            let directory = URL(fileURLWithPath: configDirectory)
            let revision = try RuleBook.Revision(directory: directory, preferences: .init(preferenceDefaults))
            let files = await appKeymapWriteFiles(store: store)
            let before = try await snapshotRuleFiles(files)
            let previous = try await store.loadForMutation()
            var keymaps = previous
            try mutate(&keymaps)
            let (configuration, appContent) = try await checkedAppChange(previous: previous, keymaps: keymaps, preferenceDefaults: preferenceDefaults)
            let contents = try await ["config": Data(configuration.content.utf8),
                                      "appKeymaps": store.encodedKeymaps(keymaps),
                                      "appInclude": Data(appContent.utf8),
                                      "deviceTargetingManifest": Data(deviceTargetingRegion(from: configuration.content).utf8)]
            try Task.checkCancellation()
            onWillStageConfigurationWrite?(configuration.content)
            let pending = try await performRuleFileOperation {
                try revision.requireCurrent()
                let staged = try RecoverableRuleWrite.stage(files: files, contents: contents, directory: directory, scope: .appKeymaps, expectedBefore: before)
                do {
                    try revision.stagingAppFiles(contents).requireCurrent()
                } catch {
                    try RecoverableRuleWrite.rollback(staged)
                    throw error
                }
                return staged
            }
            return AppKeymapWrite(expected: revision.stagingAppFiles(contents), pending: pending, previousKeymaps: previous, keymaps: keymaps,
                                  configuration: configuration, store: store)
        }
    }

    /// The CLI's Karabiner import: add app shortcuts and write the source, the
    /// include and the main config together. The caller reloads the engine.
    @MainActor
    package func importKarabinerAppKeymaps(
        _ incoming: [AppKeymap], store: AppKeymapStore, mutationPermit: ConfigurationOperationGate.Permit
    ) async throws {
        let staged = try await stageAppKeymapChange(store: store, mutationPermit: mutationPermit) { current in
            try AppKeymapStore.importKarabinerKeymaps(incoming, into: &current)
        }
        do {
            let fingerprint = try Data(Self.generatedFingerprint(staged.configuration.content).utf8)
            try await settleAppKeymapWrite(staged, commit: true, mutationPermit: mutationPermit)
            didCommitCLIRules(staged.expected.published(fingerprint: fingerprint))
        } catch {
            try await settleAppKeymapWrite(staged, commit: false, mutationPermit: mutationPermit)
            throw error
        }
    }

    package func settleAppKeymapWrite(_ write: AppKeymapWrite, commit: Bool, mutationPermit: ConfigurationOperationGate.Permit) async throws {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] _ in
            try await performRuleFileOperation {
                if commit {
                    try write.expected.requireCurrent()
                    try RecoverableRuleWrite.commit(write.pending)
                } else { try RecoverableRuleWrite.rollback(write.pending) }
            }
            if commit {
                await write.store.publishCommittedKeymaps(write.keymaps)
                await publishSavedConfiguration(write.configuration)
            } else {
                stateLock.withLock { currentConfiguration = nil }
                await write.store.publishCommittedKeymaps(write.previousKeymaps)
            }
        }
    }

    package func recoverPendingAppKeymapWrite(store: AppKeymapStore? = nil, mutationPermit: ConfigurationOperationGate.Permit? = nil) async throws {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] _ in
            let resolvedStore = store ?? AppKeymapStore(fileURL: URL(fileURLWithPath: configDirectory).appendingPathComponent("AppKeymaps.json"))
            let files = await appKeymapWriteFiles(store: resolvedStore)
            let directory = URL(fileURLWithPath: configDirectory)
            let recovered = try await performRuleFileOperation {
                try RecoverableRuleWrite.recover(files: files, directory: directory, scope: .appKeymaps)
            }
            if recovered {
                stateLock.withLock { currentConfiguration = nil }
                needsRecoveredRuntimeRefresh = true
                await resolvedStore.invalidateCache()
                if await AppKeymapStore.shared.persistenceURL.standardizedFileURL == resolvedStore.persistenceURL.standardizedFileURL {
                    await AppKeymapStore.shared.invalidateCache()
                }
            }
        }
    }

    /// Recovery can remove its journal before an editor rejects/cancels its next
    /// candidate. Keep runtime recovery required until an existing reload owner
    /// accepts or defers it. A later save owner can retry using this same service.
    @MainActor
    package func applyRecoveredRuntimeIfNeeded(
        mutationPermit: ConfigurationOperationGate.Permit,
        reloadHandler: (() async -> ReloadResult)?
    ) async throws -> ReloadResult? {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] _ in
            guard needsRecoveredRuntimeRefresh, !needsRecoveredDeviceRuntimeRestart, let reloadHandler else { return nil }
            let result = await Task { @MainActor in await reloadHandler() }.value
            guard result.disposition == .applied || result.disposition == .pending else {
                throw KeyPathError.configuration(.loadFailed(reason: String(localized: "Recovered files could not be applied: \(result.errorMessage ?? "keyboard service rejected recovery")")))
            }
            needsRecoveredRuntimeRefresh = false
            return result
        }
    }

    /// Device targeting changes require a daemon restart: a TCP config reload
    /// does not replace the active device-grab set. The caller owns restart
    /// sequencing, then clears this retained recovery obligation.
    package func applyRecoveredDeviceRuntimeRestartIfNeeded(
        mutationPermit: ConfigurationOperationGate.Permit? = nil,
        restartHandler: () async -> Bool
    ) async throws -> Bool {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] _ in
            guard needsRecoveredDeviceRuntimeRestart else { return false }
            guard await restartHandler() else {
                throw KeyPathError.configuration(.loadFailed(reason: String(localized: "Recovered device targeting could not be restarted")))
            }
            needsRecoveredDeviceRuntimeRestart = false
            needsRecoveredRuntimeRefresh = false
            return true
        }
    }

    private func appKeymapWriteFiles(store: AppKeymapStore) async -> [String: URL] {
        await ["config": URL(fileURLWithPath: configurationPath),
               "appKeymaps": store.persistenceURL,
               "appInclude": URL(fileURLWithPath: configDirectory).appendingPathComponent("keypath-apps.kbd"),
               "deviceTargetingManifest": deviceTargetingManifestURL]
    }

    private func ruleWriteFiles(collectionStore: RuleCollectionStore, customStore: CustomRulesStore) async -> [String: URL] {
        await [
            "config": URL(fileURLWithPath: configurationPath),
            "collections": collectionStore.persistenceURL,
            "customRules": customStore.persistenceURL,
            "deviceTargetingManifest": deviceTargetingManifestURL
        ]
    }

    private func performRuleFileOperation<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do { try continuation.resume(returning: operation()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func preparedConfiguration(
        ruleCollections: [RuleCollection], customRules: [CustomRule],
        leaderKeyPreference: LeaderKeyPreference? = nil,
        shortcutListGenerationInput: ShortcutListGenerationInput? = nil,
        deviceGenerationInput: DeviceGenerationInput? = nil,
        preferenceDefaults: UserDefaults? = nil
    ) async throws -> KanataConfiguration {
        let newConfig = try await generateConfiguration(
            ruleCollections: ruleCollections, customRules: customRules,
            leaderKeyPreference: leaderKeyPreference,
            shortcutListGenerationInput: shortcutListGenerationInput,
            deviceGenerationInput: deviceGenerationInput,
            preferenceDefaults: preferenceDefaults
        )
        let validation = await validateConfiguration(newConfig.content)
        guard validation.isValid else {
            throw KeyPathError.configuration(.validationFailed(errors: validation.errors))
        }
        return newConfig
    }

    @MainActor
    package func checkPackPreview(collectionStore: RuleCollectionStore, customStore: CustomRulesStore, preferenceDefaults: UserDefaults) async throws {
        let inputs = try await persistedGlobalRuleGenerationInputs(preferenceDefaults: preferenceDefaults)
        try await ensureExistingGlobalConfigurationIsReproducible(collectionStore: collectionStore, customStore: customStore,
                                                                  preferenceDefaults: preferenceDefaults, inputs: inputs)
    }

    /// Global edits regenerate the main file from collection-backed sources.
    /// Refuse before staging any source or configuration file when the committed
    /// main file cannot be reproduced from the previously committed inputs.
    /// This gives collection, mapper, and standalone regeneration the same
    /// handwritten-file preservation contract as app-specific editing.
    private func ensureExistingGlobalConfigurationIsReproducible(
        collectionStore: RuleCollectionStore,
        customStore: CustomRulesStore,
        preferenceDefaults: UserDefaults?,
        inputs: GlobalRuleGenerationInputs
    ) async throws {
        let configURL = URL(fileURLWithPath: configurationPath)
        guard FileManager.default.fileExists(atPath: configURL.path) else { return }
        let existing = try String(contentsOf: configURL, encoding: .utf8)
        // A cached read can contain handwritten content. Only committed
        // generation inputs can establish managed ownership of an existing file.
        // A missing collection store is the first-write/bootstrap migration
        // case: there is no committed global input set to reproduce yet.
        // Once collections exist, every global writer must preserve a main file
        // it cannot reconstruct from that prior revision.
        let collectionURL = await collectionStore.persistenceURL
        guard FileManager.default.fileExists(atPath: collectionURL.path) else {
            try verifySequenceSourceWithoutStores()
            return
        }

        let persistedCollections = try await collectionStore.loadForMutation()
        let persistedRules = try await customStore.loadForMutation()
        let expected = try await generateConfiguration(
            ruleCollections: persistedCollections,
            customRules: persistedRules,
            appSpecificKeys: inputs.appSpecificKeys,
            leaderKeyPreference: persistedLeaderPreference(in: preferenceDefaults),
            shortcutListGenerationInput: inputs.shortcut,
            deviceGenerationInput: inputs.device
        )
        guard matchesGlobalManagedContent(existing, expected: expected.content) else {
            throw AppConfigError
                .validationFailed(
                    errors: [
                        String(localized: "Your configuration was preserved. The visual editor cannot safely reproduce keypath.kbd. Convert it explicitly with a backup before editing global rules.")
                    ]
                )
        }
    }

    /// Device enumeration is live runtime evidence, not a durable generation
    /// input. A connect/disconnect can legitimately change the device-name
    /// directives between app launches. We tolerate that only when the exact
    /// existing directives equal the sidecar snapshot written with the prior
    /// managed transaction; arbitrary handwritten directives are never erased.
    private func matchesGlobalManagedContent(_ existing: String, expected: String) -> Bool {
        if AppConfigGenerator.matchesManagedContent(existing, expected: expected) { return true }
        if isUnchangedSinceManagedWrite(existing) { return true }
        guard let manifest = try? String(contentsOf: deviceTargetingManifestURL, encoding: .utf8),
              manifest == deviceTargetingRegion(from: existing)
        else { return false }
        return AppConfigGenerator.matchesManagedContent(
            removingDynamicDeviceTargeting(from: existing),
            expected: removingDynamicDeviceTargeting(from: expected)
        )
    }

    // MARK: - Managed write fingerprint

    /// A file KeyPath wrote itself stays reproducible across generator changes:
    /// each committed write records a fingerprint of the generated portion.
    /// A handwritten sequence suffix is carried forward separately. Without this,
    /// any change to the generator's output made every upgrader's next global save
    /// fail the byte-for-byte comparison against the new generator.
    ///
    /// Files written before fingerprints existed have none. Those that still open
    /// with the generator's preamble are accepted once, as they were before this check
    /// existed; the pre-edit backup taken before every rule write keeps a copy, and
    /// the write records a fingerprint so later hand edits are protected. A file
    /// without the preamble is never treated as managed.
    private func isUnchangedSinceManagedWrite(_ existing: String) -> Bool {
        if let recorded = try? String(contentsOf: managedConfigFingerprintURL, encoding: .utf8) {
            return recorded == (try? Self.generatedFingerprint(existing))
        }
        // The preamble cannot prove ownership of handwritten activators or
        // their dependencies. Require a match against the committed sources.
        return Self.hasGeneratedPreamble(existing) && (try? HandwrittenSequences.read(existing).containsDefinitions) == false
    }

    /// The command's validation receipt covers the editable sources too.
    /// Applying a newer file set would reload an unreviewed configuration.
    private var validatedCLIConfig: RuleBook.Revision?
    private(set) var verifiedLegacyFingerprint: Data?

    package func requireValidatedSources() throws {
        try validatedCLIConfig?.requireCommitted()
    }

    func clearLegacyProof() {
        verifiedLegacyFingerprint = nil
    }

    func didCommitCLIRules(_ revision: RuleBook.Revision) {
        validatedCLIConfig = revision
        verifiedLegacyFingerprint = nil
    }

    package func verifyCLIEditSource(expected: String?, revision: RuleBook.Revision, standaloneApply: Bool = false) throws {
        try revision.requireCurrent()
        verifiedLegacyFingerprint = nil
        try checkCLIEditSource(expected: expected, standaloneApply: standaloneApply)
        validatedCLIConfig = revision
    }

    private func checkCLIEditSource(expected: String?, standaloneApply: Bool) throws {
        let bytes: Data
        do { bytes = try Data(contentsOf: URL(fileURLWithPath: configurationPath)) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return
        }
        guard let existing = String(data: bytes, encoding: .utf8) else { throw HandwrittenSequences.unsafeWrite }
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        let manual = try HandwrittenSequences.read(existing)
        if manual.containsDefinitions, manual.managedPrefix.isEmpty { return }
        let proof = try Self.generatedFingerprint(existing)
        if FileManager.default.fileExists(atPath: managedConfigFingerprintURL.path) {
            // After a crash the app may have committed the generated file
            // before publishing its proof. Only standalone apply may repair
            // it, after reproducing the entire managed content from disk.
            if standaloneApply, let expected, AppConfigGenerator.matchesManagedContent(existing, expected: expected) { return }
            guard (try? Data(contentsOf: managedConfigFingerprintURL)) == Data(proof.utf8) else {
                throw EnsureValidationError(
                    message: "Your configuration was preserved. KeyPath cannot safely reproduce keypath.kbd with its saved fingerprint. Restore the matching files before editing."
                )
            }
            return
        } else if let expected, AppConfigGenerator.matchesManagedContent(existing, expected: expected) {
            verifiedLegacyFingerprint = Data(proof.utf8)
            return
        }
        throw AppConfigError.validationFailed(errors: [
            String(localized: "Your configuration was preserved. The visual editor cannot safely reproduce keypath.kbd. Convert it explicitly with a backup before editing global rules.")
        ])
    }

    package func verifySequenceSourceWithoutStores() throws {
        let sequences = try loadPreservedSequences()
        guard sequences.managedPrefix.isEmpty || isUnchangedSinceManagedWrite(sequences.source.base) else {
            throw HandwrittenSequences.unsafeWrite
        }
    }

    /// The generator's opening lines: its header, then the enabled-rules summary
    /// (written since May 2026). The header line alone is not enough: people
    /// edit generated files and keep it.
    package nonisolated static func hasGeneratedPreamble(_ content: String) -> Bool {
        let lines = content.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        return lines.count >= 2
            && lines[0] + "\n" == KanataConfiguration.managedHeader
            && lines[1].hasPrefix(";; Enabled: ")
    }

    private static func generatedFingerprint(_ content: String) throws -> String {
        let sequences = try HandwrittenSequences.read(content)
        return KanataConfiguration.managedFingerprint(sequences.source.isEmpty ? content : String(sequences.managedPrefix))
    }

    private func recordManagedConfigFingerprint(_ content: String) {
        do {
            try Data(Self.generatedFingerprint(content).utf8).write(to: managedConfigFingerprintURL, options: .atomic)
        } catch {
            // Best effort: without it the next save falls back to regenerating and comparing.
            AppLogger.shared.log("⚠️ [ConfigService] Could not record config fingerprint: \(error.localizedDescription)")
        }
    }

    var managedConfigFingerprintURL: URL {
        URL(fileURLWithPath: configDirectory).appendingPathComponent("keypath-config.fingerprint")
    }

    private var deviceTargetingManifestURL: URL {
        URL(fileURLWithPath: configDirectory).appendingPathComponent("keypath-device-targeting.manifest")
    }

    /// Capture exactly the emitted device directive blocks. The durable
    /// snapshot is proof that a changed runtime device list is ours to replace.
    private func deviceTargetingRegion(from content: String) -> String {
        var capturing = false
        return content.components(separatedBy: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("macos-dev-names-include (") || trimmed.hasPrefix("macos-dev-names-exclude (") {
                capturing = true
                return line
            }
            if capturing {
                if trimmed == ")" { capturing = false }
                return line
            }
            return nil
        }.joined(separator: "\n")
    }

    private func removingDynamicDeviceTargeting(from content: String) -> String {
        var skippingDeviceNames = false
        return content.components(separatedBy: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("macos-dev-names-include (") || trimmed.hasPrefix("macos-dev-names-exclude (") {
                skippingDeviceNames = true
                return nil
            }
            if skippingDeviceNames {
                if trimmed == ")" { skippingDeviceNames = false }
                return nil
            }
            if trimmed == ";; Only remap selected keyboards (user device selection)." ||
                trimmed == ";; All keyboards disabled by user — remap nothing." ||
                trimmed == ";; Avoid grabbing VirtualHID output keyboard(s); prevents feedback loops."
            {
                return nil
            }
            return line
        }.joined(separator: "\n")
    }

    private struct GlobalRuleGenerationInputs {
        let shortcut: ShortcutListGenerationInput
        let device: DeviceGenerationInput
        let appSpecificKeys: Set<String>
    }

    private func persistedGlobalRuleGenerationInputs(
        preferenceDefaults: UserDefaults?
    ) async throws -> GlobalRuleGenerationInputs {
        let defaults = preferenceDefaults ?? RecoverableRuleWrite.PreferenceDefaults.canonical
        let shortcut = ShortcutListGenerationInput(persistedIn: defaults)
        let selections = try await deviceSelectionStore.loadForMutation()
        let appKeymapStore = AppKeymapStore(
            fileURL: URL(fileURLWithPath: configDirectory).appendingPathComponent("AppKeymaps.json")
        )
        let appKeymaps = try await appKeymapStore.loadForMutation()
        return await GlobalRuleGenerationInputs(
            shortcut: shortcut,
            device: deviceSelectionStore.generationInput(for: selections),
            appSpecificKeys: Self.appAliasKeys(appKeymaps)
        )
    }

    @MainActor
    private func persistedLeaderPreference(in defaults: UserDefaults?) -> LeaderKeyPreference? {
        guard let defaults else { return nil }
        return LeaderKeyPreference(persistedData: defaults.data(forKey: RecoverableRuleWrite.PreferenceRole.leader.key))
    }

    private func publishSavedConfiguration(_ newConfig: KanataConfiguration, fingerprintRecorded: Bool = false) async {
        setCurrentConfiguration(newConfig)
        if !fingerprintRecorded { recordManagedConfigFingerprint(newConfig.content) }
        let snapshot = observersSnapshot()
        let tasks = snapshot.map { observer in
            Task { @MainActor in await observer(newConfig) }
        }
        for task in tasks {
            await task.value
        }
        AppLogger.shared.log("✅ [ConfigService] Configuration saved with \(newConfig.keyMappings.count) mappings")
    }

    /// Generate a Kanata configuration from rule stores without writing it.
    package func generateConfiguration(
        ruleCollections: [RuleCollection],
        customRules: [CustomRule] = [],
        appSpecificKeys: Set<String>? = nil,
        leaderKeyPreference: LeaderKeyPreference? = nil,
        shortcutListGenerationInput: ShortcutListGenerationInput? = nil,
        deviceGenerationInput: DeviceGenerationInput? = nil,
        preferenceDefaults: UserDefaults? = nil
    ) async throws -> KanataConfiguration {
        let generationInputs: GlobalRuleGenerationInputs
        if let appSpecificKeys, let shortcutListGenerationInput, let deviceGenerationInput {
            generationInputs = .init(shortcut: shortcutListGenerationInput, device: deviceGenerationInput, appSpecificKeys: appSpecificKeys)
        } else {
            let persisted = try await persistedGlobalRuleGenerationInputs(preferenceDefaults: preferenceDefaults)
            generationInputs = .init(
                shortcut: shortcutListGenerationInput ?? persisted.shortcut,
                device: deviceGenerationInput ?? persisted.device,
                appSpecificKeys: appSpecificKeys ?? persisted.appSpecificKeys
            )
        }

        // Custom rules come first so they take priority over preset collections
        let customRuleCollections = customRules.asRuleCollections()
        AppLogger.shared.log("🔧 [ConfigService] Converting \(customRules.count) custom rules to \(customRuleCollections.count) collections")
        for (i, coll) in customRuleCollections.enumerated() {
            let mappingStrs = coll.mappings.map { "'\($0.input)' → '\($0.action.kanataOutput)'" }.joined(separator: ", ")
            AppLogger.shared.log("🔧 [ConfigService]   Custom collection \(i): '\(coll.name)' (enabled: \(coll.isEnabled), layer: \(coll.targetLayer)) mappings: [\(mappingStrs)]")
        }
        let allCollections = customRuleCollections + ruleCollections
        // Neovim Terminal is an app-scoped educational reference and should not
        // emit global deflayer mappings that conflict with regular nav rules.
        let collectionsForConfig = allCollections.filter {
            $0.id != RuleCollectionIdentifier.neovimTerminal
        }
        if collectionsForConfig.count != allCollections.count {
            AppLogger.shared.log(
                "🔧 [ConfigService] Excluding Neovim Terminal reference mappings from generated config"
            )
        }

        // Resolve the leader before checking conflicts; it participates in admission.
        let leaderKeyPref = leaderKeyPreference
            ?? persistedLeaderPreference(in: preferenceDefaults)
            ?? fallbackLeaderPreference?()
            ?? persistedLeaderPreference(in: RecoverableRuleWrite.PreferenceDefaults.canonical)
            ?? .default

        // Admission before deduplication: two intentional claims on one slot are
        // refused here, so `dedupe` below never resolves one in silence (ADR-039 §1).
        let conflicts = AdmissionEngine.mappingConflicts(in: collectionsForConfig, leaderKey: leaderKeyPref)
        if !conflicts.isEmpty {
            AppLogger.shared.log(
                "⚠️ [ConfigService] Mapping conflicts detected: \(conflicts.map(\.description).joined(separator: "; "))"
            )
            throw KeyPathError.configuration(.mappingConflicts(conflicts: conflicts))
        }
        AppLogger.shared.debug("✅ [ConfigService] No mapping conflicts detected")

        // After admission, so whether a key is free never depends on which app is running.
        let combinedCollections = RuleCollectionDeduplicator.dedupe(
            WindowManagerMenu.filling(collectionsForConfig, with: windowManagerMenu)
        )
        let mappings = combinedCollections.enabledMappings()
        let preservedChordGroups = loadPreservedChordGroups()
        try KanataConfiguration.validateSequences(combinedCollections, leader: leaderKeyPref, appSpecificKeys: generationInputs.appSpecificKeys)
        let preservedSequences = try loadPreservedSequences()

        let layoutID = LayoutPreferences.selectedID(in: preferenceDefaults)
        let inputs = KanataGenerationInputs(
            leaderKeyPreference: leaderKeyPref,
            navActivationMode: generationInputs.shortcut.triggerMode,
            navHoldDelayMs: generationInputs.shortcut.holdDelayMs,
            deviceGenerationInput: generationInputs.device,
            chordGroups: preservedChordGroups,
            sequences: preservedSequences,
            appSpecificKeys: generationInputs.appSpecificKeys,
            physicalLayout: PhysicalLayout.find(id: layoutID) ?? .macBookUS
        )
        let configContent = KanataConfiguration.generateFromCollections(combinedCollections, inputs: inputs)

        return KanataConfiguration(
            content: configContent,
            keyMappings: mappings,
            lastModified: Date(),
            path: configurationPath,
            chordGroups: preservedChordGroups,
            sequences: KanataDefseqParser.parseSequences(from: configContent)
        )
    }

    /// Strip managed-repeat directives that the runtime supports but `kanata --check` doesn't.
    package static func stripManagedRepeatForValidation(_ config: String) -> String {
        var lines = config.components(separatedBy: "\n")

        // Remove managed-repeat* lines from defcfg
        lines = lines.filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("managed-repeat")
        }

        // Remove (defrepeat ...) block
        var result: [String] = []
        var inDefrepeat = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("(defrepeat") {
                inDefrepeat = true
                continue
            }
            if inDefrepeat {
                if trimmed == ")" { inDefrepeat = false }
                continue
            }
            result.append(line)
        }
        return result.joined(separator: "\n")
    }

    /// Save configuration with key mappings (legacy helper)
    public func saveConfiguration(keyMappings: [KeyMapping]) async throws {
        let collections = [RuleCollection].collection(
            named: "Custom Mappings",
            mappings: keyMappings,
            category: .custom
        )
        try await saveConfiguration(ruleCollections: collections)
    }

    /// Save configuration with specific input/output mapping
    public func saveConfiguration(input: String, output: String) async throws {
        let keyMapping = KeyMapping(input: input, action: .keystroke(key: output))
        try await saveConfiguration(keyMappings: [keyMapping])
    }

    /// Write raw configuration content to file (for restoration/repair)
    public func writeConfigurationContent(_ content: String) async throws {
        try await writeConfigurationContent(content, mutationPermit: nil)
    }

    package func writeConfigurationContent(_ content: String, mutationPermit: ConfigurationOperationGate.Permit?) async throws {
        try await operationGate.withOperation(using: mutationPermit) { @MainActor [self] _ in
            try await writeFileAsync(string: content, to: configurationPath)
            // Update current configuration
            let newConfig = try validate(content: content)
            setCurrentConfiguration(newConfig)
        }
    }

    // MARK: - Backup and Recovery

    /// Backs up a failed config and applies safe default, returning backup path
    public func backupFailedConfigAndApplySafe(failedConfig: String, mappings: [KeyMapping])
        async throws
        -> String
    {
        try await operationGate.withOperation { @MainActor [self] _ in
            AppLogger.shared.log("🛡️ [Config] Backing up failed config and applying safe default")

            // Create backup directory if it doesn't exist
            let backupDir = "\(configDirectory)/backups"
            let backupDirURL = URL(fileURLWithPath: backupDir)
            try Foundation.FileManager().createDirectory(at: backupDirURL, withIntermediateDirectories: true)

            // Create timestamped backup filename
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let timestamp = formatter.string(from: Date())

            let backupPath = "\(backupDir)/failed_config_\(timestamp).kbd"
            let backupURL = URL(fileURLWithPath: backupPath)

            // Write the failed config to backup
            let backupContent = """
            ;; FAILED CONFIG - AUTOMATICALLY BACKED UP
            ;; Timestamp: \(timestamp)
            ;; Errors: \(mappings.count) mapping(s) could not be applied

            \(failedConfig)
            """
            try await writeFileURLAsync(string: backupContent, to: backupURL)

            AppLogger.shared.log("💾 [Config] Failed config backed up to: \(backupPath)")

            // Apply safe default config using the standard generator
            let safeConfig = KanataConfiguration.generateFromMappings(mappings)

            let configURL = URL(fileURLWithPath: configurationPath)
            try await writeFileURLAsync(string: safeConfig, to: configURL)

            AppLogger.shared.log("✅ [Config] Safe default config applied")

            // Update current configuration
            setCurrentConfiguration(
                KanataConfiguration(
                    content: safeConfig,
                    keyMappings: [KeyMapping(input: "caps", action: .keystroke(key: "escape"))],
                    lastModified: Date(),
                    path: configurationPath
                )
            )

            return backupPath
        }
    }

    /// Read the current config file content as a string
    public func readCurrentConfig() async throws -> String {
        try await readFileAsync(path: configurationPath)
    }
}

// MARK: - Private helpers (I/O and state)

extension ConfigurationService {
    func withLockedCurrentConfig() -> KanataConfiguration? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentConfiguration?.configuration
    }

    func loadPreservedChordGroups() -> [ChordGroupConfig] {
        let content: String
        if let current = withLockedCurrentConfig(), !current.chordGroups.isEmpty {
            content = current.content
        } else if let saved = try? String(contentsOfFile: configurationPath, encoding: .utf8) {
            content = saved
        } else {
            return []
        }

        // The generated UI section is last. Only manual definitions carry over.
        if content.hasPrefix(KanataConfiguration.managedHeader),
           let section = content.range(of: "\n\(KanataConfiguration.uiChordGroupsHeading)\n")
        {
            return KanataDefchordsParser.parseGroups(from: String(content[..<section.lowerBound]))
        }
        return KanataDefchordsParser.parseGroups(from: content)
    }

    /// The disk revision is authoritative, even if every sequence has been
    /// deleted since the last reload. Never restore a path from the UI cache.
    func loadPreservedSequences() throws -> HandwrittenSequences {
        guard FileManager.default.fileExists(atPath: configurationPath) else { return .empty }
        let content = try String(contentsOfFile: configurationPath, encoding: .utf8)
        if content.contains("(include keypath-apps.kbd)") {
            let apps = URL(fileURLWithPath: configDirectory).appendingPathComponent("keypath-apps.kbd")
            if FileManager.default.fileExists(atPath: apps.path) {
                let include = try String(contentsOf: apps, encoding: .utf8)
                if try HandwrittenSequences.read(include).containsDefinitions {
                    throw HandwrittenSequences.unsafeWrite
                }
            }
        }
        return try HandwrittenSequences.read(content)
    }

    func setCurrentConfiguration(_ config: KanataConfiguration, reloadedContentHash: String? = nil) {
        stateLock.withLock {
            currentConfiguration = CachedConfiguration(configuration: config, reloadedContentHash: reloadedContentHash)
        }
    }

    func observersSnapshot() -> [@Sendable (Config) async -> Void] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return Array(observers.values)
    }

    func readFileAsync(path: String) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            ioQueue.async {
                do {
                    let content = try String(contentsOfFile: path, encoding: .utf8)
                    cont.resume(returning: content)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func writeFileAsync(string: String, to path: String) async throws {
        // SAFETY: Prevent writing empty config files - this is a critical guard
        // against bugs that could wipe the user's config
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            AppLogger.shared.errorUnlessQuietTest("🛑 [ConfigService] BLOCKED: Attempted to write empty content to \(path)")
            throw KeyPathError.configuration(.invalidFormat(reason: String(localized: "Cannot write empty configuration")))
        }

        // Additional safety: config files must have minimum required structure
        if path.hasSuffix(".kbd") {
            guard trimmed.contains("defsrc") || trimmed.contains("deflayer") else {
                AppLogger.shared.errorUnlessQuietTest("🛑 [ConfigService] BLOCKED: Config missing required defsrc/deflayer: \(path)")
                throw KeyPathError.configuration(.invalidFormat(reason: String(localized: "Configuration missing required defsrc or deflayer block")))
            }
        }

        if URL(fileURLWithPath: path).standardizedFileURL == URL(fileURLWithPath: configurationPath).standardizedFileURL {
            try await requireSessionEligibleConfiguration(string)
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            ioQueue.async {
                do {
                    // Ensure the parent directory exists. An atomic write creates
                    // its temp file in the target directory, so a missing dir
                    // fails with ENOENT. Relying on ~/.config/keypath
                    // pre-existing is what made concurrent runs (a peer process
                    // removing/recreating the shared dir mid-write) fail with
                    // "could not enable associated rule collection". Idempotent.
                    let dir = (path as NSString).deletingLastPathComponent
                    if !dir.isEmpty {
                        try FileManager.default.createDirectory(
                            atPath: dir, withIntermediateDirectories: true
                        )
                    }
                    try string.write(toFile: path, atomically: true, encoding: .utf8)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func writeFileURLAsync(string: String, to url: URL) async throws {
        if url.standardizedFileURL == URL(fileURLWithPath: configurationPath).standardizedFileURL {
            try await requireSessionEligibleConfiguration(string)
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            ioQueue.async {
                do {
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(), withIntermediateDirectories: true
                    )
                    try string.write(to: url, atomically: true, encoding: .utf8)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func createDirectoryAsync(path: String) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            ioQueue.async {
                do {
                    let fileManager = Foundation.FileManager()
                    // Only the KeyPath folder itself, not ~/.config if this created it,
                    // and never a folder with another name. Creating it private leaves
                    // no moment when it is readable by others.
                    let isKeyPathFolder = (path as NSString).lastPathComponent == "keypath"
                    if isKeyPathFolder, !fileManager.fileExists(atPath: path) {
                        try fileManager.createDirectory(
                            atPath: (path as NSString).deletingLastPathComponent,
                            withIntermediateDirectories: true,
                            attributes: nil
                        )
                        try fileManager.createDirectory(
                            atPath: path,
                            withIntermediateDirectories: false,
                            attributes: [.posixPermissions: 0o700]
                        )
                    } else {
                        try fileManager.createDirectory(
                            atPath: path,
                            withIntermediateDirectories: true,
                            attributes: nil
                        )
                    }
                    if isKeyPathFolder {
                        DurableRuleFile.restrictToOwner(directory: path)
                    }
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    package func fileExistsAsync(path: String) async -> Bool {
        await withCheckedContinuation { cont in
            ioQueue.async {
                cont.resume(returning: Foundation.FileManager().fileExists(atPath: path))
            }
        }
    }

    /// True when the file is 0 bytes or contains only whitespace.
    ///
    /// Deliberately conservative: an unreadable or non-UTF-8 file returns
    /// false — callers use this to decide whether to REPLACE the file with a
    /// default, and a transient read failure or odd encoding must never cause
    /// a user's hand-edited config to be overwritten.
    func fileIsEffectivelyEmptyAsync(path: String) async -> Bool {
        await withCheckedContinuation { cont in
            ioQueue.async {
                let fm = Foundation.FileManager()
                guard let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? UInt64 else {
                    cont.resume(returning: false)
                    return
                }
                if size == 0 {
                    cont.resume(returning: true)
                    return
                }
                guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
                    cont.resume(returning: false)
                    return
                }
                cont.resume(
                    returning: contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
    }
}

extension LayoutPreferences {
    static func selectedID(in defaults: UserDefaults?) -> String {
        (defaults ?? RecoverableRuleWrite.PreferenceDefaults.canonical).string(forKey: layoutIdKey) ?? defaultLayoutId
    }
}
