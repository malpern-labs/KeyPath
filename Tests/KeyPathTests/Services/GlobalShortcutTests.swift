import AppKit
import Carbon
@testable import KeyPathAppKit
import XCTest

extension GlobalHotkeyService.System {
    /// Touches nothing on this Mac.
    static let none = Self(claim: { _, _ in {} }, isTaken: { _ in false }, systemShortcuts: { [] }, configuration: { "" })
}

@MainActor
final class GlobalShortcutTests: XCTestCase {
    private func defaults() throws -> UserDefaults {
        let suite = "GlobalShortcut-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    private func keys(_ text: String) throws -> GlobalShortcut {
        try XCTUnwrap(GlobalShortcut(text: text), text)
    }

    func testChosenKeysAreClaimedAndRemembered() throws {
        let defaults = try defaults()
        var claimed: [GlobalHotkeyAction: String] = [:]
        var system = GlobalHotkeyService.System.none
        system.claim = { keys, action in
            claimed[action] = keys.text
            return { claimed[action] = nil }
        }
        let usual = ["option+command+k", "option+command+l", "option+command+i"]
        let service = GlobalHotkeyService(defaults: defaults, system: system)
        XCTAssertEqual(claimed, [:], "Nothing is claimed before launch finishes")
        service.startMonitoring()
        XCTAssertEqual(Set(claimed.values), Set(usual))

        try service.set(keys("control+shift+j"), for: .toggleOverlay)
        service.set(nil, for: .toggleDrawer)
        let changed: [GlobalHotkeyAction: String] = [.toggleOverlay: "control+shift+j", .resetOverlay: "option+command+l"]
        XCTAssertEqual(claimed, changed)
        service.isRecording = true
        XCTAssertEqual(claimed, [:], "Pressing new keys must not act")
        service.isRecording = false
        XCTAssertEqual(claimed, changed)
        service.isEnabled = false
        XCTAssertEqual(claimed, [:])
        XCTAssertNil(service.active(.toggleOverlay), "Hints must not teach a shortcut that is off")

        let next = GlobalHotkeyService(defaults: defaults, system: system)
        XCTAssertFalse(next.isEnabled)
        XCTAssertEqual(next.shortcuts.mapValues(\.text), changed)
        next.startMonitoring()
        next.isEnabled = true
        XCTAssertEqual(claimed, changed)
        next.set(GlobalHotkeyAction.toggleOverlay.usual, for: .toggleOverlay)
        XCTAssertNil(defaults.string(forKey: "KeyPath.GlobalHotkey.toggleOverlay"), "The usual keys are not a choice")
        next.restoreUsual()
        XCTAssertEqual(Set(claimed.values), Set(usual))
        XCTAssertTrue(GlobalHotkeyService(defaults: defaults, system: system).areUsual)
    }

    func testConflictsAreFound() throws {
        func entry(_ code: Int, _ modifiers: Int, enabled: Bool = true) -> [String: Any] {
            [kHISymbolicHotKeyCode as String: code, kHISymbolicHotKeyModifiers as String: modifiers, kHISymbolicHotKeyEnabled as String: enabled]
        }
        var system = GlobalHotkeyService.System.none
        system.systemShortcuts = { [
            entry(2, optionKey | cmdKey), // the Dock
            entry(126, controlKey | 0x20000), // Mission Control: arrows carry an extra bit
            entry(3, controlKey | 0x20000), // the Globe key with Control-F, not Control-F
            entry(38, controlKey | cmdKey, enabled: false),
        ] }
        system.configuration = { "(deflayer base (tap-hold 200 200 a M-C-x) A-M-S-y S-M-9)" }
        system.isTaken = { $0.text == "control+option+command+h" }
        let service = try GlobalHotkeyService(defaults: defaults(), system: system)
        let expected: [(String, GlobalHotkeyService.Conflict?)] = [
            ("option+command+l", .keyPath(.resetOverlay)), ("option+command+k", nil),
            ("control+up", .macOS), ("control+f", nil), ("control+command+j", nil),
            ("control+command+x", .rule), ("option+shift+command+y", .rule), ("option+command+y", nil), ("shift+command+9", .rule),
            ("control+option+command+h", .otherApp),
        ]
        for (text, conflict) in expected {
            try XCTAssertEqual(service.conflict(keys(text), for: .toggleOverlay), conflict, text)
        }
        try XCTAssertTrue(service.usesSystemShortcut(keys("option+command+d")))
        XCTAssertFalse(service.usesSystemShortcut(GlobalHotkeyAction.toggleDrawer.usual))
    }

    func testKeysThatWouldTakeAnAppsShortcutAreRefused() throws {
        for text in ["command+c", "option+shift+k", "k", "shift+a", "control+option+leftmeta"] {
            try XCTAssertNotNil(keys(text).problem, text)
        }
        for text in ["option+command+k", "control+shift+space", "f13", "command+f5"] {
            try XCTAssertNil(keys(text).problem, text)
            try XCTAssertEqual(keys(text).text, text)
        }
        XCTAssertNil(GlobalShortcut(text: "hyper+k"))
        XCTAssertNotNil(GlobalShortcut(keyCode: 200, modifiers: [.command, .option]).problem, "An unknown key can't be saved as text")
    }
}
