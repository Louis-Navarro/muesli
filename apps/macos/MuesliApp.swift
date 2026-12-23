import SwiftUI

@main
struct MuesliApp: App {
    private let version = coreVersion()
    @State private var capture: Capture?
    @State private var started: Double?
    @State private var elapsed = 0.0
    @State private var busy: String?
    @State private var message: String?
    @State private var interrupted = false
    @State private var folder: URL?
    private let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Muesli/Recordings", isDirectory: true)

    init() {
        if CommandLine.arguments.contains("--version") {
            print(version)
            exit(0)
        }
    }

    private func start() {
        busy = "Starting…"
        interrupted = false
        message = nil
        if capture == nil {
            elapsed = 0
            capture = Capture {
                Task { @MainActor in
                    interrupted = true
                    if busy == nil { halt(final: true) }
                }
            }
        }
        guard let capture else { return }
        Task {
            do {
                (folder, started) = try await capture.start(root: root)
                busy = nil
                if interrupted { halt(final: true) }
            } catch {
                _ = try? await capture.halt(final: true)
                self.capture = nil
                busy = nil
                message = error.localizedDescription
            }
        }
    }

    private func halt(final: Bool) {
        guard let capture else { return }
        busy = final ? "Stopping…" : "Pausing…"
        Task {
            defer { busy = nil; started = nil }
            do {
                let end = try await capture.halt(final: final)
                if let started { elapsed += end - started }
                if final {
                    self.capture = nil
                    message = "Saved both tracks locally."
                }
            } catch {
                self.capture = nil
                message = "\(error.localizedDescription) Any partial audio has been kept."
            }
        }
    }

    var body: some Scene {
        MenuBarExtra("Muesli", systemImage: capture == nil ? "note.text" :
                        started == nil && busy == nil ? "pause.circle.fill" : "record.circle.fill") {
            controls
        }
        .menuBarExtraStyle(.window)

        Settings {
            PreferencesView(version: version)
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Muesli \(version)")
            Divider()
            if let message { Text(message).fixedSize(horizontal: false, vertical: true) }
            if let busy {
                Text(busy)
            } else if capture != nil {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let seconds = Int(elapsed + (started.map { hostTime() - $0 } ?? 0))
                    Text("\(started == nil ? "Paused" : "Recording")  \(String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))")
                        .monospacedDigit()
                }
                HStack {
                    if started == nil {
                        Button("Resume", action: start)
                    } else {
                        Button("Pause") { halt(final: false) }
                    }
                    Button("Stop") { halt(final: true) }
                }
            } else {
                Text("Get everyone’s consent first. Allow microphone and screen recording access to save your voice and all system sound locally. No video is saved.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Start Recording", action: start)
            }
            if let folder {
                Button("Show Recording in Finder") { NSWorkspace.shared.open(folder) }
            }
            Divider()
            if #available(macOS 14, *) {
                SettingsLink { Text("Preferences…") }
                    .keyboardShortcut(",")
            } else {
                Button("Preferences…") {
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
                .keyboardShortcut(",")
            }
            Button("Quit Muesli") { NSApplication.shared.terminate(nil) }
                .disabled(capture != nil).keyboardShortcut("q")
        }
        .frame(width: 280)
        .padding()
    }
}
