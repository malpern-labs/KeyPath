import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

// 1.7 prototype (docs/planning/mapper-1.7.md): one list of what the selected
// key does, and one Add Behavior menu. Rows and menu choices drive the
// existing slot selection, recorder and save path; nothing here writes a rule.

/// What the selected key does, as rows: Tap always, then whatever was added.
struct MapperBehaviorRows: Equatable {
    enum Kind: Hashable {
        case tap
        case hold
        case multiTap(Int)

        var identifier: String {
            switch self {
            case .tap: "tap"
            case .hold: "hold"
            case let .multiTap(count): "tap-\(count)"
            }
        }
    }

    struct Row: Equatable, Identifiable {
        let kind: Kind
        /// Empty while the row is a draft waiting for its action.
        let action: String
        /// Why this cannot be removed now, or nil when it can.
        var removalRefusal: String?
        var id: Kind {
            kind
        }
    }

    struct Addition: Equatable, Identifiable {
        let kind: Kind
        /// Why this cannot be added now, or nil when it can.
        let unavailableReason: String?
        var id: Kind {
            kind
        }
    }

    let rows: [Row]
    let additions: [Addition]
    /// The row being edited. Tap when the row asked for is a draft that cannot be added
    /// any more, as after the rule it built on was removed outside the editor.
    let selected: Kind

    /// - Parameters:
    ///   - tap: what a single tap sends (the key itself when unchanged)
    ///   - hold, doubleTap, tripleTap: saved actions, empty when not set
    ///   - selected: the row being edited; a selected row with no action yet
    ///     is shown as a draft so the new row appears before it is recorded
    ///   - isAppScoped: the editor is set to one app, where only Tap can be replaced
    ///   - hasMacroOrCombo: the key already does something Hold and multi-tap would replace
    init(
        tap: String, hold: String, doubleTap: String, tripleTap: String, selected: Kind,
        isAppScoped: Bool = false, hasMacroOrCombo: Bool = false, hasCustomShift: Bool = false
    ) {
        var rows = [Row(kind: .tap, action: tap)]
        let blocked: String? = if isAppScoped {
            String(localized: "Choose Everywhere first")
        } else if hasMacroOrCombo {
            String(localized: "Clear the macro or combo first")
        } else {
            nil
        }
        if let blocked {
            self.rows = rows
            self.selected = .tap
            additions = [Kind.hold, .multiTap(2), .multiTap(3)].map { Addition(kind: $0, unavailableReason: blocked) }
            return
        }
        let hasHoldSaved = !hold.isEmpty
        let hasMultiTapSaved = !doubleTap.isEmpty || !tripleTap.isEmpty
        let selected: Kind = switch selected {
        case .hold where hold.isEmpty && hasMultiTapSaved: .tap
        case .multiTap(2) where doubleTap.isEmpty && hasHoldSaved: .tap
        case .multiTap(3) where tripleTap.isEmpty && (hasHoldSaved || doubleTap.isEmpty): .tap
        default: selected
        }
        self.selected = selected
        if !hold.isEmpty || selected == .hold {
            rows.append(Row(kind: .hold, action: hold))
        }
        if !doubleTap.isEmpty || selected == .multiTap(2) {
            rows.append(Row(
                kind: .multiTap(2),
                action: doubleTap,
                removalRefusal: tripleTap.isEmpty ? nil : String(localized: "Remove Triple Tap first")
            ))
        }
        if !tripleTap.isEmpty || selected == .multiTap(3) {
            rows.append(Row(kind: .multiTap(3), action: tripleTap))
        }
        self.rows = rows

        let hasHold = !hold.isEmpty
        let hasMultiTap = !doubleTap.isEmpty || !tripleTap.isEmpty
        var additions: [Addition] = []
        if !hasHold {
            additions.append(Addition(
                kind: .hold,
                unavailableReason: hasMultiTap ? String(localized: "Remove Double Tap to add Hold") : nil
            ))
        }
        if doubleTap.isEmpty {
            additions.append(Addition(
                kind: .multiTap(2),
                unavailableReason: hasHold ? String(localized: "Remove Hold to add Double Tap") : nil
            ))
        }
        if tripleTap.isEmpty {
            let reason: String? = if hasHold {
                String(localized: "Remove Hold to add Triple Tap")
            } else if doubleTap.isEmpty {
                String(localized: "Add Double Tap first")
            } else {
                nil
            }
            additions.append(Addition(kind: .multiTap(3), unavailableReason: reason))
        }
        self.additions = hasCustomShift ? additions.map {
            Addition(kind: $0.kind, unavailableReason: String(localized: "Shift output isn't available with hold, combo, or multi-tap behaviors."))
        } : additions
    }
}

