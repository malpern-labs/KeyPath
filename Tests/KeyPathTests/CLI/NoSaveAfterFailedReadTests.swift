@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

/// A command that saves rules must not save when it could not read them:
/// the store answers an unreadable file with the defaults, and saving that
/// answer replaced the person's rules.
@MainActor
final class NoSaveAfterFailedReadTests: XCTestCase {
    func testEveryCommandThatSavesLeavesAnUnreadableRulesFileAlone() async throws {
        let damaged: [(name: String, contents: String)] = [
            ("not JSON", "{ \"version\": 2, \"collections\": [ {"),
            ("one rule group that does not decode", "[{\"id\": \"not-a-uuid\", \"name\": \"Mine\"}]"),
        ]
        let commands: [(name: String, run: @MainActor (CollectionsFacade, RuleCollectionStore) async throws -> Void)] = [
            ("create", { facade, _ in _ = try await facade.createCollection(name: "New", category: nil, summary: nil) }),
            ("rename", { facade, _ in _ = try await facade.renameCollection(nameOrId: "Vim Navigation", newName: "Other") }),
            ("delete", { facade, _ in _ = try await facade.deleteCollection(nameOrId: "Vim Navigation") }),
            ("duplicate", { facade, _ in _ = try await facade.duplicateCollection(nameOrId: "Vim Navigation", newName: nil) }),
            ("reorder", { facade, _ in _ = try await facade.reorderCollection(nameOrId: "Vim Navigation", position: 0) }),
            ("import", { facade, _ in
                let new = CLIExportedCollection(from: RuleCollection(name: "New", summary: "", category: .custom, mappings: []))
                _ = try await facade.importCollections([new])
            }),
            ("create layer", { facade, _ in _ = try await facade.createLayer(name: "mine") }),
            ("delete layer", { facade, _ in _ = try await facade.deleteLayer(name: "nav") }),
            ("rename layer", { facade, _ in _ = try await facade.renameLayer(oldName: "nav", newName: "move") }),
            ("Karabiner import", { _, store in try await KarabinerConverterService.persistLauncherMappings([], store: store) }),
        ]
        for file in damaged {
            for command in commands {
                let fixture = try CLIStoreFixture()
                defer { try? fixture.remove() }
                let url = await fixture.collections.persistenceURL
                let before = Data(file.contents.utf8)
                try before.write(to: url)

                do {
                    try await command.run(CollectionsFacade(store: fixture.collections), fixture.collections)
                    XCTFail("\(command.name) went ahead with \(file.name)")
                } catch let error as RuleSourceUnreadableError {
                    XCTAssertTrue(error.description.contains(url.path), "\(command.name): the message names the file")
                } catch {
                    XCTFail("\(command.name) with \(file.name) failed another way: \(error)")
                }
                XCTAssertEqual(try Data(contentsOf: url), before, "\(command.name) changed the file with \(file.name)")
            }
        }
    }

    func testAMissingOrReadableFileStillWorks() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let facade = CollectionsFacade(store: fixture.collections)
        _ = try await facade.createCollection(name: "First", category: nil, summary: nil)
        _ = try await facade.createCollection(name: "Second", category: nil, summary: nil)
        let names = await facade.loadRuleCollections().map(\.name)
        XCTAssertTrue(names.contains("First") && names.contains("Second"))
    }
}
