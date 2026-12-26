import KeyPathRulesCore
import SwiftUI

/// Which window manager KeyPath found, and what it could and couldn't read.
struct WindowManagerStatusBlock: View {
    var reading = WindowManagerMenuService.shared
    @Environment(\.services) private var services

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch reading.status {
            case .off:
                Text("Turn this on to let KeyPath read your window manager’s settings file and show its shortcuts.")
            case .notRunning:
                Text("AeroSpace, OmniWM and Spaceman aren’t running. Open one to add its menu to the Leader Key.")
            case let .showing(menu):
                row(String(localized: "Window manager"), menu.appName)
                row(String(localized: "Shortcuts in the menu"), menu.rows.count.formatted())
                if menu.hiddenCount > 0 {
                    row(String(localized: "Not shown"), menu.hiddenCount.formatted())
                    detail(String(localized: "The menu lists shortcuts that use \(menu.mainModifier.symbols), alone or with Shift or Control. These use other keys."))
                }
                if let note = menu.note { detail(note) }
            case let .unreadable(appName, reason):
                Label("KeyPath can’t read \(appName)’s shortcuts, so there’s no menu for it.", systemImage: "exclamationmark.triangle")
                detail(reason)
            case let .unsaved(appName):
                Label("KeyPath couldn’t update the Leader Key menu for \(appName).", systemImage: "exclamationmark.triangle")
                detail(String(localized: "Your rules haven’t changed. KeyPath tries again when a rule changes or a window manager opens or quits."))
            }
            if reading.menu != nil, !services.preferences.contextHUDDisplayMode.showsShortcutList {
                Text("The shortcut list is off, so the full shortcuts won’t appear when you open the menu.")
                Button("Show Shortcut List") {
                    services.preferences.contextHUDDisplayMode = services.preferences.contextHUDDisplayMode.withShortcutList
                }
                .accessibilityIdentifier("window-manager-show-shortcut-list")
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await reading.refresh() }
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value).fontWeight(.medium)
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}
