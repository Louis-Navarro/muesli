import AVFoundation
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
