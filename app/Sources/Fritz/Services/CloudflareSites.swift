import Foundation
import Fritz
import Observation

@MainActor @Observable final class CloudflareSites {
    private struct Connection: Codable {
        let account: String
        let token: String
        let subdomain: String
        var enabled = true
        var workers: [String: String] = [:]
    }

    private struct Domain: Decodable { let subdomain: String }
    private struct Worker: Decodable {
        struct Route: Decodable { let enabled: Bool; let url: String? }
        let id: String
        let name: String
        let subdomain: Route
    }
    private struct Version: Decodable { let id: String }
    private struct Envelope<Result: Decodable>: Decodable {
        let success: Bool
        let result: Result?
    }

    private let store: ConnectionKeychain<Connection>
    private let configuration: URLSessionConfiguration
    private var transport: APITransport
    private var connection: Connection?
    private var publishing = false
    private(set) var revision = UUID()
    private(set) var loadError: String?
    var subdomain: String? { connection?.subdomain }
    var enabled: Bool { connection?.enabled == true }

    init(keychainService: String = LegacyProfiles.shared.current.keychainService,
         configuration: URLSessionConfiguration = .ephemeral) {
        store = ConnectionKeychain(service: keychainService + ".cloudflare", title: "Cloudflare")
        self.configuration = configuration
        transport = APITransport(configuration: configuration)
    }

    func start() {
        do {
            connection = try store.load()
            loadError = nil
        } catch {
            connection = nil
            loadError = error.localizedDescription
        }
    }

    func stop() {
        revision = UUID()
        connection = nil
        transport.session.invalidateAndCancel()
    }

    private func replace(_ next: Connection?) throws {
        if let next { try store.save(next) }
        else { try store.remove() }
        stop()
        transport = APITransport(configuration: configuration)
        connection = next
        loadError = nil
    }

    func set(enabled: Bool) throws {
        guard var next = connection else { return }
        next.enabled = enabled
        try replace(next)
    }

    func disconnect() throws { try replace(nil) }

    func connect(account: String, token: String) async throws {
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connection == nil, account.wholeMatch(of: /[a-fA-F0-9]{32}/) != nil,
              token.wholeMatch(of: /[a-zA-Z0-9_-]{1,512}/) != nil else {
            throw AgentFailure(message: "Enter a 32-digit hexadecimal account ID and a Cloudflare API token.")
        }
        let api = API(account: account, token: token, transport: transport)
        let current = revision
        let domain: Domain = try await api.request("subdomain")
        try require(current)
        guard Self.validName(domain.subdomain) else {
            throw AgentFailure(message: "Set up a workers.dev subdomain in Cloudflare first.")
        }
        try replace(Connection(account: account, token: token, subdomain: domain.subdomain))
    }

