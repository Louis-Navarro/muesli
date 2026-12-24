import AppKit
import Network

extension ChatSignIn {
    func signIn(open: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
                session: URLSession = AuthTransport.session) async throws -> ChatAccount {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "Muesli.signin")
        let (callbacks, events) = AsyncThrowingStream<URL, Error>.makeStream()
        defer { listener.cancel(); events.finish() }
        listener.stateUpdateHandler = { [weak listener] status in
            switch status {
            case .ready:
                guard let port = listener?.port else { return }
                let redirect = "http://127.0.0.1:\(port.rawValue)/auth/callback"
                Task { @MainActor in
                    guard listener?.state == .ready else { return }
                    if !open(authorizationURL(redirect: redirect)) {
                        events.finish(throwing: SignInFailure.callback)
                    }
                }
            case .failed, .waiting: events.finish(throwing: SignInFailure.callback)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak listener] connection in
            guard let port = listener?.port else { connection.cancel(); return }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { connection.cancel() }
            receive(connection, port: port.rawValue, buffer: Data()) { url in
                events.yield(url)
            }
        }
        queue.asyncAfter(deadline: .now() + 180) { events.finish(throwing: SignInFailure.timeout) }
        listener.start(queue: queue)
        for try await url in callbacks {
            listener.cancel()
            return try await exchange(url, redirect: "http://127.0.0.1:\(url.port!)/auth/callback", session: session)
        }
        throw CancellationError()
    }

    private func receive(_ connection: NWConnection, port: UInt16, buffer: Data,
                         complete: @escaping @Sendable (URL) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { bytes, _, ended, error in
            guard let bytes, error == nil, buffer.count + bytes.count <= 16384 else {
                connection.cancel(); return
            }
            let data = buffer + bytes
            let request = String(decoding: data, as: UTF8.self)
            guard request.contains("\r\n\r\n") else {
                if ended { connection.cancel() }
                else { receive(connection, port: port, buffer: data, complete: complete) }
                return
            }
            let lines = request.components(separatedBy: "\r\n")
            let parts = lines[0].split(separator: " ")
            let host = "127.0.0.1:\(port)"
            guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/auth/callback?"),
                  lines.contains(where: { $0.lowercased() == "host: \(host)" }),
                  let url = URL(string: "http://\(host)\(parts[1])"),
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .contains(URLQueryItem(name: "state", value: state)) == true else {
                connection.cancel(); return
            }
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\nReturn to Muesli to check your sign-in. You can close this tab."
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
            complete(url)
        }
    }
}
