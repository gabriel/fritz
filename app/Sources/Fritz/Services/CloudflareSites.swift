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
    private struct Created: Decodable { let worker: String }
    private struct Deployment: Decodable { let deployed: Bool }

    private let agent: AgentClient
    private var active: Set<String> = []
    private let store: ConnectionKeychain<Connection>
    private var connection: Connection?
    private var publishing = false
    private(set) var revision = UUID()
    private(set) var loadError: String?
    var subdomain: String? { connection?.subdomain }
    var enabled: Bool { connection?.enabled == true }

    init(keychainService: String = LegacyProfiles.shared.current.keychainService,
         agent: AgentClient) {
        store = ConnectionKeychain(service: keychainService + ".cloudflare", title: "Cloudflare")
        self.agent = agent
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
        for id in active { agent.cancel(id) }
        active.removeAll()
    }

    private func replace(_ next: Connection?) throws {
        if let next { try store.save(next) }
        else { try store.remove() }
        stop()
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
        let current = revision
        let domain: Domain = try await request("cloudflare.subdomain", ["account": account, "token": token])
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
        let site = try await StaticSite.prepare(args, folder: folder)
        try require(revision)
        let url = "https://\(name).\(saved.subdomain).workers.dev"
        let existing = saved.workers[name]
        let title = existing == nil ? "Publish Public Site?" : "Replace Public Site?"
        guard await approve(.init(title: title, destination: url, content: site.review, action: "Publish Site")) else {
            throw AgentFailure(message: "Publication declined. Do not retry.")
        }
        try require(revision)
        var params: [String: Any] = ["account": saved.account, "token": saved.token,
                                     "name": name, "subdomain": saved.subdomain]
        let id: String
        if let existing {
            id = existing
        } else {
            let created: Created = try await request("cloudflare.create", params)
            try require(revision)
            // Persist the ID before upload. A failed upload needs fresh approval to resume.
            id = created.worker
            saved.workers[name] = id
            try store.save(saved)
            connection = saved
        }
        params["worker"] = id
        params["files"] = await Self.encode(site)
        try require(revision)
        let deployment: Deployment = try await request("cloudflare.deploy", params)
        try require(revision)
        guard deployment.deployed else {
            throw AgentFailure(message: "Deployment unconfirmed. Check Cloudflare Workers. Do not retry automatically.")
        }
        return url
    }

    @concurrent private static func encode(_ site: StaticSite) async -> [String: [String: String]] {
        site.files.mapValues { ["type": $0.type, "data": $0.data.base64EncodedString()] }
    }

    private func request<Reply: Decodable>(_ method: String, _ params: [String: Any]) async throws -> Reply {
        let id = UUID().uuidString
        active.insert(id)
        defer { active.remove(id) }
        return try await agent.request(method, params: params, as: Reply.self, id: id)
    }
}
