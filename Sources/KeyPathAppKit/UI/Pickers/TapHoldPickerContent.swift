import KeyPathCore
import KeyPathRulesCore
import SwiftUI

#if os(macOS)
    import AppKit
#endif

struct TapHoldPickerContent: View {
    /// Preset options + initial selection. Nil renders an empty shell.
    /// Decoupled from `RuleCollection` so Gallery's Pack Detail (and any
    /// future caller) can construct a config directly without fabricating
    /// a collection wrapper.
    let config: TapHoldPickerConfig?
    /// When true, selection callbacks still fire but the picker's own
    /// `@State` still tracks the selection — mounts outside Rules that want
    /// a live editor wired to external persistence can opt in as they land.
    let isEditable: Bool
    let onSelectTapOutput: (String) -> Void
    let onSelectHoldOutput: (String) -> Void
    let onChangeCapsWord: (CapsWordOptions) -> Void

    @State private var selectedTap: String
    @State private var capsWord: CapsWordOptions
    @State private var capsWordTimeoutSeconds: Double
    @AppStorage(CapsWordCursorIndicator.preferenceKey) private var showCapsWordCursorIndicator = false
    @State private var isDraggingCapsWordTimeout = false
    @State private var selectedHold: String
    @State private var showingCustomTapPopover = false
    @State private var showingCustomHoldPopover = false
    @State private var customTapInput = ""
    @State private var customHoldInput = ""

    init(
        config: TapHoldPickerConfig?,
        isEditable: Bool = true,
        onSelectTapOutput: @escaping (String) -> Void = { _ in },
        onSelectHoldOutput: @escaping (String) -> Void = { _ in },
        onChangeCapsWord: @escaping (CapsWordOptions) -> Void = { _ in }
    ) {
        self.config = config
        self.isEditable = isEditable
        self.onSelectTapOutput = onSelectTapOutput
        self.onSelectHoldOutput = onSelectHoldOutput
        self.onChangeCapsWord = onChangeCapsWord
        let capsWord = config?.capsWord ?? CapsWordOptions()
        _capsWord = State(initialValue: capsWord)
        _capsWordTimeoutSeconds = State(initialValue: Double(capsWord.timeoutMs) / 1000)
        let tapOptions = config?.tapOptions ?? []
        let holdOptions = config?.holdOptions ?? []
        _selectedTap = State(initialValue: config?.selectedTapOutput ?? tapOptions.first?.output ?? "hyper")
        _selectedHold = State(initialValue: config?.selectedHoldOutput ?? holdOptions.first?.output ?? "hyper")
    }

    private var tapOptions: [SingleKeyPreset] {
        config?.tapOptions ?? []
    }

    private var holdOptions: [SingleKeyPreset] {
        config?.holdOptions ?? []
    }

    private var selectedTapPreset: SingleKeyPreset? {
        tapOptions.first { $0.output == selectedTap }
    }

    private var selectedHoldPreset: SingleKeyPreset? {
        holdOptions.first { $0.output == selectedHold }
    }

    private var isCustomTapSelection: Bool {
        !tapOptions.contains { $0.output == selectedTap } && !selectedTap.isEmpty
    }

    private var isCustomHoldSelection: Bool {
        !holdOptions.contains { $0.output == selectedHold } && !selectedHold.isEmpty
    }

    /// Get display label for a custom tap selection (handles system actions)
    private var customTapDisplayLabel: String {
        displayLabelFor(selectedTap)
    }

    /// Get display label for a custom hold selection (handles system actions)
    private var customHoldDisplayLabel: String {
        displayLabelFor(selectedHold)
    }

    /// Get display label for a custom value (system action or key)
    private func displayLabelFor(_ value: String) -> String {
        if let actionId = CustomRuleValidator.extractSystemActionId(from: value),
           let action = CustomRuleValidator.systemAction(for: actionId)
        {
            return action.name
        }
        return value
    }

    /// Get SF Symbol for a custom value if it's a system action
    private func sfSymbolFor(_ value: String) -> String? {
        if let actionId = CustomRuleValidator.extractSystemActionId(from: value),
           let action = CustomRuleValidator.systemAction(for: actionId)
        {
            return action.sfSymbol
        }
        return nil
    }

    /// Check if caps lock is "lost" (not available via tap or hold)
    private var capsLockLost: Bool {
        selectedTap != "caps" && selectedHold != "caps"
    }

    private func saveCapsWordTimeout() {
        let timeoutMs = Int(capsWordTimeoutSeconds) * 1000
        guard isEditable, timeoutMs != capsWord.timeoutMs else { return }
        capsWord.timeoutMs = timeoutMs
        onChangeCapsWord(capsWord)
    }

