import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// The whole path with nothing real: apps, files and the command line tool are
/// made up, rules live in a temporary folder, and the real engine types the result.
@MainActor
final class WindowManagerMenuServiceTests: KeyPathTestCase {
    private typealias ID = RuleCollectionIdentifier
    private typealias App = WindowManagerMenuService.RunningApp

    private final class World {
        var running: [App] = []
        var aeroSpace: String? = #"{"main":{"binding":{"alt-h":"focus left","alt-shift-h":"move left","alt-ctrl-j":"join-with down","alt-1":"workspace 1"}}}"#
        var spaceman: String? = "[shortcuts]\nmodifier = \"ctrl+alt+cmd\""
        var fileChanged: (@MainActor () -> Void)?
        var reloads = 0
        var reads = 0
        var pauses = 0
        var onPause: () -> Void = {}
        /// Suspends the command line tool, or the clock, until the test lets it go.
        var toolHangs: AsyncStream<Never>?
        var clockHangs = false
        /// The slow retry goes on for as long as the app runs, so it waits forever unless a test sets this.
        var onRetry: (() -> Void)?
        var typesUSLetters = true
        var macOS: [OwnedShortcut] = []
        var pressed: [WindowManagerShortcut] = []
    }

    private actor Runner: SubprocessRunning {
        let answer: @MainActor ([String]) async -> String?
        init(answer: @escaping @MainActor ([String]) async -> String?) {
            self.answer = answer
        }

        func run(_: String, args: [String], timeout _: TimeInterval?) async throws -> ProcessResult {
            let output = await answer(args)
            return ProcessResult(exitCode: output == nil ? 1 : 0, stdout: output ?? "", stderr: "", duration: 0)
        }

        func launchctl(_: String, _: [String]) async throws -> ProcessResult {
            throw CancellationError()
        }
    }

    private let aeroSpace = App(bundleID: "bobko.aerospace", launched: Date(timeIntervalSince1970: 100), version: "0.22.2")
    private let spaceman = App(bundleID: "anomaly.spaceman", launched: Date(timeIntervalSince1970: 200), version: "0.3.11")

    private let omniWM = App(bundleID: "com.barut.OmniWM", launched: Date(timeIntervalSince1970: 300), version: "0.9.7")

