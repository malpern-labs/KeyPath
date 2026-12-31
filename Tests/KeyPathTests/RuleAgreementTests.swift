import Foundation
@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// Every part of KeyPath must give the same answer to "what does this key do?".
/// Each setup is saved the way the app saves it, then the Mapper, Gallery, overlay
/// and command line are compared with what the engine really does with the
/// generated configuration. Add a setup with every rule or pack fault that is fixed.
@MainActor
final class RuleAgreementTests: KeyPathTestCase {
    private enum Owner: Equatable {
        case rule(String), collection(UUID), app, nobody
    }

    private struct Ask {
        let key: String
        var layer = "base"
        /// The app in front, when it has its own rules.
        var app: AppKeymap?
        /// The key that is typed. Nil means that the key types itself.
        let types: String?
        var shifted: String?
        let owner: Owner
    }

    private struct Setup {
        let name: String
        var rules: [CustomRule] = []
        var collections: [RuleCollection] = []
        var apps: [AppKeymap] = []
        let asks: [Ask]
    }

    // MARK: - Setups

    private static func rule(
        _ title: String, _ input: String, _ output: String, on: Bool = true,
        layer: RuleCollectionLayer = .base, shifted: String? = nil, devices: [DeviceKeyOverride]? = nil
    ) -> CustomRule {
        CustomRule(title: title, input: input, action: .keystroke(key: output), shiftedOutput: shifted,
                   isEnabled: on, targetLayer: layer, deviceOverrides: devices)
    }

    private static func app(_ input: String, _ output: String) -> AppKeymap {
        AppKeymap(bundleIdentifier: "test.agreement", displayName: "Agreement",
                  overrides: [AppKeyOverride(inputKey: input, action: .keystroke(key: output))])
    }

    func testAKeyWithTwoNames() async throws {
        for (saved, asked) in [("ret", "enter"), ("enter", "ret"), ("ralt", "rightalt"), ("grv", "grave")] {
            try await check(Setup(name: "\(saved) asked as \(asked)", rules: [Self.rule("Alias", saved, "b", shifted: "x")],
                                  asks: [Ask(key: asked, types: "b", shifted: "x", owner: .rule("Alias"))]))
        }
    }

    func testARuleThatIsOffBesideOneThatIsOn() async throws {
        let off = Self.rule("Off", "equal", "b", on: false), on = Self.rule("On", "eql", "c")
        for rules in [[off, on], [on, off]] {
            try await check(Setup(name: "off beside on", rules: rules, asks: [
                Ask(key: "equal", types: "c", owner: .rule("On")), Ask(key: "eql", types: "c", owner: .rule("On"))
            ]))
        }
    }

    func testOneKeyOnSeveralLayers() async throws {
        try await check(Setup(name: "layers", rules: [
            Self.rule("Nav", "h", "c", layer: .navigation, shifted: "x"), Self.rule("Base", "h", "b"),
            Self.rule("Work", "h", "d", layer: .custom("work"))
        ], asks: [
            Ask(key: "h", types: "b", owner: .rule("Base")),
            Ask(key: "h", layer: "nav", types: "c", shifted: "x", owner: .rule("Nav")),
            Ask(key: "h", layer: "work", types: "d", owner: .rule("Work")),
            Ask(key: "j", types: nil, owner: .nobody)
        ]))
    }

