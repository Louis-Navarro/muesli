import SwiftUI

struct PreferencesView: View {
    let version: String
    @ObservedObject var downloads: ModelDownloads
    let activeRecording: URL?
    let transcribing: Set<URL>
    @ObservedObject var library: MeetingLibrary
    @StateObject private var providers = ProviderSettings()
    @AppStorage("localTranscriptionModel") private var model = "Whisper"
    @State private var search = ""
    @State private var section = "Models"

    private let pink = Color(red: 0.96, green: 0.42, blue: 0.63)
    private let models = LocalModel.all

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 6) {
                    Text("muesli")
                        .font(.system(size: 36, weight: .black, design: .rounded))
                        .tracking(-1.5)
                        .foregroundStyle(pink)
                        .padding(.vertical, 8)
                    Divider().padding(.bottom, 4)
                    sidebarButton("Meetings", icon: "waveform")
                    sidebarButton("Models", icon: "cpu")
                    sidebarButton("Providers", icon: "key")
                    sidebarButton("Advanced", icon: "slider.horizontal.3")
                    sidebarButton("About", icon: "info.circle")
                    Spacer()
                }
                .padding(8)
                .frame(width: 150)
                Divider()
                VStack(alignment: .leading, spacing: 16) {
                    Text(section)
                        .font(.title2.weight(.semibold))
                    if section == "Meetings" {
                        MeetingsView(library: library, providers: providers, activeRecording: activeRecording, transcribing: transcribing)
                    } else if section == "Providers" {
                        ProvidersView(settings: providers)
                    } else if section == "Advanced" {
                        SummaryPreferences()
                    } else if section == "About" {
                        Text("Muesli \(version)").font(.headline)
                        Text("A local-first meeting notebook for macOS. Record your microphone and system audio in separate tracks on this Mac.")
                        Text("Apache License 2.0").foregroundStyle(.secondary)
                        Button("Third-party licenses") {
                            if let url = Bundle.main.url(forResource: "Notices", withExtension: "txt") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        Text("Q8 models converted by Handy").font(.headline)
                        ForEach(models) { item in
                            Link(item.title, destination: item.source)
                        }
                    } else {
                        modelList
                        Text(downloads.failure ?? "Download from Hugging Face, then select a model. Audio stays on this Mac.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 7) {
                Circle().fill(pink).frame(width: 7, height: 7)
                Menu {
                    Picker("Local model", selection: $model) {
                        ForEach(models) { Text($0.title).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(models.first { $0.id == model }?.title ?? model)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Selected model: \(model)")
                Spacer()
                Text("Muesli \(version)")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(height: 36)
        }
        .frame(width: section == "Meetings" ? 940 : 716, height: ["Meetings", "Providers", "Advanced"].contains(section) ? 600 : 460)
        .background(Color(white: 0.15))
        .tint(pink)
        .preferredColorScheme(.dark)
    }

    private func sidebarButton(_ title: String, icon: String) -> some View {
        let selected = section == title
        return Button { section = title } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 18)).frame(width: 22)
                Text(title)
                Spacer()
            }
            .padding(10)
            .background(selected ? pink.opacity(0.78) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func downloadButton(_ item: LocalModel) -> some View {
        if downloads.downloading == item {
            ProgressView(downloads.progress).labelsHidden().frame(width: 65)
            Button("Cancel") { downloads.cancel() }
        } else if downloads.installed.contains(item) {
            Label("Installed", systemImage: "checkmark").foregroundStyle(.secondary)
        } else {
            Button("Download") { downloads.download(item) }
                .disabled(downloads.downloading != nil)
                .accessibilityLabel("Download \(item.title)")
        }
    }

    private var modelList: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = models.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search models", text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 46)
            Divider()
            HStack {
                Text("LOCAL MODELS")
                Spacer()
                Text("ON THIS MAC")
            }
            .font(.caption.weight(.medium))
            .tracking(0.5)
            .foregroundStyle(.secondary)
            .padding(.leading, 48)
            .padding(.trailing, 22)
            .frame(height: 34)
            if matches.isEmpty {
                Text("No matching models").foregroundStyle(.secondary).padding()
            }
            ForEach(matches) { item in
                let selected = model == item.id
                HStack {
                    Button { model = item.id } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18))
                                .foregroundStyle(selected ? pink : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).fontWeight(.semibold)
                                Text(item.id == "Whisper" ? "Base · Multilingual · Default" : "Multilingual")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(height: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    downloadButton(item)
                }
                .padding(.horizontal, 14)
                .background(selected ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 7)
            }
            Spacer(minLength: 8)
        }
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.1)))
    }
}
