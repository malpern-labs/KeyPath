import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// The live overlay's keyboard as a scene for the Metal keyboard, built from
/// the same `OverlayKeyFace` the SwiftUI keycaps draw from.
///
/// Prototype. Text is drawn by Metal. Symbols and app icons are returned as
/// `glyphs` for SwiftUI to draw over it, because the Metal keyboard's legends
/// are text only.
struct OverlayStageScene: Equatable {
    struct Glyph: Identifiable, Equatable {
        enum Kind: Equatable {
            case symbol(String)
            case icon(NSImage)
        }

        let id: String
        let kind: Kind
    }

    var scene: KeyboardStageScene
    var glyphs: [Glyph]

    @MainActor
    static func make(
        faces: OverlayKeyFaceSource,
        colorway: GMKColorway,
        displayMode: KeyboardStageDisplayMode,
        appIcon: (String) -> NSImage?
    ) -> OverlayStageScene {
        var glyphs: [Glyph] = []
        let layout = faces.layout
        let keys: [KeyboardStageKey] = layout.keys.enumerated().map { index, key in
            let face = faces.face(for: key)
            let id = "\(layout.id):\(index):\(key.keyCode)"
            var content = content(for: face, appIcon: appIcon)
            content.text = legendText(content.text, key: key)
            if let kind = content.glyph {
                glyphs.append(Glyph(id: id, kind: kind))
            }
            let fill = face.restingFill
            return KeyboardStageKey(
                id: id,
                keyCode: key.keyCode,
                frame: KeyboardStageRect(
                    x: Float(key.visualX), y: Float(key.visualY),
                    width: Float(key.width), height: Float(key.height)
                ),
                rotationRadians: Float(key.rotation * .pi / 180),
                legend: KeyboardStageLegend(primary: content.text),
                role: role(for: fill, isModifier: face.isModifierKey),
                opacity: (content.isQuiet ? 0.62 : 0.95) * Float(face.restingOpacity(isDarkMode: displayMode.appearance == .dark)),
                pressure: 0,
                glow: fill == .emphasized || fill == .oneShot || fill == .capsWord ? 0.5 : 0,
                interactionLevel: 0,
                scale: 1,
                translation: .zero,
                accessibilityRole: nil,
                tint: tint(for: fill, colorway: colorway)
            )
        }

        let minX = keys.map(\.frame.minX).min() ?? 0
        let minY = keys.map(\.frame.minY).min() ?? 0
        let maxX = keys.map(\.frame.maxX).max() ?? 1
        let maxY = keys.map(\.frame.maxY).max() ?? 1
        let deck = KeyboardStageRect(x: minX - 0.22, y: minY - 0.24, width: maxX - minX + 0.44, height: maxY - minY + 0.5)
        let bounds = KeyboardStageRect(
            x: deck.minX - 0.1, y: deck.minY - 0.1, width: deck.size.width + 0.2, height: deck.size.height + 0.2
        )
        let scene = KeyboardStageScene(
            layoutID: "overlay:\(layout.id)",
            layoutBounds: bounds,
            viewport: KeyboardStageViewport(focus: bounds.center, zoom: 1, verticalBias: 0),
            keys: keys,
            decorations: [KeyboardStageDecoration(
                id: "keyboard-deck", kind: .keyboardDeck, frame: deck, rotationRadians: 0,
                role: .deck, opacity: 0.98, pressure: 0, glow: 0.08, scale: 1
            )],
            revealTarget: .none,
            displayMode: displayMode,
            transitionDuration: 0.16
        ).replacingDisplayMode(displayMode)
        return OverlayStageScene(scene: scene, glyphs: glyphs)
    }

    /// Letters are capitals, as on the SwiftUI keycaps, and a key the keymap
    /// has no name for shows its own printed label.
    private static func legendText(_ text: String, key: PhysicalKey) -> String {
        if text.hasPrefix("Key ") { return key.layoutRole == .narrowModifier ? "fn" : key.label }
        return text.count == 1 ? text.uppercased() : text
    }

    private struct Content {
        var text = ""
        var glyph: Glyph.Kind?
        var isQuiet = false
    }

    @MainActor
    private static func content(for face: OverlayKeyFace, appIcon: (String) -> NSImage?) -> Content {
        let label = face.label(isPressed: false, holdLabel: nil)
        switch face.route {
        case .touchId:
            return Content()
        case .base:
            return Content(text: label)
        case .launcher:
            guard let mapping = face.launcherMapping else { return Content(text: face.baseLabel, isQuiet: true) }
            if let icon = AppIconResolver.icon(for: mapping.action) { return Content(glyph: .icon(icon)) }
            return Content(text: face.baseLabel)
        case .layer:
            let icon = face.info?.appLaunchIdentifier.flatMap(appIcon)
            switch face.layerContent(hasAppIcon: icon != nil, hasFavicon: false) {
            case let .action(glyph, _), let .zoneSubtitle(glyph):
                return content(for: glyph, icon: icon, fallback: label)
            case let .windowSymbol(name):
                return Content(glyph: .symbol(name))
            case let .navIdentity(text):
                return Content(text: text)
            case .windowManager, .fnKey:
                return Content(text: label)
            case .unmapped:
                return Content(text: face.baseLabel, isQuiet: true)
            }
        }
    }

    private static func content(for glyph: OverlayKeyFace.Glyph, icon: NSImage?, fallback: String) -> Content {
        switch glyph {
        case .none: Content()
        case let .text(text), let .word(text), let .arrow(text): Content(text: text)
        case let .symbol(name), let .customSymbol(name), let .systemActionSymbol(name): Content(glyph: .symbol(name))
        case .appIcon: icon.map { Content(glyph: .icon($0)) } ?? Content(text: fallback)
        // Website icons load in the background; the prototype shows the label.
        case .favicon: Content(text: fallback)
        }
    }

    private static func role(for fill: OverlayKeyFace.Fill, isModifier: Bool) -> KeyboardStageKeyRole {
        switch fill {
        case .dark, .outline: .dimmed
        case .modifier: .modifier
        default: isModifier ? .modifier : .standard
        }
    }

    /// The colorway's plain keys keep the Metal keyboard's own material; every
    /// color that means something is carried across.
    @MainActor
    private static func tint(for fill: OverlayKeyFace.Fill, colorway: GMKColorway) -> KeyboardStageRGBA? {
        switch fill {
        case .alpha, .modifier, .accent, .dark, .outline, .pressed, .inlineWash:
            return nil
        default:
            guard let color = NSColor(fill.color(colorway: colorway)).usingColorSpace(.sRGB) else { return nil }
            return KeyboardStageRGBA(
                Float(color.redComponent), Float(color.greenComponent), Float(color.blueComponent)
            )
        }
    }
}
