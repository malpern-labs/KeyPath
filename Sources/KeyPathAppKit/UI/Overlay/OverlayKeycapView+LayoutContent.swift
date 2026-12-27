import KeyPathCore
import SwiftUI

// Layout content rendering has moved to BaseKeycap.swift.

extension OverlayKeycapView {
    var navOverlaySymbol: String? {
        face.navOverlaySymbol
    }

    var zoneSubtitleRenderedInline: Bool {
        guard zoneSubtitle != nil, !isLayerMode, !isLauncherMode else { return false }
        if isResolvedHomeRowModHold { return false }
        if rendersHomeRowModSubtitle { return true }
        guard colorway.legendStyle == .standard else { return false }
        guard key.layoutRole == .centered else { return false }
        guard navigationSFSymbol == nil else { return false }
        guard navOverlaySymbol == nil else { return false }
        guard metadata.shiftSymbol == nil || isNumpadKey else { return false }
        return true
    }
}
