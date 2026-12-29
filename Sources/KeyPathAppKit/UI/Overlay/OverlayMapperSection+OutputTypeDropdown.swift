import KeyPathRulesCore
import SwiftUI

extension OverlayMapperSection {
    // MARK: - Output Type Dropdown

    var outputTypeDropdown: some View {
        let currentType = outputTypeDisplayInfo

        return HoverDropdownButton(
            text: currentType.label,
            sfSymbol: currentType.icon,
            accessibilityIdentifier: "overlay-mapper-output-type",
            action: { openOutputPicker() }
        )
        .accessibilityLabel("Select output action type")
        .windowAnchoredPopover(isPresented: $isSystemActionPickerOpen) {
            if viewModel.outputPickerIsShifted {
                KeystrokePresetGridView(selectedKey: viewModel.currentShiftedOutputKanataString()) { key in
                    isSystemActionPickerOpen = false
                    viewModel.selectOutputKeystroke(key, shifted: true)
                }
                .padding(12)
                .frame(width: 280)
            } else {
                systemActionPopover
            }
        }
    }

    /// Info about current output type for display
    private var outputTypeDisplayInfo: (label: String, icon: String, isDefault: Bool) {
        if selectedBehaviorSlot == .hold, currentHoldLegend?.targetLayer != nil {
            (String(localized: "Go to Layer"), "square.stack.3d.up", false)
        } else if let behavior = selectedBehaviorKind.addedBehavior {
            addedOutputDisplayInfo(viewModel.addedAction(for: behavior))
        } else if viewModel.selectedApp != nil {
            (String(localized: "Launch App"), "app.fill", false)
        } else if viewModel.selectedSystemAction != nil {
            (viewModel.selectedSystemAction?.name ?? String(localized: "System"), "gearshape", false)
        } else if viewModel.selectedURL != nil {
            (String(localized: "Open URL"), "link", false)
        } else if viewModel.selectedFolder != nil {
            (String(localized: "Open Folder"), "folder.fill", false)
        } else if viewModel.selectedScript != nil {
            (String(localized: "Run Script"), "terminal.fill", false)
        } else if viewModel.selectedLayerOutput != nil {
            (String(localized: "Go to Layer"), "square.stack.3d.up", false)
        } else if viewModel.hasShiftedOutputConfigured {
            (String(localized: "Keystroke + ⇧"), "keyboard", false)
        } else {
            (String(localized: "Keystroke"), "keyboard", true)
        }
    }

    private func addedOutputDisplayInfo(_ action: String) -> (label: String, icon: String, isDefault: Bool) {
        if !action.isEmpty, let system = SystemActionInfo.find(byOutput: action) {
            return (system.name, "gearshape", false)
        }
        return switch KanataBehaviorRenderer.parseActionString(action) {
        case .launchApp: (String(localized: "Launch App"), "app.fill", false)
        case .openURL: (String(localized: "Open URL"), "link", false)
        case .openFolder: (String(localized: "Open Folder"), "folder.fill", false)
        case .runScript: (String(localized: "Run Script"), "terminal.fill", false)
        case .activateLayer: (String(localized: "Go to Layer"), "square.stack.3d.up", false)
        default: (String(localized: "Keystroke"), "keyboard", true)
        }
    }
}
