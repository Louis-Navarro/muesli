import SwiftUI

@MainActor
func stickyPanel(library: MeetingLibrary, id: String) -> NSPanel {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 320),
                        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    panel.title = "Meeting Notes"
    panel.appearance = NSAppearance(named: .aqua)
    panel.backgroundColor = NSColor(Palette.background)
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.minSize = NSSize(width: 300, height: 200)
    panel.center()
    panel.setFrameAutosaveName("MeetingNotes")
    let pin = { [weak panel] (enabled: Bool) in
        panel?.level = enabled ? .floating : .normal
        panel?.collectionBehavior = enabled ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
    }
    pin(UserDefaults.standard.bool(forKey: "pinMeetingNotes"))
    panel.contentView = NSHostingView(rootView: StickyNote(library: library, id: id, pin: pin))
    return panel
}

private struct StickyNote: View {
    @ObservedObject var library: MeetingLibrary
    let id: String
    let pin: (Bool) -> Void
    @AppStorage("pinMeetingNotes") private var pinned = false

    var body: some View {
        let notes = library.rows.first { $0.recording == id }?.notes ?? ""
        VStack(spacing: 8) {
            MarkdownEditor(text: Binding(get: { notes }, set: { library.editRecordingNotes(id, text: $0) }))
            HStack {
                if library.failed.contains(id) {
                    Text("Unsaved").notice(.error)
                    Button("Retry") { library.editRecordingNotes(id, text: notes) }
                } else {
                    Text("Autosaves locally").foregroundStyle(Palette.textMuted)
                }
                Spacer()
                Toggle(isOn: Binding(get: { pinned }, set: { pinned = $0; pin($0) })) {
                    Label("Always on top", systemImage: pinned ? "pin.fill" : "pin")
                }
                .toggleStyle(.button)
            }
            .font(.caption)
        }
        .padding(10)
        .muesliTheme()
    }
}

struct MarkdownEditor: View {
    @Binding var text: String
    @StateObject private var editor = MarkdownTextView()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                formatButton("bold", "Bold", "b")
                formatButton("italic", "Italic", "i")
                formatButton("list.bullet", "Bullet list", "l")
                formatButton("list.number", "Numbered list", "n")
            }
            NoteScrollView(editor: editor, text: $text)
                .padding(4).oatSurface()
        }
    }

    private func formatButton(_ icon: String, _ label: String, _ key: String) -> some View {
        Button { editor.format(key) } label: { Image(systemName: icon).frame(width: 18) }
            .accessibilityLabel(label)
            .help("\(label) (⌃\(key.uppercased()) or ⌘\(key.uppercased()))")
    }
}

private struct NoteScrollView: NSViewRepresentable {
    let editor: MarkdownTextView
    @Binding var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        editor.drawsBackground = false
        editor.textColor = NSColor(Palette.text)
        editor.insertionPointColor = NSColor(Palette.primary)
        editor.isRichText = false
        editor.font = .systemFont(ofSize: 14)
        editor.allowsUndo = true
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.textContainerInset = NSSize(width: 6, height: 8)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel("Meeting notes")
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let binding = $text
        editor.onEdit = { binding.wrappedValue = $0 }
        if editor.string != text {
            editor.string = text
            editor.render()
        }
    }
}

@MainActor
final class MarkdownTextView: NSTextView, ObservableObject {
    var onEdit: ((String) -> Void)?

    override func didChangeText() {
        super.didChangeText()
        if !hasMarkedText() { render() }
        onEdit?(string)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleShortcut(event) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !handleShortcut(event) { super.keyDown(with: event) }
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if window?.firstResponder === self, flags == .control || flags == .command,
           let key = event.charactersIgnoringModifiers, ["b", "i", "l", "n"].contains(key) {
            format(key)
            return true
        }
        return false
    }

    func format(_ key: String) {
        window?.makeFirstResponder(self)
        let source = string as NSString
        var range = selectedRange()
        let replacement: String
        let selection: NSRange
        if key == "b" || key == "i" {
            let mark = key == "b" ? "**" : "_"
            let size = mark.count
            let body = source.substring(with: range)
            let surrounded = NSRange(location: range.location - size, length: range.length + size * 2)
            if range.location >= size, NSMaxRange(surrounded) <= source.length,
               source.substring(with: surrounded) == mark + body + mark {
                range = surrounded
                replacement = body
                selection = NSRange(location: range.location, length: range.length - 2 * size)
            } else {
                replacement = mark + body + mark
                selection = NSRange(location: range.location + size, length: range.length)
            }
        } else {
            let caret = range.length == 0
            range = source.lineRange(for: range)
            if range.length > 0 && source.character(at: NSMaxRange(range) - 1) == 10 { range.length -= 1 }
            let lines = source.substring(with: range).components(separatedBy: "\n")
            let numbered = key == "n"
            let remove = lines.allSatisfy { $0.range(of: numbered ? #"^\d+\. "# : #"^[-*] "#,
                                                     options: .regularExpression) != nil }
            replacement = lines.enumerated().map { index, line in
                let body = line.replacingOccurrences(of: #"^(?:[-*]|\d+\.) "#, with: "", options: .regularExpression)
                return remove ? body : (numbered ? "\(index + 1). " : "- ") + body
            }.joined(separator: "\n")
            let length = replacement.utf16.count
            selection = NSRange(location: range.location + (caret ? length : 0), length: caret ? 0 : length)
        }
        insertText(replacement, replacementRange: range)
        setSelectedRange(selection)
    }

    override func insertNewline(_ sender: Any?) {
        let range = selectedRange()
        let source = string as NSString
        let start = source.lineRange(for: range).location
        let line = source.substring(with: NSRange(location: start, length: range.location - start))
        guard range.length == 0, let prefix = line.range(of: #"^(?:[-*]|\d+\.) "#, options: .regularExpression)
        else { return super.insertNewline(sender) }
        let marker = String(line[prefix])
        if marker == line {
            insertText("", replacementRange: NSRange(location: start, length: marker.utf16.count))
        } else {
            let next = Int(marker.dropLast(2)).flatMap { $0 < Int.max ? "\($0 + 1). " : nil }
            insertText("\n" + (next ?? marker), replacementRange: range)
        }
    }

    // Keep the Markdown source editable; styling never changes the saved text.
    func render() {
        guard let storage = textStorage else { return }
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14),
                                                   .foregroundColor: NSColor(Palette.text)]
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(base, range: full)
        for (regex, font) in Self.styles {
            for match in regex.matches(in: string, range: full) {
                storage.addAttribute(.font, value: font, range: match.range)
                storage.addAttribute(.foregroundColor, value: NSColor(Palette.textMuted), range: match.range(at: 1))
                if match.numberOfRanges == 3 {
                    storage.addAttribute(.foregroundColor, value: NSColor(Palette.textMuted), range: match.range(at: 2))
                }
            }
        }
        storage.endEditing()
        typingAttributes = base
    }

    private static let styles: [(NSRegularExpression, NSFont)] = [
        (try! NSRegularExpression(pattern: #"(?m)^(#{1,3} )[^ \n].*"#), .boldSystemFont(ofSize: 18)),
        (try! NSRegularExpression(pattern: #"(?m)^([-*] |\d+\. )"#), .boldSystemFont(ofSize: 14)),
        (try! NSRegularExpression(pattern: #"(\*\*)[^*\n]+(\*\*)"#), .boldSystemFont(ofSize: 14)),
        (try! NSRegularExpression(pattern: #"(_)[^_\n]+(_)"#),
         NSFontManager.shared.convert(.systemFont(ofSize: 14), toHaveTrait: .italicFontMask))
    ]
}
