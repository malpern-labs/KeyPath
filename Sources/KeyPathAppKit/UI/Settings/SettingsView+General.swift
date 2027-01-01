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

// MARK: - Debug Logging Toggle

struct DebugLoggingToggle: View {
    @Environment(\.services) private var services

    var body: some View {
        @Bindable var preferences = services.preferences
        VStack(alignment: .leading, spacing: 8) {
            SettingsToggleRow(
                title: String(localized: "Debug Logging"),
                subtitle: String(localized: "Adds the keys you press to the KeyPath log on this Mac."),
                help: String(localized: "Detailed messages for finding a fault. Takes effect at once. KeyPath never uploads the log."),
                isOn: $preferences.debugLogging, identifier: "settings-debug-logging-toggle"
            )

            if preferences.debugLogging {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.caption)
                        .accessibilityHidden(true)

                    Text("Anyone you send the log to can read what you typed. Turning this off keeps what is already in it.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1))
                .clipShape(.rect(cornerRadius: 8))
            }
        }
    }
}
