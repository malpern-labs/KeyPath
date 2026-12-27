import KeyPathCore
import KeyPathRulesCore
import SwiftUI

extension OverlayKeycapView {
    /// Whether this key has a special label that should always be rendered in the keycap
    /// (not handled by floating labels). Includes navigation keys, system keys, number row, etc.
    var hasSpecialLabel: Bool {
        face.hasSpecialLabel(effectiveLabel: effectiveLabel)
    }

    /// SF Symbol for special keys (some use icons instead of text)
    var navigationSFSymbol: String? {
        nil
    }

    /// Whether this key is remapped to a different output
    var isRemappedKey: Bool {
        face.isRemapped(isKeymapTransitioning: isKeymapTransitioning)
    }
}
