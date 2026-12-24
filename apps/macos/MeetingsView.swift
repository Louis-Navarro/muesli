import SwiftUI

extension Meeting: Identifiable {
    public var id: String { recording }
    var date: String {
        Date(timeIntervalSince1970: Double(timestamp)).formatted(date: .abbreviated, time: .standard)
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || [date, summary, notes, transcript].contains { $0.localizedCaseInsensitiveContains(query) }
    }

    static func load(home: URL) throws -> [Meeting] {
        let files = FileManager.default
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        let rows = try listMeetings(database: home.appendingPathComponent("meetings.sqlite").path)
        var meetings = Dictionary(uniqueKeysWithValues: rows.filter { UUID(uuidString: $0.recording) != nil }
            .map { ($0.recording, $0) })
        let root = home.appendingPathComponent("Recordings")
        if files.fileExists(atPath: root.path) {
            let keys: Set<URLResourceKey> = [.creationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
            for folder in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) {
                let id = folder.lastPathComponent
                guard UUID(uuidString: id) != nil,
                      let info = try? folder.resourceValues(forKeys: keys),
                      info.isDirectory == true, info.isSymbolicLink == false else { continue }
                var row = meetings[id] ?? Meeting(recording: id, timestamp: 0, summary: "", notes: "", transcript: "")
                if let date = info.creationDate { row.timestamp = Int64(date.timeIntervalSince1970) }
                meetings[id] = row
            }
        }
        return meetings.values.sorted { $0.timestamp > $1.timestamp }
    }
}

@MainActor
final class MeetingLibrary: ObservableObject {
    @Published private(set) var rows: [Meeting] = []
    @Published private(set) var loadFailed = false
    @Published private(set) var failed = Set<String>()
    private let queue = DispatchQueue(label: "Muesli.library")
    private var pending = [String: UUID]()
    private let home: URL

    init(home: URL = LocalModel.home) { self.home = home }

    func reload() {
        queue.async { [home] in
            let result = try? Meeting.load(home: home)
            DispatchQueue.main.async {
                self.loadFailed = result == nil
                guard var result else { return }
                // A transcription can finish while the user is editing.
                for i in result.indices {
                    let id = result[i].recording
                    if self.pending[id] != nil, let draft = self.rows.first(where: { $0.recording == id }) {
                        result[i].summary = draft.summary
                        result[i].notes = draft.notes
                    }
                }
                let loaded = Set(result.map(\.recording))
                result += self.rows.filter { self.pending[$0.recording] != nil && !loaded.contains($0.recording) }
                self.rows = result
            }
        }
    }

    func editRecordingNotes(_ id: String, text: String) {
        if !rows.contains(where: { $0.recording == id }) {
            rows.insert(Meeting(recording: id, timestamp: Int64(Date().timeIntervalSince1970),
                                summary: "", notes: "", transcript: ""), at: 0)
        }
        edit(id, field: \.notes, text: text)
    }

    func finishSaving() async {
        await withCheckedContinuation { continuation in
            queue.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }

    func edit(_ id: String, field: WritableKeyPath<Meeting, String>, text: String) {
        guard let index = rows.firstIndex(where: { $0.recording == id }) else { return }
        rows[index][keyPath: field] = text
        let row = rows[index], revision = UUID()
        pending[id] = revision
        queue.async { [home] in
            let saved = (try? saveMeetingText(database: home.appendingPathComponent("meetings.sqlite").path,
                                               recording: id, summary: row.summary, notes: row.notes)) != nil
            DispatchQueue.main.async {
                guard self.pending[id] == revision else { return }
                if saved {
                    self.pending[id] = nil
                    self.failed.remove(id)
                } else {
                    self.failed.insert(id)
                }
            }
        }
    }
}

struct MeetingsView: View {
    @ObservedObject var library: MeetingLibrary
    let providers: ProviderSettings
    let activeRecording: URL?
    let transcribing: Set<URL>
    @State private var query = ""
    @State private var selection: String?
    @State private var tab = "Summary"
    @State private var transcribedOnly = false
    @State private var review: Meeting?

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = library.rows.filter {
            $0.recording != activeRecording?.lastPathComponent &&
            (!transcribedOnly || !$0.transcript.isEmpty) && $0.matches(search)
        }
        VStack {
            if library.loadFailed {
                HStack {
                    Text("Couldn’t load the meeting library.")
                    Button("Retry") { library.reload() }
                }
                .notice(.error)
            }
            HStack(spacing: 14) {
                VStack(alignment: .leading) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(Palette.textMuted)
                        TextField("Search meetings", text: $query).textFieldStyle(.plain)
                    }
                    .padding(9).oatSurface()
                    Toggle("With transcript", isOn: $transcribedOnly)
                    List(rows, id: \.recording, selection: $selection) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.date).fontWeight(.medium)
                            Text([row.summary, row.notes, row.transcript].first { !$0.isEmpty } ?? "Recording")
                                .lineLimit(1).foregroundStyle(selection == row.id ? Palette.text : Palette.textMuted)
                        }
                        .padding(.vertical, 4)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .padding(5).oatSurface()
                }
                .frame(width: 210)
                Divider().overlay(Palette.border)
                if let row = rows.first(where: { $0.recording == selection }) ?? rows.first {
                    detail(row).id(row.recording)
                } else {
                    Text(search.isEmpty && !transcribedOnly ? "No meetings yet" : "No matching meetings")
                        .foregroundStyle(Palette.textMuted).frame(maxWidth: .infinity)
                }
            }
            .task(id: rows.map(\.recording)) {
                if !rows.contains(where: { $0.recording == selection }) { selection = rows.first?.recording }
            }
        }
        .task(id: [activeRecording] + transcribing.sorted { $0.path < $1.path }) { library.reload() }
        .sheet(item: $review) { row in
            SummaryReview(meeting: row, library: library, settings: providers)
        }
    }

    private func detail(_ row: Meeting) -> some View {
        let id = row.recording
        let folder = LocalModel.home.appendingPathComponent("Recordings/\(id)", isDirectory: true)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(row.date).font(.headline)
                Spacer()
                if tab == "Summary" {
                    Button("Generate Summary…") { review = row }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(row.transcript.isEmpty || transcribing.contains(folder))
                }
            }
            PlaybackView(folder: folder).id(transcribing.contains(folder))
            Picker("Meeting content", selection: $tab) {
                Text("Summary").tag("Summary")
                Text("Handwritten Notes").tag("Notes")
                Text("Raw Transcription").tag("Transcript")
            }
            .pickerStyle(.segmented).labelsHidden()
            if tab == "Transcript" {
                ScrollView {
                    Text(row.transcript.isEmpty ? (transcribing.contains(folder) ? "Transcribing…" : "No transcript yet.")
                         : row.transcript)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12).oatSurface()
            } else {
                let field: WritableKeyPath<Meeting, String> = tab == "Summary" ? \.summary : \.notes
                let text = Binding(get: { row[keyPath: field] },
                                   set: { library.edit(id, field: field, text: $0) })
                if tab == "Notes" {
                    MarkdownEditor(text: text)
                } else {
                    TextEditor(text: text).font(.body).accessibilityLabel(tab)
                        .scrollContentBackground(.hidden).padding(8).oatSurface()
                }
                if library.failed.contains(id) {
                    HStack {
                        Text("Changes couldn’t be saved.")
                        Button("Retry") { library.edit(id, field: field, text: row[keyPath: field]) }
                    }
                    .notice(.error)
                } else {
                    Text("Edits save automatically on this Mac.").font(.caption).foregroundStyle(Palette.textMuted)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
