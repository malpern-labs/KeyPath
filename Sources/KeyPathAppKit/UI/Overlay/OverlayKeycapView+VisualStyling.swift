import AppKit
import KeyPathCore
import SwiftUI

// MARK: - Visual Styling (colors, shadows, glow)

extension OverlayKeycapView {
    // MARK: - Debug Logging

    func logSize(_ size: CGSize) {
        AppLogger.shared
            .log("[Keycap] role=\(key.layoutRole) label=\(key.label) keyCode=\(key.keyCode) size=\(String(format: "%.2f x %.2f", size.width, size.height)) scale=\(String(format: "%.2f", scale))")
    }

    // MARK: - Styling

    var cornerRadius: CGFloat {
        key.layoutRole == .arrow ? 3 * scale : 4 * scale
    }

    var keyBackground: Color {
        if fadeAmount > 0 {
            // Printed ink needs its own backing even when the overlay is idle.
            backgroundColor.opacity(1 - (atlasPaint == nil ? 0.9 : 0.18) * fadeAmount)
        } else {
            backgroundColor
        }
    }

    var keyStroke: Color {
        // No borders - keys rely on shadows for separation (user preference:
        // cleaner look without outlines, including during fade). The one
        // exception is the outlined look for keys a layer does not use.
        isOutlined ? Color.white.opacity(0.28 * (1 - fadeAmount)) : Color.white.opacity(0)
    }

    var strokeWidth: CGFloat {
        isOutlined ? max(1, scale) : 0
    }

    private var isOutlined: Bool {
        face.fill(isPressed: isPressed, isHoldActive: isHoldActive) == .outline
    }

    var shadowColor: Color {
        Color.black.opacity(isDarkMode ? 0.5 : 0.35).opacity(1 - fadeAmount)
    }

    var shadowRadius: CGFloat {
        // Ensure minimum shadow even when pressed for grounding
        let minRadius: CGFloat = 0.3 * scale
        let normalRadius: CGFloat = 0.5 * scale
        let pressedRadius: CGFloat = 0.2 * scale
        let baseRadius = isPressed ? max(pressedRadius, minRadius) : normalRadius
        // Reduce fade impact on shadow (was 1 - fadeAmount, now only 50% reduction)
        return baseRadius * (1 - fadeAmount * 0.5)
    }

    var shadowOffset: CGFloat {
        // Match shadow radius logic for consistency
        let minOffset: CGFloat = 0.3 * scale
        let normalOffset: CGFloat = 0.5 * scale
        let pressedOffset: CGFloat = 0.2 * scale
        let baseOffset = isPressed ? max(pressedOffset, minOffset) : normalOffset
        return baseOffset * (1 - fadeAmount * 0.5)
    }

    /// Whether this key is a modifier (shift, ctrl, opt, cmd, fn, etc.)
    var isModifierKey: Bool {
        face.isModifierKey
    }

    /// Whether this key should use accent colors (enter, escape, etc.)
    var isAccentKey: Bool {
        face.isAccentKey
    }

    /// Whether this key is a numpad key (doesn't show shift symbols)
    var isNumpadKey: Bool {
        face.isNumpadKey
    }

    var atlasPaint: AtlasPrint.Paint? {
        guard colorway.atlas != nil else { return nil }
        switch face.fill(isPressed: isPressed, isHoldActive: isHoldActive) {
        case .alpha, .modifier, .accent:
            return colorway.paint(code: key.keyCode, modifier: isModifierKey)
        default: return nil
        }
    }

    var foregroundColor: Color {
        if let atlasPaint { return Color(hex: atlasPaint.ink) }
        if colorway.atlas != nil { return .white }
        let baseColor: Color = if isModifierKey {
            colorway.modLegendColor
        } else if isAccentKey {
            colorway.accentLegendColor
        } else {
            colorway.alphaLegendColor
        }
        return baseColor.opacity(isPressed ? 1.0 : 0.88)
    }

    var backgroundColor: Color {
        if let atlasPaint { return Color(hex: atlasPaint.base) }
        return face.fill(isPressed: isPressed, isHoldActive: isHoldActive).color(colorway: colorway)
    }

    // MARK: - Glow (dynamic based on fade)

    /// Outer glow blur radius: reduced when visible, increases when fading
    var glowOuterRadius: CGFloat {
        let base: CGFloat = 1.5 // Reduced from 3 for crisper default
        let max: CGFloat = 5.0 // Enhanced when faded
        return (base + (max - base) * fadeAmount) * scale
    }

    /// Outer glow opacity: subtle when visible, stronger when fading
    var glowOuterOpacity: CGFloat {
        let base: CGFloat = 0.15 // Reduced from 0.25 for crisper default
        let max: CGFloat = 0.4 // Enhanced when faded
        return base + (max - base) * fadeAmount
    }

    /// Inner glow blur radius: tight when visible, softer when fading
    var glowInnerRadius: CGFloat {
        let base: CGFloat = 0.5 // Reduced from 1 for crisper default
        let max: CGFloat = 2.0 // Enhanced when faded
        return (base + (max - base) * fadeAmount) * scale
    }

    /// Inner glow opacity: subtle when visible, stronger when fading
    var glowInnerOpacity: CGFloat {
        let base: CGFloat = 0.25 // Reduced from 0.4 for crisper default
        let max: CGFloat = 0.5 // Enhanced when faded
        return base + (max - base) * fadeAmount
    }
}
