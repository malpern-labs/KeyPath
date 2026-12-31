import Darwin
import Foundation
import KeyPathCore
import KeyPathRulesCore

public struct ConfigFacade: Sendable {
    private var operation: CLIConfigurationOperation?
    private var controlSocketPath = RuntimeControl.socketURL.path
    private let configDirectory: String
    private let ruleCollectionLoader: @Sendable () async -> [RuleCollection]
    private let customRuleLoader: @Sendable () async -> [CustomRule]
    private let preferenceDefaultsOverride: RecoverableRuleWrite.PreferenceDefaults?
    private let reloadHandler: (@Sendable () async -> Bool)?

    public init(configDirectory: String = KeyPathConstants.Config.directory) {
        self.configDirectory = configDirectory
        let directory = URL(fileURLWithPath: configDirectory, isDirectory: true)
        let collectionStore = RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json"))
        let customStore = CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))
        ruleCollectionLoader = { await collectionStore.loadCollections() }
        customRuleLoader = { await customStore.loadRules() }
        preferenceDefaultsOverride = nil
        reloadHandler = nil
    }

    init(
        configDirectory: String,
        ruleCollectionLoader: @escaping @Sendable () async -> [RuleCollection],
        customRuleLoader: @escaping @Sendable () async -> [CustomRule],
        preferenceDefaults: UserDefaults? = nil,
        reloadHandler: (@Sendable () async -> Bool)? = nil,
        operation: CLIConfigurationOperation? = nil
    ) {
        self.operation = operation
        self.configDirectory = configDirectory
        self.ruleCollectionLoader = ruleCollectionLoader
        self.customRuleLoader = customRuleLoader
        preferenceDefaultsOverride = preferenceDefaults.map(RecoverableRuleWrite.PreferenceDefaults.init)
        self.reloadHandler = reloadHandler
    }

    init(operation: CLIConfigurationOperation) {
        self.init(configDirectory: operation.directory)
        self.operation = operation
    }

    /// An owned fake app endpoint, without changing routing for other facades.
    init(appControlSocketPath: String) {
        self.init()
        controlSocketPath = appControlSocketPath
    }

    // MARK: - Configuration

    @MainActor
    public func currentConfig() async -> String {
        let service = ConfigurationService(configDirectory: configDirectory)
        let config = await service.current()
        return config.content
    }

    @MainActor
    public func validateConfig() async -> CLIValidationResult {
        let service = ConfigurationService(configDirectory: configDirectory)
        let config = await service.current()
        if config.content.isEmpty {
            return CLIValidationResult(isValid: false, errors: ["No configuration generated yet. Run 'keypath-cli config apply' first."])
        }
        let result = await service.validateConfiguration(config.content)
        return CLIValidationResult(isValid: result.isValid, errors: result.errors)
    }

    // MARK: - Apply

    public func applyConfiguration(dryRun: Bool = false) async throws -> CLIApplyResult {
        let service: ConfigurationService = if let operation { operation.service }
        else { await MainActor.run { ConfigurationService(configDirectory: configDirectory) } }
        return try await service.operationGate.withOperation(using: operation?.permit) { permit in
            try await applyConfiguration(dryRun: dryRun, service: service, permit: permit)
        }
    }

    /// Finish or undo a rule write that was interrupted, before a command reads
    /// or saves rules. A preview refuses instead, because it must not write. An
    /// interrupted device or app rule change is left for KeyPath, which finishes it
    /// with steps a rule edit does not have, such as an engine restart.
    public func recoverInterruptedWrite(dryRun: Bool = false) async throws {
        let service: ConfigurationService = if let operation { operation.service }
        else { await MainActor.run { ConfigurationService(configDirectory: configDirectory) } }
        try await service.operationGate.withOperation(using: operation?.permit) { permit in
            try requireNoPendingRecovery(in: [.deviceRules, .appKeymaps], Self.openKeyPath + " Nothing was saved.")
            try await recoverInterruptedWrite(dryRun: dryRun, service: service, permit: permit)
        }
    }

    private func recoverInterruptedWrite(
        dryRun: Bool, service: ConfigurationService, permit: ConfigurationOperationGate.Permit
    ) async throws {
        // Recovered device targeting needs an engine restart, which only KeyPath does.
        // A reload here would report success with the old targeting still running.
        try requireNoPendingRecovery(in: [.deviceRules], Self.openKeyPath + " The config was not applied.")
        if dryRun {
            // Recovery can restore files and defaults and reload the running engine.
            // Refuse an ambiguous preview instead of doing those writes under --dry-run.
            try requireNoPendingRecovery(
                in: [.rules, .appKeymaps, .packRules, .rawConfig],
                "Configuration recovery is pending. Run a normal apply before previewing; dry run left existing files and settings unchanged."
            )
        } else {
            try await service.recoverPendingRuleWrite(
                mutationPermit: permit,
                preferenceDefaults: preferenceDefaults
            )
            _ = try await service.applyRecoveredRuntimeIfNeeded(
                mutationPermit: permit,
                reloadHandler: { await reloadResult() }
            )
        }
    }

    private func applyConfiguration(
        dryRun: Bool, service: ConfigurationService, permit: ConfigurationOperationGate.Permit
    ) async throws -> CLIApplyResult {
        try await recoverInterruptedWrite(dryRun: dryRun, service: service, permit: permit)
        let collections = await ruleCollectionLoader()
        let customRules = await customRuleLoader()
        let enabledCount = collections.filter(\.isEnabled).count

        // Reconcile the leader key from the Leader Key collection's explicit `selectedOutput`
        // before generating config. Config generation (ConfigurationService →
        // KanataConfiguration) derives the primary leader binding from `leaderKeyPreference`
        // AND emits a `;; Input:` binding per collection activator — the standalone CLI kept
        // neither in sync with the collection, so `keypath-cli collection`/JSON edits to
        // `selectedOutput` were silently ignored by `keypath-cli config apply`. Reconcile both, mirroring
        // the in-process reconcile the app does on load (RuleCollectionsManager). See #889.
        let previousData = preferenceDefaults.data(forKey: RecoverableRuleWrite.PreferenceRole.leader.key)
        let current = LeaderKeyPreference(persistedData: previousData)
        let (reconciledCollections, reconcile) = LeaderKeyPreference.reconciledForGeneration(collections, current: current)
        if let reconcile {
            AppLogger.shared.log(
                "🔑 [ConfigFacade] Reconciling leader key from collection selectedOutput: '\(reconcile.key)' (was '\(current.key)')"
            )
        }

        if dryRun {
            let previewConfig = try await service.generateConfiguration(
                ruleCollections: reconciledCollections,
                customRules: customRules,
                leaderKeyPreference: reconcile ?? current,
                preferenceDefaults: preferenceDefaultsOverride?.value
            )
            try await validateDryRunConfig(previewConfig.content)

            return CLIApplyResult(
                collectionsCount: collections.count,
                enabledCount: enabledCount,
                customRulesCount: customRules.count,
                reloadSuccess: false,
                changeset: changeset(collections: collections, customRules: customRules),
                dryRun: true
            )
        }

        let changes = try reconcile.map { leader in
            try [RecoverableRuleWrite.PreferenceChange.leader(
                before: previousData,
                after: JSONEncoder().encode(leader)
            )]
        } ?? []
        try await service.saveConfiguration(
            ruleCollections: reconciledCollections,
            customRules: customRules,
            mutationPermit: permit,
            preferenceDefaults: preferenceDefaults,
            leaderKeyPreference: reconcile,
            preferenceChanges: changes
        )

        let reloadSuccess = await reloadRuntime()

        return CLIApplyResult(
            collectionsCount: collections.count,
            enabledCount: enabledCount,
            customRulesCount: customRules.count,
            reloadSuccess: reloadSuccess,
            changeset: changeset(collections: collections, customRules: customRules)
        )
    }

    /// Add app-only shortcuts from a Karabiner import. The files change together;
    /// the engine picks them up at the next reload.
    public func importKarabinerAppKeymaps(_ keymaps: [AppKeymap]) async throws {
        let service: ConfigurationService = if let operation { operation.service }
        else { await MainActor.run { ConfigurationService(configDirectory: configDirectory) } }
        let store = AppKeymapStore(
            fileURL: URL(fileURLWithPath: configDirectory, isDirectory: true).appendingPathComponent("AppKeymaps.json")
        )
        try await service.operationGate.withOperation(using: operation?.permit) { permit in
            try await service.recoverPendingRuleWrite(mutationPermit: permit, preferenceDefaults: preferenceDefaults)
            _ = try await service.applyRecoveredRuntimeIfNeeded(
                mutationPermit: permit,
                reloadHandler: { await reloadResult() }
            )
            try await service.importKarabinerAppKeymaps(keymaps, store: store, mutationPermit: permit)
        }
    }

    private func reloadResult() async -> ReloadResult {
        let success = await reloadRuntime()
        return ReloadResult(
            success: success, response: nil,
            errorMessage: success ? nil : "CLI reload failed",
            disposition: success ? .applied : .failed
        )
    }

    private func reloadRuntime() async -> Bool {
        if let reloadHandler { return await reloadHandler() }
        return await tcpReload()
    }

    private var preferenceDefaults: UserDefaults {
        preferenceDefaultsOverride?.value ?? RecoverableRuleWrite.PreferenceDefaults.canonical
    }

    // MARK: - Engine

    /// Engine requests answered by the app. A missing app, or one that cannot
    /// answer, reads as "not available".
    private func askApp(_ operation: RuntimeControl.Operation, argument: String? = nil) async throws
        -> RuntimeControl.Response
    {
        try await RuntimeControl.requestEngine(operation, argument: argument, socketPath: controlSocketPath)
    }

    public func tcpCheckHealth() async -> Bool {
        // The engine must answer, not only the app report "running".
        await (try? askApp(.layer))?.layer != nil
    }

    public func tcpGetCurrentLayer() async throws -> String {
        guard let layer = try await askApp(.layer).layer else { throw Self.error("No current layer reported") }
        return layer
    }

    public func tcpGetLayers() async throws -> [String] {
        try await askApp(.layers).layers ?? []
    }

    public func tcpReload() async -> Bool {
        await (try? askApp(.reload)) != nil
    }

    public func tcpGetHrmStats() async throws -> CLIHrmStats {
        guard let stats = try await askApp(.hrmStats).hrmStats else { throw Self.error("No HRM statistics reported") }
        return CLIHrmStats(totalDecisions: stats.totalDecisions, tapCount: stats.tapCount, holdCount: stats.holdCount)
    }

    public func tcpResetHrmStats() async throws {
        _ = try await askApp(.resetHrmStats)
    }

    public func tcpChangeLayer(_ layerName: String) async -> Bool {
        await (try? askApp(.changeLayer, argument: layerName)) != nil
    }

    private func validateDryRunConfig(_ content: String) async throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keypath-cli-dry-run-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        let service = await MainActor.run { ConfigurationService(configDirectory: tempDirectory.path) }
        let validation = await service.validateConfiguration(content)
        guard validation.isValid else {
            throw KeyPathError.configuration(.validationFailed(errors: validation.errors))
        }
    }

    private func changeset(
        collections: [RuleCollection],
        customRules: [CustomRule]
    ) -> CLIApplyChangeset {
        CLIApplyChangeset(
            enabledCollections: collections.filter(\.isEnabled).map(\.name),
            disabledCollections: collections.filter { !$0.isEnabled }.map(\.name),
            customRules: customRules.filter(\.isEnabled).map { "\($0.input) → \($0.action.outputString)" }
        )
    }

    private static let openKeyPath =
        "A device or app rule change was interrupted. Open KeyPath to finish it, then try again."

    private func requireNoPendingRecovery(in scopes: [RecoverableRuleWrite.Scope], _ message: String) throws {
        let directory = URL(fileURLWithPath: configDirectory, isDirectory: true)
        for scope in scopes {
            let journal = RecoverableRuleWrite.journalURL(directory, scope: scope)
            var metadata = stat()
            // lstat also catches dangling journal symlinks. An unreadable path must
            // not be interpreted as proof that no recovery is pending.
            if lstat(journal.path, &metadata) == 0 || errno != ENOENT {
                throw Self.error(message)
            }
        }
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "KeyPath.ConfigFacade", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

// MARK: - Config Types

public struct CLIApplyResult: Codable, Sendable {
    public let collectionsCount: Int
    public let enabledCount: Int
    public let customRulesCount: Int
    public let reloadSuccess: Bool
    public let changeset: CLIApplyChangeset?
    public let dryRun: Bool?

    public init(
        collectionsCount: Int,
        enabledCount: Int,
        customRulesCount: Int,
        reloadSuccess: Bool,
        changeset: CLIApplyChangeset?,
        dryRun: Bool? = nil
    ) {
        self.collectionsCount = collectionsCount
        self.enabledCount = enabledCount
        self.customRulesCount = customRulesCount
        self.reloadSuccess = reloadSuccess
        self.changeset = changeset
        self.dryRun = dryRun
    }
}

public struct CLIApplyChangeset: Codable, Sendable {
    public let enabledCollections: [String]
    public let disabledCollections: [String]
    public let customRules: [String]
}

public struct CLIValidationResult: Codable, Sendable {
    public let isValid: Bool
    public let errors: [String]
    public let configPath: String?
    public let configBytes: Int?
    public let collectionsCount: Int?
    public let customRulesCount: Int?

    public init(isValid: Bool, errors: [String], configPath: String? = nil, configBytes: Int? = nil, collectionsCount: Int? = nil, customRulesCount: Int? = nil) {
        self.isValid = isValid
        self.errors = errors
        self.configPath = configPath
        self.configBytes = configBytes
        self.collectionsCount = collectionsCount
        self.customRulesCount = customRulesCount
    }
}

public struct CLIHrmStats: Codable, Sendable {
    public let totalDecisions: Int
    public let tapCount: Int
    public let holdCount: Int
}
