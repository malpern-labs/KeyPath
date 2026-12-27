import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

struct LayerModeKeycap: View {
    /// What the key shows on this layer. Every choice below comes from it.
    let face: OverlayKeyFace
    let holdLabel: String?
    let scale: CGFloat
    let foregroundColor: Color
    let appIcon: NSImage?
    let faviconImage: NSImage?

    private var key: PhysicalKey {
        face.key
    }

    private var baseLabel: String {
        face.baseLabel
    }

    private var layerKeyInfo: LayerKeyInfo? {
        face.info
    }

    private var currentLayerName: String {
        face.context.layerName
    }

    /// Every key also holds the icon of its Quick Launcher shortcut, ready for that
    /// layer. On any other layer an icon shows only if the key opens something there.
    var ownAppIcon: NSImage? {
        layerKeyInfo?.appLaunchIdentifier == nil ? nil : appIcon
    }

    var ownFavicon: NSImage? {
        layerKeyInfo?.urlIdentifier == nil ? nil : faviconImage
    }

    private var keyLabel: String {
        holdLabel ?? baseLabel
    }

    /// Under the letter-in-every-corner rule a word stays on one line and shrinks to fit.
    private var wordLineLimit: Int {
        face.context.labelStyle == .cornerLetter ? 1 : 2
    }

    private var isArrowKey: Bool {
        key.layoutRole == .arrow
    }

    var body: some View {
        switch face.layerContent(hasAppIcon: appIcon != nil, hasFavicon: faviconImage != nil) {
        case .navIdentity:
            navIdentityContent
        case .windowManager:
            WindowManagerKeycap(
                legends: layerKeyInfo?.windowManagerLegends ?? [],
                keyLabel: keyLabel, scale: scale, isShort: isArrowKey
            )
        case .fnKey:
            fnKeyFallback
        case let .zoneSubtitle(glyph):
            ZStack(alignment: .topLeading) {
                if !isArrowKey {
                    topLeftLabel(opacity: 0.25)
                }
                glyphView(glyph)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case let .windowSymbol(symbol):
            ZStack(alignment: .topLeading) {
                Image(systemName: symbol)
                    .font(.system(size: 16 * scale, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !isArrowKey {
                    topLeftLabel(opacity: 0.7)
                }
            }
        case let .action(glyph, cornerOpacity):
            ZStack(alignment: .topLeading) {
                if let cornerOpacity {
                    topLeftLabel(opacity: cornerOpacity)
                }

                glyphView(glyph)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .unmapped:
            if face.context.unmappedStyle != .blank {
                unmappedContent
            }
        }
    }

    // MARK: - Sub-views

    private var navIdentityContent: some View {
        Text(baseLabel.uppercased())
            .font(.system(size: 12 * scale, weight: .medium))
            .foregroundStyle(foregroundColor)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func topLeftLabel(opacity: Double) -> some View {
        Text(keyLabel.uppercased())
            .font(.system(size: 8 * scale, weight: .medium, design: .rounded))
            .foregroundStyle(Color.white.opacity(opacity))
            .padding(3 * scale)
    }

    /// Draws the one thing a layer key shows.
    @ViewBuilder
    private func glyphView(_ glyph: OverlayKeyFace.Glyph) -> some View {
        switch glyph {
        case .none:
            EmptyView()
        case let .customSymbol(name):
            Image(systemName: name)
                .font(.system(size: 18 * scale, weight: .medium))
                .foregroundStyle(Color.accentColor.opacity(0.9))
        case .appIcon:
            iconImage(appIcon)
        case .favicon:
            iconImage(faviconImage)
        case let .systemActionSymbol(name):
            Image(systemName: name)
                .font(.system(size: 14 * scale, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.9))
        case let .arrow(arrow):
            Text(arrow)
                .font(.system(size: 16 * scale, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
        case let .word(word):
            KeycapSymbols.dynamicTextLabel(word, scale: scale, capitalize: false, lineLimit: wordLineLimit)
                .help(layerKeyInfo?.displayLabel ?? word)
        case let .symbol(name):
            Image(systemName: name)
                .font(.system(size: 14 * scale, weight: .semibold))
                .foregroundStyle(Color.white)
                .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                .help(layerKeyInfo?.displayLabel ?? "")
        case let .text(text):
            KeycapSymbols.dynamicTextLabel(text, scale: scale, lineLimit: wordLineLimit)
                .help(text)
        }
    }

    @ViewBuilder
    private func iconImage(_ image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18 * scale, height: 18 * scale)
                .clipShape(RoundedRectangle(cornerRadius: 4 * scale))
        }
    }

    // MARK: - Unmapped Key Fallback

    @ViewBuilder
    private var unmappedContent: some View {
        if isArrowKey {
            Text(baseLabel)
                .font(.system(size: 8 * scale, weight: .regular))
                .foregroundStyle(foregroundColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if key.layoutRole == .narrowModifier {
            fnKeyFallback
        } else if key.layoutRole == .bottomAligned || key.layoutRole == .escKey {
            unmappedBottomLabel
        } else {
            unmappedCenteredLabel
        }
    }

    private var fnKeyFallback: some View {
        Group {
            if key.label == "fn" {
                HStack(spacing: 4 * scale) {
                    Image(systemName: "globe")
                        .font(.system(size: 8.5 * scale, weight: .regular))
                    if scale >= 1.0 {
                        Text("fn")
                            .font(.system(size: 7 * scale, weight: .regular))
                    }
                }
            } else {
                Text(baseLabel)
                    .font(.system(size: 11 * scale, weight: .medium))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(foregroundColor)
    }

    private var unmappedBottomLabel: some View {
        let displayLabel: String = {
            if currentLayerName.lowercased() == "nav" {
                let physicalMetadata = LabelMetadata.forLabel(keyLabel)
                return physicalMetadata.wordLabel ?? keyLabel
            }
            return keyLabel
        }()
        let finalLabel = displayLabel.count > 2 ? displayLabel : displayLabel.uppercased()

        return VStack {
            Spacer(minLength: 0)
            HStack {
                Text(finalLabel)
                    .font(.system(size: 8 * scale, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.5))
                Spacer(minLength: 0)
            }
            .padding(.leading, 4 * scale)
            .padding(.bottom, 3 * scale)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var unmappedCenteredLabel: some View {
        let displayLabel: String = {
            if currentLayerName.lowercased() == "nav" {
                let modifierSymbols: Set = ["⌃", "⌥", "⌘", "fn"]
                if modifierSymbols.contains(keyLabel) { return keyLabel }
                let physicalMetadata = LabelMetadata.forLabel(keyLabel)
                return physicalMetadata.wordLabel ?? keyLabel
            }
            return keyLabel
        }()
        let finalLabel = displayLabel.count > 2 ? displayLabel : displayLabel.uppercased()
        let isCapsLock = key.keyCode == 57
        let alignment: Alignment = isCapsLock ? .bottomLeading : .topLeading

        return ZStack(alignment: alignment) {
            Text(finalLabel)
                .font(.system(size: 8 * scale, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.5))
                .padding(3 * scale)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }
}
