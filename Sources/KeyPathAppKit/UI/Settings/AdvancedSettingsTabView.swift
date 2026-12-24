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
            VStack(alignment: .leading, spacing: 0) {
                // Hero Section with Uninstall
                HStack(alignment: .top, spacing: 40) {
                    // Left: Uninstall section
                    VStack(spacing: 16) {
                        VStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(Color.red.opacity(0.15))
                                    .frame(width: 80, height: 80)

                                Image(systemName: "trash.circle.fill")
                                    .font(.largeTitle)
                                    .foregroundColor(.red)
                            }

                            VStack(spacing: 4) {
                                Text("Uninstall KeyPath")
                                    .font(.title3.weight(.semibold))
                                    .multilineTextAlignment(.center)
                            }
                        }

                        Text("Back up your rules and settings, then remove KeyPath. Reinstalling starts fresh.")
                            .font(.callout)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 220)

                        Button("Uninstall KeyPath…", role: .destructive) { showingUninstall = true }
                            .settingsAction()
                            .accessibilityIdentifier("settings-uninstall-keypath-button")
                    }
                    .frame(minWidth: 220)

                    // Right: Repair tools in priority order
                    VStack(alignment: .leading, spacing: 20) {
                        // Simulator
                        SettingsSection(title: String(localized: "Simulator", comment: "Settings section for the key simulator")) {
                            SettingsCard {
                                VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
                                    Text("Advanced virtual keyboard testing for key behaviors, app context, and timing.")
                                        .font(.caption)
                                        .foregroundColor(.secondary)

                                    Button {
                                        SimulatorWindowController.shared.showWindow()
                                    } label: {
                                        Label("Open Simulator", systemImage: "keyboard")
                                    }
                                    .settingsAction()
                                    .accessibilityIdentifier("settings-open-simulator-button")
                                    .accessibilityLabel("Open Simulator")
                                }
                            }
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, SettingsDesign.pageInset)
                .padding(.top, 24)

                // Configuration Backups
                configBackupsSection
                    .padding(.horizontal, SettingsDesign.pageInset)
                    .padding(.top, 20)
            }
        }
        .sheet(isPresented: $showingUninstall) {
            UninstallKeyPathDialog().environment(kanataManager)
        }
        .settingsBackground()
        .task {
            backups = kanataManager.underlyingManager.configBackupManager.getAvailableBackups()
        }
    }

    // MARK: - Configuration Backups

    private var configBackupsSection: some View {
        SettingsCard {
            SettingsDetailRow(
                title: String(localized: "Configuration Backups"), icon: "clock.arrow.circlepath",
                action: String(localized: "View Backups…"), identifier: "settings-backup-history",
                status: backups.first?.createdAt.relativeDescription ?? String(localized: "No backups yet"),
                isBusy: restoreInProgress, toasts: backupToasts
            ) {
                backupHistory
            }
        }
    }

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

// MARK: - Local Components

private struct HelperStatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 14, height: 14)
            .shadow(color: color.opacity(0.35), radius: 6, x: 0, y: 2)
    }
}

private extension Date {
    var relativeDescription: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: self, relativeTo: Date())
    }
}
