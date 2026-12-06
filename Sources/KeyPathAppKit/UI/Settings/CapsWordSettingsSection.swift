import KeyPathRulesCore
import SwiftUI

struct CapsWordSettingsSection: View {
    var showsCapsLockTap = true

    @Environment(KanataViewModel.self) private var runtime
    @AppStorage(CapsWordCursorIndicator.preferenceKey) private var showCursorIndicator = false
    @State private var replacingBackupCapsLock = false
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var timeout: Double?
    @State private var draggingTimeout = false

    private var capsLockRemap: RuleCollection? {
        runtime.ruleCollections.first { $0.id == RuleCollectionIdentifier.capsLockRemap }
    }

    private var options: CapsWordOptions {
        capsLockRemap?.configuration.tapHoldPickerConfig?.capsWord ?? CapsWordOptions()
    }

    private var capsLockTap: Bool {
        capsLockRemap?.isEnabled == true
            && capsLockRemap?.configuration.tapHoldPickerConfig?.selectedTapOutput == CapsWordOptions.tapOutput
    }

    private var backupCapsLock: Bool {
        runtime.ruleCollections.contains { $0.id == RuleCollectionIdentifier.backupCapsLock && $0.isEnabled }
    }

    private var timeoutSeconds: Double {
        timeout ?? Double(options.timeoutMs) / 1000
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
            if showsCapsLockTap {
                Toggle("Caps Lock tap", isOn: Binding(get: { capsLockTap }, set: { apply(.capsLockTap($0)) }))
                    .accessibilityIdentifier("settings-caps-word-caps-lock-tap")
            }
            Toggle(isOn: Binding(
                get: { options.bothShiftTrigger && !backupCapsLock },
                set: { enabled in
                    if enabled, backupCapsLock {
                        replacingBackupCapsLock = true
                    } else {
                        apply(.bothShiftKeys(enabled, replaceBackup: false))
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Both Shift keys")
                    if backupCapsLock {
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
