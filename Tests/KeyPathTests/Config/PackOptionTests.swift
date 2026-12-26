import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// Every choice in a pack's own settings, made the way its screen makes it, saved,
/// then typed through the real engine.
@MainActor
final class PackOptionTests: KeyPathTestCase {
    private typealias ID = RuleCollectionIdentifier
    private static let hyper = ["lalt", "lctl", "lmet", "lsft"]
    private static let long = "t:600"

    private struct Option {
        let name: String
        let script: String
        let sends: [String]
        let choose: @MainActor (RuleCollectionsManager) async -> Void
    }

    private func tap(_ key: String) -> String {
        "d:\(key) t:30 u:\(key) t:400"
    }

    private func onLeader(_ script: String, _ leader: String = "spc") -> String {
        "d:\(leader) t:400 \(script) u:\(leader) t:50"
    }

    private var options: [Option] {
        var options: [Option] = []
        for (choice, sends) in [("esc", ["esc"]), ("caps", ["caps"]), ("bspc", ["bspc"]), ("hyper", Self.hyper)] {
            options.append(Option(name: "Caps tap \(choice)", script: tap("caps"), sends: sends) {
                await $0.updateCollectionTapOutput(id: ID.capsLockRemap, tapOutput: choice)
            })
        }
        // Caps Word capitalizes the next word, then stops at the space.
        options.append(Option(name: "Caps tap caps-word", script: tap("caps") + " " + tap("a") + " " + tap("spc") + " " + tap("a"),
                              sends: ["lsft", "a", "spc", "a"])
        {
            await $0.updateCollectionTapOutput(id: ID.capsLockRemap, tapOutput: CapsWordOptions.tapOutput)
            })
        for (choice, sends) in [("hyper", Self.hyper), ("meh", ["lalt", "lctl", "lsft"]), ("lctl", ["lctl"]), ("lsft", ["lsft"])] {
            options.append(Option(name: "Caps hold \(choice)", script: "d:caps \(Self.long) u:caps t:50", sends: sends) {
                await $0.updateCollectionHoldOutput(id: ID.capsLockRemap, holdOutput: choice)
            })
        }
        for (choice, script) in [("both-shifts", "d:lsft t:5 d:rsft t:30 u:lsft t:5 u:rsft t:400"), ("double-tap-esc", "d:esc t:30 u:esc t:50 d:esc t:30 u:esc t:400")] {
            options.append(Option(name: "Backup Caps \(choice)", script: script, sends: ["caps"]) {
                await $0.updateCollectionOutput(id: ID.backupCapsLock, output: choice)
            })
        }
        for choice in ["caps", "grv", "tab"] {
            options.append(Option(name: "Escape \(choice)", script: tap("esc"), sends: [choice]) {
                await $0.updateCollectionOutput(id: ID.escapeRemap, output: choice)
            })
        }
        for (choice, sends) in [("del", ["del"]), ("A-bspc", ["lalt", "bspc"]), ("M-bspc", ["lmet", "bspc"])] {
            options.append(Option(name: "Delete \(choice)", script: onLeader(tap("bspc")), sends: sends) {
                await $0.updateCollectionOutput(id: ID.deleteRemap, output: choice)
            })
        }
        for (choice, key) in [("space", "spc"), ("caps", "caps"), ("tab", "tab"), ("grv", "grv"), ("rctl", "rctl"), ("ralt", "ralt")] {
            options.append(Option(name: "Leader \(choice)", script: onLeader(tap("h"), key), sends: ["left"]) {
                await $0.toggleCollection(id: ID.vimNavigation, isEnabled: true, bypassOwnershipCheck: true)
                await $0.updateCollectionOutput(id: ID.leaderKey, output: choice)
            })
        }
        for (choice, key, sends) in [("mirrored", "f", ["eql"]), ("paired", "q", ["lsft", "grv"]), ("programmer", "q", ["lsft", "1"])] {
            options.append(Option(name: "Symbol \(choice)", script: onLeader("d:s t:300 \(tap(key)) u:s t:50"), sends: sends) {
                await $0.updateCollectionLayerPreset(id: ID.symbolLayer, presetId: choice)
            })
        }
        for (choice, script, sends) in [("inverted-t", "i", "up"), ("vim", "h", "left")] {
            options.append(Option(name: "Home Row Arrows \(choice)", script: "d:f t:400 \(tap(script)) u:f t:50", sends: [sends]) {
                await $0.updateCollectionLayerPreset(id: ID.homeRowArrows, presetId: choice)
            })
        }
        options.append(Option(name: "Chord Groups turned on", script: "d:s t:5 d:d t:30 u:s t:5 u:d t:400", sends: ["esc"]) {
            await $0.toggleCollection(id: ID.chordGroups, isEnabled: true, bypassOwnershipCheck: true)
        })
        for (choice, sends) in [(FunctionKeyMode.function, "f1"), (.media, "brightnessdown")] {
            options.append(Option(name: "Function keys \(choice)", script: tap("f1"), sends: [sends]) {
                await $0.updateFunctionKeyMode(id: ID.macFunctionKeys, mode: choice)
            })
        }
        return options
    }

