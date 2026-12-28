import SwiftUI

/// Shared by the moving keymap and the Reduce Motion path.
struct AtlasLegend: View {
    let label: String
    let shift: String?
    let printStyle: AtlasPrint
    let scale: CGFloat
    let ink: Color

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                if let shift, scale >= 0.8 {
                    Text(shift).font(.system(size: 9 * scale, weight: .medium))
                }
                Text(label.uppercased()).font(.system(size: 11 * scale, weight: .semibold))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if scale >= 0.8, let kana = printStyle.secondary(label) {
                Text(kana).font(.system(size: 9 * scale, weight: .medium))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(ink)
        .padding(4 * scale)
    }
}

extension OverlayKeycapView {
    /// Keep Mac shortcuts, media functions and user actions meaningful even
    /// when the pictured keyboard has PC modifiers or a different layout.
    var atlasControl: String? {
        guard colorway.atlas != nil, colorway.legendStyle != .dots else { return nil }
        let icons = colorway.legendStyle == .iconMods
        switch key.keyCode {
        case 53: return "Esc"
        case 48: return icons ? "⇤ ⇥" : "⇥ Tab"
        case 51: return icons ? "←" : "← Backspace"
        case 36: return icons ? "↵" : "↵ Enter"
        case 56, 60: return icons ? "⇧" : "⇧ Shift"
        case 57: return icons ? "⇩" : "Caps Lock"
        case 54, 55: return "Cmd"
        case 58, 61: return "Opt"
        case 59, 62: return "Ctrl"
        case 63: return "Fn"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default: return nil
        }
    }
}
