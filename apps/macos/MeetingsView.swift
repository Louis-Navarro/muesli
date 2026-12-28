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
    @Published private(set) var transcribing = Set<String>()
    @Published private(set) var deleting = Set<String>()
    @Published private(set) var deletionError: String?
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

    func beginTranscription(_ id: String) -> Bool {
        guard !deleting.contains(id), !transcribing.contains(id) else { return false }
        transcribing.insert(id)
        return true
    }

    func endTranscription(_ id: String) {
        transcribing.remove(id)
    }

    func delete(_ ids: Set<String>) async {
        guard !ids.isEmpty, deleting.isEmpty else { return }
        guard ids.isDisjoint(with: transcribing) else {
            deletionError = "Wait for transcription to finish, then try deleting again."
            return
        }
        deletionError = nil
        deleting = ids
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [home] in
                let removed = Set(ids.filter { id in
                    (try? deleteMeeting(home: home.path, recording: id)) != nil
                })
                DispatchQueue.main.async {
                    self.rows.removeAll { removed.contains($0.id) }
                    self.failed.subtract(removed)
                    for id in removed { self.pending[id] = nil }
                    if removed != ids {
                        self.deletionError = "Couldn’t fully delete the selection. Check file permissions and try again."
                    }
                    self.deleting = []
                    continuation.resume()
                }
            }
        }
    }

    func finishSaving() async {
        await withCheckedContinuation { continuation in
            queue.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }

    func edit(_ id: String, field: WritableKeyPath<Meeting, String>, text: String) {
        guard !deleting.contains(id),
              let index = rows.firstIndex(where: { $0.recording == id }) else { return }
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
    @State private var query = ""
    @State private var selection = Set<String>()
    @State private var deleteConfirmation: Set<String>?
    @State private var tab = "Summary"
    @State private var transcribedOnly = false
    @State private var review: Meeting?

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = library.rows.filter {
            $0.recording != activeRecording?.lastPathComponent &&
            (!transcribedOnly || !$0.transcript.isEmpty) && $0.matches(search)
        }
        let visibleIDs = rows.map(\.id)
        let selected = selection.intersection(visibleIDs)
        let selectionIsTranscribing = !selected.isDisjoint(with: library.transcribing)
        let canDelete = !selected.isEmpty && library.deleting.isEmpty && !selectionIsTranscribing
        VStack {
            if library.loadFailed {
                HStack {
                    Text("Couldn’t load the meeting library.")
                    Button("Retry") { library.reload() }
                }
                .notice(.error)
            }
            if let error = library.deletionError {
                Text(error).notice(.error)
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
                                .lineLimit(1).foregroundStyle(selection.contains(row.id) ? Palette.text : Palette.textMuted)
                        }
                        .padding(.vertical, 4)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background {
                        MeetingDeleteKeys {
                            if canDelete { deleteConfirmation = selected }
                        }
                    }
                    .padding(5).oatSurface()
                }
                .frame(width: 210)
                Divider().overlay(Palette.border)
                VStack(alignment: .leading) {
                    if selected.count == 1, let row = rows.first(where: { selected.contains($0.id) }),
                       !library.deleting.contains(row.id) {
                        detail(row).id(row.id)
                    } else {
                        let placeholder = rows.isEmpty
                            ? (search.isEmpty && !transcribedOnly ? "No meetings yet" : "No matching meetings")
                            : (selected.isEmpty ? "Select a meeting" : "\(selected.count) meetings selected")
                        Text(library.deleting.isEmpty ? placeholder : "Deleting…")
                            .foregroundStyle(Palette.textMuted).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if !selected.isEmpty {
                        HStack {
                            if selected.count == 1 && tab != "Transcript" && library.failed.isDisjoint(with: selected) {
                                Text("Edits save automatically on this Mac.")
                                    .font(.caption).foregroundStyle(Palette.textMuted)
                            }
                            Spacer()
                            Button(selected.count == 1 ? "Delete Meeting…" : "Delete \(selected.count) Meetings…",
                                   role: .destructive) { deleteConfirmation = selected }
                                .disabled(!canDelete)
                                .help(selectionIsTranscribing ? "Wait for transcription to finish." : "Delete the selected meetings.")
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .task(id: visibleIDs) {
                selection.formIntersection(visibleIDs)
                if selection.isEmpty, let first = visibleIDs.first { selection = [first] }
            }
        }
        .task(id: library.transcribing) { library.reload() }
        .onChange(of: activeRecording) { _ in library.reload() }
        .alert("Permanently delete \(deleteConfirmation?.count == 1 ? "this meeting" : "\(deleteConfirmation?.count ?? 0) meetings")?",
               isPresented: Binding(get: { deleteConfirmation != nil },
                                    set: { if !$0 { deleteConfirmation = nil } }),
               presenting: deleteConfirmation) { ids in
            Button("Delete", role: .destructive) { Task { await library.delete(ids) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Recordings, transcripts, notes and summaries will be removed from this Mac. This can’t be undone.")
        }
        .sheet(item: $review) { row in
            SummaryReview(meeting: row, library: library, settings: providers)
        }
    }

    private func detail(_ row: Meeting) -> some View {
        let id = row.recording
        let folder = LocalModel.home.appendingPathComponent("Recordings/\(id)", isDirectory: true)
        let transcribing = library.transcribing.contains(id)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(row.date).font(.headline)
                Spacer()
                if tab == "Summary" {
                    Button("Generate Summary…") { review = row }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(row.transcript.isEmpty || transcribing)
                }
            }
            PlaybackView(folder: folder).id(transcribing)
            Picker("Meeting content", selection: $tab) {
                Text("Summary").tag("Summary")
                Text("Handwritten Notes").tag("Notes")
                Text("Raw Transcription").tag("Transcript")
            }
            .pickerStyle(.segmented).labelsHidden()
            if tab == "Transcript" {
                ScrollView {
                    Text(row.transcript.isEmpty ? (transcribing ? "Transcribing…" : "No transcript yet.")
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
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// SwiftUI's Delete command handles forward Delete but misses the Mac Backspace key.
private struct MeetingDeleteKeys: NSViewRepresentable {
    let delete: () -> Void

    final class Coordinator {
        var monitor: Any?
        var delete: (() -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view, weak coordinator] event in
            guard let characters = event.charactersIgnoringModifiers,
                  ["\u{7f}", "\u{8}", "\u{f728}"].contains(characters),
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  let view, let window = view.window, event.window === window,
                  let table = window.firstResponder as? NSTableView,
                  view.convert(view.bounds, to: nil).intersects(table.convert(table.visibleRect, to: nil))
            else { return event }
            if !event.isARepeat { coordinator?.delete?() }
            return nil
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.delete = delete
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}