    private var directory: URL!
    private var world: World!
    private var defaults: IsolatedPreferenceDefaults!
    private var manager: RuleCollectionsManager!
    private var service: WindowManagerMenuService!

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("window-managers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let world = World()
        self.world = world

        let defaults = try IsolatedPreferenceDefaults()
        self.defaults = defaults
        let manager = makeManager(hiding: HeldRules.hidden)
        manager.ruleCollections = RuleCollectionCatalog().defaultCollections()
        manager.customRules = [CustomRule(input: "f18", action: .keystroke(key: "f19"), createdAt: Date(timeIntervalSince1970: 42))]
        let collections = manager.ruleCollectionStore
        try await manager.configurationService.saveRuleState(
            ruleCollections: manager.ruleCollections, customRules: manager.customRules,
            collectionStore: collections, customStore: manager.customRulesStore, preferenceDefaults: defaults.defaults
        )
        self.manager = manager

        let access = WindowManagerAccess(
            home: "/nobody", environment: [:],
            runner: Runner { args in
                world.reads += 1
                if let hang = world.toolHangs { for await _ in hang {} }
                return args.contains("--config-path") ? "/nobody/.aerospace.toml\n" : world.aeroSpace
            },
            isExecutable: { $0 == "/usr/local/bin/aerospace" },
            readText: { $0.hasSuffix("Spaceman/config.toml") ? world.spaceman : $0.hasSuffix("omniwm/settings.luau") ? "return {}" : "" },
            fileExists: { _ in false },
            typesUSLetters: { world.typesUSLetters }
        )
        service = WindowManagerMenuService(
            access: access, runningApps: { world.running },
            pause: { duration in
                let isRetry = duration == WindowManagerMenuService.retryPause
                if isRetry, let onRetry = world.onRetry {
                    world.onRetry = nil
                    return onRetry()
                }
                if !isRetry { world.pauses += 1 }
                if world.clockHangs || isRetry {
                    let (untilCancelled, open) = AsyncStream<Never>.makeStream()
                    for await _ in untilCancelled {}
                    withExtendedLifetime(open) {}
                    try Task.checkCancellation()
                }
                world.onPause()
            },
            watch: { _, changed in world.fileChanged = changed },
            choices: defaults.defaults,
            press: { world.pressed.append($0) }
        )
        service.connect(
            isEnabled: { await collections.loadCollections().contains { $0.id == ID.windowManagerMenu && $0.isEnabled } },
            apply: { menu in
                await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
                    await manager.applyWindowManagerMenu(menu)
                }
            },
            otherShortcuts: {
                .init(macOS: world.macOS, rules: ShortcutClashFinder.ruleOutputs(
                    collections: manager.ruleCollections, customRules: manager.customRules
                ))
            },
            turnOff: { rule in
                guard case let .custom(id) = rule else { return XCTFail("\(rule)") }
                await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
                    _ = await manager.toggleCustomRule(id: id, isEnabled: false)
                }
            }
        )
    }

    /// KeyPath as a build that hides these rules would start it, on the same files.
    private func makeManager(hiding hidden: Set<UUID>) -> RuleCollectionsManager {
        let collections = RuleCollectionStore(
            fileURL: directory.appendingPathComponent("RuleCollections.json"), catalog: RuleCollectionCatalog(hiding: hidden)
        )
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let configuration = ConfigurationService.sessionTestService(
            configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules,
            deviceSelectionStore: .testStore(at: directory.appendingPathComponent("DeviceSelections.json"))
        )
        let manager = RuleCollectionsManager(
            ruleCollectionStore: collections, customRulesStore: rules, configurationService: configuration,
            keymapPreferences: defaults.defaults,
            preferencesService: PreferencesService(leaderDefaults: defaults.defaults, defaults: defaults.defaults),
            installedPackTracker: InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json")),
            notificationCenter: NotificationCenter()
        )
        manager.onPrerequisiteSetup = { _, apply in await apply([ID.leaderKey]) }
        manager.onRulesChanged = { [world = world!] in
            world.reloads += 1
            return ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied)
        }
        manager.onError = { XCTFail($0) }
        return manager
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        (service, manager, world, defaults) = (nil, nil, nil, nil)
        try await super.tearDown()
    }

    private func turnOn() async {
        await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            await manager.updateCollectionOutput(id: ID.leaderKey, output: "space")
            _ = await manager.toggleCollection(id: ID.windowManagerMenu, isEnabled: true, bypassOwnershipCheck: true)
        }
        await service.rulesChanged()
        await service.refreshTask?.value
    }

    private func apps(_ running: [App]) async {
        world.running = running
        service.runningAppsChanged()
        await service.refreshTask?.value
    }

    private func savedRules() throws -> [Data] {
        try ["RuleCollections.json", "CustomRules.json"].map { try Data(contentsOf: directory.appendingPathComponent($0)) }
    }

    private func typed(_ script: String) async throws -> String {
        let result = try await SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
            .simulateRaw(simContent: script, configPath: manager.configurationService.configurationPath)
        return result.events.compactMap { event in
            guard case let .output(_, action, key) = event, action == .press else { return nil }
            return key.lowercased()
        }.joined(separator: " ")
    }

    /// Hold the Leader key, tap Z, then type.
    private func menu(_ keys: String) -> String {
        "d:spc t:400 d:z t:30 u:z t:30 \(keys) t:50 u:spc t:50"
    }

    func testMenuFollowsTheRunningAppAndLeavesSavedRulesAlone() async throws {
        await apps([aeroSpace])
        XCTAssertEqual(service.status, .off)
        XCTAssertEqual(world.reads, 0, "Nothing is read before the person turns it on")

        await turnOn()
        let saved = try savedRules()
        let shiftH = "d:lsft t:30 d:h t:30 u:h t:30 u:lsft"
        for (keys, sends) in [
            ("d:h t:30 u:h", "lalt h"), (shiftH, "lsft lalt h"), ("d:rctl t:30 d:j t:30 u:j t:30 u:rctl", "rctl lctl lalt j"),
            ("d:1 t:30 u:1", "lalt 1"),
            // Not in the menu, so nothing is sent but the Control key itself.
            ("d:rctl t:30 d:h t:30 u:h t:30 u:rctl", "rctl"),
        ] {
            let result = try await typed(menu(keys))
            XCTAssertEqual(result, sends, keys)
        }

        // The newest app wins, and each change is one reload.
        var reloads = world.reloads
        await apps([aeroSpace, spaceman])
        XCTAssertEqual(service.menu?.appName, "Spaceman")
        let spacemanTyped = try await typed(menu(shiftH))
        XCTAssertEqual(spacemanTyped, "lsft lctl lalt lmet h")
        reloads += 1
        XCTAssertEqual(world.reloads, reloads)

        // OmniWM's own shortcuts use arrows and every combination of Shift and Control.
        await apps([aeroSpace, spaceman, omniWM])
        for (keys, sends) in [
            ("d:left t:30 u:left", "lalt left"), ("d:lctl t:30 d:lsft t:30 d:left t:30 u:left t:30 u:lsft t:30 u:lctl", "lctl lsft lalt left"),
            ("d:lctl t:30 d:3 t:30 u:3 t:30 u:lctl", "lctl lalt 3"), ("d:grv t:30 u:grv", "lalt grv"),
        ] {
            let result = try await typed(menu(keys))
            XCTAssertEqual(result, sends, keys)
        }
        await apps([aeroSpace, spaceman])
        XCTAssertEqual(service.menu?.appName, "Spaceman")
        reloads += 2

        // Nothing new: same apps, same shortcuts, or a rule save that isn't about this.
        service.runningAppsChanged()
        await service.rulesChanged()
        await service.refresh()
        world.fileChanged?()
        await service.refreshTask?.value
        XCTAssertEqual(world.reloads, reloads)
        world.spaceman = "[shortcuts]\nmodifier = \"cmd\""
        world.fileChanged?()
        await service.refreshTask?.value
        XCTAssertEqual(service.menu?.mainModifier, .command)
        XCTAssertEqual(world.reloads, reloads + 1)

        await apps([])
        XCTAssertEqual(service.status, .notRunning)
        XCTAssertEqual(world.reloads, reloads + 2)
        let withoutApp = try await typed(menu("d:h t:30 u:h"))
        XCTAssertFalse(withoutApp.contains("lmet"), withoutApp)
        XCTAssertEqual(try savedRules(), saved)
    }

    /// Turning the menu on with clashes still turns it on; the page lists them and each choice lasts.
    func testClashesAreListedAndEachChoiceLasts() async throws {
        func listed() -> [String] {
            service.clashes.map { clash in
                let who = switch clash.party {
                case let .macOS(name): name
                case let .keyPathRule(name, _): "rule \(name)"
                case .unchecked: "try it"
                }
                return "\(WindowManagerStatusBlock.keys(clash.shortcut)) \(who)"
            }
        }
        func save(_ rule: CustomRule) async {
            await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
                _ = await manager.saveCustomRule(rule)
            }
            await service.rulesChanged()
        }
        world.macOS = [OwnedShortcut(name: "Mission Control", modifiers: [.option], key: "h")]
        await save(CustomRule(title: "Mail", input: "f17", action: .keystroke(key: "A-1")))
        await apps([aeroSpace])
        XCTAssertEqual(listed(), [], "Nothing is checked before the person turns it on")

        await turnOn()
        XCTAssertEqual(service.menu?.appName, "AeroSpace", "A clash doesn't stop the menu")
        XCTAssertEqual(listed(), ["⌥H Mission Control", "⌥1 rule Mail"])

        // Left out: the menu stops sending it, and stays that way when the app comes back.
        let focusLeft = try XCTUnwrap(service.clashes.first?.shortcut)
        await service.leaveOut(focusLeft)
        XCTAssertEqual(listed(), ["⌥1 rule Mail"])
        XCTAssertEqual(service.leftOut, [focusLeft])
        let plainH = try await typed(menu("d:h t:30 u:h"))
        XCTAssertFalse(plainH.contains("lalt"), plainH)
        let shiftH = try await typed(menu("d:lsft t:30 d:h t:30 u:h t:30 u:lsft"))
        XCTAssertEqual(shiftH, "lsft lalt h", "Only that one shortcut is left out")
        await apps([])
        XCTAssertEqual(service.leftOut, [])
        await apps([aeroSpace])
        XCTAssertEqual(service.leftOut, [focusLeft])

        guard case let .keyPathRule(_, rule) = service.clashes.first?.party else { return XCTFail("\(service.clashes)") }
        await service.turnOffRule(rule)
        XCTAssertEqual(listed(), [])
        XCTAssertEqual(manager.customRules.first { $0.title == "Mail" }?.isEnabled, false)

        await service.putBack(focusLeft)
        XCTAssertEqual(listed(), ["⌥H Mission Control"])
        XCTAssertEqual(service.leftOut, [])
        let back = try await typed(menu("d:h t:30 u:h"))
        XCTAssertEqual(back, "lalt h")

        // With a Hyper key, a shortcut on all four modifiers is offered to try, and pressed only when asked.
        await save(CustomRule(title: "Hyper", input: "f16", action: .hyper))
        await apps([aeroSpace, spaceman])
        XCTAssertEqual(listed().count, 18)
        XCTAssertEqual(listed().first, "⌃⌥⇧⌘` try it")
        XCTAssertEqual(world.pressed, [])
        let sendToOne = try XCTUnwrap(service.clashes.first?.shortcut)
        service.tryOut(sendToOne)
        XCTAssertEqual(world.pressed, [sendToOne])
        service.nothingElseHappened(sendToOne)
        XCTAssertEqual(listed().first, "⌃⌥⇧⌘H try it")
        await service.refresh()
        XCTAssertEqual(listed().count, 17, "The answer is remembered")
    }

    /// A public build opens the files of a local one, with the menu on and in the live config.
    func testPublicBuildDropsTheMenuAndKeepsTheSavedRule() async throws {
        await turnOn()
        await apps([aeroSpace])
        let config = { try String(contentsOfFile: self.manager.configurationService.configurationPath, encoding: .utf8) }
        XCTAssertTrue(try config().contains(WindowManagerMenu.layer))
        let local = manager.ruleCollections

        let publicBuild = makeManager(hiding: [ID.windowManagerMenu])
        await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            await publicBuild.bootstrap()
            XCTAssertEqual(publicBuild.ruleCollections, local.filter { $0.id != ID.windowManagerMenu })
            XCTAssertEqual((try? config())?.contains(WindowManagerMenu.layer), false)
            let saved = await publicBuild.saveCustomRule(CustomRule(input: "f17", action: .keystroke(key: "f16")))
            XCTAssertTrue(saved)
        }
        XCTAssertFalse(try config().contains(WindowManagerMenu.layer))

        // The next local build has it on again, and the edit made in between.
        manager = makeManager(hiding: HeldRules.hidden)
        await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            await manager.bootstrap()
        }
        let byID = { (rules: [RuleCollection]) in rules.sorted { $0.id.uuidString < $1.id.uuidString } }
        XCTAssertEqual(byID(manager.ruleCollections), byID(local))
        XCTAssertEqual(manager.customRules.map(\.input).sorted(), ["f17", "f18"])
    }

    func testSettingsThatCannotBeReadSaySoAndTakeTheMenuAway() async {
        await apps([spaceman])
        await turnOn()
        XCTAssertNotNil(service.menu)

        // Spaceman quits as AeroSpace opens: its menu goes before the wait for AeroSpace ends.
        let answer = world.aeroSpace
        world.aeroSpace = nil
        world.pauses = 0
        world.onPause = { [world, service] in
            XCTAssertNil(service?.menu)
            if world?.pauses == 2 { world?.aeroSpace = answer }
        }
        await apps([aeroSpace])
        XCTAssertEqual(service.menu?.appName, "AeroSpace")

        world.onPause = {}
        world.spaceman = "[shortcuts]\nmodifier = "
        await apps([aeroSpace, spaceman])
        guard case let .unreadable(name, reason) = service.status else { return XCTFail("\(service.status)") }
        XCTAssertEqual(name, "Spaceman")
        XCTAssertTrue(reason.contains("2"), reason)
        XCTAssertNil(service.menu)
    }

    /// The retry runs in its own task, so wait for what it does.
    private func wait(until done: @MainActor () -> Bool) async {
        for _ in 0 ..< 1000 where !done() {
            await Task.yield()
            await service.refreshTask?.value
        }
    }

    /// None of this was asked for by the person, so it stays quiet: `onError` fails the test.
    func testChangesNobodyAskedForAreQuietKeepBackupsAndTryAgain() async throws {
        await turnOn()
        let backups = { try FileManager.default.contentsOfDirectory(atPath: self.directory.appendingPathComponent(".backups").path).sorted() }
        let before = try backups()
        XCTAssertFalse(before.isEmpty)
        for _ in 0 ..< 3 {
            await apps([aeroSpace])
            await apps([])
        }
        XCTAssertEqual(try backups(), before, "Only the latest five are kept, so these must not push the person's out")

        // AeroSpace answers only once it has its permission, which can take minutes.
        let answer = world.aeroSpace
        world.aeroSpace = nil
        world.onRetry = { [world, service] in
            guard case .unreadable = service?.status else { return XCTFail("Said nothing while waiting") }
            world?.onRetry = { world?.aeroSpace = answer }
        }
        await apps([aeroSpace])
        await wait { self.service.menu != nil }
        XCTAssertEqual(service.menu?.appName, "AeroSpace")

        // It loads new settings without a word; the menu catches up when it closes.
        world.aeroSpace = answer?.replacingOccurrences(of: "alt-1", with: "alt-2")
        service.layerChanged(WindowManagerMenu.layer)
        await service.refreshTask?.value
        XCTAssertEqual(service.menu?.rows.contains { $0.key == "1" }, true, "Not while its keys are held")
        service.layerChanged("base")
        await service.refreshTask?.value
        XCTAssertEqual(service.menu?.rows.contains { $0.key == "2" }, true)

        // A config edited by hand is never overwritten.
        let config = URL(fileURLWithPath: manager.configurationService.configurationPath)
        let managed = try Data(contentsOf: config)
        let edited = Data("(defsrc a) (deflayer base b)".utf8)
        try edited.write(to: config)
        world.onRetry = { [service] in
            XCTAssertEqual(service?.status, .unsaved(appName: "AeroSpace"))
            XCTAssertNotNil(service?.menu)
            XCTAssertEqual(try? Data(contentsOf: config), edited)
            XCTAssertNotNil(try? managed.write(to: config))
        }
        await apps([])
        await wait { self.service.menu == nil }
        XCTAssertEqual(service.status, .notRunning)
        XCTAssertNil(service.menu)
    }

    func testSpacemanMenuFollowsTheKeyboardLanguage() async {
        await apps([spaceman])
        await turnOn()
        for letters in [false, true] {
            world.typesUSLetters = letters
            service.keyboardLanguageChanged()
            await service.refreshTask?.value
            XCTAssertEqual(service.menu != nil, letters)
        }
    }

    /// KeyPath starts the person's rules after this, so it can't wait on another app.
    func testStartWaitsForAQuickAnswerOnly() async {
        await turnOn()
        world.running = [aeroSpace]
        world.clockHangs = true
        await service.readAtStart()
        XCTAssertEqual(service.menu?.appName, "AeroSpace", "A quick answer is in the first config")

        world.running = []
        await service.refresh()
        world.clockHangs = false
        world.running = [aeroSpace]
        let (hang, release) = AsyncStream<Never>.makeStream()
        world.toolHangs = hang
        var started = false
        let start = Task {
            await service.readAtStart()
            started = true
        }
        for _ in 0 ..< 1000 where !started {
            await Task.yield()
        }
        XCTAssertTrue(started, "Started without it")
        XCTAssertNil(service.menu)
        world.toolHangs = nil
        release.finish()
        await start.value
        await service.refreshTask?.value
        XCTAssertEqual(service.menu?.appName, "AeroSpace", "Added once it answers")
    }

    /// The person already uses Leader → Z, so turning this on is refused as any other clash is.
    func testLeaderKeyTheirRulesUseStaysTheirs() async {
        let theirs = CustomRule(input: "z", action: .keystroke(key: "f13"), targetLayer: .navigation)
        manager.onError = { _ in }
        let added = await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            await manager.saveCustomRule(theirs)
        }
        XCTAssertTrue(added)
        await apps([aeroSpace])
        await turnOn()
        XCTAssertEqual(manager.customRules.first { $0.id == theirs.id }?.isEnabled, true)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == ID.windowManagerMenu }?.isEnabled, false)
        XCTAssertEqual(service.status, .off)
    }

    func testOmniWMFileIsFoundAndWhatItCannotShowIsSaid() async throws {
        let list = #"return { hotkeys = { { id = "focus.left", binding = "Option+H" } } }"#
        typealias Case = (environment: [String: String], files: [String: String], version: String, says: [String]?)
        let cases: [Case] = [
            ([:], ["/nobody/.config/omniwm/settings.luau": list], "2.0", []),
            (["XDG_CONFIG_HOME": "/xdg"], ["/xdg/omniwm/settings.luau": list, "/xdg/omniwm/init.luau": ""], "2.0", ["init.luau"]),
            (["XDG_CONFIG_HOME": "relative"], ["/nobody/.config/omniwm/settings.luau": "return {}"], "2.0", ["2.0"]),
            ([:], ["/nobody/.config/omniwm/settings.luau": "return {}"], OmniWMShortcuts.builtInVersion, []),
            ([:], [:], "0.8.0", nil),
        ]
        for example in cases {
            let access = WindowManagerAccess(
                home: "/nobody", environment: example.environment, runner: Runner { _ in nil }, isExecutable: { _ in false },
                readText: { example.files[$0] }, fileExists: { example.files[$0] != nil }, typesUSLetters: { false }
            )
            let reader = try XCTUnwrap(WindowManagerReader.all.first { $0.bundleID == "com.barut.OmniWM" })
            let path = try await reader.settingsPath(access)
            guard let says = example.says else {
                do {
                    _ = try await reader.read(path, example.version, access)
                    XCTFail("Read a file that isn't there")
                } catch { XCTAssertTrue(error.localizedDescription.contains("settings.luau")) }
                continue
            }
            let reading = try await reader.read(path, example.version, access)
            XCTAssertFalse(reading.shortcuts.isEmpty)
            XCTAssertEqual(reading.note == nil, says.isEmpty, "\(example)")
            for text in says {
                XCTAssertTrue(reading.note?.contains(text) == true, "\(example)")
            }
        }
    }

    func testListShowsTheKeyToPressAndTheShortcutToLearn() throws {
        let shortcuts = try AeroSpaceShortcuts.read(modes: XCTUnwrap(world.aeroSpace), settings: nil)
        let hud = try ContextHUDViewModel(defaults: IsolatedPreferenceDefaults().defaults)
        hud.update(menu: WindowManagerMenu(appName: "AeroSpace", bundleID: "bobko.aerospace", shortcuts: shortcuts))
        XCTAssertEqual(hud.page.rows.map { "\($0.section ?? "") \($0.key) \($0.title) \($0.detail ?? "")" }, [
            "Focus H Focus left ⌥H", "Move ⇧H Move left ⌥⇧H", "Go to workspace 1 Workspace 1 ⌥1", "Other ⌃J join-with down ⌃⌥J",
        ])

        // Ten numbered workspaces are one line; lettered ones and a short run keep their own.
        for (menu, expected) in try [
            (WindowManagerMenu(appName: "Spaceman", bundleID: "anomaly.spaceman",
                               shortcuts: SpacemanShortcuts.read(settings: TOMLDocument("[shortcuts]\nmodifier = \"ctrl+alt+cmd\""))),
             ["1–0 Workspace 1–10 ⌃⌥⌘1–0", "⇧1–0 Send to workspace 1–10 ⌃⌥⇧⌘1–0"]),
            (WindowManagerMenu(appName: "AeroSpace", bundleID: "bobko.aerospace", shortcuts: AeroSpaceShortcuts.read(modes: #"""
            {"main":{"binding":{"alt-1":"workspace 1","alt-2":"workspace 2","alt-3":"workspace 3","alt-5":"workspace 5","alt-7":"workspace 8",
            "alt-d":"workspace D","alt-shift-1":"move-node-to-workspace 1","alt-shift-2":"move-node-to-workspace 2"}}}
            """#, settings: nil)),
            ["1–3 Workspace 1–3 ⌥1–3", "5 Workspace 5 ⌥5", "7 Workspace 8 ⌥7", "D Workspace D ⌥D",
             "⇧1 Send to workspace 1 ⌥⇧1", "⇧2 Send to workspace 2 ⌥⇧2"]),
            (WindowManagerMenu(appName: "OmniWM", bundleID: "com.barut.OmniWM", shortcuts: OmniWMShortcuts.read(settings: "return {}").shortcuts),
             ["1–9 Workspace 1–9 ⌥1–9", "⇧1–9 Send to workspace 1–9 ⌥⇧1–9"]),
        ] {
            hud.update(menu: menu)
            let lines = hud.page.rows.map { "\($0.key) \($0.title) \($0.detail ?? "")" }.filter { $0.contains(/orkspace [0-9D]/) }
            XCTAssertEqual(lines, expected)
        }
        // OmniWM's is the longest list, and all of it fits on a small MacBook's screen.
        XCTAssertEqual(hud.page.rows.first { $0.title == "Move column left" }?.key, "⌃⇧←")
        XCTAssertEqual(ShortcutLayout(rows: hud.page.rows, screen: CGSize(width: 1280, height: 740)).sheetCount, 1)

        hud.update(
            layerName: "nav", keyMap: [6: .layerSwitch(displayLabel: "z", collectionId: ID.windowManagerMenu)],
            collections: [], style: .shortcuts, windowManagerName: "AeroSpace"
        )
        XCTAssertEqual(hud.page.rows.map(\.title), ["AeroSpace"])
    }
}
