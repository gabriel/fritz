import Foundation
import Fritz
import Observation
import Security

@MainActor @Observable final class GoogleWorkspace {
    enum Service: String, Codable, CaseIterable, Identifiable {
        case gmail, drive

        var title: String {
            switch self {
            case .gmail: "Gmail"
            case .drive: "Google Drive, Docs, Sheets, and Slides"
            }
        }

        var id: String { rawValue }
        var scope: String {
            switch self {
            case .gmail: "https://www.googleapis.com/auth/gmail.readonly"
            case .drive: "https://www.googleapis.com/auth/drive.readonly"
            }
        }
        var tools: Set<DesktopIntegrations.Tool> {
            switch self {
            case .gmail: [.searchGmail, .readGmail]
            case .drive: [.searchDrive, .readDocument, .readSheet]
            }
        }
    }

    private struct Connection: Codable {
        let email: String
        let client: GoogleClient
        let refreshToken: String
        let granted: Set<Service>
        var enabled: Set<Service>
    }

    private var connection: Connection?
    private var api: GoogleAPI
    private var cachedToken: (value: String, expiry: Date)?
    private(set) var revision = UUID()
    private(set) var error: String?
    private let keychainService: String
    private let configuration: URLSessionConfiguration

    init(keychainService: String, configuration: URLSessionConfiguration) {
        self.keychainService = keychainService + ".google"
        self.configuration = configuration
        api = GoogleAPI(configuration: configuration)
    }

    var email: String? { connection?.email }
    var granted: Set<Service> { connection?.granted ?? [] }
    var enabled: Set<Service> { connection?.enabled ?? [] }
    var tools: Set<DesktopIntegrations.Tool> { Set(enabled.flatMap(\.tools)) }

    func start() {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess, let data = item as? Data,
              let saved = try? JSONDecoder().decode(Connection.self, from: data),
              saved.enabled.isSubset(of: saved.granted) else {
            error = "Could not read Google access. Check Fritz’s Keychain permissions."
            return
        }
        connection = saved
    }

    func stop() {
        revision = UUID()
        api.session.invalidateAndCancel()
        cachedToken = nil
    }

    func connect(file: URL, services: Set<Service>, open: (URL) -> Bool) async throws {
        guard connection == nil, !services.isEmpty else { return }
        let current = revision
        let client = try GoogleClient.read(file)
        let grant = try await GoogleOAuth(client: client, services: services).authorize(open: open)
        try require(current)
        let token = try await api.token(client: client, grant: grant)
        try require(current)
        let scopes = Set(token.scope?.split(separator: " ").map(String.init) ?? [])
        guard let refresh = token.refresh_token, !refresh.isEmpty, services.allSatisfy({ scopes.contains($0.scope) }) else {
            throw AgentFailure(message: "Google did not grant all selected permissions. Select fewer apps or allow each requested permission.")
        }
        let email = try await api.email(token: token.access_token, gmailEnabled: services.contains(.gmail))
        try require(current)
        try save(Connection(email: email, client: client, refreshToken: refresh, granted: services, enabled: services))
        cache(token)
    }

    func set(_ service: Service, enabled: Bool) throws {
        guard var next = connection, next.granted.contains(service) else { return }
        if enabled { next.enabled.insert(service) } else { next.enabled.remove(service) }
        try save(next)
    }

    func disconnect() throws {
        let status = SecItemDelete(keychainQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AgentFailure(message: "Could not remove Google from Fritz’s Keychain.")
        }
        connection = nil
        error = nil
        stop()
        api = GoogleAPI(configuration: configuration)
    }

    func read(_ read: GoogleAPI.Read, revision: UUID) async throws -> [String: Any] {
        try require(revision)
        guard let connection, enabled.contains(read.service) else {
            throw AgentFailure(message: "Enable this Google service in Settings → Connected Apps.")
        }
        let access: String
        if let cachedToken, cachedToken.expiry > Date() {
            access = cachedToken.value
        } else {
            let token = try await api.token(client: connection.client, grant: [
                "grant_type": "refresh_token", "refresh_token": connection.refreshToken,
            ])
            try require(revision)
            cache(token)
            access = token.access_token
        }
        let result = try await api.read(read, token: access)
        try require(revision)
        return result
    }

    private func cache(_ token: GoogleAPI.Token) {
        cachedToken = (token.access_token, Date().addingTimeInterval(token.expires_in - 60))
    }

    private func require(_ expected: UUID) throws {
        try Task.checkCancellation()
        guard expected == revision else {
            throw AgentFailure(message: "Google access changed. Start a new turn.")
        }
    }

    private var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
         kSecAttrAccount as String: "connection-v1"]
    }

    private func save(_ next: Connection) throws {
        let values = [kSecValueData as String: try JSONEncoder().encode(next)]
        let status = connection == nil
            ? SecItemAdd(keychainQuery.merging(values) { _, new in new } as CFDictionary, nil)
            : SecItemUpdate(keychainQuery as CFDictionary, values as CFDictionary)
        guard status == errSecSuccess else {
            throw AgentFailure(message: "Could not save Google access in Fritz’s Keychain.")
        }
        stop()
        api = GoogleAPI(configuration: configuration)
        connection = next
        error = nil
    }
}

private extension GoogleAPI.Read {
    var service: GoogleWorkspace.Service {
        switch self {
        case .gmail, .message: .gmail
        case .drive, .document, .spreadsheet: .drive
        }
    }
}
