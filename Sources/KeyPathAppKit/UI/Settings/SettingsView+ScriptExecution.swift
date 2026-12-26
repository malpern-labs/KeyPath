import KeyPathCore
import SwiftUI

// MARK: - Script Execution Settings Section

/// Settings section for Script Execution in Quick Launcher
struct ScriptExecutionSettingsSection: View {
    @Bindable var securityService: ScriptSecurityService = .shared
    @State private var showingExecutionLog = false
    @State private var showingEnableConfirmation = false
    @State private var feedback: String?
    @State private var linksPressVirtualKeys = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: String(localized: "Script Execution"), icon: "terminal", color: .green)
            SettingsToggleRow(
                title: String(localized: "Allow script execution in Quick Launcher"),
                subtitle: String(localized: "Scripts can run commands on your system. Only enable for trusted scripts."),
                isOn: Binding(get: { securityService.isScriptExecutionEnabled }, set: { newValue in
                    if newValue { showingEnableConfirmation = true }
                    else { securityService.isScriptExecutionEnabled = false }
                }), identifier: "settings-script-execution-toggle"
            )
            .sheet(isPresented: $showingEnableConfirmation) {
                ScriptEnableConfirmationView(
                    onAllow: {
                        showingEnableConfirmation = false
                    },
                    onCancel: {
                        showingEnableConfirmation = false
                    }
                )
            }

            Group {
                Text("Each script asks before its first run. \"Always Allow\" remembers it until the script changes.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.leading, 24)

                approvedScripts
                    .padding(.leading, 24)

                if let feedback {
                    Text(feedback).font(.caption).foregroundStyle(.secondary)
                }

                // Execution log button
                HStack {
                    Button(action: { showingExecutionLog = true }) {
                        Label("View Execution Log", systemImage: "list.bullet.rectangle")
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("settings-script-execution-log-button")

                    Text("(\(securityService.executionLog.count) entries)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.leading, 24)
                .padding(.top, 4)
            }
            if linksPressVirtualKeys {
                HStack {
                    Text("Links from other apps can press virtual keys without asking.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(String(localized: "Ask Again")) {
                        if KeychainLinkGrantStore.shared.setAllowsVirtualKeys(false) {
                            feedback = nil
                            linksPressVirtualKeys = false
                        } else {
                            feedback = String(localized: "KeyPath couldn’t revoke access for links. Try again.")
                        }
                    }
                    .accessibilityIdentifier("settings-links-virtual-keys-ask-again-button")
                }
            }
        }
        .sheet(isPresented: $showingExecutionLog) {
            ScriptExecutionLogView()
        }
        .onAppear {
            securityService.refreshApprovedScripts()
            linksPressVirtualKeys = KeychainLinkGrantStore.shared.allowsVirtualKeys
        }
        .onChange(of: securityService.isScriptExecutionEnabled) { _, _ in
            feedback = nil
        }
    }

    /// Everything that runs without asking, each with its own way to stop that.
    @ViewBuilder private var approvedScripts: some View {
        if let scripts = securityService.approvedScripts {
            if !scripts.isEmpty {
                VStack(alignment: .leading, spacing: SettingsDesign.optionGap) {
                    HStack {
                        Text("Always Allowed").font(.body.weight(.medium))
                        Spacer()
                        if scripts.count > 1 {
                            Button("Stop Allowing All") { report(securityService.forgetApprovedScripts()) }
                                .settingsAction()
                                .accessibilityIdentifier("settings-script-forget-approvals-button")
                        }
                    }
                    ForEach(scripts) { script in
                        let name = (script.path as NSString).lastPathComponent
                        HStack {
                            VStack(alignment: .leading, spacing: SettingsDesign.labelGap) {
                                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                                Text(verbatim: (script.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle).help(script.path)
                                if let note = script.status.note {
                                    Label { Text(verbatim: note).foregroundStyle(.secondary) } icon: {
                                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                    }
                                    .font(.caption)
                                }
                            }
                            .accessibilityElement(children: .combine)
                            Spacer()
                            Button("Stop Allowing") { report(securityService.forgetApprovedScript(at: script.path)) }
                                .settingsAction()
                                .accessibilityLabel(Text("Stop allowing \(name)"))
                                .accessibilityIdentifier("settings-script-forget-\(name)")
                        }
                    }
                }
            }
        } else {
            Text("KeyPath couldn’t read your approved scripts from the Keychain.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func report(_ removed: Bool) {
        feedback = removed
            ? String(localized: "KeyPath will ask again before running a script you stopped allowing.")
            : String(localized: "KeyPath couldn’t remove approvals from the Keychain. They still apply.")
    }
}

extension ScriptSecurityService.ApprovedScript.Status {
    var note: String? {
        switch self {
        case .unchanged: nil
        case .changed: String(localized: "Changed since you allowed it, so it will ask again.")
        case .missing: String(localized: "The file is no longer there.")
        }
    }
}

// MARK: - Script Execution Log View

/// Shows the history of script executions for audit purposes
private struct ScriptExecutionLogView: View {
    private var securityService = ScriptSecurityService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showingClearConfirmation = false

    private var logEntries: [(id: Int, path: String, timestamp: String, success: Bool, error: String)] {
        securityService.executionLog.enumerated().reversed().map { index, entry in
            (
                id: index,
                path: entry["path"] as? String ?? String(localized: "Unknown", comment: "Placeholder when a script path is missing"),
                timestamp: entry["timestamp"] as? String ?? String(localized: "Unknown", comment: "Placeholder when a timestamp is missing"),
                success: entry["success"] as? Bool ?? false,
                error: entry["error"] as? String ?? ""
            )
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Script Execution Log")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("settings-script-log-done")
            }
            .padding()

            Divider()

            if logEntries.isEmpty {
                // Empty state
                VStack(spacing: 12) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("No scripts have been executed yet")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Log entries table
                List(logEntries, id: \.id) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: entry.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundColor(entry.success ? .green : .red)

                            Text(entry.path)
                                .font(.footnote.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()

                            Text(formatTimestamp(entry.timestamp))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        if !entry.error.isEmpty {
                            Text(entry.error)
                                .font(.caption)
                                .foregroundColor(.red)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.plain)
            }

            Divider()

            // Footer with clear button
            HStack {
                Text("\(logEntries.count) entries (max 100)")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Button("Clear Log") {
                    showingClearConfirmation = true
                }
                .settingsAction()
                .disabled(logEntries.isEmpty)
                .accessibilityIdentifier("settings-script-clear-log-button")
            }
            .padding()
        }
        .frame(width: 500, height: 400)
        .confirmationDialog(
            "Clear the script execution log?",
            isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Log", role: .destructive) {
                clearLog()
            }
            .accessibilityIdentifier("settings-script-clear-log-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("settings-script-clear-log-cancel")
        } message: {
            Text("This permanently deletes the audit history of scripts KeyPath has run. This can't be undone.")
        }
    }

    private func formatTimestamp(_ iso8601: String) -> String {
        let formatter = ISO8601DateFormatter()
        guard let date = formatter.date(from: iso8601) else { return iso8601 }

        let displayFormatter = DateFormatter()
        displayFormatter.dateStyle = .short
        displayFormatter.timeStyle = .medium
        return displayFormatter.string(from: date)
    }

    private func clearLog() {
        UserDefaults.standard.removeObject(forKey: "KeyPath.Security.ScriptExecutionLog")
    }
}
