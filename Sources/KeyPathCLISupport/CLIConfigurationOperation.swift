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

    public var rules: RulesFacade {
        RulesFacade(
            configDirectory: URL(fileURLWithPath: directory), gate: service.operationGate, permit: permit,
            currentLeader: { [service] in await service.currentLeaderPreference }
        )
    }

    public var collections: CollectionsFacade {
        CollectionsFacade(
            configDirectory: URL(fileURLWithPath: directory),
            gate: service.operationGate,
            permit: permit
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

    /// For a command that saves rules: first finish or undo a save that was interrupted.
    /// Recovery refuses files that changed since, so saving first would leave it stuck.
    public static func edit<Result: Sendable>(
        _ body: @escaping @Sendable (CLIConfigurationOperation) async throws -> Result
    ) async throws -> Result {
        try await edit(configDirectory: KeyPathConstants.Config.directory, body)
    }

    /// Tests pass `config` so that recovery never asks the real KeyPath to reload.
    static func edit<Result: Sendable>(
        configDirectory: String,
        config: @escaping @Sendable (CLIConfigurationOperation) -> ConfigFacade = { $0.config },
        _ body: @escaping @Sendable (CLIConfigurationOperation) async throws -> Result
    ) async throws -> Result {
        try await run(configDirectory: configDirectory) { operation in
            try await config(operation).recoverInterruptedWrite()
            return try await body(operation)
        }
    }

    /// Test seam for command-owned rule/config, tracker and pack snapshot files.
    /// This remains internal rather than a public workspace API.
    static func run<Result: Sendable>(
        configDirectory: String,
        _ body: @escaping @Sendable (CLIConfigurationOperation) async throws -> Result
    ) async throws -> Result {
        let directory = URL(fileURLWithPath: configDirectory, isDirectory: true)
        let service = await MainActor.run {
            ConfigurationService(
                configDirectory: configDirectory,
                ruleCollectionStore: RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")),
                customRulesStore: CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))
            )
        }
        return try await service.operationGate.withOperation { permit in
            try await body(Self(service: service, permit: permit, directory: configDirectory,
                                installedPackTracker: InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))))
        }
    }
}
