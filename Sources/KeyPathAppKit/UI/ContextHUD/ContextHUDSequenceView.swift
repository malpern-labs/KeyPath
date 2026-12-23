import SwiftUI

/// All choices come directly from the engine, including handwritten sequences.
struct ContextHUDSequenceView: View {
    let hint: KanataSequenceChange.Hint

    var body: some View {
        VStack(alignment: hint.nextKeys.count < 4 ? .center : .leading, spacing: 12) {
            HStack(spacing: 8) {
                if !hint.prefix.isEmpty {
                    Text(verbatim: hint.prefix.split(separator: " ").map { Self.label(String($0)) }.joined(separator: " › "))
                        .font(.headline.monospaced())
                        .lineLimit(1)
                        .truncationMode(.head)
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
                Text("Next key")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(Array(stride(from: 0, to: hint.nextKeys.count, by: 6)), id: \.self) { start in
                    GridRow {
                        ForEach(hint.nextKeys[start...].prefix(6), id: \.self) { key in
                            Text(verbatim: Self.label(key))
                                .font(.title3.monospaced().weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .frame(minWidth: 36, minHeight: 34)
                                .background(.white.opacity(0.12), in: .rect(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.22)))
                        }
                    }
                }
            }
        }
        .fixedSize()
        .frame(minWidth: 200)
        .padding(20)
        .appGlassSheet(cornerRadius: 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("context-hud-sequence-hints")
    }

    static func label(_ key: String) -> String {
        var remaining = key[...]
        var modifiers = ""
        for (prefix, symbol) in [("S-", "⇧"), ("C-", "⌃"), ("A-", "⌥"), ("AG-", "R⌥"), ("M-", "⌘")] {
            if remaining.hasPrefix(prefix) {
                modifiers += symbol
                remaining = remaining.dropFirst(prefix.count)
            }
        }
        return modifiers + (remaining.count == 1 ? remaining.uppercased() : remaining.capitalized)
    }
}
