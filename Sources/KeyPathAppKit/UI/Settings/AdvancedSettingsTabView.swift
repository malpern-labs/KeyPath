import AppKit
import KeyPathCore
import KeyPathInstallationWizard
import KeyPathRulesCore
import KeyPathWizardCore
import SwiftUI

struct AdvancedSettingsTabView: View {
    @Environment(KanataViewModel.self) var kanataManager

    @State private var showingUninstall = false

    @State private var backupToasts = WizardToastManager()
    @State private var backups: [BackupInfo] = []
    @State private var backupToRestore: BackupInfo?
    @State private var showingRestoreConfirm = false
    @State private var restoreInProgress = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsDesign.sectionGap) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: SettingsDesign.rowGap) { tools }
                }
                SettingsCard { uninstallRow }
            }
            .padding(.horizontal, SettingsDesign.pageInset)
            .padding(.top, SettingsDesign.pageInset)
            .padding(.bottom, 16)
        }
        .sheet(isPresented: $showingUninstall) {
            UninstallKeyPathDialog().environment(kanataManager)
        }
        .settingsBackground()
        .task {
            backups = kanataManager.underlyingManager.configBackupManager.getAvailableBackups()
        }
    }

    @ViewBuilder private var tools: some View {
        SettingsControlRow(
            title: String(localized: "Simulator"), icon: "keyboard",
            subtitle: String(localized: "Test keys without typing")
        ) {
            Button("Open…") { SimulatorWindowController.shared.showWindow() }
                .settingsAction()
                .accessibilityIdentifier("settings-open-simulator-button")
                .accessibilityLabel("Open Simulator")
        }
        Divider()
        SettingsDetailRow(
            title: String(localized: "Scripts & Links"), icon: "terminal",
            action: String(localized: "Details…"), identifier: "settings-scripts-links",
            subtitle: String(localized: "What shortcuts may run")
        ) {
            ScriptExecutionSettingsSection()
        }
        Divider()
        SettingsDetailRow(
            title: String(localized: "Virtual Keys"), icon: "keyboard.badge.ellipsis",
            action: String(localized: "Inspect…"), identifier: "settings-virtual-keys-disclosure",
            subtitle: String(localized: "Trigger keys from other apps")
        ) {
            VirtualKeysInspectorView()
        }
        Divider()
        SettingsDetailRow(
            title: String(localized: "Logs & Diagnostics"), icon: "waveform.path.ecg",
            action: String(localized: "Details…"), identifier: "settings-logs-disclosure",
            subtitle: String(localized: "For tracking down a problem")
        ) {
            LogsAndDiagnosticsSettings()
        }
        Divider()
        SettingsDetailRow(
            title: String(localized: "Backups"), icon: "clock.arrow.circlepath",
            action: String(localized: "Restore…"), identifier: "settings-backup-history",
            subtitle: String(localized: "Go back to earlier rules"),
            status: backups.first?.createdAt.relativeDescription ?? String(localized: "No backups yet"),
            isBusy: restoreInProgress, toasts: backupToasts
        ) {
            backupHistory
        }
        #if DEBUG
            Divider()
            SettingsDetailRow(
                title: String(localized: "Experimental"), icon: "flask",
                action: String(localized: "Details…"), identifier: "settings-experimental-disclosure"
            ) {
                ExperimentalSettingsSection()
            }
        #endif
    }

    private var uninstallRow: some View {
        SettingsControlRow(
            title: String(localized: "Uninstall KeyPath"), icon: "trash",
            subtitle: String(localized: "Backs up your rules first")
        ) {
            Button("Uninstall…", role: .destructive) { showingUninstall = true }
                .settingsAction()
                .accessibilityIdentifier("settings-uninstall-keypath-button")
                .accessibilityLabel("Uninstall KeyPath")
        }
    }

    // MARK: - Backups

    private var backupHistory: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
            Text("KeyPath keeps up to 5 recent rule and configuration backups. Older config-only backups can be opened for manual recovery.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if backups.isEmpty {
                Text("No backups yet").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(backups.enumerated()), id: \.element.filename) { index, backup in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(backup.createdAt.relativeDescription)
                                    .font(.subheadline)
                                Text("\(backup.formattedDate) \u{2022} \(backup.formattedSize)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Button("Open") {
                                openFileInPreferredEditor(URL(fileURLWithPath: backup.fullPath))
                            }
                            .accessibilityIdentifier("settings-open-backup-\(index)")

                            Button("Restore") {
                                backupToRestore = backup
                                showingRestoreConfirm = true
                            }
                            .settingsAction()
                            .accessibilityIdentifier("settings-restore-backup-\(index)")
                            .disabled(restoreInProgress || !FileManager.default.fileExists(atPath: backup.fullPath + ".json"))
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)

                        if index < backups.count - 1 {
                            Divider()
                        }
                    }
                }
            }
        }
        .onAppear {
            backups = kanataManager.underlyingManager.configBackupManager.getAvailableBackups()
        }
        .alert("Restore Configuration?", isPresented: $showingRestoreConfirm) {
            Button("Cancel", role: .cancel) {
                backupToRestore = nil
            }
            Button("Restore", role: .destructive) {
                if let backup = backupToRestore, !restoreInProgress {
                    restoreInProgress = true
                    Task { await restoreBackup(backup) }
                }
            }
        } message: {
            if let backup = backupToRestore {
                Text("Restore rules and configuration from \(backup.formattedDate)?")
            }
        }
    }

    @MainActor
    private func restoreBackup(_ backup: BackupInfo) async {
        defer { restoreInProgress = false; backupToRestore = nil }
        let result = await kanataManager.underlyingManager.restoreFromBackup(backup)
        backups = kanataManager.underlyingManager.configBackupManager.getAvailableBackups()
        if result.success {
            if result.reloadResult?.disposition == .pending {
                backupToasts.showInfo(String(localized: "Rules restored. Start KeyPath to apply them."))
            } else {
                backupToasts.showSuccess(String(localized: "Restored rules from \(backup.createdAt.relativeDescription)"))
            }
        } else {
            let reason = result.error?.localizedDescription ?? String(localized: "Your current setup was kept.")
            backupToasts.showError(String(localized: "Restore failed: \(reason)"))
        }
    }
}

// MARK: - Logs & Diagnostics

private struct LogsAndDiagnosticsSettings: View {
    @AppStorage(IncidentHistory.preference) private var keepIncidents = false

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
            Button("KeyPath Log") { openLog() }
                .settingsAction()
                .accessibilityIdentifier("settings-open-keypath-log-button")
            SettingsToggleRow(
                title: String(localized: "Keep incident history for 30 days"),
                subtitle: String(localized: "Saves remapping failures and recoveries on this Mac. Turn off to clear history."),
                help: String(localized: "Includes timestamps, counts and the app macOS says is using Secure Input, without keystrokes or typed text."),
                isOn: Binding(get: { keepIncidents }, set: { enabled in
                    keepIncidents = enabled
                    IncidentHistory.record(enabled ? .enabled : nil, clearing: !enabled)
                }), identifier: "settings-incident-history-toggle"
            )
            VerboseLoggingToggle()
        }
    }

    private func openLog() {
        let path = KeyPathConstants.Logs.userDebugLog
        Task {
            do {
                try await DefaultTextEditor.open(path)
                AppLogger.shared.log("📝 [Settings] Opened log in default text editor: \(path)")
            } catch {
                AppLogger.shared.log("❌ [Settings] Failed to open log file: \(error.localizedDescription)")
            }
        }
    }
}

private extension Date {
    var relativeDescription: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: self, relativeTo: Date())
    }
}
