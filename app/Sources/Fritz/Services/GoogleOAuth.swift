import CryptoKit
import Foundation
import Fritz
import Network

struct GoogleClient: Codable {
    let client_id: String
    let client_secret: String

    static func read(_ url: URL) throws -> Self {
        struct Configuration: Decodable { let installed: GoogleClient }
        guard url.isFileURL, let file = try? FileHandle(forReadingFrom: url),
              let data = try? file.read(upToCount: 65_537), data.count <= 65_536,
              let client = try? JSONDecoder().decode(Configuration.self, from: data).installed,
              client.client_id.hasSuffix(".apps.googleusercontent.com"), !client.client_secret.isEmpty else {
            throw AgentFailure(message: "Choose a Desktop app OAuth client JSON file downloaded from Google Cloud.")
        }
        // Only take the client credentials. Never use endpoints supplied by a file.
        return client
    }
}

struct GoogleOAuth {
    let client: GoogleClient
    let services: Set<GoogleWorkspace.Service>
    private let state = UUID().uuidString
    private let verifier = UUID().uuidString + UUID().uuidString

    private func authorizationURL(redirect: String) -> URL {
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!.appending(queryItems: [
            .init(name: "client_id", value: client.client_id),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: services.map(\.scope).sorted().joined(separator: " ")),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
        ])
    }

    @MainActor func authorize(open: (URL) -> Bool) async throws -> [String: String] {
        try Task.checkCancellation()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let unavailable = AgentFailure(message: "Could not start Google sign-in. Check your network and try again.")
        guard let listener = try? NWListener(using: params) else { throw unavailable }
        defer { listener.cancel() }

        enum Event { case ready(UInt16), code(String) }
        let (events, sink) = AsyncThrowingStream<Event, Error>.makeStream()
        listener.stateUpdateHandler = { [weak listener] status in
            switch status {
            case .ready:
                if let port = listener?.port { sink.yield(.ready(port.rawValue)) }
            case .failed: sink.finish(throwing: unavailable)
            default: break
            }
        }
        listener.newConnectionHandler = { [state] connection in
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { connection.cancel() }
            Self.receive(connection, state: state, buffer: Data()) { code in
                if let code { sink.yield(.code(code)) }
                else { sink.finish(throwing: AgentFailure(message: "Google sign-in was declined.")) }
            }
        }
        listener.start(queue: .main)
        let timeout = Task {
            try await Task.sleep(for: .seconds(180))
            sink.finish(throwing: AgentFailure(message: "Google sign-in timed out. Connect again."))
        }
        defer { timeout.cancel() }
        var redirect: String?
        for try await event in events {
            try Task.checkCancellation()
            switch event {
            case .ready(let port):
                guard redirect == nil else { continue }
                let address = "http://127.0.0.1:\(port)"
                redirect = address
                guard open(authorizationURL(redirect: address)) else { throw unavailable }
            case .code(let code):
                guard let redirect else { throw unavailable }
                return ["grant_type": "authorization_code", "code": code, "redirect_uri": redirect, "code_verifier": verifier]
            }
        }
        throw CancellationError()
    }

    // The browser may split its request across packets or make unrelated requests.
    private static func receive(_ connection: NWConnection, state: String, buffer: Data,
                                completion: @escaping @Sendable (String?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384 - buffer.count) { bytes, _, done, error in
            guard let bytes, !bytes.isEmpty, error == nil else { connection.cancel(); return }
            let data = buffer + bytes
            guard data.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if !done && data.count < 16_384 { receive(connection, state: state, buffer: data, completion: completion) }
                else { connection.cancel() }
                return
            }
            guard let line = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n").first,
                  let result = callback(line, state: state) else { connection.cancel(); return }
            let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nReturn to Fritz to check your Google connection."
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            switch result {
            case .code(let code): completion(code)
            case .denied: completion(nil)
            }
        }
    }

    enum Callback: Equatable { case code(String), denied }

    static func callback(_ line: String, state: String) -> Callback? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/?"),
              let items = URLComponents(string: String(parts[1]))?.queryItems,
              items.filter({ $0.name == "state" }) == [URLQueryItem(name: "state", value: state)] else { return nil }
        if items.contains(where: { $0.name == "error" }) { return .denied }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else { return nil }
        return .code(code)
    }
}