@MainActor
extension MapperBehaviorRows {
    /// How a saved action reads on a row: a key's symbol, or an app, site or layer by name.
    static func label(for action: String) -> String {
        guard !action.isEmpty else { return "" }
        let parsed = KanataBehaviorRenderer.parseActionString(action)
        return AppIconResolver.appName(for: parsed) ?? KeycapActionLegend(trigger: .tap, action: parsed).actionName
    }

    /// How a rule list names the key a rule is on. A keycap shows one symbol for both
    /// Options; a list has no keyboard beside it, so the right-hand one says so.
    static func inputLabel(for key: String) -> String {
        let symbol = label(for: key)
        guard ["ralt", "rmet", "rctl", "rsft"].contains(key.lowercased()) else { return symbol }
        return String(localized: "Right \(symbol)")
    }

    /// The icon of the app a saved action opens, if it opens one.
    static func appIcon(for action: String) -> NSImage? {
        let parsed = KanataBehaviorRenderer.parseActionString(action)
        guard case .launchApp = parsed else { return nil }
        return AppIconResolver.icon(for: parsed)
    }
}

@MainActor
extension KeyAction {
    /// What a rule list shows: an app, site or folder by name, never the saved command text.
    var ruleListLabel: String {
        switch KanataBehaviorRenderer.parseActionString(kanataOutput) {
        case .rawKanata: displayName
        default: MapperBehaviorRows.label(for: kanataOutput)
        }
    }
}

extension MapperBehaviorRows.Kind {
    /// The saved behavior this row stands for. Tap is the rule itself, not an addition.
    var addedBehavior: AddedBehavior? {
        switch self {
        case .tap: nil
        case .hold: .hold
        case let .multiTap(count): .multiTap(count)
        }
    }

    var label: String {
        switch self {
        case .tap: String(localized: "Tap")
        case .hold: String(localized: "Hold")
        case .multiTap(2): String(localized: "Double Tap")
        case .multiTap(3): String(localized: "Triple Tap")
        case let .multiTap(count): String(localized: "\(count)× Tap")
        }
    }

    var icon: String {
        switch self {
        case .tap: "hand.tap"
        case .hold: "hand.point.down"
        case let .multiTap(count): "\(count).circle"
        }
    }
}

extension OverlayMapperSection {
    /// The row the two keycaps are editing now.
    var selectedBehaviorKind: MapperBehaviorRows.Kind {
        switch selectedBehaviorSlot {
        case .hold: .hold
        case .tap where selectedTapCount > 1: .multiTap(selectedTapCount)
        default: .tap
        }
    }

    var behaviorRows: MapperBehaviorRows {
        rowsForKey(usingNames: false)
    }

    func rowsForKey(usingNames: Bool) -> MapperBehaviorRows {
        func describe(_ action: String) -> String {
            if usingNames, let name = MapperKeyChoices.modifierName(action) { return name }
            return MapperBehaviorRows.label(for: action)
        }
        let holdLabel: String = if let layer = currentHoldLegend?.targetLayer {
            LayerInfo.displayName(for: layer)
        } else {
            describe(viewModel.holdAction)
        }
        return MapperBehaviorRows(
            tap: viewModel.outputLabel,
            hold: holdLabel,
            doubleTap: describe(viewModel.addedAction(for: .multiTap(2))),
            tripleTap: describe(viewModel.addedAction(for: .multiTap(3))),
            selected: selectedBehaviorKind,
            isAppScoped: viewModel.selectedAppCondition != nil,
            hasMacroOrCombo: viewModel.macroBehavior?.isValid == true || viewModel.advancedBehavior.hasValidCombo,
            hasCustomShift: viewModel.currentShiftedOutputKanataString() != nil
        )
    }

    /// After the saved rule changed under the editor, stop editing a row that is gone.
    func leaveUnavailableDraft() {
        guard !isAnyRecordingActive else { return }
        selectBehavior(behaviorRows.selected)
    }

    func selectBehavior(_ kind: MapperBehaviorRows.Kind) {
        guard viewModel.beginBehaviorSelection(kind, from: selectedBehaviorKind, shifted: selectedTapOutputMode == .shifted) else { return }
        selectedTapOutputMode = .default
        switch kind {
        case .tap:
            selectedBehaviorSlot = .tap
            selectedTapCount = 1
        case .hold:
            selectedBehaviorSlot = .hold
        case let .multiTap(count):
            selectedBehaviorSlot = .tap
            selectedTapCount = count
        }
    }

    /// Add a row and put the output keycap straight into recording for it.
    func addBehavior(_ kind: MapperBehaviorRows.Kind) {
        behaviorBeforeDraft = selectedBehaviorKind
        selectBehavior(kind)
        if !isRecordingForCurrentSlot {
            toggleRecordingForCurrentSlot()
        }
    }

