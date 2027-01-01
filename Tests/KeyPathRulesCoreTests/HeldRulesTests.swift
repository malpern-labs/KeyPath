import Foundation
@testable import KeyPathRulesCore
import Testing

/// What a public build does, tried in a Debug one by passing it the public build's list.
struct HeldRulesTests {
    @Test
    func publicBuildsHaveNoHeldRuleAndDebugBuildsHaveThemAll() {
        #expect(HeldRules.hidden.isEmpty, "Tests and quick-deploy.sh make Debug builds")
        let ids = { (hidden: Set<UUID>) in Set(RuleCollectionCatalog(hiding: hidden).originalCollections().map(\.id)) }
        let packs = { (hidden: Set<UUID>) in Set(PackRegistry.packs(hiding: hidden).map(\.associatedCollectionID)) }
        #expect(ids([]).subtracting(ids(HeldRules.all)) == HeldRules.all)
        #expect(packs([]) == Set(PackRegistry.starterKit.map(\.associatedCollectionID)))
        #expect(packs(HeldRules.all).isDisjoint(with: HeldRules.all))
    }

    /// The saved copy may come from a newer build, so this one must not need to understand it.
    @Test(arguments: [true, false], [true, false])
    func savedCopyIsNeitherReadNorLost(versioned: Bool, readable: Bool) async throws {
        let hidden: Set = [RuleCollectionIdentifier.windowManagerMenu]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("held-rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("RuleCollections.json")

        func json(_ rules: [RuleCollection]) throws -> [[String: Any]] {
            try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(rules)) as? [[String: Any]])
        }
        var rules = RuleCollectionCatalog(hiding: []).defaultCollections()
        let index = try #require(rules.firstIndex { $0.id == RuleCollectionIdentifier.windowManagerMenu })
        rules[index].isEnabled = true
        var saved = try json(rules)
        saved[index]["fromANewerBuild"] = ["delay": 0.25]
        if !readable { saved[index]["configuration"] = "something new" }
        let held = saved[index] as NSDictionary
        try JSONSerialization.data(withJSONObject: versioned ? ["schemaVersion": 1, "collections": saved] : saved).write(to: file)

        // Every save backs up the file first, and a backup it can't read stops a restore.
        let backup = try RuleBackupSnapshot(
            version: 1, config: "", generationPreferences: nil, wasManagedWrite: true,
            collections: Data(contentsOf: file), customRules: Data("[]".utf8)
        )
        #expect(try backup.decodedRules(hiding: hidden).collections.count == rules.count - 1)

        let store = RuleCollectionStore(fileURL: file, catalog: RuleCollectionCatalog(hiding: hidden))
        let loaded = await store.loadCollectionsDetailed()
        #expect(loaded.failedCollectionNames.isEmpty && !loaded.wasFullReset && loaded.backupPath == nil)
        #expect(Set(loaded.collections.map(\.id)) == Set(rules.map(\.id)).subtracting(hidden))
        var changed = try await store.loadForMutation()
        #expect(changed.count == rules.count - 1)

        changed[0].isEnabled.toggle()
        for _ in 1 ... 2 {
            try await store.encodedCollections(changed).write(to: store.persistenceURL)
        }
        let after = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let kept = try #require(after["collections"] as? [[String: Any]])
        #expect(kept.filter { $0["id"] as? String == held["id"] as? String } as [NSDictionary] == [held])
        #expect(try await store.loadForMutation() == changed)
    }
}
