import KeyPathCore
import SwiftUI

extension OverlayInspectorPanel {
    // MARK: - Physical Layout Content

    var physicalLayoutContent: some View {
        KeyboardSelectionGridView(
            selectedLayoutId: $selectedLayoutId,
            isDark: isDark,
            scrollToCategory: $scrollToLayoutCategory
        )
        // Stable identity prevents scroll position reset when parent re-renders
        // (e.g., when modifier keys like Command trigger pressedKeyCodes updates)
        .id("physical-layout-grid")
    }

    // MARK: - Keycaps Content

    var keycapsContent: some View {
        VStack(spacing: 12) {
            if let url = URL(string: "https://malpern.github.io/keyboard-photo-atlas/") {
                Link(destination: url) {
                    Label("Browse all 100 keysets", systemImage: "arrow.up.right.square")
                }
                .accessibilityIdentifier("keycaps-atlas")
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(GMKColorway.picker) { colorway in
                    ColorwayCard(
                        colorway: colorway,
                        isSelected: selectedColorwayId == colorway.id,
                        isDark: isDark
                    ) {
                        selectedColorwayId = colorway.id
                    }
                }
            }
        }
    }

    // MARK: - Sounds Content

    var soundsContent: some View {
        TypingSoundsSection(isDark: isDark)
    }

    // MARK: - Launchers Content

    var launchersContent: some View {
        OverlayLaunchersSection(
            isDark: isDark,
            fadeAmount: fadeAmount,
            onMappingHover: onRuleHover,
            onCustomize: { activeDrawerPanel = .launcherSettings },
            kanataViewModel: kanataViewModel
        )
    }
}
