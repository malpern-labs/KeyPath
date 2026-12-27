@testable import KeyPathAppKit
@testable import KeyPathRulesCore
import SnapshotTesting
import SwiftUI
import XCTest

/// Snapshot tests for views with clean dependency injection.
/// These views accept simple value types, bindings, and closures — no singletons needed.
final class EasyViewSnapshotTests: ScreenshotTestCase {
    // MARK: - Window manager clashes

    @MainActor
    func testWindowManagerClashes() throws {
        let suite = "WindowManagerClashes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hyper: WindowManagerShortcut.Modifiers = [.control, .option, .shift, .command]
        let main: WindowManagerShortcut.Modifiers = [.control, .option, .command]
        let workspace = WindowManagerShortcut(modifiers: main, key: "1", action: WindowManagerShortcut.goToWorkspace("1"))
        let focus = WindowManagerShortcut(modifiers: main, key: "left", action: WindowManagerShortcut.focus(.left))
        let moves = [("h", WindowManagerShortcut.Direction.left), ("l", .right)].map {
            WindowManagerShortcut(modifiers: hyper, key: $0.0, action: WindowManagerShortcut.move($0.1))
        }
        let float = WindowManagerShortcut(modifiers: main, key: "f", action: WindowManagerShortcut.float)
        let menu = WindowManagerMenu(appName: "Spaceman", bundleID: "anomaly.spaceman", shortcuts: [workspace, focus] + moves)
        let service = WindowManagerMenuService.sample(menu, clashes: [
            ShortcutClash(shortcut: focus, party: .macOS(name: "Move left a space")),
            ShortcutClash(shortcut: workspace, party: .keyPathRule(name: "Open Mail", rule: .custom(UUID()))),
        ] + moves.map { ShortcutClash(shortcut: $0, party: .unchecked) }, leftOut: [float])
        let view = WindowManagerStatusBlock(reading: service)
            .environment(\.services, ServiceContainer(preferences: PreferencesService(defaults: defaults)))
            .padding(20)
        assertScreenshot(of: view, size: CGSize(width: 520, height: 560), named: "window-manager-clashes")
    }

    // MARK: - KeymapCard

    func testKeymapCardSelected() throws {
        let keymap = try XCTUnwrap(LogicalKeymap.all.first { $0.id == "qwerty-us" })
        let view = KeymapCard(
            keymap: keymap,
            isSelected: true,
            isDark: false,
            fadeAmount: 0,
            onSelect: {}
        )
        assertScreenshot(of: view, size: SnapshotSize.card, named: "keymap-card-selected")
    }

    func testKeymapCardUnselected() {
        let keymap = LogicalKeymap.all.first { $0.id == "colemak" }
            ?? LogicalKeymap.all[1]
        let view = KeymapCard(
            keymap: keymap,
            isSelected: false,
            isDark: false,
            fadeAmount: 0,
            onSelect: {}
        )
        assertScreenshot(of: view, size: SnapshotSize.card, named: "keymap-card-unselected")
    }

    // MARK: - AppRuleCard

    func testAppRuleCardSafari() {
        let keymap = MockFactories.safariKeymap
        let view = AppRuleCard(
            keymap: keymap,
            onEdit: { _ in },
            onDelete: { _ in },
            onAddRule: {}
        )
        assertScreenshot(
            of: view,
            size: SnapshotSize.card,
            named: "app-rule-card-safari",
            precision: 0.99,
            perceptualPrecision: 0.99
        )
    }

    // MARK: - CustomRulesInlineEditor

    func testCustomRulesEditorCapsToEscape() {
        let view = CustomRulesInlineEditor(
            inputKey: .constant("caps_lock"),
            outputKey: .constant("escape"),
            title: .constant(""),
            notes: .constant(""),
            inlineError: .constant(nil),
            keyOptions: ["caps_lock", "escape", "left_shift", "left_control", "left_command"],
            onAddRule: {}
        )
        assertScreenshot(
            of: view,
            size: SnapshotSize.panel,
            named: "concepts-new-rule-dialog"
        )
    }

    func testCustomRulesEditorWithHold() {
        let view = CustomRulesInlineEditor(
            inputKey: .constant("caps_lock"),
            outputKey: .constant("escape"),
            title: .constant("Caps Lock to Escape/Control"),
            notes: .constant(""),
            inlineError: .constant(nil),
            keyOptions: ["caps_lock", "escape", "left_shift", "left_control", "left_command"],
            onAddRule: {}
        )
        assertScreenshot(
            of: view,
            size: SnapshotSize.panel,
            named: "tap-hold-rule-editor"
        )
    }

    // MARK: - HomeRowTimingSection

    func testHomeRowTimingSlider() {
        var config = MockFactories.homeRowModsConfig()
        config.timing.requirePriorIdleMs = 0
        let view = HomeRowTimingSection(
            config: .constant(config),
            onConfigChanged: { _ in }
        )
        assertDocScreenshot(of: view, size: DocSize.subpanel, named: "hrm-typing-feel-slider")
    }

    func testHomeRowTimingPerFinger() {
        let config = MockFactories.homeRowModsConfig(perFingerOffsets: true)
        let view = HomeRowTimingSection(
            config: .constant(config),
            onConfigChanged: { _ in }
        )
        assertDocScreenshot(of: view, size: DocSize.subpanelTall, named: "hrm-per-finger-sliders")
    }

    func testHomeRowTimingFastTyping() {
        var config = MockFactories.homeRowModsConfig()
        config.timing.requirePriorIdleMs = 200
        let view = HomeRowTimingSection(
            config: .constant(config),
            onConfigChanged: { _ in }
        )
        assertDocScreenshot(of: view, size: DocSize.subpanel, named: "hrm-fast-typing")
    }

    // MARK: - LauncherDrawerView

    func testLauncherDrawer() {
        let config = MockFactories.launcherGridConfig()
        let view = LauncherDrawerView(
            config: .constant(config),
            selectedKey: .constant(nil)
        )
        // App icon loading from NSWorkspace produces pixel-level variation between runs
        assertScreenshot(
            of: view,
            size: SnapshotSize.drawer,
            named: "action-uri-launcher-drawer",
            precision: 0.97,
            perceptualPrecision: 0.98
        )
    }
}
