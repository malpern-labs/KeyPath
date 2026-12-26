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

        for (command, reason) in [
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
            ("pack install no-such-pack", "not found")
        ] {
            try program.refuses(command, saying: reason)
        }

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
            try files.copyItem(at: products.appendingPathComponent("keypath-cli"), to: contents.appendingPathComponent("MacOS/keypath-cli"))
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
                                   "TMPDIR": root.path, "DYLD_FRAMEWORK_PATH": products.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (String(decoding: data, as: UTF8.self), process.terminationStatus)
        }
    }
}
