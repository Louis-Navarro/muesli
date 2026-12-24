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
        for name in ["microphone.caf", "system.caf"] {
            let file = try AVAudioFile(forWriting: folder.appendingPathComponent(name), settings: format.settings)
            try file.write(from: silence)
        }
        let audio = MeetingPlayback()
        await audio.load(folder)
        precondition(audio.players.count == 2 && audio.duration == 2)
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
    }
}
