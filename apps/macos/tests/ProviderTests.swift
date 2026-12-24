import Foundation
import Security

private final class FakeAuth: URLProtocol {
    static var responses = [String: Data]()
    static var paths = [String]()
    static var modelRequests = [URLRequest]()
    static var status = 200
    static var offline = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        if url.host != "auth.openai.com" { Self.modelRequests.append(request) }
        Self.paths.append(url.path)
        if Self.offline {
            client!.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Self.responses[url.path]!)
        client!.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
struct ProviderTests {
    static func main() async throws {
        let api = APIProvider.openAI
        precondition(api.key("\n ") == nil && api.key("a\nb") == nil && api.key(" key ") == Data("key".utf8))
        if CommandLine.arguments.contains("--keychain") {
            let store = ProviderKeychain(service: "ltnj.muesli.local.test.\(UUID())")
            try await store.write(api.key("synthetic"), to: api.rawValue)
            try await store.write(api.key("replacement"), to: api.rawValue)
            let saved = try await store.read(api.rawValue)
            let other = try await store.read(APIProvider.grok.rawValue)
            try await store.write(nil, to: api.rawValue)
            let removed = try await store.read(api.rawValue)
            precondition(saved == api.key("replacement") && other == nil && removed == nil)
            print("Isolated Keychain save, replace and delete passed")
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeAuth.self]
        let session = URLSession(configuration: config)
        let attempt = ChatSignIn(host: "urn:uuid:\(UUID())", previous: nil)
        let redirect = "http://127.0.0.1:1234/auth/callback"
        for query in ["state=other&code=x", "state=\(attempt.state)&error=access_denied",
                      "state=\(attempt.state)&code=x&client_id=dynamic_agent_client"] {
            do {
                _ = try await attempt.exchange(URL(string: "\(redirect)?\(query)")!, redirect: redirect, session: session)
                preconditionFailure("Invalid or declined callback accepted")
            } catch is SignInFailure {}
        }
        precondition(FakeAuth.paths.isEmpty)

        let options: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                      kSecAttrKeySizeInBits as String: 2048]
        let key = SecKeyCreateRandomKey(options as CFDictionary, nil)!
        let publicBytes = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        // The generated 2048-bit public key ends with the modulus and DER exponent 65537.
        precondition(publicBytes.suffix(5) == Data([2, 3, 1, 0, 1]))
        let n = Data(publicBytes.dropLast(5).suffix(256)).base64URL
        let jwks = Data(#"{"keys":[{"kid":"test","kty":"RSA","n":"\#(n)","e":"AQAB"}]}"#.utf8)
        let header = Data(#"{"kid":"test","alg":"RS256"}"#.utf8).base64URL
        let payload = Data(#"{"iss":"https://auth.openai.com","sub":"test","aud":"client","nonce":"\#(attempt.nonce)","exp":4102444800}"#.utf8).base64URL
        let message = "\(header).\(payload)"
        let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(message.utf8) as CFData, nil)! as Data
        let token = message + "." + signature.base64URL
        precondition((try? attempt.validate(token, client: "wrong", keys: jwks)) == nil)
        precondition((try? attempt.validate(message + ".AAAA", client: "client", keys: jwks)) == nil)
        let other = ChatSignIn(host: attempt.host, previous: nil)
        precondition((try? other.validate(token, client: "client", keys: jwks)) == nil)
        let tokenPath = "/api/accounts/oauth/token"
        let keysPath = "/.well-known/jwks.json"
        func response(_ scope: String) throws -> Data {
            try JSONEncoder().encode(ChatAccount.Tokens(id_token: token, access_token: "fixture",
                scope: scope, token_type: "Bearer", refresh_token: "fixture", expires_in: 3600))
        }
        FakeAuth.responses[tokenPath] = try response("openid")
        FakeAuth.responses[keysPath] = jwks
        let callback = URL(string: "\(redirect)?state=\(attempt.state)&code=x&client_id=client")!
        let identityOnly = try await attempt.exchange(callback, redirect: redirect, session: session)
        precondition(!identityOnly.planEnabled)
        FakeAuth.paths = []
        FakeAuth.responses[tokenPath] = try response("resource.invoke chatgpt.tokens.use.direct")
        let account = try await attempt.signIn(open: { url in
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            func value(_ name: String) -> String { fields.first { $0.name == name }!.value! }
            precondition(value("client_id") == "dynamic_agent_client" && value("code_challenge_method") == "S256")
            let callback = URL(string: value("redirect_uri") + "?state=\(value("state"))&code=x&client_id=client")!
            precondition(callback.host == "127.0.0.1")
            Task {
                let result = try? await URLSession.shared.data(from: callback)
                precondition(result != nil)
            }
            return true
        }, session: session)
        precondition(account.subject == "test" && account.planEnabled && FakeAuth.paths == [tokenPath, keysPath])
        let returning = ChatSignIn(host: attempt.host, previous: account)
        let url = returning.authorizationURL(redirect: redirect).absoluteString
        precondition(url.contains("client_id=client") && !url.contains("agent_name_hint"))
        let cancellation = Task { try await returning.signIn(open: { _ in true }, session: session) }
        cancellation.cancel()
        do {
            _ = try await cancellation.value
            preconditionFailure("Cancellation ignored")
        } catch is CancellationError {}
        precondition(FakeAuth.paths == [tokenPath, keysPath])
        print("Loopback sign-in, identity, scope, refusal and cancellation checks passed")
        try await summaries(session: session, account: account)
    }

    @MainActor static func summaries(session: URLSession, account: ChatAccount) async throws {
        if CommandLine.arguments.contains("--keychain") {
            let store = ProviderKeychain(service: "ltnj.muesli.local.test.\(UUID())")
            let settings = ProviderSettings(store: store)
            settings.accounts = [ChatAccount(id: account.id, subject: account.subject, email: nil,
                                              tokens: account.tokens, savedAt: .distantPast)]
            FakeAuth.responses["/api/accounts/oauth/token"] = Data(#"{"access_token":"new","refresh_token":"rotated","expires_in":3600,"token_type":"Bearer"}"#.utf8)
            let refreshed = try await settings.credential(for: .chatGPT, accountID: account.id, session: session)
            let saved = try await store.read("ChatGPT")
            try await store.write(nil, to: "ChatGPT")
            let accounts = try JSONDecoder().decode([ChatAccount].self, from: saved!)
            precondition(refreshed == "new" && accounts.first?.tokens?.refresh_token == "rotated")
            print("Rotated plan credentials persisted")
        }
        for ip in ["example.org", "8.8.8.8", "127.0.0.1@external", "172.32.0.1", "192.168.01.2"] {
            precondition(SummaryDestination.local.endpoint(ip: ip, port: "80") == nil)
        }
        let request = SummaryRequest(destination: .local, ip: "127.0.0.1", port: "11434",
                                     model: "test", prompt: "guide", transcript: "fixture", notes: nil)
        do {
            _ = try await request.send(approved: false, credential: nil, session: session)
            preconditionFailure("Declined request sent")
        } catch is CancellationError {}
        precondition(FakeAuth.modelRequests.isEmpty)
        FakeAuth.responses["/v1/models"] = Data(#"{"models":[{"slug":"a","display_name":"A","visibility":"list"},{"slug":"b","display_name":"B","visibility":"hide"}]}"#.utf8)
        let models = try await PlanModel.list(token: "fixture", session: session)
        precondition(models.map(\.slug) == ["a"])
        let destinations: [SummaryDestination] = [.local, .chatGPT] + APIProvider.allCases.map(SummaryDestination.api)
        for destination in destinations {
            let url = destination.endpoint(ip: "192.168.1.2", port: "11434")!
            let response: String
            switch destination.format {
            case .responses:
                response = """
                data: {"type":"response.output_text.delta","delta":"partial"}

                data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"report"}]}]}}

                """
            case .anthropic: response = #"{"stop_reason":"end_turn","content":[{"type":"text","text":"report"}]}"#
            default: response = #"{"choices":[{"finish_reason":"stop","message":{"content":"report"}}]}"#
            }
            FakeAuth.responses[url.path] = Data(response.utf8)
            let input = SummaryRequest(destination: destination, ip: "192.168.1.2", port: "11434",
                model: "test", prompt: "instructions", transcript: "fixture", notes: destination == .local ? nil : "personal")
            let report = try await input.send(approved: true, credential: "synthetic", session: session)
            let sent = FakeAuth.modelRequests.last!
            precondition(report == "report" && sent.url == url && sent.httpMethod == "POST")
            let authorization = sent.value(forHTTPHeaderField: "Authorization")
            let key = sent.value(forHTTPHeaderField: "x-api-key")
            if destination == .local { precondition(authorization == nil && key == nil) }
            else if destination == .api(.anthropic) { precondition(key == "synthetic" && authorization == nil) }
            else { precondition(authorization == "Bearer synthetic" && key == nil) }
            let body = summaryPayload(format: destination.format, model: input.model, prompt: input.prompt,
                                      transcript: input.transcript, notes: input.notes)
            let text = String(decoding: body, as: UTF8.self)
            precondition(text.contains("fixture") && text.contains("personal") == (destination != .local))
            precondition(!text.contains("synthetic") && !text.contains("\"tools\""))
        }
        let count = FakeAuth.modelRequests.count
        FakeAuth.status = 429
        do {
            _ = try await request.send(approved: true, credential: nil, session: session)
            preconditionFailure("Rate limit ignored")
        } catch SummaryFailure.limit {}
        precondition(FakeAuth.modelRequests.count == count + 1)
        FakeAuth.offline = true
        do {
            _ = try await request.send(approved: true, credential: nil, session: session)
            preconditionFailure("Offline request returned a summary")
        } catch let error as URLError { precondition(error.code == .notConnectedToInternet) }
        precondition(FakeAuth.modelRequests.count == count + 2)
        print("All summary destinations, consent, model catalog, offline and rate limit checks passed")
    }
}