    func testAPackOwnsTheKey() async throws {
        var arrows = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.homeRowArrows })
        arrows.isEnabled = true
        arrows.configuration.updateSelectedPreset("vim")
        try await check(Setup(name: "pack", collections: [arrows], asks: [
            Ask(key: "h", layer: arrows.targetLayer.kanataName, types: "left", owner: .collection(arrows.id)),
            Ask(key: "h", types: nil, owner: .nobody)
        ]))
        arrows.isEnabled = false
        try await check(Setup(name: "pack that is off", collections: [arrows], asks: [Ask(key: "h", types: nil, owner: .nobody)]))
    }

    func testAnAppRule() async throws {
        let app = Self.app("a", "c")
        try await check(Setup(name: "app rule alone", apps: [app], asks: [
            Ask(key: "a", types: nil, owner: .nobody), Ask(key: "a", app: app, types: "c", owner: .app)
        ]))
        try await check(Setup(name: "app rule beside a rule", rules: [Self.rule("Base", "a", "b", shifted: "x")], apps: [app],
                              asks: [Ask(key: "a", app: app, types: "c", owner: .app)]))
    }

    func testAnAppRuleLeavesTheNormalRuleInOtherApps() async throws {
        for (normal, appKey) in [("a", "a"), ("ret", "enter"), ("enter", "ret")] {
            let app = Self.app(appKey, "c")
            try await check(Setup(name: "\(normal) with an app rule for \(appKey)", rules: [Self.rule("Base", normal, "b", shifted: "x")],
                                  apps: [app], asks: [
                                      Ask(key: normal, types: "b", shifted: "x", owner: .rule("Base")),
                                      Ask(key: normal, app: app, types: "c", owner: .app)
                                  ]))
        }
    }

    /// A setup saved before the main config chose between the two rules must still be
    /// recognised as KeyPath's own, and get the fix from the next save of either kind.
    func testAnOlderSetupIsUpgradedByTheNextSave() async throws {
        let app = Self.app("a", "c")
        let setup = Setup(name: "old", rules: [Self.rule("Base", "a", "b")], apps: [app], asks: [])
        for savesAppRule in [false, true] {
            let manager = try await save(setup)
            let folder = directory(of: manager), main = folder.appendingPathComponent("keypath.kbd")
            let include = try Data(contentsOf: folder.appendingPathComponent("keypath-apps.kbd"))
            // Older versions put the app's alias in the layer and had no block to choose.
            var old = try String(contentsOf: main, encoding: .utf8)
            let block = try XCTUnwrap(old.range(of: ";; An app's own rule[^\\n]*\\n\\(defalias\\n[^\\n]*\\n\\)\\n", options: .regularExpression))
            old.removeSubrange(block)
            old = old.replacingOccurrences(of: "@kp-or-normal-a", with: "@kp-a")
            XCTAssertFalse(old.contains("or-normal"))
            try old.write(to: main, atomically: true, encoding: .utf8)
            try KanataConfiguration.managedFingerprint(old)
                .write(to: folder.appendingPathComponent("keypath-config.fingerprint"), atomically: true, encoding: .utf8)
            let before = try await pressed("d:a t:50 u:a t:250", manager: manager)
            XCTAssertEqual(before, ["a"], "the older fault")

            let service = manager.configurationService
            if savesAppRule {
                let store = AppKeymapStore.testStore(at: folder.appendingPathComponent("AppKeymaps.json"))
                try await service.operationGate.withOperation { @MainActor permit in
                    try await service.importKarabinerAppKeymaps(
                        [AppKeymap(bundleIdentifier: "test.second", displayName: "Second",
                                   overrides: [AppKeyOverride(inputKey: "z", action: .keystroke(key: "d"))])],
                        store: store, mutationPermit: permit
                    )
                }
            } else {
                try await service.saveRuleState(
                    ruleCollections: [], customRules: setup.rules + [Self.rule("New", "z", "d")],
                    collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
                )
                XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("keypath-apps.kbd")), include)
            }
            let after = try await pressed("d:a t:50 u:a t:250", manager: manager)
            XCTAssertEqual(after, ["b"])
        }
    }

    func testTwoAppsKeepTheirOwnRules() async throws {
        let first = Self.app("enter", "c")
        let second = AppKeymap(bundleIdentifier: "test.second", displayName: "Second",
                               overrides: [AppKeyOverride(inputKey: "ret", action: .keystroke(key: "d"))])
        for rules in [[], [Self.rule("Base", "ret", "b")]] {
            try await check(Setup(name: "two apps", rules: rules, apps: [first, second], asks: [
                Ask(key: "ret", types: rules.isEmpty ? nil : "b", owner: rules.isEmpty ? .nobody : .rule("Base")),
                Ask(key: "ret", app: first, types: "c", owner: .app),
                Ask(key: "ret", app: second, types: "d", owner: .app)
            ]))
        }
    }

    /// The session bridge admits the imported Command shortcut in one shape only, so an
    /// app rule on its key was once refused.
    func testAnAppRuleBesideAnImportedCommandShortcut() async throws {
        let app = Self.app("a", "c")
        let action = KarabinerConverterService.leftCommandTriggerAction(input: "a", output: "b")
        let manager = try await save(Setup(name: "command", rules: [CustomRule(input: "a", action: .rawKanata(action))], apps: [app], asks: []))
        let inApp = "vk:\(app.mapping.virtualKeyName):press t:20 "
        for (events, expected) in [
            ("d:a t:50 u:a t:50", ["a"]), ("d:lmet t:50 d:a t:50 u:a t:50 u:lmet t:50", ["lmet", "b", "lmet"]),
            (inApp + "d:a t:50 u:a t:50", ["c"])
        ] {
            let typed = try await pressed(events, manager: manager)
            XCTAssertEqual(typed, expected, events)
        }
    }

    /// Tap and hold belong to the normal rule everywhere except in the app.
    func testAnAppRuleLeavesTapAndHoldInOtherApps() async throws {
        let app = Self.app("a", "c")
        let hold = CustomRule(input: "a", action: .keystroke(key: "b"),
                              behavior: .dualRole(DualRoleBehavior(tapAction: .keystroke(key: "b"), holdAction: .keystroke(key: "lctl"))))
        let manager = try await save(Setup(name: "hold", rules: [hold], apps: [app], asks: []))
        let inApp = "vk:\(app.mapping.virtualKeyName):press t:20 "
        for (events, expected) in [
            ("d:a t:50 u:a t:300", "b"), ("d:a t:500 u:a t:50", "lctl"),
            (inApp + "d:a t:50 u:a t:300", "c"), (inApp + "d:a t:500 u:a t:50", "c")
        ] {
            let typed = try await pressed(events, manager: manager)
            XCTAssertEqual(typed, [expected], events)
        }
    }

    /// While the Leader is held, a key with nothing on that layer does what it does on Base.
    /// Known difference: the overlay tries each layer by itself, so it labels such a key as plain.
    /// When the last check fails, the overlay is right: make it expect "b".
    func testAKeyWithNothingOnTheLayerKeepsItsBaseRule() async throws {
        let setup = Setup(name: "fall through", rules: [
            Self.rule("Nav", "h", "c", layer: .navigation), Self.rule("Base", "j", "b", shifted: "x"),
            Self.rule("Hidden", "h", "d", shifted: "y")
        ], asks: [])
        let manager = try await save(setup, leader: LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true))
        let typed = try await pressed("d:spc t:400 d:j t:50 u:j t:50 u:spc t:250", manager: manager)
        XCTAssertEqual(typed, ["b"])
        let shifted = try await pressed("d:spc t:400 d:lsft t:20 d:j t:50 u:j t:20 u:lsft t:50 u:spc t:250", manager: manager)
        XCTAssertEqual(shifted.last, "x")

        let mapper = try LayerKeyMapper(simulatorService: .forTesting(simulatorPath: SimulatorFixture.requirePath()), simulatorEnabled: { true })
        let simulated = try await mapper.getMapping(for: "nav", configPath: manager.configurationService.configurationPath,
                                                    layout: .macBookUS, collections: []).mapping
        let overlay = LayerMappingBuilder.overlayMapping(from: simulated, customRules: manager.customRules, ruleCollections: [], layer: "nav")
        XCTAssertEqual(overlay[38]?.customShiftLabel, KeyDisplayFormatter.format("x"))
        XCTAssertNil(overlay[4]?.customShiftLabel, "the Nav rule replaces the Base one")
        XCTAssertEqual(overlay[38]?.outputKeyCode, 38)
    }

    func testTheLeader() async throws {
        let setup = Setup(name: "leader", rules: [Self.rule("Nav", "h", "c", layer: .navigation)], asks: [
            Ask(key: "h", types: nil, owner: .nobody), Ask(key: "h", layer: "nav", types: "c", owner: .rule("Nav"))
        ])
        let leader = LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true)
        try await check(setup, leader: leader)
        let manager = try await save(setup, leader: leader)
        let typed = try await pressed("d:spc t:400 d:h t:50 u:h t:50 u:spc t:250", manager: manager)
        XCTAssertEqual(typed, ["c"], "engine: holding the Leader")
    }

    /// The simulator has no keyboards, so this covers every keyboard without its own output.
    func testARuleForOneKeyboard() async throws {
        let devices = [DeviceKeyOverride(deviceHash: "0xAAAA0000", output: .keystroke(key: "x"))]
        let setup = Setup(name: "one keyboard", rules: [Self.rule("Device", "e", "b", devices: devices)],
                          asks: [Ask(key: "e", types: "b", owner: .rule("Device"))])
        try await check(setup)
        let manager = try await save(setup)
        let shown = await RulesFacade(store: manager.customRulesStore).showRule(input: "e")
        let mapped = manager.getCustomRule(forInput: "e", layer: .base)
        XCTAssertEqual(shown?.deviceOverrides?.count, 1)
        XCTAssertEqual(mapped?.deviceOverrides ?? [], devices)
    }

    func testAChordInEitherOrder() async throws {
        let manager = try await save(Setup(name: "chord", rules: [Self.rule("Chord", "s d", "b")], asks: []))
        for input in ["s d", "d s"] {
            let keys = input.split(separator: " ")
            let typed = try await pressed("d:\(keys[0]) t:5 d:\(keys[1]) t:60 u:\(keys[0]) u:\(keys[1]) t:300", manager: manager)
            XCTAssertEqual(typed, ["b"], "engine: \(input)")
            XCTAssertEqual(manager.getCustomRule(forInput: input, layer: .base)?.title, "Chord", "Mapper: \(input)")
            let shown = await RulesFacade(store: manager.customRulesStore).showRule(input: input)
            XCTAssertEqual(shown?.title, "Chord", "command line: \(input)")
        }
    }

    // MARK: - Comparing

    private func check(_ setup: Setup, leader: LeaderKeyPreference? = nil) async throws {
        let manager = try await save(setup, leader: leader)
        let mapper = try LayerKeyMapper(simulatorService: .forTesting(simulatorPath: SimulatorFixture.requirePath()), simulatorEnabled: { true })
        let enabled = manager.ruleCollections.filter(\.isEnabled)
        for ask in setup.asks {
            let at = "\(setup.name): \(ask.key) on \(ask.layer)\(ask.app == nil ? "" : " in the app")"
            let layer = RuleCollectionLayer(kanataName: ask.layer)
            let keyCode = try XCTUnwrap(KanataKeyCodeMap.keyCode(for: ask.key), at)
            let wanted = try XCTUnwrap(KanataKeyCodeMap.keyCode(for: ask.types ?? ask.key), at)

            // What the engine types.
            let name = mapper.toSimulatorKeyName(OverlayKeyboardView.keyCodeToKanataName(keyCode))
            let start = "ls:\(ask.layer) " + (ask.app.map { "vk:\($0.mapping.virtualKeyName):press t:20 " } ?? "")
            let typed = try await pressed(start + "d:\(name) t:50 u:\(name) t:250", manager: manager)
            XCTAssertEqual(typed.map(KanataKeyCodeMap.keyCode(for:)), [wanted], "engine: \(at)")
            if let shifted = ask.shifted {
                let typed = try await pressed(start + "d:lsft t:20 d:\(name) t:50 u:\(name) t:20 u:lsft t:250", manager: manager)
                XCTAssertEqual(typed.last, shifted, "engine with Shift: \(at)")
            }

            // The overlay.
            let simulated = try await mapper.getMapping(for: ask.layer, configPath: manager.configurationService.configurationPath,
                                                        layout: .macBookUS, collections: enabled).mapping
            let info = LayerMappingBuilder.overlayMapping(
                from: simulated, customRules: manager.customRules, ruleCollections: enabled, layer: ask.layer,
                appOverrides: ask.app?.overrides ?? []
            )[keyCode]
            XCTAssertNotNil(info, "overlay: \(at)")
            XCTAssertEqual(info?.outputKeyCode, wanted, "overlay: \(at)")
            XCTAssertEqual(info?.customShiftLabel, ask.shifted.map(KeyDisplayFormatter.format), "overlay Shift label: \(at)")
            var collection: UUID?
            if case let .collection(id) = ask.owner { collection = id }
            XCTAssertEqual(info?.collectionId, collection, "overlay owner: \(at)")

            // The Mapper and the command line edit the normal rule, also while an app has its own.
            guard ask.app == nil else { continue }
            var title: String?
            if case let .rule(name) = ask.owner { title = name }
            let mapped = manager.getCustomRule(forInput: ask.key, layer: layer)
            XCTAssertEqual(mapped?.title, title, "Mapper: \(at)")
            let shown = await RulesFacade(store: manager.customRulesStore).showRule(input: ask.key, layer: ask.layer)
            XCTAssertEqual(shown?.title, title, "command line: \(at)")
            if title != nil {
                XCTAssertEqual(shown?.isEnabled, true, "command line: \(at)")
                XCTAssertEqual(shown.flatMap { KanataKeyCodeMap.keyCode(for: $0.action.outputString) }, wanted, "command line: \(at)")
            }
        }
        // The Gallery says a pack is on exactly when its rules are.
        let tracker = InstalledPackTracker(fileURL: directory(of: manager).appendingPathComponent("installed-packs.json"))
        for collection in setup.collections {
            let pack = try XCTUnwrap(PackRegistry.starterKit.first { $0.associatedCollectionID == collection.id })
            let record = try await PackInstaller.shared.reconcileInstallRecord(for: pack, manager: manager, installedPackTracker: tracker)
            XCTAssertEqual(record != nil, collection.isEnabled, "Gallery: \(setup.name)")
        }
    }

    private func directory(of manager: RuleCollectionsManager) -> URL {
        URL(fileURLWithPath: manager.configurationService.configurationPath).deletingLastPathComponent()
    }

    private func save(_ setup: Setup, leader: LeaderKeyPreference? = nil) async throws -> RuleCollectionsManager {
        try SessionBridgeTestFixture.requireAvailable()
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        manager.ruleCollections = setup.collections
        manager.customRules = setup.rules
        let service = manager.configurationService
        let suite = "RuleAgreementTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        try defaults.set(JSONEncoder().encode(leader ?? .default), forKey: PreferencesService.leaderKeyPreferenceKey)
        try await service.saveRuleState(
            ruleCollections: setup.collections, customRules: setup.rules,
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore, preferenceDefaults: defaults
        )
        if !setup.apps.isEmpty {
            let store = AppKeymapStore.testStore(at: directory(of: manager).appendingPathComponent("AppKeymaps.json"))
            try await service.operationGate.withOperation { @MainActor permit in
                try await service.importKarabinerAppKeymaps(setup.apps, store: store, mutationPermit: permit)
            }
        }
        return manager
    }

    private func pressed(_ events: String, manager: RuleCollectionsManager) async throws -> [String] {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        let result = try await simulator.simulateRaw(simContent: events, configPath: manager.configurationService.configurationPath)
        return result.events.compactMap { event in
            guard case let .output(_, action, key) = event, action == .press else { return nil }
            return LayerKeyMapper.normalizeKeyName(key.lowercased())
        }
    }
}
