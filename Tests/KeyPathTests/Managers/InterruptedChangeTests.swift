import Foundation
@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// Any change can be cancelled: a window closes, KeyPath quits, a newer change takes its place. Whenever that happens,
/// everything is as it was, on disk and in memory, and the next change works. Add each new kind of change to `changes`.
@MainActor
final class InterruptedChangeTests: KeyPathTestCase {
    private enum Stage: CaseIterable {
        case beforeItsTurn, beforeSaving, whileReloading
    }

    private struct Change {
        let name: String
        let make: @MainActor (RuleCollectionsManager) async -> Void
    }

    private struct State: Equatable {
        var files: [String: Data]
        var collections: [RuleCollection]
        var rules: [CustomRule]
        var layout: String
        var leader: LeaderKeyPreference
    }

    private static let collection = RuleCollection(
        name: "Mine", summary: "", category: .custom, mappings: [KeyMapping(input: "f17", action: .keystroke(key: "a"))]
    )

    private let changes = [
        Change(name: "save a rule") { _ = await $0.saveCustomRule(CustomRule(input: "f13", action: .keystroke(key: "b"))) },
        Change(name: "save from the Mapper") { _ = await $0.saveRemap(CustomRule(input: "f13", action: .keystroke(key: "b"))) },
        Change(name: "turn a rule off") { _ = await $0.toggleCustomRule(id: $0.customRules.first?.id ?? UUID(), isEnabled: false) },
        Change(name: "delete a rule") { _ = await $0.removeCustomRule(id: $0.customRules.first?.id ?? UUID()) },
        Change(name: "turn a collection on") { await $0.toggleCollection(id: RuleCollectionIdentifier.vimNavigation, isEnabled: true) },
        Change(name: "add a collection") { _ = await $0.addCollection(RuleCollection(
            name: "New", summary: "", category: .custom, mappings: [KeyMapping(input: "f18", action: .keystroke(key: "a"))]
        )) },
        Change(name: "delete a collection") { await $0.removeCollection(id: InterruptedChangeTests.collection.id) },
        Change(name: "create a layer") { _ = await $0.createLayer("work") },
        Change(name: "change the letter layout") { _ = await $0.setActiveKeymap("colemak", includePunctuation: false) },
        Change(name: "change the leader key") { await $0.updateLeaderKey("f16") },
        Change(name: "turn a pack on") { manager in
            let pack = Pack(id: "com.keypath.test.interrupted", version: "1", name: "Test", tagline: "", shortDescription: "",
                            longDescription: "", category: "Test", iconSymbol: "testtube.2",
                            bindings: [PackBindingTemplate(input: "f15", output: "f14", title: "f15")])
            _ = try? await PackInstaller.testInstaller().install(pack, manager: manager, installedPackTracker: manager.installedPackTracker)
        },
    ]

    func testAnInterruptedChangeLeavesEverythingAsItWas() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        for change in changes {
            for stage in Stage.allCases {
                let what = "\(change.name), \(stage)"
                let manager = try await makeManager()
                let before = try state(of: manager)
                var errors: [String] = []
                manager.onError = { errors.append($0) }

                var running: Task<Void, Never>?
                var reloads = 0
                if stage == .beforeSaving { manager.onBeforeSave = { running?.cancel() } }
                manager.onRulesChanged = {
                    reloads += 1
                    if stage == .whileReloading, reloads == 1 { running?.cancel() }
                    else { XCTAssertFalse(Task.isCancelled, "Putting it back must not be cancelled too: \(what)") }
                    return Self.applied
                }
                running = Task { await change.make(manager) }
                if stage == .beforeItsTurn { running?.cancel() }
                await running?.value

                XCTAssertEqual(reloads, stage == .whileReloading ? 2 : 0, what)
                XCTAssertEqual(errors, [], "The person asked for this, so it is not an error: \(what)")
                try assertSame(state(of: manager), before, what)

                manager.onBeforeSave = nil
                manager.onRulesChanged = { Self.applied }
                await change.make(manager)
                let after = try state(of: manager)
                XCTAssertNotEqual(after.files, before.files, "The next change must be saved: \(what)")
            }
        }
    }

    private static let applied = ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied)

    private func makeManager() async throws -> RuleCollectionsManager {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        manager.onRulesChanged = { Self.applied }
        manager.ruleCollections = await manager.ruleCollectionStore.loadCollections()
        _ = await manager.addCollection(Self.collection)
        _ = await manager.saveCustomRule(CustomRule(input: "f20", action: .keystroke(key: "f19"), createdAt: Date(timeIntervalSince1970: 42)))
        XCTAssertEqual(manager.customRules.count, 1)
        return manager
    }

    private func state(of manager: RuleCollectionsManager) throws -> State {
        let directory = URL(fileURLWithPath: manager.configurationService.configDirectory)
        var files: [String: Data] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
            where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true && url.pathExtension != "lock"
        {
            files[url.lastPathComponent] = try Data(contentsOf: url)
        }
        return State(files: files, collections: manager.ruleCollections, rules: manager.customRules,
                     layout: manager.activeKeymapId, leader: manager.preferencesService.leaderKeyPreference)
    }

    private func assertSame(_ now: State, _ before: State, _ what: String) {
        let changed = Set(now.files.keys).union(before.files.keys).filter { now.files[$0] != before.files[$0] }
        XCTAssertEqual(changed.sorted(), [], "files: \(what)")
        XCTAssertEqual(now.collections, before.collections, "collections: \(what)")
        XCTAssertEqual(now.rules, before.rules, "rules: \(what)")
        XCTAssertEqual(now.layout, before.layout, "layout: \(what)")
        XCTAssertEqual(now.leader, before.leader, "leader: \(what)")
    }
}
