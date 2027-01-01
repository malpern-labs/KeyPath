import ArgumentParser
import Foundation
import KeyPathCLISupport
import KeyPathRulesCore

struct CollectionDuplicate: AsyncParsableCommand, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "duplicate",
        abstract: "Duplicate a rule collection"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Collection name or ID to duplicate")
    var nameOrId: String

    @Option(help: "Name for the duplicate (default: '<name> (Copy)')")
    var name: String?

    mutating func run() async throws {
        let command = self
        try await CLIConfigurationOperation.edit { try await command.run(facade: $0.collections) }
    }

    func run(facade: CollectionsFacade) async throws {
        let ctx = globals.outputContext

        do {
            guard let collection = try await facade.duplicateCollection(nameOrId: nameOrId, newName: name) else {
                let candidates = await facade.loadRuleCollections().map(\.name)
                let suggestions = FuzzyMatch.suggestions(for: nameOrId, from: candidates)
                let error = CLIError.notFound("Collection", query: nameOrId, listCommand: "keypath-cli collection list", suggestions: suggestions)
                CLIOutput.writeError(error, context: ctx)
                throw error.code.exitCode
            }

            CLIOutput.write(collection, context: ctx) {
                "Duplicated as: \(collection.name) (id: \(collection.id))"
            }
        } catch let error as CollectionNotCopyableError {
            let cliError = CLIError.validation(error.localizedDescription)
            CLIOutput.writeError(cliError, context: ctx)
            throw cliError.code.exitCode
        } catch let error as AmbiguousCollectionMatch {
            let cliError = CLIError.ambiguous(error.description, matches: error.matches.map { "\($0.name) (\($0.id))" })
            CLIOutput.writeError(cliError, context: ctx)
            throw CLIExitCode.conflict.exitCode
        }
    }
}
