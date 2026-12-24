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

    private let models = LocalModel.all

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 6) {
                    Wordmark().padding(.vertical, 10)
                    Divider().overlay(Palette.border).padding(.bottom, 4)
                    sidebarButton("Meetings", icon: "waveform")
                    sidebarButton("Models", icon: "cpu")
                    sidebarButton("Providers", icon: "key")
                    sidebarButton("Advanced", icon: "slider.horizontal.3")
                    sidebarButton("About", icon: "info.circle")
                    Spacer()
                }
                .padding(8)
                .frame(width: 150)
                .background(Palette.surface)
                Divider().overlay(Palette.border)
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
                        Text("Apache License 2.0").foregroundStyle(Palette.textMuted)
                        Button("Third-party licenses") {
                            if let url = Bundle.main.url(forResource: "Notices", withExtension: "txt") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        Text("Q8 models converted by Handy").font(.headline)
                        ForEach(models) { item in
                            Link(destination: item.source) {
                                Label(item.title, systemImage: "arrow.up.right.square")
                            }
                            .foregroundStyle(Palette.primary)
                        }
                    } else {
                        modelList
                        Text(downloads.failure ?? "Download from Hugging Face, then select a model. Audio stays on this Mac.")
                            .font(.callout).notice(downloads.failure == nil ? .info : .error)
                    }
                    Spacer(minLength: 0)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().overlay(Palette.border)
            HStack(spacing: 7) {
                Image(systemName: "cpu").foregroundStyle(Palette.primary)
                Menu {
                    Picker("Local model", selection: $model) {
                        ForEach(models.filter { downloads.installed.contains($0) }) { Text($0.title).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(models.first { $0.id == model }?.title ?? model)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Selected model: \(model)")
                Spacer()
                Text("Muesli \(version)").foregroundStyle(Palette.textMuted)
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(Palette.surface)
        }
        .frame(width: section == "Meetings" ? 940 : 716, height: ["Meetings", "Providers", "Advanced"].contains(section) ? 600 : 460)
        .muesliTheme()
    }

    private func sidebarButton(_ title: String, icon: String) -> some View {
        let selected = section == title
        return Button { section = title } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 16)).frame(width: 22)
                    .foregroundStyle(selected ? Palette.text : Palette.primary)
                Text(title).fontWeight(selected ? .semibold : .regular)
                Spacer()
            }
            .padding(10)
            .background(selected ? Palette.secondary : .clear, in: RoundedRectangle(cornerRadius: 8))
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
            Text("Installed").font(.callout).notice(.success)
        } else {
            Button("Download") { downloads.download(item) }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(downloads.downloading != nil)
                .accessibilityLabel("Download \(item.title)")
        }
    }

    private var modelList: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = models.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.textMuted)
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
            Divider().overlay(Palette.border)
            HStack {
                Text("LOCAL MODELS")
                Spacer()
                Text("ON THIS MAC")
            }
            .font(.caption.weight(.medium))
            .tracking(0.5)
            .foregroundStyle(Palette.textMuted)
            .padding(.leading, 48)
            .padding(.trailing, 22)
            .frame(height: 34)
            if matches.isEmpty {
                Text("No matching models").foregroundStyle(Palette.textMuted).padding()
            }
            ForEach(matches) { item in
                let selected = model == item.id
                HStack {
                    Button { model = item.id } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18))
                                .foregroundStyle(selected ? Palette.primary : Palette.textMuted)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).fontWeight(.semibold)
                                Text(item.id == "Whisper" ? "Base · Multilingual · Default" : "Multilingual")
                                    .font(.callout).foregroundStyle(Palette.textMuted)
                            }
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                                .font(.callout).foregroundStyle(Palette.textMuted)
                        }
                        .frame(height: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!downloads.installed.contains(item))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    downloadButton(item)
                }
                .padding(.horizontal, 14)
                .background(selected ? Palette.background : .clear, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 7)
            }
            Spacer(minLength: 8)
        }
        .oatSurface()
    }
}
