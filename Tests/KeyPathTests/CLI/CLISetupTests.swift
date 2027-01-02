import Foundation
@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
import XCTest

/// Setting KeyPath up from the command line.
final class CLISetupTests: XCTestCase {
    /// Every option of every collection can be set by the name it is listed under.
    /// An option the app gains is found here by itself; one the command line
    /// can't set, or lists without saying what it takes, fails.
    func testEveryOptionCanBeListedAndSet() throws {
        let freeText: Set = ["key", "tap", "hold"]
        var count = 0
        for collection in RuleCollectionCatalog().defaultCollections() {
            for option in try PackOptions.list(for: collection) {
                count += 1
                let name = "\(collection.name) \(option.name)"
                let isWord = Int(option.value) == nil && !["true", "false"].contains(option.value)
                    && !option.value.hasPrefix("[") && !option.value.hasPrefix("{") && !option.value.contains(",")
                if isWord { XCTAssertTrue(freeText.contains(option.name) || !option.choices.isEmpty, "\(name) doesn't say what it takes") }

                var values = option.choices + (option.value.isEmpty ? [] : [option.value])
                if let number = Int(option.value), number > 1 { values.append("\(number - 1)") }
                if option.value == "true" || option.value == "false" { values.append(option.value == "true" ? "false" : "true") }
                for value in values {
                    let changed = try PackOptions.applying([(option.name, value)], to: collection)
                    let now = try PackOptions.list(for: changed).first { $0.name == option.name }?.value
                    XCTAssertEqual(now, value, name)
                }
                if !option.choices.isEmpty, !freeText.contains(option.name) {
                    XCTAssertThrowsError(try PackOptions.applying([(option.name, "nonsense")], to: collection), name)
                }
            }
            XCTAssertThrowsError(try PackOptions.applying([("no-such-option", "1")], to: collection))
        }
        XCTAssertGreaterThan(count, 50, "The options themselves weren't found")
    }

    /// Every setting takes each value it lists, keeps it, and refuses anything else.
    /// A new `PreferencesService` setting fails here until the command line has it.
    @MainActor
    func testEveryAppSettingCanBeListedAndSet() async throws {
        let suite = "AppSettings-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = PreferencesService(
            leaderDefaults: defaults, defaults: defaults, notificationCenter: NotificationCenter(),
            logger: AppLogger(enableConsoleLogging: false)
        )
        var (login, shortcuts, scripts) = (false, true, true)
        @MainActor final class Saves { var work = true }
        let saves = Saves()
        var sound = (id: SoundProfile.off.id, volume: Float(0.7))
        let settings = await AppSettings(preferences: preferences, defaults: defaults, services: .init(
            loginItem: { login }, setLoginItem: { login = $0 },
            globalShortcuts: { shortcuts }, setGlobalShortcuts: { shortcuts = $0 },
            shortcuts: GlobalHotkeyService(defaults: defaults, system: .none),
            sound: { sound }, setSound: { sound.id = $0.id }, setVolume: { sound.volume = $0 },
            scripts: { scripts }, stopScripts: { scripts = false },
            selectKeyboardLayout: { defaults.set($0, forKey: LayoutPreferences.layoutIdKey) },
            applyLeaderTiming: { if saves.work { preferences.stageShortcutListGenerationInput($0) }; return saves.work },
            applyKeymap: { id, punctuation in
                if saves.work { KeymapPreferences.testSave(id, includePunctuation: punctuation, to: defaults) }
                return saves.work
            }
        ))

        // Only the person at the Mac can start logging their key presses; anyone can stop it.
        // These act on the real updater or on shared flags, so only their listing is checked.
        let readOnlyHere: Set = ["check-for-updates", "install-updates", "update-channel", "learning-tips", "scripts", "debug-logging"]
        for setting in settings.list() {
            let range = setting.choices.first.flatMap { choice -> [String]? in
                let ends = choice.split(separator: "-").map(String.init)
                return setting.choices.count == 1 && ends.count == 2 && ends.allSatisfy { Int($0) != nil } ? ends : nil
            }
            if range == nil, !setting.choices.isEmpty, setting.name != "neovim-topics" {
                XCTAssertTrue(setting.choices.contains(setting.value), "\(setting.name) is “\(setting.value)”")
            }
            guard !readOnlyHere.contains(setting.name) else { continue }
            let isShortcut = setting.name.hasPrefix("shortcut-")
            let free = isShortcut ? ["control+option+f16", "none"] : ["com.example.one,com.example.two", "none"]
            for value in range ?? (setting.choices.isEmpty ? free : setting.choices) {
                let changed = try await settings.set(setting.name, to: value)
                XCTAssertEqual(changed.value, value, setting.name)
                XCTAssertEqual(settings.list().first { $0.name == setting.name }?.value, value, setting.name)
            }
            if !setting.choices.isEmpty || isShortcut { await refused { _ = try await settings.set(setting.name, to: "nonsense") } }
        }
        _ = try await settings.set("scripts", to: "off")
        XCTAssertFalse(scripts)
        await refused { _ = try await settings.set("scripts", to: "on") }
        await refused { _ = try await settings.set("debug-logging", to: "on") }
        XCTAssertFalse(preferences.debugLogging)
        preferences.debugLogging = true
        _ = try await settings.set("debug-logging", to: "off")
        XCTAssertFalse(preferences.debugLogging)
        await refused { _ = try await settings.set("no-such-setting", to: "on") }
        saves.work = false
        for change in [("leader-hold-delay", "450"), ("leader-keeps-navigation", "while-held"), ("letter-layout", LogicalKeymap.all[0].id)] {
            let before = settings.list()
            await refused { _ = try await settings.set(change.0, to: change.1) }
            XCTAssertEqual(settings.list(), before, "\(change.0) changed although it wasn't saved")
        }

