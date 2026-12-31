@testable import KeyPathAppKit
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// Another program saves the file between a command's read and its save.
private final class ChangingFileManager: FileManager, @unchecked Sendable {
    private let other: Data
    private var checks = 0

    init(other: Data) {
        self.other = other
        super.init()
    }

    override func fileExists(atPath path: String) -> Bool {
        checks += 1
        if checks == 2 { try? other.write(to: URL(fileURLWithPath: path)) }
        return super.fileExists(atPath: path)
    }
}

/// Collection and layer commands share one read, one check and one save.
@MainActor
final class CollectionEditTests: XCTestCase {
    private func exported(_ name: String) -> CLIExportedCollection {
        CLIExportedCollection(from: RuleCollection(name: name, summary: "", category: .custom, mappings: []))
    }

    func testAnImportThatIsRefusedPartwaySavesNoneOfIt() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let facade = CollectionsFacade(store: fixture.collections)
        _ = try await facade.createCollection(name: "Mine", category: nil, summary: nil)
        let url = await fixture.collections.persistenceURL
        let before = try Data(contentsOf: url)
        do {
            _ = try await facade.importCollections([exported("New"), exported("Mine")])
            XCTFail("Imported over a collection with the same name")
        } catch let conflict as AmbiguousCollectionMatch { XCTAssertEqual(conflict.query, "Mine") }
        XCTAssertEqual(try Data(contentsOf: url), before)

        let imported = try await facade.importCollections([exported("New"), exported("Mine")], onConflict: .skip)
        XCTAssertEqual(imported.map(\.name), ["New", "Mine"])
        let names = await facade.loadRuleCollections().map(\.name)
        XCTAssertEqual(names.filter { $0 == "New" || $0 == "Mine" }, ["Mine", "New"])
    }

    func testACommandThatFindsNothingToChangeDoesNotSave() async throws {
        let commands: [(String, @MainActor (CollectionsFacade) async throws -> Void)] = [
            ("rename", { let name = try await $0.renameCollection(nameOrId: "zz-none", newName: "x"); XCTAssertNil(name) }),
            ("delete", { let done = try await $0.deleteCollection(nameOrId: "zz-none"); XCTAssertFalse(done) }),
            ("duplicate", { let copy = try await $0.duplicateCollection(nameOrId: "zz-none", newName: nil); XCTAssertNil(copy) }),
            ("reorder", { let done = try await $0.reorderCollection(nameOrId: "zz-none", position: 0); XCTAssertFalse(done) }),
            ("delete layer", { let count = try await $0.deleteLayer(name: "zz-none"); XCTAssertEqual(count, 0) }),
            ("rename layer", { let count = try await $0.renameLayer(oldName: "zz-none", newName: "x"); XCTAssertEqual(count, 0) }),
        ]
        for (name, run) in commands {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            try await run(CollectionsFacade(store: fixture.collections))
            let url = await fixture.collections.persistenceURL
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "\(name) saved a file")
        }
    }

    func testACommandDoesNotSaveOverCollectionsThatChangedWhileItRan() async throws {
        let commands: [(String, @MainActor (CollectionsFacade) async throws -> Void)] = [
            ("create", { _ = try await $0.createCollection(name: "x", category: nil, summary: nil) }),
            ("rename", { _ = try await $0.renameCollection(nameOrId: "Mine", newName: "x") }),
            ("delete", { _ = try await $0.deleteCollection(nameOrId: "Mine") }),
            ("duplicate", { _ = try await $0.duplicateCollection(nameOrId: "Mine", newName: "x") }),
            ("reorder", { _ = try await $0.reorderCollection(nameOrId: "Mine", position: 0) }),
            ("import", { [self] in _ = try await $0.importCollections([exported("x")]) }),
            ("create layer", { _ = try await $0.createLayer(name: "x") }),
            ("delete layer", { _ = try await $0.deleteLayer(name: "work") }),
            ("rename layer", { _ = try await $0.renameLayer(oldName: "work", newName: "x") })
        ]
        for (name, run) in commands {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let mine = RuleCollection(name: "Mine", summary: "", category: .custom, mappings: [], targetLayer: .custom("work"))
            let theirs = RuleCollection(name: "Theirs", summary: "", category: .custom, mappings: [])
            try await fixture.collections.saveCollections([mine])
            let url = await fixture.collections.persistenceURL
            let other = try await fixture.collections.encodedCollections([mine, theirs])
            let store = RuleCollectionStore(fileURL: url, fileManager: ChangingFileManager(other: other))
            do {
                try await run(CollectionsFacade(store: store))
                XCTFail("\(name) saved over another program's change")
            } catch is RulesChangedDuringEditError {}
            XCTAssertEqual(try Data(contentsOf: url), other, name)
        }
    }

    /// A Karabiner file can hold only app rules. That must not need a readable collections file.
    func testImportingNothingDoesNotReadTheCollections() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await Data("not JSON".utf8).write(to: fixture.collections.persistenceURL)
        let imported = try await CollectionsFacade(store: fixture.collections).importCollections([])
        XCTAssertTrue(imported.isEmpty)
    }
}
