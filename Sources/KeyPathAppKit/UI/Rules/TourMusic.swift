import AppKit
import AVFoundation
import SwiftUI

@MainActor
final class TourMusic: ObservableObject {
    @Published private(set) var muted: Bool
    @Published private(set) var failed = false
    static let titles = ["Home Row", "Ipanema", "Blue Hour", "Sunday Shift"]
    static let styles = ["Electric piano", "Flute bossa nova", "Tenor sax ballad", "Baritone sax groove"]
    @Published private(set) var selected = 0
    private let selectionKey = "discover.jazzScore"
    private var player: AVAudioPlayer?
    private var fading: AVAudioPlayer?
    private var cleanup: Task<Void, Never>?
    private let defaults: UserDefaults
    private let key = "discover.musicMuted"
    private var foreground = false
    init(defaults: UserDefaults) {
        self.defaults = defaults
        muted = defaults.bool(forKey: key)
        let saved = defaults.integer(forKey: selectionKey)
        choose(Self.titles.indices.contains(saved) ? saved : 0)
    }

    func choose(_ index: Int) {
        guard index != selected || player == nil || failed else { return }
        guard let url = KeyPathAppKitResources.url(forResource: "Score" + String(index), withExtension: "m4a"),
              let audio = try? AVAudioPlayer(contentsOf: url) else { failed = true; return }
        audio.volume = 0
        audio.numberOfLoops = -1
        guard audio.prepareToPlay() else { failed = true; return }
        stopFade()
        if let previous = player, previous.isPlaying {
            fading = previous
            previous.setVolume(0, fadeDuration: 0.35)
            cleanup = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                previous.stop()
                self?.fading = nil
            }
        }
        player = audio
        selected = index
        failed = false
        if defaults.integer(forKey: selectionKey) != index {
            defaults.set(index, forKey: selectionKey)
        }
        update()
    }

    private func stopFade() {
        cleanup?.cancel()
        fading?.stop()
        fading = nil
    }

    func toggle() {
        muted.toggle()
        defaults.set(muted, forKey: key)
        update()
    }

    func focus(_ visible: Bool) {
        foreground = visible
        update()
    }

    func update() {
        guard let player else { return }
        guard foreground, !muted else {
            stopFade()
            player.pause()
            return
        }
        guard !player.isPlaying else { return }
        player.volume = 0
        if !player.play() { failed = true; return }
        failed = false
        player.setVolume(0.28, fadeDuration: fading == nil ? 1.25 : 0.55)
    }
}

struct TourMusicControls: View {
    @ObservedObject var music: TourMusic
    var body: some View {
        HStack(spacing: 6) {
            Menu {
                Picker("Music", selection: Binding(get: { music.selected }, set: { music.choose($0) })) {
                    ForEach(TourMusic.titles.indices, id: \.self) { i in
                        Text(TourMusic.titles[i] + "  ·  " + TourMusic.styles[i]).tag(i)
                    }
                }.pickerStyle(.inline).accessibilityIdentifier("tour-music-score")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                    Text(TourMusic.titles[music.selected])
                }.font(.callout.weight(.medium)).padding(.horizontal, 11).padding(.vertical, 7)
                    .background(.thinMaterial, in: Capsule())
            }.accessibilityIdentifier("tour-music-menu").menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
                .help("Choose a jazz score").accessibilityLabel("Music, " + TourMusic.titles[music.selected])
            Button { music.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: music.failed ? "exclamationmark.triangle" : music.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    Text(music.failed ? "Audio unavailable" : music.muted ? "Play music" : "Mute")
                }.font(.callout.weight(.medium)).padding(.horizontal, 11).padding(.vertical, 7)
                    .background(.thinMaterial, in: Capsule())
            }.buttonStyle(.plain)
                .help(music.muted ? "Play music" : "Mute music")
                .accessibilityIdentifier("tour-mute")
        }.padding(.trailing, 26).padding(.top, 24)
    }
}
