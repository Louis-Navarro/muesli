import SwiftUI

struct PreferencesView: View {
    let version: String
    @AppStorage("localTranscriptionModel") private var model = "Whisper"
    @State private var search = ""
    @State private var showAbout = false

    private let pink = Color(red: 0.96, green: 0.42, blue: 0.63)
    private let models = ["Whisper", "Parakeet Ultra", "Cohere Transcribe 2 Nano"]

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
                    sidebarButton("Models", icon: "cpu", about: false)
                    sidebarButton("About", icon: "info.circle", about: true)
                    Spacer()
                }
                .padding(8)
                .frame(width: 150)
                Divider()
                VStack(alignment: .leading, spacing: 16) {
                    Text(showAbout ? "About" : "Models")
                        .font(.title2.weight(.semibold))
                    if showAbout {
                        Text("Muesli \(version)").font(.headline)
                        Text("A local-first meeting notebook for macOS. Record your microphone and system audio in separate tracks on this Mac.")
                        Text("Apache License 2.0").foregroundStyle(.secondary)
                    } else {
                        modelList
                        Text("Your choice is saved on this Mac. Transcription isn’t available yet.")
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
                        ForEach(models, id: \.self) { Text($0).tag(key($0)) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(models.first { key($0) == model } ?? model)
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
        .frame(width: 716, height: 440)
        .background(Color(white: 0.15))
        .tint(pink)
        .preferredColorScheme(.dark)
    }

    private func sidebarButton(_ title: String, icon: String, about: Bool) -> some View {
        let selected = showAbout == about
        return Button { showAbout = about } label: {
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

    // Keep the original preference spelling when displaying Nano with title case.
    private func key(_ name: String) -> String {
        name == "Cohere Transcribe 2 Nano" ? "Cohere Transcribe 2 nano" : name
    }

    private var modelList: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = models.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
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
                Text("PROCESSING")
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
            ForEach(matches, id: \.self) { name in
                let selected = model == key(name)
                Button { model = key(name) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18))
                            .foregroundStyle(selected ? pink : .secondary)
                        Text(name).fontWeight(.semibold)
                        if name == "Whisper" {
                            Text("Default").font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .overlay(Capsule().stroke(.secondary.opacity(0.5)))
                        }
                        Spacer()
                        Label("On device", systemImage: "desktopcomputer")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 56)
                    .background(selected ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .padding(.horizontal, 7)
            }
            Spacer(minLength: 8)
        }
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.1)))
    }
}
