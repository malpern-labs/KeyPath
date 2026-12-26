import SwiftUI

/// The switch for KeyPath's global shortcuts, and the keys each one uses.
struct GlobalShortcutsSettings: View {
    @Bindable var service: GlobalHotkeyService = .shared
    @State private var recording: GlobalHotkeyAction?
    @State private var note: Note?
    @State private var monitor: Any?

    /// What stands under a row after new keys were pressed.
    private struct Note {
        let action: GlobalHotkeyAction
        let message: String
        /// Keys that can still be used although something else has them.
        var offered: GlobalShortcut?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
            SettingsToggleRow(
                title: String(localized: "Global shortcuts"),
                subtitle: String(localized: "These work from any app. The same commands are in the View menu."),
                isOn: $service.isEnabled, identifier: "settings-global-hotkey-toggle"
            )
            if service.isEnabled {
                ForEach(GlobalHotkeyAction.allCases, id: \.self, content: row)
                if !service.areUsual {
                    Button("Restore Default Shortcuts") {
                        stop()
                        note = nil
                        service.restoreUsual()
                    }
                    .settingsAction()
                    .accessibilityIdentifier("settings-global-shortcuts-restore")
                    .padding(.leading, SettingsDesign.cardInset)
                }
            }
        }
        .onChange(of: service.isEnabled) { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
        .onDisappear(perform: stop)
    }

    private func row(_ action: GlobalHotkeyAction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(action.title)
                Spacer()
                Button { recording == action ? stop() : record(action) } label: {
                    Text(verbatim: keys(for: action)).frame(minWidth: 110)
                }
                .settingsAction()
                .accessibilityLabel(Text("Shortcut for \(action.title)"))
                .accessibilityValue(Text(verbatim: recording == action ? keys(for: action) : service.shortcuts[action]?.spoken ?? String(localized: "None")))
                .accessibilityHint(Text("Press to choose new keys. Escape cancels and Delete removes the shortcut."))
                .accessibilityIdentifier("settings-global-shortcut-\(action.rawValue)")
            }
            if recording == action {
                caption(String(localized: "Esc cancels. Delete removes the shortcut."))
            } else if let note, note.action == action {
                HStack {
                    caption(note.message)
                    Spacer()
                    if let offered = note.offered {
                        Button("Use Anyway") { save(offered, for: action) }
                            .settingsAction().accessibilityIdentifier("settings-global-shortcut-use-anyway")
                    }
                }
            } else if let shortcut = service.shortcuts[action], service.usesSystemShortcut(shortcut) {
                caption(String(localized: "macOS uses \(shortcut.label) too. KeyPath gets it while it runs."))
            }
        }
        .padding(.leading, SettingsDesign.cardInset)
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func keys(for action: GlobalHotkeyAction) -> String {
        recording == action ? String(localized: "Press keys…") : service.shortcuts[action]?.label ?? String(localized: "None")
    }

    // MARK: - Choosing keys

    private func record(_ action: GlobalHotkeyAction) {
        stop()
        note = nil
        recording = action
        service.isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            pressed(GlobalShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags), for: action)
            return nil
        }
    }

    private func stop() {
        guard recording != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        service.isRecording = false
    }

    private func pressed(_ shortcut: GlobalShortcut, for action: GlobalHotkeyAction) {
        if shortcut.modifiers.isEmpty, shortcut.keyCode == 53 { return stop() }
        if shortcut.modifiers.isEmpty, [51, 117].contains(shortcut.keyCode) { return save(nil, for: action) }
        let conflict = shortcut.problem == nil ? service.conflict(shortcut, for: action) : nil
        guard shortcut.problem != nil || conflict != nil else { return save(shortcut, for: action) }
        stop()
        note = Note(action: action, message: shortcut.problem ?? conflict!.message(shortcut), offered: conflict?.canBeIgnored == true ? shortcut : nil)
        AccessibilityNotification.Announcement(note!.message).post()
    }

    private func save(_ shortcut: GlobalShortcut?, for action: GlobalHotkeyAction) {
        stop()
        note = nil
        service.set(shortcut, for: action)
    }
}

extension GlobalHotkeyService.Conflict {
    var canBeIgnored: Bool {
        if case .keyPath = self { false } else { true }
    }

    @MainActor func message(_ shortcut: GlobalShortcut) -> String {
        switch self {
        case let .keyPath(other): String(localized: "\(shortcut.label) is already the shortcut for \(other.title).")
        case .macOS: String(localized: "macOS already uses \(shortcut.label). KeyPath would get it instead while it runs.")
        case .rule: String(localized: "One of your rules sends \(shortcut.label), so that rule would control KeyPath instead.")
        case .otherApp: String(localized: "Another app already uses \(shortcut.label). Both may respond.")
        }
    }
}
