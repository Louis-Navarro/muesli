import Foundation
import CryptoKit
import Security

enum SignInFailure: Error {
    case callback, declined, timeout, token, identity, keychain
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init(urlEncoded value: String) throws {
        let padded = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            + String(repeating: "=", count: (4 - value.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded) else { throw SignInFailure.identity }
        self = data
    }
}

struct ChatAccount: Codable, Identifiable {
    let id: String
    let subject: String
    let email: String?
    var tokens: Tokens?

    struct Tokens: Codable {
        let id_token, access_token, scope, token_type: String
        let refresh_token: String?
        let expires_in: Int
    }
    let savedAt: Date

    var planEnabled: Bool {
        guard let tokens else { return false }
        let scopes = Set(tokens.scope.split(separator: " "))
        return scopes.contains("resource.invoke") && scopes.contains("chatgpt.tokens.use.direct")
    }

    var status: String {
        guard let tokens else { return "Signed out" }
        if !planEnabled { return "Plan access disabled" }
        return savedAt.addingTimeInterval(Double(tokens.expires_in)) > Date() ? "Authorized" : "Token expired"
    }
}

struct ChatSignIn {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let registration = "dynamic_agent_client"
    let host: String
    let previous: ChatAccount?
    let state = UUID().uuidString
    let nonce = UUID().uuidString
    let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64URL }

    func authorizationURL(redirect: String) -> URL {
        var url = URLComponents(string: Self.issuer + "/api/accounts/authorize")!
        var parameters = [
            "client_id": previous?.id ?? Self.registration, "ext_agent_host_id": host,
            "redirect_uri": redirect, "response_type": "code", "resource": Self.resource,
            "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
            "state": state, "nonce": nonce, "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        ]
        if previous == nil { parameters["agent_name_hint"] = "Muesli" }
        if let previous, previous.tokens != nil && !previous.planEnabled { parameters["prompt"] = "consent" }
        url.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
    }

    func exchange(_ callback: URL, redirect: String, session: URLSession) async throws -> ChatAccount {
        try Task.checkCancellation()
        guard var url = URLComponents(url: callback, resolvingAgainstBaseURL: false) else {
            throw SignInFailure.callback
        }
        var fields = [String: String]()
        for item in url.queryItems ?? [] {
            guard fields[item.name] == nil else { throw SignInFailure.callback }
            fields[item.name] = item.value ?? ""
        }
        url.query = nil
        guard url.string == redirect, fields["state"] == state,
              fields["iss"] == nil || fields["iss"] == Self.issuer else { throw SignInFailure.callback }
        if fields["error"] != nil { throw SignInFailure.declined }
        guard let code = fields["code"], !code.isEmpty, let client = fields["client_id"] ?? previous?.id,
              !client.isEmpty, client != Self.registration, previous == nil || client == previous?.id else {
            throw SignInFailure.callback
        }
        let data = try await Self.request(session, path: "/api/accounts/oauth/token", form: [
            "grant_type": "authorization_code", "code": code, "client_id": client,
            "code_verifier": verifier, "redirect_uri": redirect, "resource": Self.resource
        ])
        let tokens = try JSONDecoder().decode(ChatAccount.Tokens.self, from: data)
        guard tokens.token_type.lowercased() == "bearer", !tokens.access_token.isEmpty,
              tokens.expires_in > 0 else { throw SignInFailure.token }
        let keys = try await Self.request(session, path: "/.well-known/jwks.json")
        let claims = try validate(tokens.id_token, client: client, keys: keys)
        return ChatAccount(id: client, subject: claims.sub, email: claims.email, tokens: tokens, savedAt: Date())
    }

    static func request(_ session: URLSession, path: String, form: [String: String]? = nil) async throws -> Data {
        var request = URLRequest(url: URL(string: issuer + path)!, timeoutInterval: 20)
        if let form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var body = URLComponents()
            body.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
            request.httpBody = body.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SignInFailure.token }
        return data
    }

    struct Claims: Decodable {
        let iss, sub, nonce: String
        let email, azp: String?
        let exp: Double
        let aud: Audience
        struct Audience: Decodable {
            let values: [String]
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let single = try? container.decode(String.self) { values = [single] }
                else { values = try container.decode([String].self) }
            }
        }
    }

    func validate(_ token: String, client: String, keys: Data) throws -> Claims {
        struct Header: Decodable { let kid, alg: String }
        struct KeySet: Decodable { let keys: [Key] }
        struct Key: Decodable {
            let kid, kty: String
            let alg, use, n, e: String?
        }
        let parts = token.components(separatedBy: ".")
        guard parts.count == 3 else { throw SignInFailure.identity }
        let decoder = JSONDecoder()
        let header = try decoder.decode(Header.self, from: Data(urlEncoded: parts[0]))
        let jwks = try decoder.decode(KeySet.self, from: keys)
        guard header.alg == "RS256",
              let jwk = jwks.keys.first(where: { $0.kid == header.kid && $0.kty == "RSA" }),
              jwk.alg == nil || jwk.alg == "RS256", jwk.use == nil || jwk.use == "sig",
              let n = jwk.n, let e = jwk.e else { throw SignInFailure.identity }
        let key = try Self.publicKey(modulus: Data(urlEncoded: n), exponent: Data(urlEncoded: e))
        let message = Data("\(parts[0]).\(parts[1])".utf8)
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData,
                                    try Data(urlEncoded: parts[2]) as CFData, nil) else { throw SignInFailure.identity }
        let claims = try decoder.decode(Claims.self, from: Data(urlEncoded: parts[1]))
        guard claims.iss == Self.issuer, claims.nonce == nonce, claims.exp > Date().timeIntervalSince1970,
              claims.aud.values.contains(client), (claims.azp == nil && claims.aud.values.count == 1) || claims.azp == client,
              !claims.sub.isEmpty, previous == nil || previous?.subject == claims.sub else { throw SignInFailure.identity }
        return claims
    }

    // Security imports PKCS#1 DER; the issuer publishes unsigned JWK integers.
    private static func publicKey(modulus: Data, exponent: Data) throws -> SecKey {
        guard (256...1024).contains(modulus.count), (1...8).contains(exponent.count) else {
            throw SignInFailure.identity
        }
        func der(_ tag: UInt8, _ body: Data) -> Data {
            let length = body.count
            let prefix: [UInt8] = length < 128 ? [UInt8(length)] :
                [0x82, UInt8(length >> 8), UInt8(length & 255)]
            return Data([tag] + prefix) + body
        }
        func integer(_ data: Data) -> Data {
            der(2, data.first! >= 128 ? Data([0]) + data : data)
        }
        let bytes = der(0x30, integer(modulus) + integer(exponent))
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(bytes as CFData, attributes as CFDictionary, nil) else {
            throw SignInFailure.identity
        }
        return key
    }
}

final class AuthTransport: NSObject, URLSessionTaskDelegate {
    static let session = makeSession(local: false)
    static let localSession = makeSession(local: true)

    private static func makeSession(local: Bool) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        if local { config.connectionProxyDictionary = [:] }
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: AuthTransport(), delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
