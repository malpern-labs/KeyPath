import KeyPathRulesCore
import SwiftUI

/// Practice is local. Only the explicit enable button can change the keyboard.
struct TourLayerPractice: View {
    let enabled: Bool
    let previewOnly: Bool
    let enable: () async throws -> Void
    @Binding var practicing: Bool
    @Binding var busy: Bool
    @Binding var exercise: TourExercise
    @State private var failure: String?
    @Binding var installed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 20) {
            Text("Keep your fingers on the home row.", bundle: KeyPathAppKitResources.bundle)
                .font(.largeTitle.bold())
            Text("A layer gives keys a second job. Try the letters, then switch to arrows and move the dot to the star.", bundle: KeyPathAppKitResources.bundle)
                .foregroundStyle(.secondary)
            ZStack {
                ForEach(0 ..< 21, id: \.self) { n in
                    RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.07)).frame(width: 60, height: 42)
                        .offset(x: CGFloat(n % 7 - 3) * 68, y: CGFloat(n / 7 - 1) * 50)
                }
                Image(systemName: "star.fill").font(.title2).foregroundStyle(.orange).offset(x: 136, y: -50)
                Circle().fill(.orange).frame(width: 31, height: 31)
                    .overlay { if exercise.won { Image(systemName: "checkmark").bold().foregroundStyle(.black) }}
                    .offset(x: CGFloat(exercise.col - 3) * 68, y: CGFloat(exercise.row - 1) * 50)
                    .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: exercise)
            }.frame(height: 146).opacity(exercise.arrows ? 1 : 0.45)
            Text(exercise.status).font(.headline)
            HStack(spacing: 12) {
                ForEach(0 ..< 4, id: \.self) { i in
                    Button { exercise.tap(i) } label: {
                        Text(verbatim: exercise.arrows ? ["←", "↓", "↑", "→"][i] : TourExercise.letters[i])
                            .font(.system(size: 30, weight: .medium)).foregroundStyle(.black)
                            .frame(width: 84, height: 68)
                            .background(exercise.arrows ? Color.orange : .white, in: RoundedRectangle(cornerRadius: 12))
                            .shadow(color: .gray.opacity(0.5), radius: 0, y: 4)
                    }.buttonStyle(.plain).accessibilityIdentifier("tour-practice-\(i)")
                }
            }
            HStack(spacing: 20) {
                Toggle("Practice arrows", isOn: $exercise.arrows).toggleStyle(.switch)
                    .accessibilityIdentifier("tour-practice-layer")
                Button(practicing ? "End Practice (Esc)" : "Practice with Keyboard") { practicing.toggle() }
                    .accessibilityIdentifier("tour-practice-keys")
                Button("Reset") { exercise = TourExercise() }.accessibilityIdentifier("tour-practice-reset")
            }.controlSize(.large)
            Divider()
            if enabled || installed {
                Label("Vim Navigation is enabled in KeyPath", systemImage: "checkmark.circle.fill")
            } else {
                HStack(spacing: 18) {
                    Text("Want this outside practice? Hold your Leader key for arrows and other Vim shortcuts.", bundle: KeyPathAppKitResources.bundle)
                    Button("Enable Vim Navigation") {
                        guard !busy else { return }
                        busy = true
                        practicing = false
                        failure = nil
                        Task { @MainActor in
                            defer { busy = false }
                            do {
                                try await enable()
                                installed = true
                            } catch PackInstaller.InstallError.needsReview {
                                failure = String(localized: "Your rules overlap with Vim Navigation. Continue without it and review the conflicts in Rules.", bundle: KeyPathAppKitResources.bundle)
                            } catch {
                                failure = error.localizedDescription
                            }
                        }
                    }.disabled(previewOnly).accessibilityIdentifier("tour-enable-navigation")
                }
                if let failure {
                    Text(verbatim: failure).foregroundStyle(.orange).lineLimit(2).help(failure)
                }
            }
        }.frame(maxWidth: 860).multilineTextAlignment(.center)
    }
}

struct TourExercise: Equatable {
    static let letters = ["H", "J", "K", "L"]
    var arrows = false
    private(set) var col = 2
    private(set) var row = 1
    private var text = ""
    var won: Bool {
        col == 4 && row == 0
    }

    var status: String {
        if !arrows {
            return text.isEmpty ? String(localized: "Your letters will appear here", bundle: KeyPathAppKitResources.bundle) : text
        }
        return won ? String(localized: "You reached the star!", bundle: KeyPathAppKitResources.bundle) : String(
            localized: "H moves left, J down, K up and L right.",
            bundle: KeyPathAppKitResources.bundle
        )
    }

    mutating func tap(_ index: Int) {
        guard Self.letters.indices.contains(index) else { return }
        if !arrows { text = String((text + Self.letters[index].lowercased()).suffix(14)); return }
        col = min(6, max(0, col + [-1, 0, 0, 1][index]))
        row = min(2, max(0, row + [0, 1, -1, 0][index]))
    }
}
