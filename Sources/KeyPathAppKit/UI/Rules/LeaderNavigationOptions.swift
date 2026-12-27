import KeyPathRulesCore
import SwiftUI

/// How long Navigation stays on after the Leader key, on the Leader Key page.
/// These choices change the generated key bindings, so each one is saved with
/// its configuration before the page shows it.
struct LeaderNavigationOptions: View {
    @Environment(\.services) private var services
    @Environment(KanataViewModel.self) private var kanataManager
    @State private var applying = false
    /// The choice just made, shown at once while it is saved.
    @State private var pending: ShortcutListGenerationInput?

    var body: some View {
        let input = pending ?? services.preferences.shortcutListGenerationInput
        let leader = services.preferences.leaderKeyPreference
        let sequences = SequencesConfig.active(in: kanataManager.ruleCollections, leader: leader)
        let key = Self.keyName(leader)
        VStack(alignment: .leading, spacing: SettingsDesign.cardInset) {
            if leader.startsSequenceOnRelease(sequences) {
                Text("Hold \(key) for Navigation. Release it without pressing another key to start a sequence.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("leader-navigation-sequences-note")
            } else {
                Text("After I hold \(key), Navigation stays on")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 14) {
                    ForEach(ContextHUDTriggerMode.allCases, id: \.self) { mode in
                        LeaderNavigationCard(
                            mode: mode, leaderKey: key, isSelected: input.triggerMode == mode,
                            select: { apply(triggerMode: mode) }
                        )
                    }
                }
            }
            SettingsCard {
                VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
                    holdDelayRow(input, key: key)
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
            }
        }
    }

    private func holdDelayRow(_ input: ShortcutListGenerationInput, key: String) -> some View {
        HStack(spacing: SettingsDesign.rowGap) {
            VStack(alignment: .leading, spacing: SettingsDesign.labelGap) {
                Text(TimingCopy.leaderHoldDelay).font(.body.weight(.medium))
                Text("How long before \(key) turns Navigation on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: SettingsDesign.rowGap)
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
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help(Text(TimingCopy.leaderHoldDelayExplanation))
            .accessibilityIdentifier("settings-leader-hold-delay-preset")
        }
    }

    /// The key that holds Navigation now. Space does when the Leader Key rule is off.
    /// The name goes into sentences, so it leaves out the symbol that menus show before it.
    nonisolated static func keyName(_ leader: LeaderKeyPreference) -> String {
        let name = KeyDisplayFormatter.nameWithSymbol(leader.enabled ? leader.key : LeaderKeyPreference.default.key)
        let words = name.split(separator: " ", maxSplits: 1)
        guard words.count == 2, words[0].count == 1 else { return name }
        return String(words[1])
    }

    private func apply(
        triggerMode: ContextHUDTriggerMode? = nil,
        holdDelayPreset: ContextHUDHoldDelayPreset? = nil,
        customHoldDelayMs: Int? = nil
    ) {
        let input = pending ?? services.preferences.shortcutListGenerationInput
        let candidate = ShortcutListGenerationInput(
            triggerMode: triggerMode ?? input.triggerMode,
            holdDelayPreset: holdDelayPreset ?? input.holdDelayPreset,
            customHoldDelayMs: customHoldDelayMs ?? input.customHoldDelayMs
        )
        guard candidate != input else { return }
        // The choice shows at once, and a second click during a save is kept, not dropped.
        pending = candidate
        guard !applying else { return }
        applying = true
        Task {
            defer { (applying, pending) = (false, nil) }
            while let next = pending {
                _ = await kanataManager.applyShortcutListGenerationInput(next)
                if pending == next { break }
            }
        }
    }
}

/// One choice, shown as the keys you press: together while you hold the Leader
/// key, or one after it.
private struct LeaderNavigationCard: View {
    let mode: ContextHUDTriggerMode
    let leaderKey: String
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(spacing: 0) {
                SettingsPictureBackdrop()
                    .frame(height: 110)
                    .overlay { picture.accessibilityHidden(true) }
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    Text(mode.displayName).font(.body.weight(.semibold))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(SettingsDesign.groupFill)
            .clipShape(RoundedRectangle(cornerRadius: SettingsDesign.cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: SettingsDesign.cornerRadius)
                .strokeBorder(isSelected ? Color.accentColor : SettingsDesign.groupStroke, lineWidth: isSelected ? 2.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(mode.displayName))
        .accessibilityHint(Text(mode.description))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(mode == .holdToShow ? "leader-navigation-while-held" : "leader-navigation-one-key")
    }

    @ViewBuilder
    private var picture: some View {
        switch mode {
        case .holdToShow:
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(["H", "J", "K"], id: \.self) { keycap($0, color: .green, width: 32) }
                }
                keycap(leaderKey, color: .accentColor, width: 150)
            }
        case .tapToToggle:
            HStack(spacing: 10) {
                keycap(leaderKey, color: .accentColor, width: 110)
                Image(systemName: "arrow.right").font(.body.weight(.semibold)).foregroundStyle(.secondary)
                keycap("H", color: .green, width: 32)
            }
        }
    }

    private func keycap(_ label: String, color: Color, width: CGFloat) -> some View {
        Text(verbatim: label)
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .frame(width: width, height: 32)
            .background(color, in: RoundedRectangle(cornerRadius: 7))
    }
}
