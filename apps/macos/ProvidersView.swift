import SwiftUI
import Security

enum APIProvider: String, CaseIterable {
    case openRouter = "OpenRouter", grok = "Grok (xAI)", gemini = "Gemini", anthropic = "Anthropic", openAI = "OpenAI"

    func key(_ input: String) -> Data? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return Data(value.utf8)
    }
}

actor ProviderKeychain {
    private let service: String
    init(service: String = "ltnj.muesli.local.providers") { self.service = service }

    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: name, kSecAttrSynchronizable as String: false]
    }

    func read(_ name: String) throws -> Data? {
        var attributes = query(name)
        attributes[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw SignInFailure.keychain }
        return data
    }

    func write(_ data: Data?, to name: String) throws {
        var attributes = query(name)
        guard let data else {
            let status = SecItemDelete(attributes as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw SignInFailure.keychain }
            return
        }
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(attributes as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SignInFailure.keychain }
    }
}

@MainActor
final class ProviderSettings: ObservableObject {
    private let store: ProviderKeychain
    init(store: ProviderKeychain = ProviderKeychain()) { self.store = store }
    @Published var accounts = [ChatAccount]()
    @Published var saved = Set<APIProvider>()
    @Published var message: String?
    @Published var busy = false
    @Published var login: Task<ChatAccount, Error>?
    @Published var welcome = false
    @Published var loaded = false
    @AppStorage("chatGPTHost") private var host = ""
    @AppStorage("welcomedChatGPT") private var welcomed = false
    private let registrations = "ChatGPT"

    func run(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch SignInFailure.keychain { message = "Keychain access failed. Unlock it and try again." }
            catch SignInFailure.declined { message = "Sign-in declined. No account changed." }
            catch SignInFailure.timeout { message = "Sign-in timed out. Please try again." }
            catch SignInFailure.identity { message = "Couldn’t verify the ChatGPT account. Sign in again." }
            catch { message = "Couldn’t complete setup. Check your connection and try again." }
        }
    }

    func load() {
        guard !loaded else { return }
        run { [self] in
            if let data = try await store.read(registrations) {
                accounts = try JSONDecoder().decode([ChatAccount].self, from: data)
            }
            for provider in APIProvider.allCases {
                if try await store.read(provider.rawValue) != nil { saved.insert(provider) }
            }
            loaded = true
        }
    }

    func save(_ data: Data?, provider: APIProvider) {
        run { [self] in
            try await store.write(data, to: provider.rawValue)
            if data == nil { saved.remove(provider) } else { saved.insert(provider) }
        }
    }

    private func persist(_ account: ChatAccount) async throws {
        var updated = accounts.filter { $0.id != account.id }
        updated.append(account)
        try await store.write(JSONEncoder().encode(updated), to: registrations)
        accounts = updated
    }

    func credential(for destination: SummaryDestination, accountID: String,
                    session: URLSession = AuthTransport.session) async throws -> String? {
        switch destination {
        case .local: return nil
        case .api(let provider):
            guard let data = try await store.read(provider.rawValue),
                  let key = String(data: data, encoding: .utf8) else { throw SummaryFailure.credentials }
            return key
        case .chatGPT:
            guard !busy, let account = accounts.first(where: { $0.id == accountID }),
                  account.planEnabled, let tokens = account.tokens else { throw SummaryFailure.credentials }
            if account.savedAt.addingTimeInterval(Double(tokens.expires_in)) > Date().addingTimeInterval(60) {
                return tokens.access_token
            }
            guard let refresh = tokens.refresh_token, !refresh.isEmpty else { throw SummaryFailure.credentials }
            busy = true
            defer { busy = false }
            // Finish persisting rotated credentials even if the user cancels the summary.
            return try await Task { [self] in
                struct Renewal: Decodable {
                    let access_token, refresh_token, token_type: String
                    let scope: String?
                    let expires_in: Int
                }
                let data = try await ChatSignIn.request(session, path: "/api/accounts/oauth/token", form: [
                    "grant_type": "refresh_token", "client_id": account.id, "refresh_token": refresh,
                    "resource": ChatSignIn.resource
                ])
                let renewal = try JSONDecoder().decode(Renewal.self, from: data)
                guard renewal.token_type.lowercased() == "bearer", renewal.expires_in > 0,
                      !renewal.access_token.isEmpty, !renewal.refresh_token.isEmpty else { throw SummaryFailure.credentials }
                let updated = ChatAccount.Tokens(id_token: tokens.id_token, access_token: renewal.access_token,
                    scope: renewal.scope ?? tokens.scope, token_type: renewal.token_type,
                    refresh_token: renewal.refresh_token, expires_in: renewal.expires_in)
                let renewed = ChatAccount(id: account.id, subject: account.subject, email: account.email,
                                          tokens: updated, savedAt: Date())
                try await persist(renewed)
                guard renewed.planEnabled else { throw SummaryFailure.permission }
                return updated.access_token
            }.value
        }
    }

    func signIn(_ previous: ChatAccount?, selected: Binding<String>) {
        run { [self] in
            if host.isEmpty { host = "urn:uuid:\(UUID().uuidString.lowercased())" }
            let attempt = ChatSignIn(host: host, previous: previous)
            let task = Task { try await attempt.signIn() }
            login = task
            defer { login = nil; NSApp.activate(ignoringOtherApps: true) }
            do {
                let account = try await task.value
                guard login?.isCancelled == false else { return }
                if previous == nil && accounts.contains(where: { $0.id == account.id }) {
                    throw SignInFailure.identity
                }
                login = nil
                try await persist(account)
                selected.wrappedValue = account.id
                if !account.planEnabled {
                    message = "Signed in without plan access. Continue again to request permission."
                } else if !welcomed { welcome = true; welcomed = true }
            } catch {
                if login?.isCancelled != true { throw error }
            }
        }
    }

    func signOut(_ account: ChatAccount) {
        guard let tokens = account.tokens else { return }
        run { [self] in
            var revoked = false
            if let refresh = tokens.refresh_token, !refresh.isEmpty {
                revoked = (try? await ChatSignIn.request(AuthTransport.session, path: "/api/accounts/oauth/revoke",
                    form: ["token": refresh, "token_type_hint": "refresh_token", "client_id": account.id])) != nil
            }
            var signedOut = account
            signedOut.tokens = nil
            try await persist(signedOut)
            if !revoked { message = "Signed out on this Mac. Revocation unconfirmed; disconnect in ChatGPT settings." }
        }
    }
}

