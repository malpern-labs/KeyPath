import KeyPathCore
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

    /// - Parameters:
    ///   - tap: what a single tap sends (the key itself when unchanged)
    ///   - hold, doubleTap, tripleTap: saved actions, empty when not set
    ///   - selected: the row being edited; a selected row with no action yet
    ///     is shown as a draft so the new row appears before it is recorded
    init(tap: String, hold: String, doubleTap: String, tripleTap: String, selected: Kind) {
        var rows = [Row(kind: .tap, action: tap)]
        if !hold.isEmpty || selected == .hold {
            rows.append(Row(kind: .hold, action: hold))
        }
        if !doubleTap.isEmpty || selected == .multiTap(2) {
            rows.append(Row(kind: .multiTap(2), action: doubleTap))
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
        self.additions = additions
    }
}

extension MapperBehaviorRows.Kind {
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
        let holdLabel: String = if let layer = currentHoldLegend?.targetLayer {
            LayerInfo.displayName(for: layer)
        } else if viewModel.holdAction.isEmpty {
            ""
        } else {
            KeyDisplayFormatter.format(viewModel.holdAction)
        }
        return MapperBehaviorRows(
            tap: viewModel.outputLabel,
            hold: holdLabel,
            doubleTap: viewModel.multiTapAction(for: 2).map(KeyDisplayFormatter.format) ?? "",
            tripleTap: viewModel.multiTapAction(for: 3).map(KeyDisplayFormatter.format) ?? "",
            selected: selectedBehaviorKind
        )
    }

    func selectBehavior(_ kind: MapperBehaviorRows.Kind) {
        guard kind != selectedBehaviorKind else { return }
        cancelAllRecording()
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
        selectBehavior(kind)
        if !isRecordingForCurrentSlot {
            toggleRecordingForCurrentSlot()
        }
    }

    /// Remove one added row; Tap and the other rows stay.
    func removeBehavior(_ kind: MapperBehaviorRows.Kind) {
        guard kind != .tap else { return }
        selectBehavior(kind)
        clearCurrentSlot()
        selectBehavior(.tap)
    }

    @ViewBuilder
    var behaviorRowsSection: some View {
        let model = behaviorRows
        VStack(alignment: .leading, spacing: 2) {
            if model.rows.count > 1 {
                ForEach(model.rows) { row in
                    behaviorRow(row)
                }
            }
            if !model.additions.isEmpty {
                addBehaviorMenu(model.additions)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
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
                        .frame(width: 72, alignment: .leading)
                    Text(row.action.isEmpty ? String(localized: "Press a key…") : row.action)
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

            if row.kind != .tap, !row.action.isEmpty {
                Button {
                    removeBehavior(row.kind)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Remove \(row.kind.label)"))
                .accessibilityIdentifier("overlay-mapper-behavior-remove-\(row.kind.identifier)")
                .accessibilityLabel(String(localized: "Remove \(row.kind.label)"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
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
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .accessibilityIdentifier("overlay-mapper-add-behavior")
    }
}
