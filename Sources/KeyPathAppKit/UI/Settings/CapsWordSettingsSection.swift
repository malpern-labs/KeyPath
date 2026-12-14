import KeyPathRulesCore
import SwiftUI

struct CapsWordTriggers {
    let options: CapsWordOptions
    let capsLockTap: Bool
    let backupCapsLock: Bool

    init(_ collections: [RuleCollection]) {
        let remap = collections.first { $0.id == RuleCollectionIdentifier.capsLockRemap }
        let picker = remap?.configuration.tapHoldPickerConfig
        options = picker?.capsWord ?? CapsWordOptions()
        capsLockTap = remap?.isEnabled == true && picker?.selectedTapOutput == CapsWordOptions.tapOutput
        backupCapsLock = collections.contains { $0.id == RuleCollectionIdentifier.backupCapsLock && $0.isEnabled }
    }

    var bothShifts: Bool {
        options.bothShiftTrigger && !backupCapsLock
    }

    var active: Bool {
        capsLockTap || bothShifts
    }

    var summary: String {
        switch (capsLockTap, bothShifts) {
        case (true, true): String(localized: "Caps Lock tap or both Shift keys")
        case (true, false): String(localized: "Caps Lock tap")
        case (false, true): String(localized: "Both Shift keys")
        case (false, false): String(localized: "Capitalize one word with Caps Lock or both Shift keys.")
        }
    }
}

struct CapsWordCatalogRow: View {
    @Environment(KanataViewModel.self) private var runtime

    static func matches(_ query: String) -> Bool {
        query.isEmpty || [
            String(localized: "Caps Word"), String(localized: "Both Shift keys"),
            String(localized: "Capitalize one word with Caps Lock or both Shift keys."),
            "caps-word capsword"
        ].contains { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let triggers = CapsWordTriggers(runtime.ruleCollections)
        HStack(spacing: SettingsDesign.rowGap) {
            Button {
                NotificationCenter.default.post(name: .openCapsWord, object: nil)
            } label: {
                HStack(alignment: .top, spacing: SettingsDesign.rowGap) {
                    Image(systemName: "textformat.size.larger").frame(width: 24)
                    VStack(alignment: .leading, spacing: SettingsDesign.labelGap) {
                        Text("Caps Word").font(.body.weight(.medium))
                        Text(triggers.summary).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("rules-caps-word")
            .accessibilityValue(triggers.active ? "on" : "off")
            Button("Options…") { NotificationCenter.default.post(name: .openCapsWord, object: nil) }
                .settingsAction()
                .accessibilityLabel("Caps Word options")
                .accessibilityIdentifier("rules-caps-word-options")
        }
        .padding(8)
    }
}

struct CapsWordSettingsSection: View {
    @Environment(KanataViewModel.self) private var runtime
    @AppStorage(CapsWordCursorIndicator.preferenceKey) private var showCursorIndicator = false
    @State private var replacingBackupCapsLock = false
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var timeout: Double?
    @State private var draggingTimeout = false

    private var triggers: CapsWordTriggers {
        CapsWordTriggers(runtime.ruleCollections)
    }

    private var options: CapsWordOptions {
        triggers.options
    }

    private var timeoutSeconds: Double {
        timeout ?? Double(options.timeoutMs) / 1000
    }

    var body: some View {
        SettingsDetailSheet(title: String(localized: "Caps Word"), identifier: "settings-caps-word", isBusy: saving) {
            controls
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
            Text("Capitalize one word. Choose either shortcut or use both.")
                .foregroundStyle(.secondary)
            Toggle("Caps Lock tap", isOn: Binding(get: { triggers.capsLockTap }, set: { apply(.capsLockTap($0)) }))
                .accessibilityIdentifier("settings-caps-word-caps-lock-tap")
            Toggle(isOn: Binding(
                get: { triggers.bothShifts },
                set: { enabled in
                    if enabled, triggers.backupCapsLock {
                        replacingBackupCapsLock = true
                    } else {
                        apply(.bothShiftKeys(enabled, replaceBackup: false))
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Both Shift keys")
                    if triggers.backupCapsLock {
                        Text("Currently used by Backup Caps Lock.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("settings-caps-word-both-shifts")

            Divider()
            LabeledContent("Turns off after") {
                Slider(
                    value: Binding(get: { timeoutSeconds }, set: { seconds in
                        timeout = seconds
                        if !draggingTimeout { saveTimeout() }
                    }),
                    in: Double(CapsWordOptions.timeoutRangeMs.lowerBound) / 1000 ... Double(CapsWordOptions.timeoutRangeMs.upperBound) / 1000,
                    step: 1
                ) { editing in
                    draggingTimeout = editing
                    if !editing { saveTimeout() }
                }
                .frame(maxWidth: SettingsDesign.optionWidth)
                .accessibilityLabel(String(localized: "Caps Word turns off after"))
                .accessibilityValue(String(localized: "\(Int(timeoutSeconds)) seconds"))
                .accessibilityIdentifier("settings-caps-word-timeout")
                Text("\(Int(timeoutSeconds)) s")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Toggle("Hyphens become underscores", isOn: Binding(
                get: { options.underscoreForHyphen },
                set: { apply(.underscoreForHyphen($0)) }
            ))
            .accessibilityIdentifier("settings-caps-word-underscore")
            Toggle("Show indicator near the text cursor", isOn: $showCursorIndicator)
                .accessibilityIdentifier("settings-caps-word-cursor-indicator")
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.orange)
            }
        }
        .disabled(saving)
        .alert("Use both Shift keys for Caps Word?", isPresented: $replacingBackupCapsLock) {
            Button("Keep Backup Caps Lock", role: .cancel) {}
                .accessibilityIdentifier("settings-caps-word-keep-backup")
            Button("Use Caps Word") { apply(.bothShiftKeys(true, replaceBackup: true)) }
                .accessibilityIdentifier("settings-caps-word-replace-backup")
        } message: {
            Text("This turns off Backup Caps Lock so the shortcut has one action.")
        }
    }

    private func saveTimeout() {
        guard let timeout else { return }
        let milliseconds = Int(timeout) * 1000
        if milliseconds == options.timeoutMs {
            self.timeout = nil
        } else {
            apply(.timeout(milliseconds))
        }
    }

    private func apply(_ edit: CapsWordEdit) {
        guard !saving else { return }
        saving = true
        errorMessage = nil
        Task {
            let coordinator = runtime.underlyingManager
            if await coordinator.rulesManager.editCapsWord(edit) {
                coordinator.refreshRuleMappings()
            } else {
                errorMessage = String(localized: "KeyPath couldn’t save the Caps Word settings.")
            }
            timeout = nil
            saving = false
        }
    }
}