        let elsewhere = [
            "contextHUDHoldDelayCustomMs": "leader-hold-delay sets it", "leaderKeyPreference": "the Leader Key collection's options",
            "accessibilityTestMode": "for testing KeyPath", "secureInputBadgeCount": "a counter", "overlayHiddenHintShowCount": "a counter",
            "hintsSuppressedForApp": "not saved", "unmappedLayerKeyStyle": "one look for everyone, not saved"
        ]
        let covered = Set(settings.settings.compactMap(\.preference)).union(elsewhere.keys)
        let stored = Mirror(reflecting: preferences).children.compactMap(\.label).filter { $0.hasPrefix("_") && !$0.hasPrefix("_$") }.map { String($0.dropFirst()) }
            .filter { !$0.hasPrefix("suppress") }
        XCTAssertGreaterThan(stored.count, 15)
        XCTAssertEqual(Set(stored).subtracting(covered), [], "The command line can't change these")
    }

    @MainActor
    private func refused(_ change: () async throws -> Void, line: UInt = #line) async {
        do {
            try await change()
            XCTFail("Should have been refused", line: line)
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty, line: line)
        }
    }

    /// The real program, from nothing to a working setup, in a home folder of its own.
    /// Each step says what it should print or refuse; a refusal must change nothing.
    func testTheRealProgramSetsUpKeyPath() throws {
        let program = try Program()
        defer { program.remove() }

        // Completions are for this program's own name, in shells that load them.
        for shell in ["zsh", "bash"] {
            try program.shell(shell, """
            eval "$(keypath-cli completions \(shell))" 2>/dev/null
            type _keypath-cli_pack_options >/dev/null || exit 3
            """, prints: "")
        }
        try program.shell("bash", """
        eval "$(keypath-cli completions bash)"
        COMP_WORDS=(keypath-cli pack install home-row-a); COMP_CWORD=3
        _keypath_complete keypath-cli home-row-a install; echo "${COMPREPLY[@]}"
        """, prints: "home-row-arrows")

        try program.run("rule add f13 f14", prints: "f13")
        try program.run("pack install caps-lock-to-escape --setting tap=esc --setting hold=lctl", prints: "")
        try program.run("pack options caps-lock-to-escape", prints: "hold = lctl")
        try program.run("pack install home-row-mods --setting timing.holdDelay=210", prints: "")
        try program.run("pack configure home-row-mods --setting modifierAssignments.a=lctl --setting keySelection=leftOnly", prints: "Configured")
        try program.run("pack options home-row-mods", prints: "enabledKeys = a,d,f,s", "timing.holdDelay = 210", #""a":"lctl""#)

        // Again, as a setup script does: the options still end up as asked.
        try program.run("pack install caps-lock-to-escape --setting hold=hyper", prints: "already installed")
        try program.run("pack options caps-lock-to-escape", prints: "hold = hyper")
        // By the name 'pack list' shows, and by the rule it turned on.
        try program.run("pack configure caps-lock-remap --setting hold=meh", prints: "Configured")
        try program.run("pack configure \(RuleCollectionIdentifier.homeRowMods) --setting timing.holdDelay=215", prints: "Configured Home Row Mods")
        for pack in PackRegistry.starterKit {
            XCTAssertEqual(try CLIPackCatalog.resolvePack(nameOrId: RuleCollectionLookup.slug(for: pack.name))?.id, pack.id)
        }

        for (command, reason) in [
            ("rule disable f13 --dry-run", "can't preview"),
            ("collection disable home-row-mods --dry-run", "can't preview"),
            ("pack install no-such-pack --dry-run", "not found"),
            ("pack configure caps-lock-to-escape --setting hold=banana", "Choose one of: hyper, meh, lctl, lsft"),
            ("pack configure caps-lock-to-escape --setting nope=1", "has no option “nope”"),
            ("pack configure caps-lock-to-escape --setting capsWord.timeoutMs=99999", "between 1000 and 10000"),
            ("pack configure home-row-mods --setting enabledKeys=z", "home row keys"),
            ("pack configure leader-key --setting key=tab", "is off"),
            ("pack install home-row-arrows", "Home Row Mods will be turned off"),
            ("pack install home-row-arrows --setting preset=vim", "Home Row Mods will be turned off"),
            ("collection enable home-row-arrows", "both use: f"),
            ("pack install window-snapping", "needs one of these turned on first"),
            ("pack install window-snapping --enable-required", "needs one of these turned on first"),
            ("pack install no-such-pack", "not found"),
            ("settings set key-labels=words", "KeyPath.app")
        ] {
            try program.refuses(command, saying: reason)
        }

        try program.run("rule remove f13 --dry-run", prints: "f13")
        try program.run("rule list", prints: "f13")
        try program.run("pack install home-row-arrows --on-conflict replace", prints: "")
        try program.run("pack options home-row-mods", prints: "(off)")
        try program.run("config check", prints: "valid")
        try program.run("config show", prints: "f14")
        try program.run("simulate f13", prints: "press f14")
        try program.run("config backup --output \(program.home.path)/backup", prints: "")
        try program.run("pack uninstall home-row-arrows", prints: "")
        try program.run("rule remove f13", prints: "")
        try program.run("config restore \(program.home.path)/backup", prints: "")
        try program.run("rule list", prints: "f13")
        try program.run("pack options home-row-arrows", prints: "preset = inverted-t")
    }

    /// `keypath-cli` as built, laid out as it is inside the app.
    private struct Program {
        let root: URL
        let home: URL
        private let products: URL
        private var settings: URL {
            home.appendingPathComponent(".config/keypath")
        }

        init() throws {
            products = Bundle(for: CLISetupTests.self).bundleURL.deletingLastPathComponent()
            root = FileManager.default.temporaryDirectory.appendingPathComponent("cli-setup-\(UUID().uuidString)")
            home = root.appendingPathComponent("home")
            let contents = root.appendingPathComponent("KeyPath.app/Contents")
            let files = FileManager.default
            for folder in ["MacOS", "Library/KeyPath", "Resources"] {
                try files.createDirectory(at: contents.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            try files.createDirectory(at: home, withIntermediateDirectories: true)
            // The installed command shares the app's identity, which changes how macOS finds its settings.
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.keypath.KeyPath"], format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            try files.copyItem(at: products.appendingPathComponent("keypath-cli"), to: contents.appendingPathComponent("MacOS/keypath-cli"))
            // The program looks beside itself. macOS drops DYLD_FRAMEWORK_PATH when a system shell starts it.
            try files.createSymbolicLink(
                at: contents.appendingPathComponent("MacOS/Sparkle.framework"),
                withDestinationURL: products.appendingPathComponent("Sparkle.framework")
            )
            let engine = try XCTUnwrap(ProcessInfo.processInfo.environment["KEYPATH_SESSION_TEST_BRIDGE_PATH"], "Run through Scripts/run-tests-safe.sh")
            try files.copyItem(atPath: engine, toPath: contents.appendingPathComponent("Library/KeyPath/libkeypath_kanata_host_bridge.dylib").path)
            try files.copyItem(atPath: SimulatorFixture.requirePath(), toPath: contents.appendingPathComponent("Library/KeyPath/kanata-simulator").path)
            for bundle in try files.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
                where bundle.pathExtension == "bundle"
            {
                try files.createSymbolicLink(at: contents.appendingPathComponent("Resources/\(bundle.lastPathComponent)"), withDestinationURL: bundle)
            }
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }

        func run(_ command: String, prints expected: String..., file: StaticString = #filePath, line: UInt = #line) throws {
            let (output, code) = try launch(command)
            XCTAssertEqual(code, 0, "\(command)\n\(output)", file: file, line: line)
            for text in expected where !text.isEmpty {
                XCTAssertTrue(output.contains(text), "\(command)\n\(output)", file: file, line: line)
            }
        }

        func refuses(_ command: String, saying reason: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let before = try saved()
            let (output, code) = try launch(command)
            XCTAssertNotEqual(code, 0, "\(command) should fail\n\(output)", file: file, line: line)
            XCTAssertTrue(output.contains(reason), "\(command)\n\(output)", file: file, line: line)
            XCTAssertEqual(try saved(), before, "\(command) changed something", file: file, line: line)
        }

        func shell(_ shell: String, _ script: String, prints expected: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let (output, code) = try start("/bin/\(shell)", ["-c", script])
            XCTAssertEqual(code, 0, "\(shell): \(output)", file: file, line: line)
            XCTAssertTrue(expected.isEmpty || output.contains(expected), "\(shell): \(output)", file: file, line: line)
        }

        private func saved() throws -> [String: Data] {
            try ["CustomRules.json", "RuleCollections.json", "installed-packs.json", "keypath.kbd"].reduce(into: [:]) { result, name in
                let url = settings.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) { result[name] = try Data(contentsOf: url) }
            }
        }

        private func launch(_ command: String) throws -> (String, Int32) {
            try start(root.appendingPathComponent("KeyPath.app/Contents/MacOS/keypath-cli").path,
                      command.split(separator: " ").map(String.init) + ["--no-json"])
        }

        private func start(_ path: String, _ arguments: [String]) throws -> (String, Int32) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            // The real user's home, settings and app must stay out of reach.
            process.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": "\(root.path)/KeyPath.app/Contents/MacOS:/usr/bin:/bin",
                                   "TMPDIR": root.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(output.contains("NSUserDefaults"), "macOS complained: \(output)")
            return (output, process.terminationStatus)
        }
    }
}