    /// Caps Word settings, shown under the tap choices while Caps Word is selected.
    private var capsWordSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Turns off after")
                Slider(
                    value: $capsWordTimeoutSeconds,
                    in: Double(CapsWordOptions.timeoutRangeMs.lowerBound / 1000) ... Double(CapsWordOptions.timeoutRangeMs.upperBound / 1000),
                    step: 1
                ) { editing in
                    isDraggingCapsWordTimeout = editing
                    if !editing { saveCapsWordTimeout() }
                }
                // Keyboard and VoiceOver changes never start a drag; save those as they happen.
                .onChange(of: capsWordTimeoutSeconds) { _, _ in
                    if !isDraggingCapsWordTimeout { saveCapsWordTimeout() }
                }
                .frame(maxWidth: 180)
                .accessibilityLabel(String(localized: "Caps Word turns off after"))
                .accessibilityValue(String(localized: "\(Int(capsWordTimeoutSeconds)) seconds"))
                .accessibilityIdentifier("tap-hold-caps-word-timeout")
                Text("\(Int(capsWordTimeoutSeconds)) s")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text("Typing keeps it on. Space, punctuation or Return end it.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(isOn: Binding(
                get: { capsWord.underscoreForHyphen },
                set: { newValue in
                    guard isEditable else { return }
                    capsWord.underscoreForHyphen = newValue
                    onChangeCapsWord(capsWord)
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hyphens become underscores")
                    Text("Typing max-retry-count gives MAX_RETRY_COUNT.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("tap-hold-caps-word-underscore")
            Toggle("Show indicator near the text cursor", isOn: $showCapsWordCursorIndicator)
                .toggleStyle(.checkbox)
                .disabled(!isEditable)
                .accessibilityIdentifier("tap-hold-caps-word-cursor-indicator")
        }
        .font(.callout)
        .padding(.top, 6)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // TAP section
            VStack(alignment: .leading, spacing: 8) {
                Text("Tap")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.secondary)

                FlowLayout(spacing: 6) {
                    ForEach(tapOptions) { preset in
                        PickerSegment(
                            label: preset.label,
                            isSelected: selectedTap == preset.output,
                            isFirst: false,
                            isLast: false
                        ) {
                            guard isEditable else { return }
                            selectedTap = preset.output
                            onSelectTapOutput(preset.output)
                        }
                    }

                    if isCustomTapSelection {
                        CustomValueSegment(
                            label: customTapDisplayLabel,
                            sfSymbol: sfSymbolFor(selectedTap),
                            isSelected: true,
                            isLast: false
                        ) {}
                    }

                    PickerSegment(
                        label: isCustomTapSelection ? String(localized: "Edit", comment: "Picker segment: edit the custom key") : String(
                            localized: "Custom",
                            comment: "Picker segment: choose a custom key"
                        ),
                        isSelected: false,
                        isFirst: false,
                        isLast: false
                    ) {
                        customTapInput = isCustomTapSelection ? selectedTap : ""
                        showingCustomTapPopover = true
                    }
                    .popover(isPresented: $showingCustomTapPopover, arrowEdge: .bottom) {
                        CustomKeyPopover(
                            keyInput: $customTapInput,
                            onConfirm: {
                                if CustomRuleValidator.isSystemActionOutput(customTapInput) {
                                    selectedTap = customTapInput
                                    onSelectTapOutput(customTapInput)
                                } else {
                                    let normalized = CustomRuleValidator.normalizeKey(customTapInput)
                                    if CustomRuleValidator.isValidKey(normalized) {
                                        selectedTap = normalized
                                        onSelectTapOutput(normalized)
                                    }
                                }
                                showingCustomTapPopover = false
                            },
                            onCancel: {
                                showingCustomTapPopover = false
                            }
                        )
                    }
                }

                if let preset = selectedTapPreset {
                    Text(preset.description)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                if selectedTap == CapsWordOptions.tapOutput {
                    capsWordSettings
                }
            }

            Divider()
                .padding(.vertical, 14)

            // HOLD section
            VStack(alignment: .leading, spacing: 8) {
                Text("Hold")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.secondary)

                FlowLayout(spacing: 6) {
                    ForEach(holdOptions) { preset in
                        PickerSegment(
                            label: preset.label,
                            isSelected: selectedHold == preset.output,
                            isFirst: false,
                            isLast: false
                        ) {
                            guard isEditable else { return }
                            selectedHold = preset.output
                            onSelectHoldOutput(preset.output)
                        }
                    }

                    if isCustomHoldSelection {
                        CustomValueSegment(
                            label: customHoldDisplayLabel,
                            sfSymbol: sfSymbolFor(selectedHold),
                            isSelected: true,
                            isLast: false
                        ) {}
                    }

                    PickerSegment(
                        label: isCustomHoldSelection ? String(localized: "Edit", comment: "Picker segment: edit the custom key") : String(
                            localized: "Custom",
                            comment: "Picker segment: choose a custom key"
                        ),
                        isSelected: false,
                        isFirst: false,
                        isLast: false
                    ) {
                        customHoldInput = isCustomHoldSelection ? selectedHold : ""
                        showingCustomHoldPopover = true
                    }
                    .popover(isPresented: $showingCustomHoldPopover, arrowEdge: .bottom) {
                        CustomKeyPopover(
                            keyInput: $customHoldInput,
                            onConfirm: {
                                if CustomRuleValidator.isSystemActionOutput(customHoldInput) {
                                    selectedHold = customHoldInput
                                    onSelectHoldOutput(customHoldInput)
                                } else {
                                    let normalized = CustomRuleValidator.normalizeKey(customHoldInput)
                                    if CustomRuleValidator.isValidKey(normalized) {
                                        selectedHold = normalized
                                        onSelectHoldOutput(normalized)
                                    }
                                }
                                showingCustomHoldPopover = false
                            },
                            onCancel: {
                                showingCustomHoldPopover = false
                            }
                        )
                    }
                }

                if let preset = selectedHoldPreset {
                    Text(preset.description)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            // Suggestion: Lost Caps Lock
            if capsLockLost {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .foregroundColor(.yellow)
                        .font(.caption)
                    Text("Lost Caps Lock? Enable \"Backup Caps Lock\" to get it back via Both Shifts.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.yellow.opacity(0.08))
                )
                .padding(.top, 16)
            }
        }
        .padding(.vertical, 12)
        .animation(.easeInOut(duration: 0.15), value: selectedTap)
        .animation(.easeInOut(duration: 0.15), value: selectedHold)
    }
}
