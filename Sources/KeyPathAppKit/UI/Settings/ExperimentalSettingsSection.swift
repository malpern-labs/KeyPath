import KeyPathCore
import KeyPathPermissions
import KeyPathPluginKit
import SwiftUI

/// Settings section for experimental features and feature flags
struct ExperimentalSettingsSection: View {
    @Environment(\.services) private var services

    // Feature flag states
    @State private var learningTipsMode = FeatureFlags.learningTipsMode
    @State private var keyboardAttributionEnabled = KeyboardAttributionMonitor.isEnabled()
    @State private var accessibilityTestMode = PreferencesService.shared.accessibilityTestMode
    @State private var hasRetiredAIKey = KeychainService.shared.hasRetiredAIKey
    @State private var couldNotRemoveAIKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.sectionGap) {
            if hasRetiredAIKey {
                SettingsCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Saved Claude API Key")
                                .font(.body)
                                .fontWeight(.medium)
                            Text(couldNotRemoveAIKey ? "KeyPath couldn't remove it from your Keychain. Try again." : "KeyPath no longer uses this key.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove", action: removeRetiredAIKey)
                            .settingsAction()
                            .accessibilityLabel("Remove saved Claude API key")
                            .accessibilityIdentifier("settings-remove-retired-ai-key")
                    }
                }
            }

            // Plugins Section
            if !PluginManager.shared.plugins.isEmpty {
                ForEach(PluginManager.shared.plugins.map(PluginWrapper.init)) { wrapper in
                    SettingsCard {
                        InstalledPluginCard(plugin: wrapper.plugin)
                    }
                }
            }

            // Testing Section
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsSectionHeader(title: String(localized: "Testing", comment: "Settings section header for test-only options"), icon: "ant.fill", color: .green)

                    SettingsToggleRow(
                        title: String(localized: "Accessibility Test Mode"),
                        help: String(localized: "Makes overlay discoverable by automation tools (Peekaboo). Takes effect immediately."),
                        isOn: Binding(get: { accessibilityTestMode }, set: { newValue in
                            accessibilityTestMode = newValue
                            services.preferences.accessibilityTestMode = newValue
                        }), identifier: "settings-accessibility-test-mode"
                    )
                }
            }

            // Developer Feature Flags Section
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsSectionHeader(title: String(localized: "Developer Feature Flags"), icon: "flag.fill", color: .orange)

                    Text("These flags control experimental functionality. Changes may require app restart.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    featureFlagsSection
                }
            }
        }
    }

    private func removeRetiredAIKey() {
        do {
            try KeychainService.shared.deleteRetiredAIKey()
            hasRetiredAIKey = false
        } catch {
            AppLogger.shared.warn("⚠️ [Settings] Couldn't delete the retired AI key: \(error.localizedDescription)")
            couldNotRemoveAIKey = true
        }
    }

    // MARK: - Feature Flags

    private var featureFlagsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            featureFlagToggle(
                title: String(localized: "Keyboard Attribution (log only)"),
                description: String(localized: "Count which keyboard each key came from, in the log. Needs Input Monitoring. Applies when the engine next starts."),
                isOn: $keyboardAttributionEnabled,
                onChange: { enabled in
                    UserDefaults.standard.set(enabled, forKey: KeyboardAttributionMonitor.enabledKey)
                    if enabled, SystemStateProvider.shared.keyPathInputMonitoringStatus() != .granted {
                        SystemStateProvider.shared.requestKeyPathInputMonitoring()
                    }
                },
                identifier: "feature-flag-keyboard-attribution"
            )

            learningTipsModePicker
        }
    }

    private func featureFlagToggle(
        title: String,
        description: String,
        isOn: Binding<Bool>,
        onChange: @escaping (Bool) -> Void,
        identifier: String
    ) -> some View {
        SettingsToggleRow(title: title, subtitle: description, isOn: Binding(
            get: { isOn.wrappedValue },
            set: { newValue in
                isOn.wrappedValue = newValue
                onChange(newValue)
            }
        ), identifier: identifier)
    }

    private var learningTipsModePicker: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Text("Learning Tips")
                    .font(.subheadline)
                    .fontWeight(.medium)
                InfoTip(String(localized: "Control when contextual tips are shown"))
            }

            Spacer()

            Picker("", selection: Binding(
                get: { learningTipsMode },
                set: { newValue in
                    learningTipsMode = newValue
                    FeatureFlags.setLearningTipsMode(newValue)
                }
            )) {
                ForEach(LearningTipsMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .accessibilityIdentifier("feature-flag-learning-tips")
            .accessibilityLabel("Learning tips mode")
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    ExperimentalSettingsSection()
        .frame(width: 600, height: 800)
}

#Preview("Experimental Settings - Compact") {
    ExperimentalSettingsSection()
        .frame(width: 420, height: 640)
        .padding()
}
