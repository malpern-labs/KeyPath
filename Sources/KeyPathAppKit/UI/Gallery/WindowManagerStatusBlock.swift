import KeyPathRulesCore
import SwiftUI

/// Which window manager KeyPath found, and what it could and couldn't read.
struct WindowManagerStatusBlock: View {
    var reading = WindowManagerMenuService.shared
    @Environment(\.services) private var services
    @Environment(\.openURL) private var openURL
    /// Shortcuts KeyPath has just pressed for the person, who is now asked what happened.
    @State private var justTried: Set<String> = []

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
                if !reading.clashes.isEmpty { clashList(menu) }
                if !reading.leftOut.isEmpty { leftOutList }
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

    // MARK: Clashes

    private func clashList(_ menu: WindowManagerMenu) -> some View {
        let known = reading.clashes.filter(\.isKnown)
        let toTry = reading.clashes.filter { !$0.isKnown }
        return VStack(alignment: .leading, spacing: 10) {
            Divider()
            if !known.isEmpty {
                Label("Something else uses these shortcuts too", systemImage: "exclamationmark.triangle")
                    .fontWeight(.medium)
                ForEach(Array(known.enumerated()), id: \.offset) { _, clash in
                    knownRow(clash, appName: menu.appName)
                }
            }
            if !toTry.isEmpty {
                Text("Worth trying: \(toTry.count) use every modifier, like your Hyper key").fontWeight(.medium)
                detail(String(localized: "If another app has a Hyper shortcut on the same key, it runs too. Try It presses the shortcut once, and \(menu.appName) acts on this window."))
                ForEach(Array(toTry.enumerated()), id: \.offset) { _, clash in
                    tryRow(clash.shortcut)
                }
            }
            detail(String(localized: "KeyPath checks macOS and its own rules. It can’t see shortcuts other apps use."))
            Button("Find other apps’ shortcuts with HotkeyClash") {
                if let url = URL(string: "https://hotkeyclash.com/") { openURL(url) }
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("window-manager-hotkeyclash")
        }
        .accessibilityIdentifier("window-manager-clashes")
    }

    private func knownRow(_ clash: ShortcutClash, appName: String) -> some View {
        let shortcut = clash.shortcut
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "\(Self.keys(shortcut))  \(shortcut.title)").fontWeight(.medium)
            HStack(spacing: 8) {
                switch clash.party {
                case let .macOS(name):
                    detail(String(localized: "macOS uses it for “\(name)”, so both happen."))
                    Spacer()
                    Button("Open Keyboard Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { openURL(url) }
                    }
                case let .keyPathRule(name, rule):
                    detail(String(localized: "Your rule “\(name)” sends it too, so \(appName) answers that rule as well."))
                    Spacer()
                    Button("Turn Off Rule") { Task { await reading.turnOffRule(rule) } }
                        .accessibilityLabel(Text("Turn off the rule \(name)"))
                case .unchecked:
                    EmptyView()
                }
                leaveOutButton(shortcut, title: String(localized: "Leave Out"))
            }
            .controlSize(.small)
        }
        .accessibilityElement(children: .contain)
    }

    private func tryRow(_ shortcut: WindowManagerShortcut) -> some View {
        let id = shortcut.chordID ?? ""
        return HStack(spacing: 8) {
            Text(verbatim: "\(Self.keys(shortcut))  \(shortcut.title)")
            Spacer()
            if justTried.contains(id) {
                Text("Did anything else happen?").foregroundStyle(.secondary)
                Button("No") {
                    justTried.remove(id)
                    reading.nothingElseHappened(shortcut)
                }
                .accessibilityLabel(Text("No, nothing else happened for \(shortcut.title)"))
                leaveOutButton(shortcut, title: String(localized: "Yes, Leave It Out"))
            } else {
                Button("Try It") {
                    reading.tryOut(shortcut)
                    justTried.insert(id)
                }
                .accessibilityLabel(Text("Try \(shortcut.title)"))
                leaveOutButton(shortcut, title: String(localized: "Leave Out"))
            }
        }
        .controlSize(.small)
    }

    private func leaveOutButton(_ shortcut: WindowManagerShortcut, title: String) -> some View {
        Button(title) {
            justTried.remove(shortcut.chordID ?? "")
            Task { await reading.leaveOut(shortcut) }
        }
        .accessibilityLabel(Text("Leave \(shortcut.title) out of the menu"))
    }

    private var leftOutList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("Left out of the menu").fontWeight(.medium)
            ForEach(Array(reading.leftOut.enumerated()), id: \.offset) { _, shortcut in
                HStack {
                    Text(verbatim: "\(Self.keys(shortcut))  \(shortcut.title)")
                    Spacer()
                    Button("Put Back") { Task { await reading.putBack(shortcut) } }
                        .controlSize(.small)
                        .accessibilityLabel(Text("Put \(shortcut.title) back in the menu"))
                }
            }
        }
        .accessibilityIdentifier("window-manager-left-out")
    }

    /// The shortcut as the window manager's own settings show it: ⌃⌥⇧⌘H.
    static func keys(_ shortcut: WindowManagerShortcut) -> String {
        let key = shortcut.key ?? ""
        let named = [
            "left": "←", "right": "→", "up": "↑", "down": "↓", "grave": "`", "grv": "`", "minus": "-", "equal": "=",
            "comma": ",", "dot": ".", "slash": "/", "semicolon": ";", "apostrophe": "'", "leftbrace": "[", "rightbrace": "]",
            "backslash": "\\", "space": "Space", "enter": "↩", "tab": "⇥",
        ]
        return shortcut.modifiers.symbols + (named[key] ?? key.uppercased())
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
