import ArgumentParser
import Foundation
import KeyPathRulesCore

struct LayerCreate: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create a new layer (with an empty collection targeting it)"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Name for the new layer")
    var name: String

    mutating func run() async throws {
        try await run(facade: CollectionsFacade())
    }

    func run(facade: CollectionsFacade) async throws {
        let ctx = globals.outputContext
        let collection: CLIRuleCollection
        do {
            collection = try await facade.createLayer(name: name)
        } catch {
            throw packFailure(error, context: ctx)
        }
        CLIOutput.write(collection, context: ctx) {
            "Created layer '\(name)' (collection: \(collection.name))"
        }
    }
}
