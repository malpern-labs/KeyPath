//
//  SequencesModalView.swift
//  KeyPath
//
//  Created by Claude Code on 2026-01-09.
//  MAL-45: Kanata Sequences (defseq) UI Support
//

import KeyPathRulesCore
import SwiftUI

/// Modal view for creating and editing key sequences (defseq).
///
/// Follows the pattern established by ChordGroupsModalView:
/// - Two-panel layout (sidebar + editor)
/// - Visual key sequence builder with dropdowns
/// - Preset sequences for quick setup
/// - Conflict detection with warnings
/// - Sequence pause limit configuration
struct SequencesModalView: View {
    // MARK: - State

    let availableLayers: Set<RuleCollectionLayer>
    @State private var localConfig: SequencesConfig
    @State private var selectedSequenceID: UUID?
    @State private var sequenceKeyIDs: [UUID: [UUID]] = [:]

    private var conflicts: [SequenceConflict] {
        localConfig.detectConflicts()
    }

    // MARK: - Callbacks

    let onSave: (SequencesConfig) -> Void
    let onCancel: () -> Void

    // MARK: - Initialization

    init(
        config: SequencesConfig,
        availableLayers: Set<RuleCollectionLayer>,
        onSave: @escaping (SequencesConfig) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _localConfig = State(initialValue: config)
        self.availableLayers = availableLayers
        self.onSave = onSave
        self.onCancel = onCancel
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 0) {
            // Left sidebar
            sidebar
                .frame(width: 240)
                .background(SettingsDesign.groupFill)

            Divider()

            VStack(spacing: 0) {
                if let selectedID = selectedSequenceID,
                   let sequence = localConfig.sequences.first(where: { $0.id == selectedID })
                {
                    editorPanel(for: Binding(
                        get: { localConfig.sequences.first { $0.id == selectedID } ?? sequence },
                        set: { update in
                            if let index = localConfig.sequences.firstIndex(where: { $0.id == selectedID }) {
                                localConfig.sequences[index] = update
                            }
                        }
                    ))
                } else {
                    emptyState
                }
                Divider()
                footer
            }
        }
        .frame(width: 900, height: 600)
        .onAppear {
            syncSequenceKeyIDs()
            // Select first sequence if none selected
            if selectedSequenceID == nil, let first = localConfig.sequences.first {
                selectedSequenceID = first.id
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        let conflictingIDs = Set(conflicts.flatMap { [$0.sequence1.id, $0.sequence2.id] })
        return VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("Sequences")
                    .font(.headline)
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sequences-modal-close-button")
                .accessibilityLabel("Close sequences modal")
            }
            .padding()

            Divider()

            // Sequence list
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(localConfig.sequences) { sequence in
                        sequenceRow(sequence, hasConflict: conflictingIDs.contains(sequence.id))
                    }
                }
                .padding(.vertical, 8)
            }

            Divider()

            // Bottom controls
            VStack(spacing: 12) {
                // Add button
                Button(action: addSequence) {
                    Label("Add Sequence", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("sequences-modal-add-button")
                .accessibilityLabel("Add new sequence")

                // Presets menu
                Menu {
                    Button("Window Management") {
                        addPreset(.windowManagementPreset)
                    }
                    .accessibilityIdentifier("sequences-modal-preset-window")
                    Button("Navigation") {
                        addPreset(.navigationPreset)
                    }
                    .accessibilityIdentifier("sequences-modal-preset-navigation")
                    Button("App Launcher") {
                        addPreset(.appLauncherPreset)
                    }
                    .accessibilityIdentifier("sequences-modal-preset-launcher")
                } label: {
                    Label("Add Preset", systemImage: "star.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("sequences-modal-preset-menu")
                .accessibilityLabel("Add preset sequence")
            }
            .padding()
        }
    }

    private func sequenceRow(_ sequence: SequenceDefinition, hasConflict: Bool) -> some View {
        Button {
            selectedSequenceID = sequence.id
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(sequence.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)

                    Text(sequence.prettyKeys)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                // Conflict indicator
                if hasConflict {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.footnote)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(selectedSequenceID == sequence.id ? Color.accentColor.opacity(0.2) : Color.clear)
            .clipShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .accessibilityIdentifier("sequences-modal-row-\(sequence.id.uuidString)")
        .accessibilityLabel("Sequence: \(sequence.name), keys: \(sequence.prettyKeys)")
    }

    // MARK: - Editor Panel

    private func editorPanel(for sequence: Binding<SequenceDefinition>) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            // Header
            HStack {
                TextField("Sequence Name", text: sequence.name)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .accessibilityIdentifier("sequences-modal-name-field")
                    .accessibilityLabel("Sequence name")

                Spacer()

                // Delete button
                Button {
                    deleteSequence(sequence.wrappedValue.id)
                } label: {
                    Image(systemName: "trash")
                        .foregroundColor(.red)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sequences-modal-delete-button")
                .accessibilityLabel("Delete sequence")
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("Start all sequences with", selection: $localConfig.triggerKey) {
                            Text("Choose a key").tag(String?.none)
                            ForEach(SequencesConfig.triggerKeys, id: \.self) { key in
                                Text(SequencesConfig.triggerLabel(key)).tag(Optional(key))
                            }
                        }
                        .fixedSize()
                        .accessibilityIdentifier("sequences-modal-trigger-picker")
                        Text("Tap and release this key, then type the keys below. You don’t need to hold the Leader key. This replaces the selected key’s usual action.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Key Sequence Builder
                    sequenceBuilder(for: sequence)

                    // Action Section
                    actionSection(for: sequence)

                    // Description
                    descriptionSection(for: sequence)

                    // Sequence pause limit
                    timeoutSection

                    // Conflicts
                    conflictWarnings(for: sequence.wrappedValue)

                    // Tips
                    tipsSection
                }
                .padding()
            }
        }
        .padding([.top, .horizontal])
    }

    private var canSave: Bool {
        localConfig.sequences.isEmpty || (
            localConfig.hasTrigger && conflicts.isEmpty &&
                localConfig.sequences.allSatisfy { $0.isValid && availableLayers.contains($0.targetLayer) }
        )
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("sequences-modal-cancel-button")
                .accessibilityLabel("Cancel changes")

            Button("Save") {
                onSave(localConfig)
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .disabled(!canSave)
            .accessibilityIdentifier("sequences-modal-save-button")
            .accessibilityLabel("Save sequences")
        }
        .padding()
    }

    // MARK: - Sequence Builder

    private func sequenceBuilder(for sequence: Binding<SequenceDefinition>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Key Sequence")
                .font(.headline)

            HStack(spacing: 8) {
                ForEach(keyIDs(for: sequence.wrappedValue), id: \.self) { id in
                    if let index = sequenceKeyIDs[sequence.wrappedValue.id]?.firstIndex(of: id),
                       sequence.keys.wrappedValue.indices.contains(index)
                    {
                        KeyPicker(selection: Binding(
                            get: { SequenceDefinition.keyChoice(for: sequence.keys.wrappedValue[index]) },
                            set: { newValue in
                                var keys = sequence.keys.wrappedValue
                                keys[index] = newValue
                                sequence.keys.wrappedValue = keys
                            }
                        ))
                        .accessibilityIdentifier("sequences-modal-key-picker-\(index)")
                        .accessibilityLabel("Key \(index + 1) in sequence")

                        if index < sequence.keys.wrappedValue.count - 1 {
                            Image(systemName: "arrow.right")
                                .foregroundColor(.secondary)
                                .font(.footnote)
                        }

                        // Remove button
                        if sequence.keys.wrappedValue.count > 1 {
                            Button {
                                var keys = sequence.keys.wrappedValue
                                keys.remove(at: index)
                                sequence.keys.wrappedValue = keys
                                sequenceKeyIDs[sequence.wrappedValue.id]?.remove(at: index)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.red.opacity(0.7))
                                    .font(.body)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("sequences-modal-remove-key-\(index)")
                            .accessibilityLabel("Remove key \(index + 1)")
                        }
                    }
                }

                // Add key button
                if sequence.keys.wrappedValue.count < 5 {
                    Button {
                        var keys = sequence.keys.wrappedValue
                        keys.append("space")
                        sequence.keys.wrappedValue = keys
                        sequenceKeyIDs[sequence.wrappedValue.id, default: []].append(UUID())
                    } label: {
                        Label("Add Key", systemImage: "plus.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("sequences-modal-add-key-button")
                    .accessibilityLabel("Add key to sequence")
                }
            }

            Text("Maximum 5 keys in a sequence")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Action Section

    private func actionSection(for sequence: Binding<SequenceDefinition>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Action")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                let layer = sequence.wrappedValue.targetLayer
                Picker("Layer for the next key", selection: Binding(
                    get: { layer },
                    set: { sequence.action.wrappedValue = .activateLayer($0) }
                )) {
                    ForEach(availableLayers.union([layer]).sorted { $0.kanataName < $1.kanataName }, id: \.self) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("sequences-modal-layer-picker")
                if !availableLayers.contains(layer) {
                    Text("Enable mappings on the \(layer.displayName) layer before saving, or choose another layer.")
                        .foregroundStyle(.orange)
                } else {
                    Text("The layer ends after one key press or five seconds, whichever comes first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
            .background(Color.accentColor.opacity(0.1))
            .clipShape(.rect(cornerRadius: 8))
        }
    }

    // MARK: - Description Section

    private func descriptionSection(for sequence: Binding<SequenceDefinition>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Description (Optional)")
                .font(.headline)

            TextEditor(text: Binding(
                get: { sequence.description.wrappedValue ?? "" },
                set: { sequence.description.wrappedValue = $0.isEmpty ? nil : $0 }
            ))
            .frame(height: 60)
            .padding(4)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(.rect(cornerRadius: 4))
            .accessibilityIdentifier("sequences-modal-description-field")
            .accessibilityLabel("Sequence description")
        }
    }

    // MARK: - Sequence Pause Limit

    private var timeoutSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sequence pause limit")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Slider(value: Binding(
                        get: { Double(localConfig.globalTimeout) },
                        set: { localConfig.globalTimeout = Int($0) }
                    ), in: Double(SequencesConfig.minimumPauseLimitMs) ... Double(SequencesConfig.maximumPauseLimitMs),
                    step: Double(SequencesConfig.pauseLimitStepMs))
                        .accessibilityIdentifier("sequences-modal-timeout-slider")
                        .accessibilityLabel("Sequence pause limit")
                        .accessibilityValue("\(localConfig.globalTimeout) ms")

                    Text("\(localConfig.globalTimeout) ms")
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 70, alignment: .trailing)
                }

                Text(pauseLimitDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text("The timer restarts after each matching key. If you pause longer than this, KeyPath clears the incomplete sequence.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var pauseLimitDescription: LocalizedStringKey {
        switch localConfig.globalTimeout {
        case ..<400:
            "Requires a quick rhythm and clears incomplete sequences sooner."
        case 400 ..< 800:
            "Balances comfortable entry with a short wait after incomplete sequences."
        default:
            "Allows longer pauses while learning, but incomplete sequences stay pending longer."
        }
    }

    // MARK: - Conflict Warnings

    private func conflictWarnings(for sequence: SequenceDefinition) -> some View {
        let sequenceConflicts = conflicts.filter {
            $0.sequence1.id == sequence.id || $0.sequence2.id == sequence.id
        }

        return Group {
            if !sequenceConflicts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(sequenceConflicts) { conflict in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)

                            Text(conflict.description)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                        }
                        .padding()
                        .background(Color.orange.opacity(0.1))
                        .clipShape(.rect(cornerRadius: 8))
                    }
                }
            }
        }
    }

    // MARK: - Tips Section

    private var tipsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "lightbulb.fill")
                    .foregroundColor(.blue)
                Text("Tips")
                    .font(.headline)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("• For a shorter path, remove Space from the Navigation preset and just type N after the starting key.")
                Text("• Use memorable combinations like Space → W for windows")
                Text("• Keys can share a start, like Space → N and Space → W. A complete sequence can’t start another one.")
                Text("• The same key starts handwritten sequences in your config file.")
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .padding()
        .background(Color.blue.opacity(0.05))
        .clipShape(.rect(cornerRadius: 8))
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.right.arrow.left.circle")
                .font(.system(size: 60))
                .foregroundColor(.secondary)

            Text("No Sequence Selected")
                .font(.title2)

            Text("Select a sequence from the sidebar or add a new one")
                .font(.body)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func addSequence() {
        let defaultLayer = availableLayers.contains(.navigation) ? .navigation : availableLayers.min { $0.kanataName < $1.kanataName }
        let newSequence = SequenceDefinition(
            name: "New Sequence",
            keys: ["space"],
            action: .activateLayer(defaultLayer ?? .navigation),
            description: nil
        )
        localConfig.sequences.append(newSequence)
        selectedSequenceID = newSequence.id
        sequenceKeyIDs[newSequence.id] = newSequence.keys.map { _ in UUID() }
    }

    private func addPreset(_ preset: SequenceDefinition) {
        if localConfig.sequences.contains(where: { $0.id == preset.id }) {
            selectedSequenceID = preset.id
            return
        }
        localConfig.sequences.append(preset)
        selectedSequenceID = preset.id
        sequenceKeyIDs[preset.id] = preset.keys.map { _ in UUID() }
    }

    private func deleteSequence(_ id: UUID) {
        localConfig.sequences.removeAll { $0.id == id }
        sequenceKeyIDs[id] = nil
        selectedSequenceID = localConfig.sequences.first?.id
        if localConfig.sequences.isEmpty { localConfig.triggerKey = nil }
    }

    private func keyIDs(for sequence: SequenceDefinition) -> [UUID] {
        if let ids = sequenceKeyIDs[sequence.id], ids.count == sequence.keys.count {
            return ids
        }

        return sequence.keys.map { _ in UUID() }
    }

    private func syncSequenceKeyIDs() {
        let activeSequenceIDs = Set(localConfig.sequences.map(\.id))
        sequenceKeyIDs = sequenceKeyIDs.filter { activeSequenceIDs.contains($0.key) }

        for sequence in localConfig.sequences where sequenceKeyIDs[sequence.id]?.count != sequence.keys.count {
            sequenceKeyIDs[sequence.id] = sequence.keys.map { _ in UUID() }
        }
    }
}

// MARK: - Key Picker

private struct KeyPicker: View {
    @Binding var selection: String

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(SequenceDefinition.keyChoices, id: \.self) { key in
                Text(key.capitalized).tag(key)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(width: 72)
        .accessibilityIdentifier("sequences-key-picker")
        .accessibilityLabel("Sequence key picker")
    }
}
