import KeyPathRulesCore
import SwiftUI

struct OnScreenHintsSettingsSection: View {
    @Environment(\.services) private var services

    var body: some View {
        @Bindable var preferences = services.preferences
        SettingsSection(title: String(localized: "On-Screen Hints")) {
            SettingsCard {
                VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("When a layer is active").font(.body.weight(.medium))
                        Picker("When a layer is active", selection: $preferences.contextHUDDisplayMode) {
                            ForEach(ContextHUDDisplayMode.allCases, id: \.self) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("settings-layer-display")
                    }
                    Divider()
                    SettingsToggleRow(
                        title: String(localized: "Show next keys when I pause"),
                        subtitle: String(localized: "During a sequence, type ahead or browse the choices with the arrow keys."),
                        isOn: $preferences.showSequenceHints,
                        identifier: "settings-sequence-hints"
                    )
                    if preferences.showSequenceHints || preferences.contextHUDDisplayMode != .none {
                        SettingsControlRow(
                            title: String(localized: "Show hints after"),
                            icon: "timer",
                            help: String(localized: "Only changes when hints appear. Your shortcuts respond immediately.")
                        ) {
                            Picker("Show hints after", selection: $preferences.hintDelay) {
                                ForEach(HintDelay.allCases, id: \.self) { delay in
                                    Text(delay.displayName).tag(delay)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 140)
                            .accessibilityIdentifier("settings-hint-delay")
                        }
                    }
                    Divider()
                    LayerIndicatorToggle()
                }
            }
        }
    }
}

/// These controls change the generated key bindings. Commit each candidate
/// with its configuration before displaying the new value.
struct LeaderKeySettingsSection: View {
    @Environment(\.services) private var services
    @Environment(KanataViewModel.self) private var kanataManager
    @State private var applying = false

    var body: some View {
        let input = services.preferences.shortcutListGenerationInput
        let leader = services.preferences.leaderKeyPreference
        let sequences = SequencesConfig.active(in: kanataManager.ruleCollections, leader: leader)
        SettingsSection(title: String(localized: "Leader Key")) {
            SettingsCard {
                VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
                    if leader.startsSequenceOnRelease(sequences) {
                        Text("Hold Leader for Navigation. Release it without pressing another key to start a sequence.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        SettingsControlRow(
                            title: String(localized: "Keep Navigation active"),
                            icon: "arrowkeys",
                            help: input.triggerMode.description
                        ) {
                            Picker("Keep Navigation active", selection: Binding(
                                get: { input.triggerMode },
                                set: { apply(triggerMode: $0) }
                            )) {
                                ForEach(ContextHUDTriggerMode.allCases, id: \.self) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 200)
                            .accessibilityIdentifier("settings-leader-trigger")
                        }
                    }
                    SettingsControlRow(
                        title: String(localized: TimingCopy.leaderHoldDelay),
                        icon: "timer",
                        help: String(localized: TimingCopy.leaderHoldDelayExplanation)
                    ) {
                        Picker(selection: Binding(
                            get: { input.holdDelayPreset },
                            set: { apply(holdDelayPreset: $0) }
                        )) {
                            ForEach(ContextHUDHoldDelayPreset.allCases, id: \.self) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        } label: {
                            Text(TimingCopy.leaderHoldDelay)
                        }
                        .labelsHidden()
                        .frame(width: 140)
                        .accessibilityIdentifier("settings-leader-hold-delay-preset")
                    }
                    if input.holdDelayPreset == .custom {
                        SettingsControlRow(title: String(localized: "Custom (ms)"), icon: "number") {
                            TextField("Milliseconds", value: Binding(
                                get: { input.customHoldDelayMs },
                                set: { apply(customHoldDelayMs: $0) }
                            ), format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 100)
                                .accessibilityIdentifier("settings-leader-hold-delay-custom")
                                .accessibilityLabel(Text(TimingCopy.customLeaderHoldDelayAccessibilityLabel))
                        }
                    }
                }
                .disabled(applying)
            }
        }
    }

    private func apply(
        triggerMode: ContextHUDTriggerMode? = nil,
        holdDelayPreset: ContextHUDHoldDelayPreset? = nil,
        customHoldDelayMs: Int? = nil
    ) {
        let input = services.preferences.shortcutListGenerationInput
        let candidate = ShortcutListGenerationInput(
            triggerMode: triggerMode ?? input.triggerMode,
            holdDelayPreset: holdDelayPreset ?? input.holdDelayPreset,
            customHoldDelayMs: customHoldDelayMs ?? input.customHoldDelayMs
        )
        guard !applying, candidate != input else { return }
        applying = true
        Task {
            defer { applying = false }
            _ = await kanataManager.applyShortcutListGenerationInput(candidate)
        }
    }
}
