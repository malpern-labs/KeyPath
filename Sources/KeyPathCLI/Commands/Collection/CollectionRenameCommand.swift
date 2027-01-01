import ArgumentParser
import Foundation
import KeyPathCLISupport
import KeyPathRulesCore

struct CollectionRename: AsyncParsableCommand, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "rename",
        abstract: "Rename a rule collection"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Collection name or ID to rename")
    var nameOrId: String

    @Argument(help: "New name for the collection")
    var newName: String

    mutating func run() async throws {
        let command = self
        try await CLIConfigurationOperation.edit { try await command.run(facade: $0.collections) }
    }

    func run(facade: CollectionsFacade) async throws {
        let ctx = globals.outputContext

        do {
            guard let oldName = try await facade.renameCollection(nameOrId: nameOrId, newName: newName) else {
                let candidates = await facade.loadRuleCollections().map(\.name)
                let suggestions = FuzzyMatch.suggestions(for: nameOrId, from: candidates)
                let error = CLIError.notFound("Collection", query: nameOrId, listCommand: "keypath-cli collection list", suggestions: suggestions)
                CLIOutput.writeError(error, context: ctx)
                throw error.code.exitCode
            }

            CLIOutput.write(["oldName": oldName, "newName": newName], context: ctx) {
                "Renamed '\(oldName)' → '\(newName)'"
            }
        } catch let error as AmbiguousCollectionMatch {
            let cliError = CLIError.ambiguous(error.description, matches: error.matches.map { "\($0.name) (\($0.id))" })
            CLIOutput.writeError(cliError, context: ctx)
            throw CLIExitCode.conflict.exitCode
        }
    }
}