struct ProvidersView: View {
    @ObservedObject var settings: ProviderSettings
    @AppStorage("selectedChatGPT") private var selected = ""
    @State private var provider = APIProvider.openRouter
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Generate summaries in Meetings. Each submission requires your approval.").notice(.info)
            if settings.loaded {
                VStack(alignment: .leading, spacing: 12) {
                    Text("API keys").font(.headline)
                    HStack {
                        Picker("Provider", selection: Binding(get: { provider }, set: { key = ""; provider = $0 })) {
                            ForEach(APIProvider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.frame(width: 235)
                        if settings.saved.contains(provider) {
                            Text("Saved in Keychain").font(.caption).notice(.success)
                            Button("Remove") { settings.save(nil, provider: provider); key = "" }
                        }
                    }
                    HStack {
                        SecureField("API key", text: $key)
                        Button(settings.saved.contains(provider) ? "Replace key" : "Save key") {
                            if let data = provider.key(key) { settings.save(data, provider: provider); key = "" }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(provider.key(key) == nil)
                    }
                    Text("Keys are stored in Keychain and used only with their provider. API charges may apply.").font(.caption)
                    Divider().overlay(Palette.border)
                    Text("ChatGPT plan").font(.headline)
                    Text("Eligible Plus or Pro accounts can authorize plan usage or credits separately from OpenAI API billing.")
                        .fixedSize(horizontal: false, vertical: true)
                    if !settings.accounts.isEmpty {
                        Picker("Account", selection: $selected) {
                            Text("Add account or workspace").tag("")
                            ForEach(settings.accounts) { account in
                                Text("\(account.email ?? "ChatGPT") · \(account.id.suffix(8)) · \(account.status)")
                                    .tag(account.id)
                            }
                        }
                    }
                    HStack {
                        let account = settings.accounts.first { $0.id == selected }
                        Button("Continue with ChatGPT") { settings.signIn(account, selected: $selected) }
                            .buttonStyle(PrimaryButtonStyle())
                        if let account, account.tokens != nil {
                            Button("Sign out") { settings.signOut(account) }
                        }
                        Spacer()
                        Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                            .foregroundStyle(Palette.primary)
                    }
                }
                .padding(14).oatSurface()
                .disabled(settings.busy)
            } else if !settings.busy {
                Button("Retry Keychain access") { settings.load() }
            }
            if settings.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    if let login = settings.login {
                        Text("Complete sign-in in your browser.")
                        Button("Cancel") { login.cancel() }
                    }
                }
            }
            if let message = settings.message { Text(message).fixedSize(horizontal: false, vertical: true).notice(.warning) }
        }
        .onAppear { settings.load() }
        .onDisappear { key = ""; settings.login?.cancel() }
        .alert("ChatGPT plan authorized", isPresented: $settings.welcome) {
            Button("Got it") {}
        } message: {
            Text("Eligible requests you approve will use your ChatGPT plan or credits. Manage usage in ChatGPT settings.")
        }
    }
}