    /// Open the output picker for the selected row. Recording stops, so a search is not captured.
    func openOutputPicker(page: MapperViewModel.OutputPickerPage = .root) {
        viewModel.outputPickerPage = page
        viewModel.outputPickerTarget = selectedBehaviorKind
        viewModel.outputPickerIsShifted = selectedBehaviorKind == .tap && selectedTapOutputMode == .shifted
        isSystemActionPickerOpen = true
        cancelAllRecording()
    }

    /// Give a picked action to the added row the picker was opened for.
    /// Returns false when that row is Tap, which has its own save paths.
    func applyToAddedRow(_ action: String) -> Bool {
        let kind = viewModel.outputPickerTarget
        guard let behavior = kind.addedBehavior else { return false }
        isSystemActionPickerOpen = false
        selectBehavior(kind)
        viewModel.setAddedAction(action, for: behavior)
        return true
    }

    /// A new row that ends its capture with no action goes away again.
    func discardEmptyDraft() {
        guard !viewModel.showingURLDialog else { return }
        let kind = selectedBehaviorKind
        guard kind != .tap, behaviorRows.rows.first(where: { $0.kind == kind })?.action.isEmpty == true else { return }
        selectBehavior(behaviorBeforeDraft == kind ? .tap : behaviorBeforeDraft)
        behaviorBeforeDraft = .tap
    }

    /// Remove one added row from the saved rule; Tap and the other rows stay.
    func removeBehavior(_ kind: MapperBehaviorRows.Kind) {
        guard let behavior = kind.addedBehavior, let manager = kanataViewModel?.underlyingManager else { return }
        cancelAllRecording()
        let editor = viewModel.editorIdentity
        let keyCode = viewModel.inputKeyCode
        Task {
            guard editor == viewModel.editorIdentity, await viewModel.removeBehavior(behavior, kanataManager: manager) else { return }
            SoundPlayer.shared.playSuccessSound()
            guard viewModel.inputKeyCode == keyCode else { return }
            if selectedBehaviorKind == kind { selectBehavior(.tap) }
            updateConfiguredBehaviorSlots()
        }
    }

    @ViewBuilder
    var behaviorRowsSection: some View {
        let model = behaviorRows
        VStack(alignment: .leading, spacing: 5) {
            Divider().padding(.bottom, 3)
            HStack {
                Text("Behaviors")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                if !model.additions.isEmpty {
                    addBehaviorMenu(model.additions)
                }
            }
            ForEach(model.rows) { row in
                behaviorRow(row)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
    }

    private func behaviorRow(_ row: MapperBehaviorRows.Row) -> some View {
        let isSelected = row.kind == selectedBehaviorKind
        return HStack(spacing: 8) {
            Button {
                selectBehavior(row.kind)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: row.kind.icon)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(row.kind.label)
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 64, alignment: .leading)
                    Text(row.action.isEmpty ? String(localized: "Press a key…") : MapperKeycapView.keycapWord(row.action))
                        .font(.system(size: 11))
                        .foregroundStyle(row.action.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("overlay-mapper-behavior-row-\(row.kind.identifier)")
            .accessibilityLabel("\(row.kind.label): \(row.action)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            // Practice stays available after the offer is dismissed. While it is on
            // offer or under way, the status line above has it.
            if isSelected, viewModel.tryIt == nil, let behavior = row.kind.addedBehavior,
               let manager = kanataViewModel?.underlyingManager,
               let tryIt = viewModel.savedTryIt(behavior, kanataManager: manager)
            {
                Button {
                    viewModel.startPractice(tryIt)
                } label: {
                    Image(systemName: "play.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Try It"))
                .accessibilityIdentifier("overlay-mapper-behavior-try-\(row.kind.identifier)")
                .accessibilityLabel(String(localized: "Try It"))
            }

            if row.kind != .tap, !row.action.isEmpty {
                Button {
                    removeBehavior(row.kind)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(row.removalRefusal != nil)
                .help(row.removalRefusal ?? String(localized: "Remove \(row.kind.label)"))
                .accessibilityIdentifier("overlay-mapper-behavior-remove-\(row.kind.identifier)")
                .accessibilityLabel(String(localized: "Remove \(row.kind.label)"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.04))
        )
    }

    private func addBehaviorMenu(_ additions: [MapperBehaviorRows.Addition]) -> some View {
        Menu {
            ForEach(additions) { addition in
                Button {
                    addBehavior(addition.kind)
                } label: {
                    if let reason = addition.unavailableReason {
                        Text("\(addition.kind.label) — \(reason)")
                    } else {
                        Label(addition.kind.label, systemImage: addition.kind.icon)
                    }
                }
                .disabled(addition.unavailableReason != nil)
                .accessibilityIdentifier("overlay-mapper-add-behavior-\(addition.kind.identifier)")
            }
        } label: {
            Label(String(localized: "Add Behavior"), systemImage: "plus")
                .font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.vertical, 4)
        .accessibilityIdentifier("overlay-mapper-add-behavior")
    }
}
