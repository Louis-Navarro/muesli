import AVFoundation
import AppKit
import SQLite3

@main
struct LibraryTests {
    @MainActor static func main() async throws {
        let files = FileManager.default
        let home = URL(fileURLWithPath: "target/\(UUID())").standardizedFileURL
        defer { try? files.removeItem(at: home) }
        let id = UUID().uuidString
        let folder = home.appendingPathComponent("Recordings/\(id)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = home.appendingPathComponent("meetings.sqlite").path
        var db: OpaquePointer?
        precondition(sqlite3_open(database, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let oldSchema = """
            CREATE TABLE transcripts(recording TEXT PRIMARY KEY, model TEXT, body TEXT,
                                     created_at TEXT DEFAULT CURRENT_TIMESTAMP);
            INSERT INTO transcripts(recording, model, body) VALUES ('\(id)', 'fixture', 'Original');
            """
        precondition(sqlite3_exec(db, oldSchema, nil, nil, nil) == SQLITE_OK)
        var rows = try Meeting.load(home: home)
        precondition(rows.count == 1 && rows[0].matches("ORIGINAL"))
        try saveMeetingText(database: database, recording: id, summary: "Plan", notes: "Follow up")
        precondition(sqlite3_exec(db, "UPDATE transcripts SET body='Retry'", nil, nil, nil) == SQLITE_OK)
        let pending = UUID().uuidString
        try files.createDirectory(at: home.appendingPathComponent("Recordings/\(pending)"),
                                  withIntermediateDirectories: true)
        rows = try Meeting.load(home: home)
        precondition(rows.count == 2 && rows.contains { $0.recording == pending && $0.transcript.isEmpty })
        let row = rows.first { $0.recording == id }!
        precondition(row.matches("plan") && row.matches("follow") && row.transcript == "Retry")

        _ = NSApplication.shared
        let library = MeetingLibrary(home: home)
        let panel = stickyPanel(library: library, id: pending)
        panel.contentView!.layoutSubtreeIfNeeded()
        func findEditor(_ view: NSView) -> MarkdownTextView? {
            if let editor = view as? MarkdownTextView { return editor }
            return view.subviews.compactMap(findEditor).first
        }
        let editor = findEditor(panel.contentView!)!
        precondition(editor.frame.width > 0 && panel.makeFirstResponder(editor))
        editor.string = "🍎 Agenda"
        editor.setSelectedRange(NSRange(location: 3, length: 6))
        let bold = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                                    timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                    characters: "\u{2}", charactersIgnoringModifiers: "b",
                                    isARepeat: false, keyCode: 11)!
        precondition(editor.performKeyEquivalent(with: bold))
        precondition(editor.string == "🍎 **Agenda**")
        let font = editor.textStorage!.attribute(.font, at: 5, effectiveRange: nil) as! NSFont
        precondition(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        let marker = editor.textStorage!.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor
        let content = editor.textStorage!.attribute(.foregroundColor, at: 5, effectiveRange: nil) as? NSColor
        precondition(marker == NSColor(Palette.textMuted) && content == NSColor(Palette.text))
        editor.format("b")
        precondition(editor.string == "🍎 Agenda")
        editor.format("i")
        precondition(editor.string == "🍎 _Agenda_")
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.format("n")
        editor.insertNewline(nil)
        precondition(editor.string == "1. 🍎 _Agenda_\n2. ")
        editor.insertNewline(nil)
        editor.format("l")
        editor.insertText("Next", replacementRange: editor.selectedRange())
        precondition(editor.string == "1. 🍎 _Agenda_\n- Next")
        panel.close()
        await library.finishSaving()
        let restored = stickyPanel(library: library, id: pending)
        restored.contentView!.layoutSubtreeIfNeeded()
        precondition(findEditor(restored.contentView!)?.string == editor.string)
        restored.close()
        let reopened = try Meeting.load(home: home)
        precondition(reopened.first { $0.recording == pending }?.notes == editor.string)
        precondition(reopened.first { $0.recording == id }?.notes == "Follow up")
        print("Live Markdown, lists and sticky note recovery passed")

        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000)!
        silence.frameLength = silence.frameCapacity
        silence.floatChannelData![0].initialize(repeating: 0, count: Int(silence.frameLength))
        let mic = folder.appendingPathComponent("microphone.caf")
        let system = folder.appendingPathComponent("system.caf")
        let clean = folder.appendingPathComponent(Echo.filename)
        let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true)!
        for url in [system, mic] {
            try autoreleasepool {
                let file = try AVAudioFile(forWriting: url, settings: pcm.settings)
                if url == mic { silence.floatChannelData![0][95_980] = 0.5 }
                try file.write(from: silence)
            }
        }
        let audio = MeetingPlayback()
        await audio.load(folder)
        precondition(audio.players.count == 2 && audio.duration == 2)
        precondition(audio.players[.microphone]?.url == mic)
        let originals = try [mic, system].map { try Data(contentsOf: $0) }
        let worker = TranscriptionWorker()
        do {
            try await worker.run(folder: folder, model: LocalModel.all[0], home: home)
            fatalError("accepted missing model")
        } catch TranscriptionError.Model {}
        let result = try AVAudioFile(forReading: clean)
        precondition(result.length == 96_000)
        try result.read(into: silence)
        precondition(silence.floatChannelData![0][95_980] > 0.25)
        let modified = try clean.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        _ = try Echo.prepare(in: folder)
        let retried = try clean.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        precondition(modified == retried)
        try files.removeItem(at: clean)
        try files.createSymbolicLink(at: clean, withDestinationURL: mic)
        do {
            try await worker.run(folder: folder, model: LocalModel.all[0], home: home)
            fatalError("accepted symlink in place of cleaned track")
        } catch TranscriptionWorker.CleanupError.failed {}
        try files.removeItem(at: clean)
        try Data("incomplete".utf8).write(to: clean)
        _ = try Echo.prepare(in: folder)
        let repaired = try AVAudioFile(forReading: clean)
        precondition(repaired.length == 96_000)
        let after = try [mic, system].map { try Data(contentsOf: $0) }
        precondition(originals == after)
        await audio.load(folder)
        precondition(audio.players[.microphone]?.url == clean && audio.players[.system]?.url == system)
        print("Echo cleanup before model loading, original tracks, retry and playback passed")
        audio.seek(1)
        audio.source = .microphone
        precondition(audio.players[.system]?.volume == 0 && audio.players[.microphone]?.volume == 1)
        audio.source = .system
        precondition(audio.players[.system]?.volume == 1 && audio.players[.microphone]?.volume == 0)
        audio.source = .both
        precondition(audio.players.values.allSatisfy { $0.volume == 1 && abs($0.currentTime - 1) < 0.01 })
        audio.seek(3)
        precondition(audio.position == 2)
        if CommandLine.arguments.contains("--play") {
            audio.play()
            try await Task.sleep(for: .milliseconds(350))
            audio.update()
            precondition(audio.playing && audio.position > 0 && audio.position < 1)
            audio.source = .system
            audio.seek(1)
            try await Task.sleep(for: .milliseconds(350))
            audio.update()
            precondition(audio.playing && audio.position > 1)
            precondition(audio.players.values.allSatisfy { abs($0.currentTime - audio.position) < 0.02 })
            audio.pause()
            precondition(!audio.playing)
        }
        try files.removeItem(at: folder)
        rows = try Meeting.load(home: home)
        precondition(rows.contains { $0.recording == id && $0.notes == "Follow up" })
        print("Meeting history, search, transcript replacement and shared playback controls passed")

        let recordings = folder.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("fixture".utf8).write(to: folder.appendingPathComponent("Transcript.txt"))
        let filesOnly = UUID().uuidString
        let filesOnlyFolder = recordings.appendingPathComponent(filesOnly)
        try files.createDirectory(at: filesOnlyFolder, withIntermediateDirectories: false)
        let textOnly = UUID().uuidString
        try saveMeetingText(database: database, recording: textOnly, summary: "Fixture", notes: "")
        library.reload()
        await library.finishSaving()
        precondition(library.beginTranscription(id))
        await library.delete([id])
        precondition(library.deletionError != nil && files.fileExists(atPath: folder.path))
        library.endTranscription(id)
        library.edit(id, field: \.notes, text: "Last pending edit")
        await library.delete([id, filesOnly, textOnly])
        precondition(library.deletionError == nil && library.rows.map(\.id) == [pending])
        precondition(!files.fileExists(atPath: folder.path) && !files.fileExists(atPath: filesOnlyFolder.path))
        let remaining = try Meeting.load(home: home)
        precondition(remaining.map(\.id) == [pending])

        let blocked = recordings.appendingPathComponent(pending)
        try files.removeItem(at: blocked)
        try Data("not a folder".utf8).write(to: blocked)
        await library.delete([pending])
        precondition(library.deletionError != nil && library.rows.map(\.id) == [pending])
        let preserved = try Meeting.load(home: home)
        precondition(preserved.first?.notes == editor.string)
        try files.removeItem(at: blocked)
        await library.delete([pending])
        precondition(library.deletionError == nil && library.rows.isEmpty)
        print("Bulk meeting deletion, queued edits, and retry after failure passed")

        let model = LocalModel.all[0], invalid = LocalModel.all[1]
        let modelFile = model.file(in: home)
        try files.createDirectory(at: invalid.file(in: home), withIntermediateDirectories: true)
        try Data("model fixture".utf8).write(to: modelFile)
        let downloads = ModelDownloads(home: home)
        await downloads.uninstall(model)
        precondition(!downloads.installed.contains(model) && !files.fileExists(atPath: modelFile.path))
        await downloads.uninstall(invalid)
        precondition(downloads.installed.contains(invalid) && downloads.failure != nil)
        print("Model uninstall removes the weights and preserves unexpected directories")
    }
}