    private func typing(_ option: Option) async throws -> [String] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("options-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try IsolatedPreferenceDefaults()
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(
            configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules,
            deviceSelectionStore: .testStore(at: directory.appendingPathComponent("DeviceSelections.json"))
        )
        let manager = RuleCollectionsManager(
            ruleCollectionStore: collections, customRulesStore: rules, configurationService: service,
            keymapPreferences: defaults.defaults,
            preferencesService: PreferencesService(leaderDefaults: defaults.defaults, defaults: defaults.defaults),
            installedPackTracker: InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json")),
            notificationCenter: NotificationCenter()
        )
        // As the app does when a rule needs the Leader key: offer it, and here accept.
        manager.onPrerequisiteSetup = { _, apply in await apply([ID.leaderKey]) }
        manager.onRulesChanged = { ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied) }
        var errors: [String] = []
        manager.onError = { errors.append($0) }
        manager.ruleCollections = RuleCollectionCatalog().defaultCollections()
        manager.customRules = []
        try await service.saveRuleState(
            ruleCollections: manager.ruleCollections, customRules: [],
            collectionStore: collections, customStore: rules, preferenceDefaults: defaults.defaults
        )
        await option.choose(manager)
        XCTAssertEqual(errors, [], option.name)
        let result = try await SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
            .simulateRaw(simContent: option.script, configPath: service.configurationPath)
        return result.events.compactMap { event in
            guard case let .output(_, action, key) = event, action == .press else { return nil }
            return key.lowercased()
        }
    }

    func testEveryPackOptionTypesWhatItSays() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        for option in options {
            do {
                let typed = try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
                    try await self.typing(option)
                }
                // Modifiers pressed together have no order.
                let sorted = option.sends == option.sends.sorted() ? typed.sorted() : typed
                XCTAssertEqual(sorted, option.sends, option.name)
            } catch let skip as XCTSkip {
                throw skip
            } catch {
                XCTFail("\(option.name): \(error)")
            }
        }
    }

    /// Backup Caps Lock is on, then moves to a key another pack already uses.
    func testChoiceThatTakesAnotherPacksKeyAsksFirst() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        for answer in [RuleConflictChoice.keepExisting, .keepNew] {
            let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
            manager.onRulesChanged = { ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied) }
            manager.ruleCollections = RuleCollectionCatalog().defaultCollections()
            var asked: [[String]] = []
            manager.onConflictResolution = { asked.append($0.conflictingKeys); return answer }
            await manager.updateCollectionOutput(id: ID.escapeRemap, output: "tab")
            await manager.updateCollectionOutput(id: ID.backupCapsLock, output: "both-shifts")
            XCTAssertEqual(asked, [])

            await manager.updateCollectionOutput(id: ID.backupCapsLock, output: "double-tap-esc")

            XCTAssertEqual(asked, [["esc"]])
            let backup = try XCTUnwrap(manager.ruleCollections.first { $0.id == ID.backupCapsLock })
            XCTAssertEqual(backup.mappings.map(\.input), [answer == .keepNew ? "esc" : "lsft rsft"])
            XCTAssertEqual(backup.configuration.singleKeyPickerConfig?.selectedOutput, answer == .keepNew ? "double-tap-esc" : "both-shifts")
            XCTAssertEqual(manager.ruleCollections.first { $0.id == ID.escapeRemap }?.isEnabled, answer == .keepExisting)
        }
    }

    /// Double-tap Esc leaves both Shifts to Caps Word, whichever is turned on first.
    func testDoubleTapEscapeAndBothShiftCapsWordWorkTogether() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        for capsWordFirst in [true, false] {
            let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
            manager.onRulesChanged = { ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied) }
            manager.ruleCollections = RuleCollectionCatalog().defaultCollections()
            var errors: [String] = []
            manager.onError = { errors.append($0) }
            manager.onConflictResolution = { _ in XCTFail("Nothing clashes"); return nil }

            if capsWordFirst { _ = await manager.editCapsWord(.bothShiftKeys(true, replaceBackup: false)) }
            await manager.updateCollectionOutput(id: ID.backupCapsLock, output: "double-tap-esc")
            if !capsWordFirst { _ = await manager.editCapsWord(.bothShiftKeys(true, replaceBackup: false)) }

            XCTAssertEqual(errors, [])
            XCTAssertEqual(manager.ruleCollections.first { $0.id == ID.backupCapsLock }?.isEnabled, true)
            let caps = manager.ruleCollections.first { $0.id == ID.capsLockRemap }
            XCTAssertEqual(caps?.configuration.tapHoldPickerConfig?.capsWord?.bothShiftTrigger, true)
            XCTAssertTrue(KanataConfiguration.generateFromCollections(manager.ruleCollections).contains(CapsWordOptions.physicalShiftVirtualKey))
        }
    }
}
