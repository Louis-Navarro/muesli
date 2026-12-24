import Foundation

enum SummaryDestination: Hashable {
    case api(APIProvider), chatGPT, local

    var title: String {
        switch self {
        case .api(let provider): return provider.rawValue + " API"
        case .chatGPT: return "ChatGPT plan"
        case .local: return "Local server"
        }
    }

    var suggestedModel: String {
        switch self {
        case .api(.openRouter): return "deepseek/deepseek-v4.1-flash-1214"
        case .api(.openAI): return "gpt-6-luna"
        case .api(.grok): return "grok-4.3"
        case .api(.gemini): return "gemini-helium"
        case .api(.anthropic): return "claude-haiku-5-5"
        case .chatGPT, .local: return ""
        }
    }

    var format: SummaryFormat {
        switch self {
        case .api(.openAI), .chatGPT: return .responses
        case .api(.anthropic): return .anthropic
        case .api(.openRouter): return .router
        default: return .chat
        }
    }

    func endpoint(ip: String, port: String) -> URL? {
        switch self {
        case .api(.openAI), .chatGPT: return URL(string: "https://api.openai.com/v1/responses")
        case .api(.openRouter): return URL(string: "https://openrouter.ai/api/v1/chat/completions")
        case .api(.grok): return URL(string: "https://api.x.ai/v1/chat/completions")
        case .api(.gemini): return URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        case .api(.anthropic): return URL(string: "https://api.anthropic.com/v1/messages")
        case .local:
            let parts = ip.split(separator: ".").compactMap { UInt8($0) }
            guard parts.count == 4, parts.map(String.init).joined(separator: ".") == ip,
                  parts[0] == 127 || parts[0] == 10 || (parts[0] == 192 && parts[1] == 168)
                    || (parts[0] == 172 && (16...31).contains(parts[1])),
                  let number = UInt16(port), number > 0 else { return nil }
            return URL(string: "http://\(ip):\(number)/v1/chat/completions")
        }
    }
}

enum SummaryFailure: Error {
    case credentials, permission, limit, incomplete, invalid, unavailable

    var message: String {
        switch self {
        case .credentials: return "Check your API key or sign in again under Providers."
        case .permission: return "The selected account does not have permission for this model or plan."
        case .limit: return "Usage or rate limit reached. Check the provider’s usage settings."
        case .invalid: return "Request rejected. Check the model ID and transcript length."
        case .incomplete: return "No complete summary was returned. Your saved summary is unchanged."
        case .unavailable: return "Couldn’t reach the provider. Check the server and your connection."
        }
    }

    static func check(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return
        case 401: throw Self.credentials
        case 403: throw Self.permission
        case 402, 429: throw Self.limit
        case 400, 404, 413, 422: throw Self.invalid
        default: throw Self.unavailable
        }
    }
}

struct PlanModel: Decodable {
    let slug, display_name, visibility: String

    static func list(token: String, session: URLSession = AuthTransport.session) async throws -> [PlanModel] {
        struct Catalog: Decodable { let models: [PlanModel] }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!, timeoutInterval: 20)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try SummaryFailure.check(response)
        let models = try JSONDecoder().decode(Catalog.self, from: data).models.filter { $0.visibility == "list" }
        guard !models.isEmpty else { throw SummaryFailure.permission }
        return models
    }
}

struct SummaryRequest {
    let destination: SummaryDestination
    let ip, port, model, prompt, transcript: String
    let notes: String?

    func send(approved: Bool, credential: String?, session override: URLSession? = nil) async throws -> String {
        guard approved else { throw CancellationError() }
        try Task.checkCancellation()
        guard let url = destination.endpoint(ip: ip, port: port),
              !model.isEmpty, !prompt.isEmpty, !transcript.isEmpty else { throw SummaryFailure.invalid }
        let session = override ?? (destination == .local ? AuthTransport.localSession : AuthTransport.session)
        var request = URLRequest(url: url, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if destination != .local {
            guard let credential, !credential.isEmpty else { throw SummaryFailure.credentials }
            if destination == .api(.anthropic) {
                request.setValue(credential, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            } else {
                request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
            }
        }
        let format = destination.format
        request.httpBody = summaryPayload(format: format, model: model, prompt: prompt, transcript: transcript, notes: notes)
        try Task.checkCancellation()
        if format == .responses {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request)
            try SummaryFailure.check(response)
            for try await line in bytes.lines where line.hasPrefix("data:") {
                try Task.checkCancellation()
                let data = Data(line.dropFirst(5).utf8)
                if let report = summaryReport(format: format, data: data) { return report }
            }
        } else {
            let (data, response) = try await session.data(for: request)
            try SummaryFailure.check(response)
            try Task.checkCancellation()
            if let report = summaryReport(format: format, data: data) { return report }
        }
        throw SummaryFailure.incomplete
    }
}
