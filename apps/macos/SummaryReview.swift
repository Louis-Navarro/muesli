import SwiftUI

struct SummaryPreferences: View {
    @AppStorage("summaryPrompt") private var prompt = defaultSummaryPrompt()
    @AppStorage("summaryIP") private var ip = "127.0.0.1"
    @AppStorage("summaryPort") private var port = "11434"

    var body: some View {
        HStack {
            Text("Summary system prompt").font(.headline)
            Spacer()
            Button("Restore default") { prompt = defaultSummaryPrompt() }
        }
        TextEditor(text: $prompt).font(.body).accessibilityLabel("Summary system prompt")
            .scrollContentBackground(.hidden).padding(8).oatSurface()
        Text("This prompt accompanies every summary request. Keep credentials and private meeting details out of it.")
            .font(.callout).notice(.info)
        Divider().overlay(Palette.border)
        Text("Local server").font(.headline)
        HStack {
            Text("IPv4")
            TextField("127.0.0.1", text: $ip)
            Text("Port")
            TextField("11434", text: $port).frame(width: 80)
        }
        if let url = SummaryDestination.local.endpoint(ip: ip, port: port) {
            Text(url.absoluteString).textSelection(.enabled)
        } else {
            Text("Enter a loopback or private IPv4 address and a port from 1 to 65535.").notice(.error)
        }
        Text("Use an OpenAI-compatible server you trust. Local HTTP is unencrypted and sends no API key.")
            .font(.callout).notice(.warning)
    }
}

struct SummaryReview: View {
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var settings: ProviderSettings
    @Environment(\.dismiss) private var dismiss
    @AppStorage("selectedChatGPT") private var accountID = ""
    @AppStorage("summaryPrompt") private var prompt = defaultSummaryPrompt()
    @AppStorage("summaryIP") private var ip = "127.0.0.1"
    @AppStorage("summaryPort") private var port = "11434"
    @State private var destination: SummaryDestination?
    @State private var model = ""
    @State private var models = [PlanModel]()
    @State private var includeNotes = false
    @State private var result: String?
    @State private var failure: String?
    @State private var task: Task<Void, Never>?
    @State private var loadingModels = false

    private var account: ChatAccount? {
        settings.accounts.first { $0.id == accountID && $0.planEnabled }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(result == nil ? "Generate Summary" : "Review Summary").font(.title2.bold())
            Text(meeting.date).foregroundStyle(Palette.textMuted)
            if let result {
                ScrollView {
                    Text(verbatim: result).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10).oatSurface()
                if !meeting.summary.isEmpty { Text("Saving replaces the existing summary.").notice(.warning) }
            } else {
                controls.disabled(task != nil)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("System prompt").font(.headline)
                        Text(verbatim: prompt)
                        if includeNotes {
                            Text("Handwritten notes").font(.headline)
                            Text(verbatim: meeting.notes)
                        }
                        Text("Raw transcription").font(.headline)
                        Text(verbatim: meeting.transcript)
                    }
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10).oatSurface()
            }
            if let failure { Text(failure).notice(.error) }
            HStack {
                if task != nil {
                    ProgressView().controlSize(.small)
                    Text(loadingModels ? "Loading models…" : "Generating summary…")
                }
                Spacer()
                Button(result == nil ? "Cancel" : "Discard") { task?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let result {
                    Button(meeting.summary.isEmpty ? "Save Summary" : "Replace Summary") {
                        library.edit(meeting.recording, field: \.summary, text: result)
                        dismiss()
                    }.buttonStyle(PrimaryButtonStyle())
                } else if let destination, task == nil {
                    Button("Send & Generate") { generate(destination) }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  destination.endpoint(ip: ip, port: port) == nil || settings.busy)
                }
            }
        }
        .padding(22).frame(width: 620, height: 550)
        .muesliTheme()
        .onAppear { settings.load() }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private var controls: some View {
        Picker("Send to", selection: Binding(get: { destination }, set: { choice in
            destination = choice
            failure = nil
            models = []
            model = choice.flatMap { UserDefaults.standard.string(forKey: "summaryModel.\($0.title)") ?? $0.suggestedModel } ?? ""
            if choice == .chatGPT { model = "" }
        })) {
            Text("Choose a provider").tag(SummaryDestination?.none)
            if account != nil { Text("ChatGPT plan").tag(Optional(SummaryDestination.chatGPT)) }
            ForEach(APIProvider.allCases, id: \.self) { api in
                if settings.saved.contains(api) {
                    Text(SummaryDestination.api(api).title).tag(Optional(SummaryDestination.api(api)))
                }
            }
            Text("Local server").tag(Optional(SummaryDestination.local))
        }
        if let destination {
            if destination == .chatGPT, let account {
                HStack {
                    Text("Using ChatGPT plan · \(account.email ?? "Account") · \(account.id.suffix(8))")
                    Spacer()
                    Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                        .foregroundStyle(Palette.primary)
                }
                if models.isEmpty {
                    Button("Load ChatGPT models") { loadModels() }
                } else {
                    Picker("Model", selection: $model) {
                        ForEach(models, id: \.slug) { Text("\($0.display_name) · \($0.slug)").tag($0.slug) }
                    }
                }
            } else {
                HStack {
                    Text("Model ID")
                    TextField("Enter a model ID", text: $model)
                }
            }
            Toggle("Include handwritten notes", isOn: $includeNotes).disabled(meeting.notes.isEmpty)
            if let url = destination.endpoint(ip: ip, port: port) {
                Text("Send the prompt, transcript\(includeNotes ? " and notes" : " only") to \(url.absoluteString). No audio.").font(.callout)
                Text(destination == .local ? "Unencrypted HTTP. Only use a trusted server." :
                        destination == .api(.openRouter) ? "OpenRouter routes text to a model provider. Charges may apply." :
                        "Provider usage limits or charges may apply.")
                    .font(.callout).notice(.warning)
            } else {
                Text("Check your local server address in Advanced.").notice(.error)
            }
        } else {
            Text("Add API keys or select a ChatGPT account in Providers. Configure a local server in Advanced.")
                .notice(.info)
        }
    }

    private func loadModels() {
        loadingModels = true
        perform {
            guard let token = try await settings.credential(for: .chatGPT, accountID: accountID) else {
                throw SummaryFailure.credentials
            }
            models = try await PlanModel.list(token: token)
            model = models.first?.slug ?? ""
        }
    }

    private func generate(_ destination: SummaryDestination) {
        let request = SummaryRequest(destination: destination, ip: ip, port: port,
            model: model.trimmingCharacters(in: .whitespacesAndNewlines), prompt: prompt,
            transcript: meeting.transcript, notes: includeNotes ? meeting.notes : nil)
        perform {
            let credential = try await settings.credential(for: destination, accountID: accountID)
            let report = try await request.send(approved: true, credential: credential)
            try Task.checkCancellation()
            if destination != .chatGPT {
                UserDefaults.standard.set(request.model, forKey: "summaryModel.\(destination.title)")
            }
            result = report
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        failure = nil
        task = Task {
            defer { task = nil; loadingModels = false }
            do { try await operation() }
            catch is SignInFailure { failure = SummaryFailure.credentials.message }
            catch { failure = ((error as? SummaryFailure) ?? .unavailable).message }
        }
    }
}
