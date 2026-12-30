import Foundation
import KeyPathCore
import KeyPathRulesCore

/// A command-scoped view of the existing configuration operation gate.
/// Scoped facades may compose writes and apply without releasing ownership.
/// They cannot be used to mutate after the command returns.
public struct CLIConfigurationOperation: Sendable {
    package let service: ConfigurationService
    package let permit: ConfigurationOperationGate.Permit
    package let directory: String
    package let installedPackTracker: InstalledPackTracker

    let preferenceDefaults: RecoverableRuleWrite.PreferenceDefaults?

    public var rules: RulesFacade {
        RulesFacade(configDirectory: URL(fileURLWithPath: directory), gate: service.operationGate,
                    permit: permit, service: service, preferences: preferenceDefaults ?? .init(RecoverableRuleWrite.PreferenceDefaults.canonical),
                    validate: { try await config.validateCandidate($0) })
    }

    public var collections: CollectionsFacade {
        CollectionsFacade(
            configDirectory: URL(fileURLWithPath: directory),
            gate: service.operationGate,
            permit: permit, service: service,
            installedPackTracker: installedPackTracker, preferences: preferenceDefaults
        )
    }

    public var config: ConfigFacade {
        ConfigFacade(operation: self)
    }

    public static func run<Result: Sendable>(
        _ body: @escaping @Sendable (CLIConfigurationOperation) async throws -> Result
    ) async throws -> Result {
        try await run(configDirectory: KeyPathConstants.Config.directory, body)
    }

    /// Test seam for command-owned rule/config, tracker and pack snapshot files.
    /// This remains internal rather than a public workspace API.
    static func run<Result: Sendable>(
        configDirectory: String, operationGate: ConfigurationOperationGate? = nil, preferenceDefaults: RecoverableRuleWrite.PreferenceDefaults? = nil,
        _ body: @escaping @Sendable (CLIConfigurationOperation) async throws -> Result
    ) async throws -> Result {
        let directory = URL(fileURLWithPath: configDirectory, isDirectory: true)
        let service = await MainActor.run {
            ConfigurationService(
                configDirectory: configDirectory,
                ruleCollectionStore: RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")),
                customRulesStore: CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json")),
                operationGate: operationGate
            )
        }
        return try await service.operationGate.withOperation { permit in
            try await body(Self(service: service, permit: permit, directory: configDirectory,
                                installedPackTracker: InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json")),
                                preferenceDefaults: preferenceDefaults))
        }
    }
}
