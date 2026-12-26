import SwiftUI

/// One window manager action on a keycap.
struct WindowManagerLegend: Equatable, Sendable {
    /// "⇧" when Shift is held in the menu, "" for the key alone.
    let held: String
    let word: String?
    let symbol: String
    /// The whole action in words, for hover and VoiceOver.
    let detail: String

    /// What the small line under the main action says: the Shift action, or what to hold for the only one.
    static func smallLegend(_ legends: [Self]) -> (text: String, symbol: String?)? {
        guard let first = legends.first else { return nil }
        guard first.held.isEmpty else { return (first.held, nil) }
        guard let shifted = legends.first(where: { $0.held == "⇧" }) else { return nil }
        if let word = shifted.word, word.count <= 7 { return ("⇧" + word, nil) }
        return ("⇧", shifted.symbol)
    }
}

struct WindowManagerKeycap: View {
    let legends: [WindowManagerLegend]
    let keyLabel: String
    let scale: CGFloat
    /// The half-height arrow keys have room for one symbol. The list and hover have the rest.
    var isShort = false

    var body: some View {
        ZStack {
            if let main = legends.first {
                let small = isShort ? nil : WindowManagerLegend.smallLegend(legends)
                // "3" on the 3 key says it once.
                if !isShort, main.word?.caseInsensitiveCompare(keyLabel) != .orderedSame {
                    Text(keyLabel.uppercased())
                        .font(.system(size: 8 * scale, weight: .medium, design: .rounded))
                        .opacity(0.7)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                Group {
                    if let word = main.word {
                        Text(word)
                            .font(.system(size: (word.count <= 2 ? 13 : 9) * scale, weight: .semibold))
                    } else {
                        Image(systemName: main.symbol)
                            .font(.system(size: (isShort ? 10 : 13) * scale, weight: .semibold))
                    }
                }
                .minimumScaleFactor(0.6)
                // Make room below, but keep a long word clear of the key's own label.
                .offset(y: small == nil || (main.word?.count ?? 0) > 2 ? 0 : -4 * scale)
                if let small {
                    HStack(spacing: 0) {
                        Text(small.text)
                        if let symbol = small.symbol { Image(systemName: symbol) }
                    }
                    .font(.system(size: 8 * scale, weight: .medium))
                    .minimumScaleFactor(0.7)
                    .opacity(0.8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
        }
        .lineLimit(1)
        .foregroundStyle(.white)
        .padding(3 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .help(legends.map(\.detail).joined(separator: "\n"))
    }
}
