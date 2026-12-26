import KeyPathCore
import KeyPathInstallationWizard
import KeyPathWizardCore
import SwiftUI

// MARK: - General Settings Tab

struct GeneralSettingsTabView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsDesign.sectionGap) {
                LaunchAtLoginSettingsSection()
                UpdatesSettingsSection()
            }
            .padding(.horizontal, SettingsDesign.pageInset)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .settingsBackground()
    }
}

// MARK: - Overlay Opacity

struct OverlayOpacityRow: View {
    @Environment(\.services) private var services

    var body: some View {
        let opacity = Binding(
            get: { services.preferences.overlayOpacity },
            set: { services.preferences.overlayOpacity = $0 }
        )
        HStack(spacing: SettingsDesign.rowGap) {
            VStack(alignment: .leading, spacing: SettingsDesign.labelGap) {
                Text("Overlay opacity").font(.body.weight(.medium))
                Text("Lower it to see your work through the keyboard.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Slider(value: opacity, in: 0.3 ... 1.0, step: 0.05)
                .frame(width: 160)
                .accessibilityIdentifier("settings-overlay-opacity-slider")
                .accessibilityLabel("Overlay opacity")
                .accessibilityValue("\(Int((opacity.wrappedValue * 100).rounded())) percent")
            Text("\(Int((opacity.wrappedValue * 100).rounded()))%")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

// MARK: - Layer Indicator Toggle

struct LayerIndicatorToggle: View {
    @AppStorage("KeyPath.layerIndicatorDisabled") private var disabled: Bool = true

    var body: some View {
        SettingsToggleRow(
            title: String(localized: "Layer change notification"),
            subtitle: String(localized: "Banner and sound when switching layers."),
            isOn: Binding(get: { !disabled }, set: { disabled = !$0 }),
            identifier: "settings-layer-indicator-toggle"
        )
    }
}

// MARK: - Verbose Logging Toggle

struct VerboseLoggingToggle: View {
    @Environment(KanataViewModel.self) var kanataManager
    @Environment(\.services) private var services
    @State private var verboseLogging = PreferencesService.shared.verboseKanataLogging
    @State private var showingRestartAlert = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsToggleRow(
                title: String(localized: "Verbose Logging"), subtitle: String(localized: "May impact performance"),
                help: String(localized: "Detailed Kanata trace logs for debugging"),
                isOn: $verboseLogging, identifier: "settings-verbose-logging-toggle"
            )
            .onChange(of: verboseLogging) { _, newValue in
                services.preferences.verboseKanataLogging = newValue
                showingRestartAlert = true
            }

            if verboseLogging {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.caption)

                    Text(
                        "Generates large log files. Use for debugging only."
                    )
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1))
                .clipShape(.rect(cornerRadius: 8))
            }
        }
        .alert("Service Restart Required", isPresented: $showingRestartAlert) {
            Button("Later", role: .cancel) {}
            Button("Restart Now") {
                Task {
                    await restartKeyPathRuntime()
                }
            }
        } message: {
            Text(
                "Kanata needs to restart for the new logging setting to take effect. Would you like to restart now?"
            )
        }
    }

    private func restartKeyPathRuntime() async {
        AppLogger.shared.log("\u{1F504} [VerboseLogging] Restarting KeyPath Runtime with new logging flags")
        let success = await kanataManager.restartKanata(reason: "Verbose logging toggle")
        if !success {
            AppLogger.shared.error("\u{274C} [VerboseLogging] KeyPath Runtime restart failed after verbose toggle")
        }
    }
}
