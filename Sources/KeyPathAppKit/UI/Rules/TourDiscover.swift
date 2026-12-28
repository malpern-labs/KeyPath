import AppKit
import SwiftUI

struct TourDiscover: View {
    @State private var down = false
    @State private var release: Task<Void, Never>?
    @State private var layout = 0
    @State private var selectedSwitch = 0
    @Environment(\.accessibilityReduceMotion) private var reduce
    private let accent = Color.orange
    private let examples = ["olivia-light", "dots-dark", "serika", "camping"]
    @MainActor private static var window: NSWindow?
    @MainActor static func show() {
        if window == nil {
            let panel = NSWindow(contentViewController: NSHostingController(rootView: TourDiscover()))
            panel.title = String(localized: "Discover Mechanical Keyboards", bundle: KeyPathAppKitResources.bundle)
            panel.isReleasedWhenClosed = false
            panel.center()
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                heading("Discover mechanical keyboards", "See what goes into a keyboard, from the switch under each key to the letters on top.")
                Text(
                    "Designers pick the colors, lettering and symbols for a set of keycaps. Fans often order together in a group buy before production begins. Delivery can take months. KeyPath lets you try the look on your own screen.",
                    bundle: KeyPathAppKitResources.bundle
                )
                .font(.title3).lineSpacing(4).frame(maxWidth: 680)
                Divider()
                feel
                Divider()
                vendors
            }.frame(width: 802).padding(.vertical, 36).frame(maxWidth: .infinity)
        }.frame(width: 880, height: 640).background(Color(white: 0.08)).preferredColorScheme(.dark)
    }

    func heading(_ title: LocalizedStringKey, _ subtitle: LocalizedStringKey) -> some View {
        VStack(spacing: 10) {
            Text(title, bundle: KeyPathAppKitResources.bundle).font(.largeTitle.bold())
            Text(subtitle, bundle: KeyPathAppKitResources.bundle).font(.title3).foregroundStyle(.secondary)
        }
    }

    let links = ["https://modedesigns.com/", "https://novelkeys.com/", "https://omnitype.com/", "https://malpern.github.io/keyboard-photo-atlas/"]
    let labels = ["Mode Designs", "NovelKeys", "Omnitype", "Keyboard Atlas"]
    let intros = [
        "Start with the case. Explore finishes, materials and layouts for a custom build.",
        "Compare colorful keycaps, switches and complete keyboards.",
        "See how designers pair a keyset with a matching desk mat and case.",
        "Browse 100 keysets and find the designers behind your favorites."
    ]
    func press() {
        release?.cancel()
        down = true
        release = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(440)); down = false } catch {}
        }
    }

    var switchArt: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.13)).frame(width: 150, height: 80).offset(y: 29)
            RoundedRectangle(cornerRadius: 5).fill(.gray).frame(width: 178, height: 11).offset(y: 70)
            Path { path in
                for i in 0 ... 12 {
                    let x = i % 2 == 0 ? 86.0 : 126.0
                    let y = 148 - Double(12 - i) * (down ? 2.0 : 4.6)
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }.stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(accent).frame(width: 50, height: 48).offset(y: 33)
                RoundedRectangle(cornerRadius: 14).fill(accent.opacity(0.68)).frame(width: 152, height: 64)
                RoundedRectangle(cornerRadius: 12).fill(accent).frame(width: 138, height: 47).offset(y: -8)
                Text("A").font(.title.bold()).foregroundStyle(.black).offset(y: -8)
            }.offset(y: down ? -18 : -50)
        }.frame(width: 212, height: 176)
            .animation(
                reduce ? nil : (down ? (selectedSwitch == 0 ? .linear(duration: 0.20) : .timingCurve(0.25, 0.75, 0.94, 0.05, duration: 0.24)) : .spring(duration: 0.38, bounce: 0.28)),
                value: down
            )
    }

    var feel: some View {
        VStack(spacing: 20) {
            heading("What’s under a key?", "Press A to see a silent switch demo, then compare keyboard sizes.")
            HStack(spacing: 36) {
                VStack(spacing: 6) {
                    Button { press() } label: { switchArt }.buttonStyle(.plain).accessibilityLabel("Press the illustrated switch").accessibilityIdentifier("discover-switch")
                    Button("Press A") { press() }.accessibilityIdentifier("discover-press-a").keyboardShortcut("a", modifiers: [])
                }
                VStack(alignment: .leading, spacing: 18) {
                    Picker("Switch", selection: $selectedSwitch) {
                        Text("Linear").tag(0); Text("Tactile").tag(1); Text("Clicky").tag(2)
                    }.accessibilityIdentifier("discover-switch-type").pickerStyle(.segmented).labelsHidden().onChange(of: selectedSwitch) { press() }
                    Text(["Smooth from top to bottom", "A bump under your finger", "A bump you can hear"][selectedSwitch]).font(.title2.weight(.semibold))
                    Text([
                        "The spring pushes back steadily as you press. There’s no bump along the way.",
                        "You feel a small rise and drop in resistance as the key registers.",
                        "A mechanism inside the switch makes a distinct click as you press through the bump."
                    ][selectedSwitch]).font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 3) {
                        ForEach(0 ..< 34, id: \.self) { i in
                            let bump = selectedSwitch != 0 && (10 ... 16).contains(i) ? 18 : 0
                            Capsule().fill(down ? accent : .white.opacity(0.35)).frame(width: 5, height: CGFloat(6 + i / 2 + bump))
                        }
                        Text("Resistance").font(.caption).foregroundStyle(.secondary).padding(.leading, 6)
                    }.frame(height: 36, alignment: .bottom)
                }.frame(width: 390, alignment: .leading)
            }.frame(maxWidth: .infinity).padding(.vertical, 15).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 24))
            HStack(spacing: 34) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("How much desk space?").font(.title3.bold())
                    Picker("Size", selection: $layout) {
                        Text("60%").tag(0); Text("75%").tag(1); Text("Full size").tag(2)
                    }.accessibilityIdentifier("discover-size").pickerStyle(.segmented).labelsHidden()
                    Text([
                        "Compact. Arrows and function keys usually live on a layer.",
                        "Dedicated arrows and a function row, without a number pad.",
                        "Room for navigation keys and a separate number pad."
                    ][layout]).foregroundStyle(.secondary).frame(height: 52, alignment: .top)
                }.frame(width: 245)
                HStack(alignment: .bottom, spacing: layout == 1 ? 3 : 11) {
                    miniBlock(14, layout == 0 ? 5 : 6, false)
                    if layout > 0 { miniBlock(layout == 1 ? 1 : 3, 6, true) }
                    if layout == 2 { miniBlock(4, 5, false) }
                }.padding(9).background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 11))
                    .animation(reduce ? nil : .smooth(duration: 0.32), value: layout).frame(width: 458, height: 150)
            }.frame(maxWidth: .infinity).padding(.vertical, 14).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 24))
            Spacer()
        }
    }

    func miniBlock(_ width: Int, _ height: Int, _ nav: Bool) -> some View {
        Canvas { context, _ in
            func cap(_ x: Double, _ y: Double, _ w: Double = 1, _ h: Double = 1, _ lit: Bool = false) {
                let shape = CGRect(x: x * 19, y: y * 19, width: w * 19 - 3, height: h * 19 - 3)
                context.fill(Path(roundedRect: shape, cornerRadius: 3), with: .color(lit ? accent : .init(white: 0.72)))
            }
            if width == 14 {
                let start = Double(height - 5)
                if height == 6 {
                    for x in 0 ..< 13 {
                        cap(Double(x) + Double((x + 3) / 4) * 0.32, 0, 1, 1, x == 0)
                    }
                }
                let rows: [[Double]] = [
                    Array(repeating: 1.0, count: 13) + [2],
                    [1.5] + Array(repeating: 1, count: 12) + [1.5],
                    [1.75] + Array(repeating: 1, count: 11) + [2.25],
                    [2.25] + Array(repeating: 1, count: 10) + [2.75],
                    [1.25, 1.25, 1.25, 6.25, 1.25, 1.25, 1.25, 1.25]
                ]
                for (r, keys) in rows.enumerated() {
                    var pos = 0.0
                    for w in keys {
                        if layout == 1, r == 4, pos >= 10 { break }
                        if layout == 1, r == 3, w > 2.5 { cap(pos, start + 3, 1.75); cap(14, start + 3, 1, 1, true) }
                        else { cap(pos, start + Double(r), w, 1, (height == 5 && pos == 0 && r == 0) || (r == 2 && w > 2)) }
                        pos += w
                    }
                }
                if layout == 1 { cap(10, 5, 1.5); cap(11.5, 5, 1.5); cap(13, 5, 1, 1, true); cap(14, 5, 1, 1, true) }
            } else if nav {
                for y in 0 ..< height {
                    for x in 0 ..< width {
                        if width == 3, y == 3 || (y == 4 && x != 1) { continue }
                        if width == 1, y == 4 { continue }
                        cap(Double(x), Double(y), 1, 1, y >= 4)
                    }
                }
            } else {
                for y in 0 ..< 5 {
                    for x in 0 ..< 4 {
                        if (x == 3 && (y == 2 || y == 4)) || (y == 4 && x == 1) { continue }
                        cap(Double(x), Double(y), y == 4 && x == 0 ? 2 : 1, x == 3 && (y == 1 || y == 3) ? 2 : 1)
                    }
                }
            }
        }.frame(width: CGFloat(width == 14 ? 15 : width) * 19 - 3, height: CGFloat(height) * 19 - 3)
    }

    var vendors: some View {
        VStack(spacing: 20) {
            heading("Your first mechanical keyboard.", "Start with a size you like. Check which switches and keycaps fit before you buy.")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 17) {
                ForEach(0 ..< 4, id: \.self) { i in
                    if let destination = URL(string: links[i]) { Link(destination: destination) {
                        VStack(alignment: .leading, spacing: 0) {
                            if let url = KeyPathAppKitResources.url(forResource: "tour-" + examples[i], withExtension: "png"),
                               let preview = NSImage(contentsOf: url)
                            {
                                Image(nsImage: preview)
                                    .resizable().scaledToFit().frame(width: 370, height: 145).padding(.top, 12)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(labels[i]).font(.title3.bold())
                                    Spacer()
                                    Image(systemName: "arrow.up.right").foregroundStyle(accent)
                                }
                                Text(intros[i]).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            }.padding(.horizontal, 16).frame(height: 86)
                        }.frame(width: 390).background(.white.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius: 17))
                    }.buttonStyle(.plain).accessibilityIdentifier("discover-link-\(i)").help(links[i]) }
                }
            }
            Text("KeyPath previews illustrate styles. Links open in your browser.").font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
    }
}
