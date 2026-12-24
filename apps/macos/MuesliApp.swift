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
    private let root = LocalModel.home.appendingPathComponent("Recordings", isDirectory: true)
    @StateObject private var downloads = ModelDownloads()
    @StateObject private var library = MeetingLibrary()
    @State private var sticky: NSPanel?
    @AppStorage("localTranscriptionModel") private var model = "Whisper"
    @AppStorage("lastRecordingID") private var lastRecordingID = ""
    @State private var transcribing = Set<URL>()
    @State private var transcriptionMessage: String?
    private let worker = TranscriptionWorker()

    private var lastRecording: URL? {
        guard UUID(uuidString: lastRecordingID) != nil else { return nil }
        return root.appendingPathComponent(lastRecordingID, isDirectory: true)
    }

    private func transcribe(_ recording: URL) {
        lastRecordingID = recording.lastPathComponent
        guard let choice = LocalModel.all.first(where: { $0.id == model }) else {
            transcriptionMessage = "Select a model in Preferences, then retry. Both tracks are saved."
            return
        }
        guard transcribing.insert(recording).inserted else { return }
        transcriptionMessage = nil
        Task {
            defer { transcribing.remove(recording) }
            do {
                try await worker.run(folder: recording, model: choice, home: LocalModel.home)
                if lastRecording == recording { transcriptionMessage = "Transcript ready · \(choice.title)" }
            } catch {
                if case TranscriptionError.Model = error { downloads.installed.remove(choice) }
                guard lastRecording == recording else { return }
                switch error {
                case TranscriptionWorker.CleanupError.failed:
                    transcriptionMessage = "Couldn’t remove echo. Both original tracks were kept. Check the files and free space, then retry."
                case TranscriptionError.Model:
                    transcriptionMessage = "Download \(choice.title) in Preferences, then retry. Both tracks are saved."
                case TranscriptionError.NoSpeech:
                    transcriptionMessage = "No speech detected. Both tracks were kept."
                case TranscriptionError.Audio:
                    transcriptionMessage = "Couldn’t transcribe both tracks. Check the recording or try another model."
                default:
                    transcriptionMessage = "Couldn’t save the transcript. Check free space and retry."
                }
            }
        }
    }

    private func chooseRecording() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.directoryURL = root
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Transcribe"
        panel.message = "Select a Muesli recording folder. A successful retry replaces its transcript."
        panel.begin { response in
            guard response == .OK, let url = panel.url, capture == nil else { return }
            let recording = root.appendingPathComponent(url.lastPathComponent, isDirectory: true)
            guard UUID(uuidString: url.lastPathComponent) != nil,
                  url.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath()
                    .appendingPathComponent(url.lastPathComponent).path else {
                message = "Select a completed recording in Muesli’s Recordings folder."
                return
            }
            folder = recording
            message = nil
            transcribe(recording)
        }
    }

    init() {
        if CommandLine.arguments.contains("--version") {
            print(version)
            exit(0)
        }
    }

    private func showNote() {
        guard let folder else { return }
        if sticky == nil {
            sticky = stickyPanel(library: library, id: folder.lastPathComponent)
        }
        NSApp.activate(ignoringOtherApps: true)
        sticky?.makeKeyAndOrderFront(nil)
    }

    private func finishNote() async {
        guard let sticky, let folder else { return }
        sticky.close()
        self.sticky = nil
        let id = folder.lastPathComponent
        await library.finishSaving()
        if library.failed.contains(id) {
            message = [message, "Notes couldn’t be saved. Retry in Preferences → Meetings before quitting."]
                .compactMap { $0 }.joined(separator: " ")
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
                message = error.localizedDescription
                await finishNote()
                self.capture = nil
                busy = nil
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
                    message = "Saved both tracks locally."
                    await finishNote()
                    self.capture = nil
                    if let folder { transcribe(folder) }
                }
            } catch {
                message = "\(error.localizedDescription) Any partial audio has been kept."
                await finishNote()
                self.capture = nil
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
            PreferencesView(version: version, downloads: downloads,
                            activeRecording: capture == nil ? nil : folder, transcribing: transcribing,
                            library: library)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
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
                Button("Open Sticky Note", action: showNote)
            } else {
                Text("Get everyone’s consent first. Allow microphone and screen recording access to save your voice and all system sound locally. No video is saved.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Start Recording", action: start)
                if !transcribing.isEmpty {
                    ProgressView("Removing echo and transcribing locally…").controlSize(.small)
                }
                if let transcriptionMessage {
                    Text(transcriptionMessage).fixedSize(horizontal: false, vertical: true)
                }
                if let lastRecording, !transcribing.contains(lastRecording) {
                    let transcript = lastRecording.appendingPathComponent("Transcript.txt")
                    if FileManager.default.fileExists(atPath: transcript.path) {
                        Button("Open Transcript") { NSWorkspace.shared.open(transcript) }
                    } else {
                        Button("Retry Transcription") { transcribe(lastRecording) }
                    }
                }
                Button("Transcribe Recording…", action: chooseRecording)
            }
            if let folder = folder ?? lastRecording {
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
                .disabled(capture != nil || !transcribing.isEmpty).keyboardShortcut("q")
        }
        .frame(width: 280)
        .padding()
    }
}
