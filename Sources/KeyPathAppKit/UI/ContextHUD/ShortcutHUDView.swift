import SwiftUI

struct ShortcutHUDView: View {
    let page: ShortcutPage
    var goingBack = false
    var pressed: Set<UInt16> = []
    var badges: [String] = []
    var embedded = false
    var previewSize: CGSize?
    var onChoose: ((Int) -> Void)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var cursor

    var body: some View {
        let geometry = ShortcutLayout(
            rows: page.rows,
            screen: previewSize ?? NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800),
            isPreview: previewSize != nil,
            focus: page.selection ?? page.rows.firstIndex { $0.keyCode.map(pressed.contains) == true }
        )
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            if !badges.isEmpty {
                Text(verbatim: badges.joined(separator: "  "))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
            }
            HStack(alignment: .top, spacing: 8) {
                ForEach(geometry.columns, id: \.lowerBound) { column in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(column, id: \.self) { index in
                            let row = page.rows[index]
                            if let section = row.section {
                                Text(verbatim: section)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .frame(height: 23)
                            }
                            if let onChoose {
                                Button { onChoose(index) } label: {
                                    shortcut(row, selected: page.selection == index, geometry: geometry)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("leader-preview-\(row.key)")
                            } else {
                                shortcut(row, selected: page.selection == index, geometry: geometry)
                            }
                        }
                    }
                    .frame(width: geometry.columnWidth, alignment: .leading)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.068), value: page.selection)
            .id(page.id)
            .transition(pageTransition)
            if geometry.sheetCount > 1 {
                Text(verbatim: "\(geometry.sheet + 1) / \(geometry.sheetCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: page.id)
        .padding(.horizontal, embedded ? 0 : 6)
        .padding(.vertical, embedded ? 0 : 9)
        .fixedSize()
        .background {
            if !embedded {
                if !opaque { shape.fill(.regularMaterial) }
                shape.fill(panelColor.opacity(opaque ? 1 : scheme == .dark ? 0.90 : 0.68))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: embedded ? 0 : 15, style: .continuous))
        .overlay {
            if !embedded {
                shape.strokeBorder(contrast == .increased ? Color.primary : Color.white.opacity(scheme == .dark ? 0.23 : 0.8),
                                   lineWidth: contrast == .increased ? 1.5 : 0.75)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shortcut List")
        .accessibilityIdentifier("shortcut-hud")
    }

    private var panelColor: Color {
        scheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.14) : Color(red: 0.97, green: 0.97, blue: 0.99)
    }

    /// Keep KeyPath's collection colors and tune the four default category
    /// accents for each appearance, including dark text on selected keys.
    private func tint(for color: Color) -> Color {
        let dark = scheme == .dark
        switch color {
        case .blue: return dark ? Color(red: 0.42, green: 0.62, blue: 1) : Color(red: 0.22, green: 0.47, blue: 0.92)
        case .purple: return dark ? Color(red: 0.67, green: 0.56, blue: 1) : Color(red: 0.54, green: 0.33, blue: 0.87)
        case .pink: return dark ? Color(red: 1, green: 0.44, blue: 0.54) : Color(red: 0.90, green: 0.22, blue: 0.38)
        case .orange: return dark ? Color(red: 1, green: 0.76, blue: 0.32) : Color(red: 0.89, green: 0.54, blue: 0.05)
        default: return dark ? color.mix(with: .white, by: 0.28) : color
        }
    }

    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        let shift: CGFloat = goingBack ? -12 : 12
        return .asymmetric(
            insertion: .offset(x: shift).combined(with: .opacity).animation(.easeOut(duration: 0.11)),
            removal: .offset(x: -shift).combined(with: .opacity).animation(.easeIn(duration: 0.09))
        )
    }

    private func shortcut(_ row: ShortcutPage.Row, selected: Bool, geometry: ShortcutLayout) -> some View {
        let highlighted = selected || row.keyCode.map(pressed.contains) == true
        let strong = contrast == .increased
        let dark = scheme == .dark
        let ink = dark ? Color.white : Color(red: 0.09, green: 0.09, blue: 0.14)
        let accent = tint(for: row.color)
        let selectedColor = dark ? accent : accent.mix(with: .black, by: row.color == .orange ? 0.38 : 0.2)
        let cap = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let selection = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return HStack(spacing: geometry.spacing) {
            Text(verbatim: row.key)
                .font(.system(size: geometry.compact ? 12 : 14.5, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(highlighted ? (dark ? Color.black : .white) : ink)
                .frame(width: geometry.keyWidth, height: geometry.compact ? 23 : 29)
                .background(highlighted ? selectedColor : ink.opacity(dark ? 0.11 : 0.075), in: cap)
                .overlay { if strong { cap.strokeBorder(ink.opacity(0.65), lineWidth: 1) } }

            Image(systemName: row.symbol)
                .font(.system(size: geometry.compact ? 16 : 20, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: geometry.compact ? 20 : 25)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: row.title)
                    .font(.system(size: geometry.compact ? 14 : 17, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.81)
                    .foregroundStyle(ink)
                if let detail = row.detail {
                    Text(verbatim: detail)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if row.opensList {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .opacity(strong ? 1 : highlighted ? 0.68 : 0.45)
                    .offset(x: highlighted && !reduceMotion ? 1.5 : 0)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: row.detail != nil ? 41 : geometry.rowHeight)
        .background {
            if selected {
                selection.fill(ink.opacity(dark ? 0.12 : 0.08))
                    .overlay(selection.strokeBorder(ink.opacity(strong ? 0.85 : 0.1), lineWidth: strong ? 1.5 : 0.75))
                    .matchedGeometryEffect(id: page.id, in: cursor)
            } else if highlighted {
                selection.fill(accent.opacity(0.15))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(row.opensList ? Text("Opens a list") : Text(""))
        .accessibilityAddTraits(highlighted ? [.isSelected] : [])
    }
}

/// Fill down each column in keyboard order. Small menus stay at the original
/// 237-point width. Large layer maps grow vertically before adding columns.
struct ShortcutLayout {
    let columns: [Range<Int>]
    let sheet: Int
    let sheetCount: Int
    let columnWidth: CGFloat
    let keyWidth: CGFloat
    let compact: Bool
    var rowHeight: CGFloat {
        compact ? 29 : 35
    }

    var spacing: CGFloat {
        compact ? 9 : 16
    }

    init(rows: [ShortcutPage.Row], screen: CGSize, isPreview: Bool = false, focus: Int? = nil) {
        let width = max(225, screen.width - 80)
        // The in-editor preview only needs margins for padding, shadow and pagination.
        let height = isPreview ? max(45, screen.height - 64) : max(80, screen.height - 144)
        compact = rows.count > 20
        keyWidth = min(80, max(32, CGFloat(rows.map(\.key.count).max() ?? 1) * 9 + 12))
        let labelWidth = rows.map { max(CGFloat($0.title.count) * 8.7, CGFloat($0.detail?.count ?? 0) * 5.7) }.max() ?? 0
        let natural = min(358, max(225, keyWidth + 101 + labelWidth))
        let limit = max(1, Int((width + 8) / (natural + 8)))
        let preferred = min(limit, max(1, (rows.count + 9) / 10))
        let plain: CGFloat = compact ? 29 : 35
        let heights: [CGFloat] = rows.map { ($0.detail == nil ? plain : 41) + ($0.section == nil ? 0 : 23) }
        /// Balance normal lists by height, including group headings and hold
        /// variants. For very large maps keep the cursor's column on screen.
        func pack(_ maximum: CGFloat) -> [Range<Int>] {
            var ranges: [Range<Int>] = []
            var start = 0
            var used: CGFloat = 0
            for (index, row) in heights.enumerated() {
                if index > start, used + row > maximum {
                    ranges.append(start ..< index)
                    start = index
                    used = 0
                }
                used += row
            }
            if start < heights.count { ranges.append(start ..< heights.count) }
            return ranges
        }
        let average = heights.reduce(0, +) / CGFloat(preferred)
        var all = pack(min(height, average.rounded(.up) + plain - 1))
        if all.count > limit { all = pack(height) }
        let count = max(1, min(all.count, Int((width + 8) / 233)))
        let active = focus.flatMap { index in all.firstIndex { $0.contains(index) } } ?? 0
        sheet = active / count
        sheetCount = max(1, (all.count + count - 1) / count)
        columns = Array(all.dropFirst(sheet * count).prefix(count))
        columnWidth = min(natural, floor((width + 8) / CGFloat(count)) - 8)
    }
}
