import AVFoundation
import SwiftUI

@MainActor
final class MeetingPlayback: ObservableObject {
    enum Source: String, CaseIterable {
        case both = "Both", microphone = "Microphone", system = "System"
    }

    @Published private(set) var players = [Source: AVAudioPlayer]()
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var failed = false
    @Published var source = Source.both {
        didSet {
            for (key, player) in players {
                player.volume = source == .both || source == key ? 1 : 0
            }
        }
    }
    private var clock: AVAudioPlayer? { players.values.max { $0.duration < $1.duration } }
    private var scheduledStart = 0.0
    var duration: Double { clock?.duration ?? 0 }

    func load(_ folder: URL) async {
        let tracks = await Task.detached {
            var tracks = [Source: AVAudioPlayer]()
            for (source, name) in [(Source.microphone, Echo.filename), (.microphone, "microphone.caf"), (.system, "system.caf")] {
                guard tracks[source] == nil else { continue }
                let url = folder.appendingPathComponent(name)
                guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
                      let player = try? AVAudioPlayer(contentsOf: url), player.duration > 0 else { continue }
                tracks[source] = player
            }
            return tracks
        }.value
        guard !Task.isCancelled else { return }
        players = tracks
        source = tracks.count == 2 ? .both : tracks.keys.first ?? .both
    }

    func play() {
        guard let clock else { return }
        if position >= duration { position = 0 }
        failed = false
        let active = players.values.filter { $0.duration > position }
        for player in active {
            player.currentTime = position
            player.prepareToPlay()
        }
        // Schedule both on the same device clock, including the muted track.
        scheduledStart = clock.deviceCurrentTime + 0.08
        for player in active where !player.play(atTime: scheduledStart) {
            players.values.forEach { $0.stop() }
            failed = true
            return
        }
        playing = true
    }

    func pause() {
        guard playing else { return }
        players.values.forEach { $0.pause() }
        position = clock?.currentTime ?? position
        playing = false
    }

    func seek(_ seconds: Double) {
        let resume = playing
        pause()
        position = min(max(seconds, 0), duration)
        for player in players.values { player.currentTime = min(position, player.duration) }
        if resume && position < duration { play() }
    }

    func update() {
        guard playing, let clock, clock.deviceCurrentTime >= scheduledStart else { return }
        if clock.isPlaying {
            position = clock.currentTime
        } else {
            playing = false
            position = duration
        }
    }
}

struct PlaybackView: View {
    let folder: URL
    @StateObject private var audio = MeetingPlayback()
    @State private var resume = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if audio.players.isEmpty {
                Text("Audio unavailable").notice(.info)
            } else {
                Picker("Audio", selection: $audio.source) {
                    ForEach(MeetingPlayback.Source.allCases, id: \.self) { source in
                        if audio.players.count == 2 || audio.players[source] != nil {
                            Text(source.rawValue).tag(source)
                        }
                    }
                }
                .pickerStyle(.segmented)
                HStack {
                    Button { audio.playing ? audio.pause() : audio.play() } label: {
                        Image(systemName: audio.playing ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityLabel(audio.playing ? "Pause" : "Play")
                    Text(time(audio.position))
                    Slider(value: Binding(get: { audio.position }, set: audio.seek),
                           in: 0...audio.duration, onEditingChanged: { editing in
                        if editing {
                            resume = audio.playing
                            audio.pause()
                        } else if resume && audio.position < audio.duration {
                            audio.play()
                        }
                    }).accessibilityLabel("Playback position")
                    Text(time(audio.duration))
                }
                .monospacedDigit()
                if audio.failed { Text("Couldn’t play audio.").notice(.error) }
            }
        }
        .task { await audio.load(folder) }
        .onReceive(Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()) { _ in audio.update() }
        .onDisappear { audio.pause() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if (event.object as? NSWindow)?.isKeyWindow == true { audio.pause() }
        }
    }

    private func time(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}
