import KeyPathCore
import KeyPathRulesCore
import SwiftUI

#if os(macOS)
    import AppKit
#endif

struct SingleKeyPickerContent: View {
    let collection: RuleCollection
    let onSelectOutput: (String) -> Void

    @State private var selectedOutput: String
    @State private var showingCustomPopover = false
    @State private var customKeyInput = ""

    private var config: SingleKeyPickerConfig? {
        collection.configuration.singleKeyPickerConfig
    }

    init(collection: RuleCollection, onSelectOutput: @escaping (String) -> Void) {
        self.collection = collection
        self.onSelectOutput = onSelectOutput
        let cfg = collection.configuration.singleKeyPickerConfig
        _selectedOutput = State(initialValue: cfg?.selectedOutput ?? cfg?.presetOptions.first?.output ?? "")
    }

    private var selectedPreset: SingleKeyPreset? {
        config?.presetOptions.first { $0.output == selectedOutput }
    }

    private var isCustomSelection: Bool {
        guard let cfg = config else { return false }
        return !cfg.presetOptions.contains { $0.output == selectedOutput }
            && !selectedOutput.isEmpty
    }

    private func chooseCustomKey() {
        customKeyInput = isCustomSelection ? selectedOutput : ""
        showingCustomPopover = true
    }

    @ViewBuilder
    private var keyPicker: some View {
        if collection.id == RuleCollectionIdentifier.leaderKey {
            // Keep full key names legible in narrow rule cards.
            Picker("Leader Key", selection: Binding(
                get: { selectedPreset?.output ?? "" },
                set: { key in
                    guard !key.isEmpty else {
                        chooseCustomKey()
                        return
                    }
                    selectedOutput = key
                    onSelectOutput(key)
                }
            )) {
                ForEach(config?.presetOptions ?? []) { preset in
                    Text(preset.label).tag(preset.output)
                }
                Divider()
                Text("Custom").tag("")
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .accessibilityIdentifier("rules-leader-key-picker")
        } else {
            HStack(spacing: 0) {
                ForEach(config?.presetOptions ?? []) { preset in
                    PickerSegment(
                        label: preset.label,
                        isSelected: selectedOutput == preset.output,
                        isFirst: preset.id == config?.presetOptions.first?.id,
                        isLast: preset.id == config?.presetOptions.last?.id && !isCustomSelection
                    ) {
                        selectedOutput = preset.output
                        onSelectOutput(preset.output)
                    }
                }

                // Custom segment with popover
                PickerSegment(
                    label: String(localized: "Custom", comment: "Picker segment: choose a custom key"),
                    isSelected: isCustomSelection,
                    isFirst: false,
                    isLast: true
                ) {
                    chooseCustomKey()
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            keyPicker
                .padding(.horizontal, 4)
                .popover(isPresented: $showingCustomPopover, arrowEdge: .bottom) {
                    CustomKeyPopover(
                        keyInput: $customKeyInput,
                        onConfirm: {
                            let normalized = CustomRuleValidator.normalizeKey(customKeyInput)
                            if CustomRuleValidator.isValidKey(normalized) {
                                selectedOutput = normalized
                                onSelectOutput(normalized)
                            }
                            showingCustomPopover = false
                        },
                        onCancel: {
                            showingCustomPopover = false
                        }
                    )
                }

            // Description that updates based on selection
            if let preset = selectedPreset {
                Text(preset.description)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
                    .transition(.opacity)
                    .id(preset.output)
            } else if isCustomSelection {
                HStack {
                    Text("Custom key: \(selectedOutput)")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Edit") {
                        customKeyInput = selectedOutput
                        showingCustomPopover = true
                    }
                    .buttonStyle(.link)
                    .font(.subheadline)
                    .accessibilityIdentifier("rules-summary-custom-key-edit-button")
                    .accessibilityLabel("Edit custom key")
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(.vertical, 8)
        .animation(.easeInOut(duration: 0.15), value: selectedOutput)
    }
}
