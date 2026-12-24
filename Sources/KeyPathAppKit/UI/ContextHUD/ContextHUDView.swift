import SwiftUI

/// Root SwiftUI view for the Context HUD floating window
struct ContextHUDView: View {
    let viewModel: ContextHUDViewModel

    var body: some View {
        let sequence = viewModel.sequenceHint != nil
        if sequence || viewModel.style == .shortcuts {
            ShortcutHUDView(
                page: viewModel.page, goingBack: viewModel.goingBack,
                pressed: sequence ? [] : viewModel.pressedKeyCodes,
                badges: sequence ? [] : viewModel.holdBadges
            )
        } else if viewModel.style == .launcherIcons {
            // The launcher's grid and activation remain independent.
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(viewModel.groups.first?.color ?? KeyPathColors.layerOrange)
                        .frame(width: 6, height: 6)
                    Text(viewModel.layerName.uppercased())
                        .font(.subheadline.monospaced().weight(.bold))
                        .foregroundStyle(.white)
                        .tracking(1.5)
                }
                Divider().background(Color.white.opacity(0.15))
                ContextHUDLauncherView(entries: viewModel.allEntries)
            }
            .padding(20)
            .fixedSize()
            .frame(minWidth: 240)
            .appGlassSheet(cornerRadius: 12)
            .environment(\.colorScheme, .dark)
        } else {
            specializedContent
                .padding(14)
                .fixedSize()
                .background(.regularMaterial, in: .rect(cornerRadius: 15))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(viewModel.layerName))
        }
    }

    @ViewBuilder private var specializedContent: some View {
        switch viewModel.style {
        case .windowSnappingGrid:
            ContextHUDWindowSnapView(entries: viewModel.allEntries, pressed: viewModel.pressedKeyCodes)
        case .symbolPicker:
            ContextHUDSymbolView(entries: viewModel.allEntries)
        case .kindaVimLearning:
            VStack(alignment: .leading, spacing: 8) {
                kindaVimHeader
                Divider()
                ContextHUDKindaVimLearningView(
                    groups: viewModel.groups,
                    state: viewModel.kindaVimState,
                    modeSetting: viewModel.kindaVimLeaderHUDMode
                )
            }
            .frame(width: min((NSScreen.main?.visibleFrame.width ?? 1440) * 0.75, 960))
        case .neovimTerminal:
            ContextHUDNeovimTerminalView(groups: viewModel.groups)
        case .launcherIcons, .shortcuts:
            EmptyView()
        }
    }

    private var kindaVimHeader: some View {
        let vimMode = viewModel.kindaVimState?.mode ?? .normal
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                Circle()
                    .fill(kindaVimModeColor(vimMode))
                    .frame(width: 7, height: 7)
                Text(vimMode.displayName.uppercased())
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(.primary)
                    .tracking(1.5)
            }
            Spacer(minLength: 16)
            Text(kindaVimCoachTip(for: vimMode))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private func kindaVimModeColor(_ mode: KindaVimStateAdapter.Mode) -> Color {
        switch mode {
        case .insert: .green
        case .normal: .blue
        case .visual: .purple
        case .operatorPending: .orange
        case .unknown: .gray
        }
    }

    private func kindaVimCoachTip(for mode: KindaVimStateAdapter.Mode) -> String {
        switch mode {
        case .insert: String(localized: "Press Esc to enter Normal mode")
        case .normal: String(localized: "Navigate with motions, operators, and text objects")
        case .visual: String(localized: "Extend selection with motion keys")
        case .operatorPending: String(localized: "Pick a motion or text object")
        case .unknown: String(localized: "Waiting for mode signal…")
        }
    }
}
