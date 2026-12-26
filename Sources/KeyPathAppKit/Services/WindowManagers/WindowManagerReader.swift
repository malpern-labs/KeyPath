import Foundation
import KeyPathCore
import KeyPathRulesCore

/// What a reader may touch. Tests replace all of it.
@MainActor
struct WindowManagerAccess {
    var home: String
    var runner: any SubprocessRunning
    var isExecutable: @MainActor (String) -> Bool
    /// Nil when there is no file. Throws when there is one that can't be read.
    var readText: @MainActor (String) throws -> String?
    /// Whether letter keys type what a US keyboard's do.
    var typesUSLetters: @MainActor () -> Bool

    static var live: Self {
        Self(
            home: NSHomeDirectory(),
            runner: SubprocessRunner.shared,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
            readText: { path in
                guard FileManager.default.fileExists(atPath: path) else { return nil }
                return try String(contentsOfFile: path, encoding: .utf8)
            },
            typesUSLetters: {
                let keys = ["a", "h", "j", "k", "l", "m", "q", "w", "y", "z", "minus", "equal", "slash", "grave"]
                let codes = keys.compactMap(KanataKeyCodeMap.keyCode)
                let labels = UCKeyTranslateLabelProvider().labels(for: codes)
                return zip(codes, ["A", "H", "J", "K", "L", "M", "Q", "W", "Y", "Z", "-", "=", "/", "`"]).allSatisfy { labels[$0]?.base == $1 }
            }
        )
    }
}

/// One supported window manager. Add another here.
@MainActor
struct WindowManagerReader {
    struct Reading {
        var shortcuts: [WindowManagerShortcut]
        var note: String?
    }

    let bundleID: String
    let name: String
    /// The settings file, watched for changes.
    let settingsPath: @MainActor (WindowManagerAccess) async throws -> String
    let read: @MainActor (_ settingsPath: String, _ version: String?, WindowManagerAccess) async throws -> Reading

    static let all = [aeroSpace, spaceman]

    static let aeroSpace = WindowManagerReader(
        bundleID: "bobko.aerospace",
        name: "AeroSpace",
        settingsPath: { access in
            try await runAeroSpace(["config", "--config-path"], access).trimmingCharacters(in: .whitespacesAndNewlines)
        },
        read: { path, _, access in
            // The running app reports what it has loaded. The file only says how keys are named.
            let modes = try await runAeroSpace(["config", "--get", "mode", "--json"], access)
            let settings = try access.readText(path).map(TOMLDocument.init)
            let shortcuts = try AeroSpaceShortcuts.read(modes: modes, settings: settings)
            let note = settings?.unreadableLines.first.map {
                String(localized: "KeyPath couldn’t read line \($0) of AeroSpace’s settings file, so it can’t tell whether that line moves any keys.")
            }
            return Reading(shortcuts: shortcuts, note: note)
        }
    )

    static let spaceman = WindowManagerReader(
        bundleID: "anomaly.spaceman",
        name: "Spaceman",
        settingsPath: { "\($0.home)/Library/Application Support/Spaceman/config.toml" },
        read: { path, version, access in
            guard access.typesUSLetters() else {
                throw WindowManagerReadError(String(localized: "Spaceman’s shortcuts follow your keyboard’s language, and KeyPath can show them only for a US keyboard."))
            }
            let shortcuts = try SpacemanShortcuts.read(settings: access.readText(path).map(TOMLDocument.init))
            let known = SpacemanShortcuts.builtInVersion
            let note = version == known ? nil
                : String(localized: "KeyPath knows the built-in shortcuts of Spaceman \(known). You have \(version ?? "?"), so some may differ.")
            return Reading(shortcuts: shortcuts, note: note)
        }
    )

    private static func runAeroSpace(_ arguments: [String], _ access: WindowManagerAccess) async throws -> String {
        let places = [
            "/opt/homebrew/bin", "/usr/local/bin", "\(access.home)/.local/bin",
            "\(access.home)/.nix-profile/bin", "/run/current-system/sw/bin",
        ]
        guard let tool = places.map({ "\($0)/aerospace" }).first(where: access.isExecutable) else {
            throw WindowManagerReadError(String(localized: "KeyPath can’t find AeroSpace’s command line tool, “aerospace”, which lists its shortcuts."))
        }
        let result = try await access.runner.run(tool, args: arguments, timeout: 3)
        guard result.exitCode == 0 else {
            throw WindowManagerReadError(String(localized: "AeroSpace’s command line tool didn’t answer."))
        }
        return result.stdout
    }
}