    private static func validName(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?/) != nil
    }

    private func require(_ expected: UUID) throws {
        try Task.checkCancellation()
        guard expected == revision else {
            throw AgentFailure(message: "Cloudflare access changed. Start a new turn.")
        }
    }

    func publish(_ args: [String: String], folder: URL?, revision: UUID,
                 approve: @MainActor (IntegrationApproval) async -> Bool) async throws -> String {
        try require(revision)
        guard var saved = connection, saved.enabled, !publishing else {
            throw AgentFailure(message: "Enable Cloudflare in Connected Apps and finish any pending deployment first.")
        }
        guard let name = args["name"], Self.validName(name) else {
            throw AgentFailure(message: "Use up to 63 lowercase letters, digits and interior hyphens for the site name.")
        }
        publishing = true
        defer { publishing = false }
        // Leave time for the last 50-second resource timeout inside the 180-second host relay.
        let api = API(account: saved.account, token: saved.token, transport: transport)
        let site = try await StaticSite.prepare(args, folder: folder)
        try require(revision)
        let url = "https://\(name).\(saved.subdomain).workers.dev"
        let existing = saved.workers[name]
        let title = existing == nil ? "Publish Public Site?" : "Replace Public Site?"
        guard await approve(.init(title: title, destination: url, content: site.review, action: "Publish Site")) else {
            throw AgentFailure(message: "Publication declined. Do not retry.")
        }
        try require(revision)
        let worker: Worker
        if let existing {
            worker = try await api.request("workers/\(existing)")
        } else {
            let domain: Domain = try await api.request("subdomain")
            guard domain.subdomain == saved.subdomain else { throw Self.changed }
            try require(revision)
            worker = try await api.request("workers", json: [
                "name": name, "subdomain": ["enabled": true, "previews_enabled": false],
                "logpush": false, "observability": ["enabled": false], "tags": ["fritz"], "tail_consumers": [],
            ])
        }
        try require(revision)
        guard worker.id.wholeMatch(of: /[a-fA-F0-9-]{32,36}/) != nil, worker.name == name,
              existing == nil || existing == worker.id, worker.subdomain.enabled,
              worker.subdomain.url == url else { throw Self.changed }
        // Remember the ID before upload so a failed upload can be resumed by a fresh, approved request.
        if existing == nil {
            saved.workers[name] = worker.id
            try store.save(saved)
            connection = saved
        }
        let completion = try await api.upload(site, name: name)
        try require(revision)
        do {
            let version: Version = try await api.request("workers/\(worker.id)/versions?deploy=true",
                json: ["compatibility_date": "2025-04-01", "assets": ["jwt": completion]])
            guard !version.id.isEmpty else { throw API.invalid }
        } catch {
            try Task.checkCancellation()
            throw AgentFailure(message: "Deployment unconfirmed. Check \(url) and Cloudflare Workers before trying again. Do not retry automatically.")
        }
        try require(revision)
        return url
    }

    private static let changed = AgentFailure(message: "Cloudflare’s public destination changed. Check the Worker and workers.dev settings before publishing.")

    private struct API: Sendable {
        let account: String
        let token: String
        let transport: APITransport
        let deadline = ContinuousClock.now + .seconds(120)
        static let invalid = AgentFailure(message: "Cloudflare did not confirm the request. Check Workers access and the site name.")

        func request<Result: Decodable>(_ path: String, json: [String: Any]? = nil) async throws -> Result {
            try await send(path, body: json.map { try JSONSerialization.data(withJSONObject: $0) },
                           type: "application/json", bearer: token)
        }

        private func send<Result: Decodable>(_ path: String, body: Data?, type: String, bearer: String,
                                             accepting statuses: Set<Int> = [200, 201]) async throws -> Result {
            guard ContinuousClock.now < deadline else {
                throw AgentFailure(message: "Cloudflare upload timed out. Check the Worker before trying again.")
            }
            var request = URLRequest(url: URL(string: "https://api.cloudflare.com/client/v4/accounts/\(account)/workers/\(path)")!)
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            if let body {
                request.httpMethod = "POST"
                request.setValue(type, forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            let data = try await transport.fetch(request, service: "Cloudflare", accepting: statuses)
            guard let envelope = try? JSONDecoder().decode(Envelope<Result>.self, from: data),
                  envelope.success, let result = envelope.result else { throw Self.invalid }
            return result
        }

        func upload(_ site: StaticSite, name: String) async throws -> String {
            struct Session: Decodable { let jwt: String; let buckets: [[String]] }
            struct Receipt: Decodable { let jwt: String? }
            let manifest = site.files.mapValues { ["hash": $0.hash, "size": $0.data.count] as [String: Any] }
            let session: Session = try await request("scripts/\(name)/assets-upload-session", json: ["manifest": manifest])
            guard session.jwt.wholeMatch(of: /[a-zA-Z0-9_.-]+/) != nil else { throw Self.invalid }
            if session.buckets.isEmpty { return session.jwt }
            var pending = Dictionary(site.files.values.map { ($0.hash, $0) }, uniquingKeysWith: { first, _ in first })
            var completion: String?
            for bucket in session.buckets {
                try Task.checkCancellation()
                guard !bucket.isEmpty, completion == nil else { throw Self.invalid }
                let boundary = UUID().uuidString
                var body = Data()
                for hash in bucket {
                    guard let asset = pending.removeValue(forKey: hash) else { throw Self.invalid }
                    body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(hash)\"; filename=\"\(hash)\"\r\n".utf8)
                    body.append(contentsOf: "Content-Type: \(asset.type)\r\n\r\n".utf8)
                    body.append(asset.data.base64EncodedData())
                    body.append(contentsOf: "\r\n".utf8)
                }
                body.append(contentsOf: "--\(boundary)--\r\n".utf8)
                let receipt: Receipt = try await send("assets/upload?base64=true", body: body,
                    type: "multipart/form-data; boundary=\(boundary)", bearer: session.jwt, accepting: [200, 201, 202])
                completion = receipt.jwt
            }
            guard let completion, !completion.isEmpty else { throw Self.invalid }
            return completion
        }
    }
}
