import KeyPathCore
import KeyPathRulesCore
import SwiftUI

extension OverlayMapperSection {
    static func individualResetSlot(_ slot: BehaviorSlot, mode: TapOutputMode, customShift: Bool) -> BehaviorSlot? {
        if slot == .shift || (slot == .tap && mode == .shifted) { return customShift ? .shift : nil }
        return slot == .tap ? nil : slot
    }

    var resetSlot: BehaviorSlot? {
        guard currentSlotIsConfigured else { return nil }
        return Self.individualResetSlot(selectedBehaviorSlot, mode: selectedTapOutputMode,
                                        customShift: viewModel.hasShiftedOutputConfigured && !viewModel.isShiftedOutputDefault)
    }

    // MARK: - Computed Properties for Selected Slot

    /// The display label for the currently selected behavior slot's output
    /// Returns the configured action, or empty string if not configured
    var currentSlotOutputLabel: String {
        switch selectedBehaviorSlot {
        case .tap:
            if selectedTapCount > 1 {
                return MapperBehaviorRows.label(for: viewModel.addedAction(for: .multiTap(selectedTapCount)))
            }
            return activeTapOutputLabel
        case .hold:
            if let layer = currentHoldLegend?.targetLayer {
                return LayerInfo.displayName(for: layer)
            }
            return MapperBehaviorRows.label(for: viewModel.holdAction)
        case .shift:
            return viewModel.shiftedOutputLabel ?? ""
        case .combo:
            let action = viewModel.comboOutput
            return action.isEmpty ? "" : KeyDisplayFormatter.format(action)
        }
    }

    /// Whether the current slot has an action configured
    /// Hold/Combo are optional behaviors that must be explicitly added
    var currentSlotIsConfigured: Bool {
        switch selectedBehaviorSlot {
        case .tap:
            if selectedTapCount > 1 {
                return viewModel.multiTapAction(for: selectedTapCount) != nil
            }
            // Tap always has a behavior (even if it's same key in/out)
            return true
        case .hold:
            return !viewModel.holdAction.isEmpty
        case .shift:
            return viewModel.hasShiftedOutputConfigured && !viewModel.isShiftedOutputDefault
        case .combo:
            return viewModel.advancedBehavior.hasValidCombo
        }
    }

    /// Whether we're currently recording for the selected slot
    var isRecordingForCurrentSlot: Bool {
        switch selectedBehaviorSlot {
        case .tap:
            if selectedTapCount > 1 {
                return viewModel.isRecordingMultiTap(for: selectedTapCount)
            }
            return activeTapIsRecording
        case .hold:
            return viewModel.isRecordingHold
        case .shift:
            return viewModel.isRecordingShiftedOutput
        case .combo:
            return viewModel.isRecordingComboOutput
        }
    }

    /// Whether any recording mode is active (for ESC cancel)
    var isAnyRecordingActive: Bool {
        viewModel.pendingRecordingStart != nil ||
            viewModel.isRecordingInput ||
            viewModel.isRecordingOutput ||
            viewModel.isRecordingShiftedOutput ||
            viewModel.advancedBehavior.isAnyRecording
    }

    /// Cancel all active recording modes
    func cancelAllRecording() {
        viewModel.stopRecording()
        viewModel.stopAllRecording()
    }
}
