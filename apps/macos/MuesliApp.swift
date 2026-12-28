import SwiftUI

@main
struct MuesliApp: App {
    private let version = coreVersion()
    @State private var capture: Capture?
    @State private var started: Double?
    @State private var elapsed = 0.0
    @State private var busy: String?
    @State private var message: (text: String, status: Palette.Status)?
    @State private var interrupted = false
    @State private var folder: URL?
    private let root = LocalModel.home.appendingPathComponent("Recordings", isDirectory: true)
    @StateObject private var downloads = ModelDownloads()
    @StateObject private var library = MeetingLibrary()
    @State private var sticky: NSPanel?
    @AppStorage("localTranscriptionModel") private var model = "Whisper"
    @AppStorage("lastRecordingID") private var lastRecordingID = ""
    @State private var transcriptionMessage: (text: String, status: Palette.Status)?
    private let worker = TranscriptionWorker()

    private var lastRecording: URL? {
        guard UUID(uuidString: lastRecordingID) != nil else { return nil }
        let recording = root.appendingPathComponent(lastRecordingID, isDirectory: true)
        return recordingExists(recording) ? recording : nil
    }

    private func recordingExists(_ recording: URL) -> Bool {
        !library.deleting.contains(recording.lastPathComponent) && FileManager.default.fileExists(atPath: recording.path)
    }

    private func transcribe(_ recording: URL) {
        let id = recording.lastPathComponent
        guard recordingExists(recording) else { return }
        lastRecordingID = id
        guard let choice = LocalModel.all.first(where: { $0.id == model }), choice != downloads.removing else {
            transcriptionMessage = ("Select a model in Preferences, then retry. Both tracks are saved.", .warning)
            return
        }
        guard library.beginTranscription(id) else { return }
        transcriptionMessage = nil
        Task {
            defer { library.endTranscription(id) }
            do {
                try await worker.run(folder: recording, model: choice, home: LocalModel.home)
                if lastRecording == recording { transcriptionMessage = ("Transcript ready · \(choice.title)", .success) }
            } catch {
                if case TranscriptionError.Model = error { downloads.installed.remove(choice) }
                guard lastRecording == recording else { return }
                switch error {
                case TranscriptionWorker.CleanupError.failed:
                    transcriptionMessage = ("Couldn’t remove echo. Both original tracks were kept. Check the files and free space, then retry.", .error)
                case TranscriptionError.Model:
                    transcriptionMessage = ("Download \(choice.title) in Preferences, then retry. Both tracks are saved.", .warning)
                case TranscriptionError.NoSpeech:
                    transcriptionMessage = ("No speech detected. Both tracks were kept.", .info)
                case TranscriptionError.Audio:
                    transcriptionMessage = ("Couldn’t transcribe both tracks. Check the recording or try another model.", .error)
                default:
                    transcriptionMessage = ("Couldn’t save the transcript. Check free space and retry.", .error)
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
                    .appendingPathComponent(url.lastPathComponent).path,
                  recordingExists(recording) else {
                message = ("Select a completed recording in Muesli’s Recordings folder.", .warning)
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
            message = ([message?.text, "Notes couldn’t be saved. Retry in Preferences → Meetings before quitting."]
                .compactMap { $0 }.joined(separator: " "), .error)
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
                message = (error.localizedDescription, .error)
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
                    message = ("Saved both tracks locally.", .success)
                    await finishNote()
                    self.capture = nil
                    if let folder { transcribe(folder) }
                }
            } catch {
                message = ("\(error.localizedDescription) Any partial audio has been kept.", .error)
                await finishNote()
                self.capture = nil
            }
        }
    }

    private static let menuIcon: NSImage = {
        let icon = Wordmark.icon.copy() as! NSImage
        icon.size = NSSize(width: 18, height: 18)
        return icon
    }()

    var body: some Scene {
        MenuBarExtra {
            controls
        } label: {
            if capture == nil {
                Image(nsImage: Self.menuIcon).renderingMode(.original).accessibilityLabel("Muesli")
            } else {
                let paused = started == nil && busy == nil
                Image(systemName: paused ? "pause.circle.fill" : "record.circle.fill")
                    .accessibilityLabel(paused ? "Muesli paused" : "Muesli recording")
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            PreferencesView(version: version, downloads: downloads,
                            activeRecording: capture == nil ? nil : folder,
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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Wordmark()
                Spacer()
                Text(version).font(.caption).foregroundStyle(Palette.textMuted)
            }
            if let message {
                Text(message.text).fixedSize(horizontal: false, vertical: true).notice(message.status)
            }
            if let busy {
                Text(busy).notice(.info)
            } else if capture != nil {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let seconds = Int(elapsed + (started.map { hostTime() - $0 } ?? 0))
                    Text("\(started == nil ? "Paused" : "Recording")  \(String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))")
                        .font(.headline).monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .notice(started == nil ? .paused : .recording)
                }
                HStack {
                    Button {
                        if started == nil { start() } else { halt(final: false) }
                    } label: {
                        Label(started == nil ? "Resume" : "Pause", systemImage: started == nil ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    Button { halt(final: true) } label: {
                        Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle(fill: Palette.Status.recording.color))
                }
                Button(action: showNote) { Label("Open Sticky Note", systemImage: "note.text") }
            } else {
                Text("Get everyone’s consent first. Allow microphone and screen recording access to save your voice and all system sound locally. No video is saved.")
                    .foregroundStyle(Palette.text)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12).oatSurface()
                Button(action: start) {
                    Label("Start Recording", systemImage: "record.circle")
                        .frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(PrimaryButtonStyle())
                if !library.transcribing.isEmpty {
                    ProgressView("Removing echo and transcribing locally…").controlSize(.small)
                }
                if lastRecording != nil, let transcriptionMessage {
                    Text(transcriptionMessage.text).fixedSize(horizontal: false, vertical: true)
                        .notice(transcriptionMessage.status)
                }
                if let lastRecording, !library.transcribing.contains(lastRecording.lastPathComponent) {
                    let transcript = lastRecording.appendingPathComponent("Transcript.txt")
                    if FileManager.default.fileExists(atPath: transcript.path) {
                        Button("Open Transcript") { NSWorkspace.shared.open(transcript) }
                    } else {
                        Button("Retry Transcription") { transcribe(lastRecording) }
                    }
                }
                Button(action: chooseRecording) { Label("Transcribe Recording…", systemImage: "waveform") }
            }
            if let folder = folder.flatMap({ recordingExists($0) ? $0 : nil }) ?? lastRecording {
                Button { NSWorkspace.shared.open(folder) } label: {
                    Label("Show Recording in Finder", systemImage: "folder")
                }
            }
            Divider().overlay(Palette.border)
            HStack {
                if #available(macOS 14, *) {
                    SettingsLink { Label("Preferences…", systemImage: "gearshape") }
                        .keyboardShortcut(",")
                } else {
                    Button {
                        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                    } label: { Label("Preferences…", systemImage: "gearshape") }
                    .keyboardShortcut(",")
                }
                Spacer()
                Button("Quit Muesli") { NSApplication.shared.terminate(nil) }
                    .disabled(capture != nil || !library.transcribing.isEmpty || !library.deleting.isEmpty)
                    .keyboardShortcut("q")
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Palette.primary)
        .frame(width: 280)
        .padding()
        .muesliTheme()
    }
}
