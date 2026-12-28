import AppKit
import SwiftUI

/// The demo rotates through examples without writing a preference.
/// Continue commits once. A replay keeps even retired, saved styles.
struct TourStyle {
    private static let key = "overlayColorwayId"
    static let featured = ["olivia-light", "dots-dark", "serika"].compactMap { GMKColorway.find(id: $0) }
    private var original: String?
    var selection: String

    init(defaults: UserDefaults) {
        original = defaults.string(forKey: Self.key)
        selection = original ?? Self.featured.first?.id ?? GMKColorway.default.id
    }

    mutating func commit(to defaults: UserDefaults) {
        guard selection != original, GMKColorway.find(id: selection) != nil else { return }
        defaults.set(selection, forKey: Self.key)
        original = selection
    }

    var current: GMKColorway {
        GMKColorway.find(id: selection) ?? .default
    }
}

struct TourStyleTile: View {
    let style: GMKColorway
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 7) {
                if let url = KeyPathAppKitResources.url(forResource: "tour-" + style.id, withExtension: "png"),
                   let image = NSImage(contentsOf: url)
                {
                    Image(nsImage: image).resizable().scaledToFit().accessibilityHidden(true)
                } else {
                    HStack(spacing: 0) {
                        ForEach(style.swatchColors.indices, id: \.self) { style.swatchColors[$0] }
                    }.aspectRatio(2.55, contentMode: .fit)
                }
                HStack(spacing: 4) {
                    if selected { Image(systemName: "checkmark.circle.fill") }
                    Text(verbatim: style.name).lineLimit(1).font(.callout)
                }
            }
            .padding(9)
            .background(.black.opacity(0.26), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(selected ? 0.85 : 0.12), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tour-style-\(style.id)")
        .accessibilityLabel(Text(verbatim: style.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct TourStyleSheet: View {
    @Binding var choice: TourStyle
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Choose your overlay", bundle: KeyPathAppKitResources.bundle).font(.title2.bold())
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("tour-style-cancel")
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 10) {
                    ForEach(GMKColorway.picker.filter { $0.atlas != nil }) { style in
                        TourStyleTile(style: style, selected: choice.selection == style.id) {
                            choice.selection = style.id
                            dismiss()
                        }
                    }
                }.padding(2)
            }.frame(maxHeight: 440)
            HStack {
                Button("Use KeyPath Default") {
                    choice.selection = GMKColorway.default.id
                    dismiss()
                }.accessibilityIdentifier("tour-style-default")
                Spacer()
                if let url = URL(string: "https://malpern.github.io/keyboard-photo-atlas/") {
                    Link("Browse all 100 keysets ↗", destination: url).accessibilityIdentifier("tour-atlas")
                }
            }
        }.padding(24).frame(width: 820).background(Color(white: 0.09)).environment(\.colorScheme, .dark).preferredColorScheme(.dark)
    }
}
