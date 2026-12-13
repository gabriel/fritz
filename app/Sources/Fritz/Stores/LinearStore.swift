import AppKit
import AuthenticationServices
import CryptoKit
import Fritz
import Observation

struct LinearIdentity: Codable, Hashable {
    let organization: String
    let viewer: String
    let name: String
    var parameters: [String: String] {
        ["organization": organization, "viewer": viewer, "name": name]
    }
}

struct LinearPage<Element: Codable>: Codable {
    struct Info: Codable {
        let hasNextPage: Bool
        let endCursor: String?
    }
    let pageInfo: Info
    let nodes: [Element]
}
struct LinearPageResponse<T: Codable>: Codable { let page: LinearPage<T> }
struct LinearParentPage<T: Codable>: Codable { let parent: LinearPageResponse<T> }
struct LinearItemResponse<T: Codable>: Codable { let item: T }
struct LinearRecord: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let identifier: String?
    let key: String?
    let url: URL?
    let state: LinearName?
    let status: LinearName?
    let priorityLabel: String?
    let assignee: LinearName?
    let project: LinearName?
    let description: String?
    let team: LinearName?
    let lead: LinearName?
    let startDate: String?
    let targetDate: String?
    var title: String { identifier.map { "\($0) · \(name)" } ?? name }
}
struct LinearName: Codable, Hashable {
    let id: String?
    let key: String?
    let url: URL?
    let name: String
    let type: String?
    let position: Double?
}
struct LinearComment: Codable, Hashable, Identifiable {
    let id: String
    let body: String
    let url: URL?
    let user: LinearName?
    let createdAt: String
}
struct LinearNotification: Codable, Identifiable {
    let id: UUID
    let type: String
    let actor: LinearName?
    let createdAt: String
    let updatedAt: String
    let readAt: String?
    let issue: LinearRecord?
    let project: LinearRecord?
    let comment: LinearComment?
    var title: String { issue?.name ?? project?.name ?? eventName }
    var timestamp: Date? { linearDate(updatedAt) }
    var eventName: String {
        switch type {
        case "issueNewComment": "Comment"
        case "issueMention", "issueCommentMention", "projectCommentMention": "Mention"
        case "issueAssigned": "Assignment"
        case "workspaceWelcome": "Welcome to Linear"
        default:
            type.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
        }
    }
    var eventIcon: String {
        if type.localizedCaseInsensitiveContains("mention") { return "at" }
        if comment != nil { return "bubble" }
        if type == "issueAssigned" { return "person.crop.circle" }
        return project != nil ? "square.stack" : "tray"
    }
}

func linearDate(_ value: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
        ?? (try? Date.ISO8601FormatStyle().parse(value))
}

private struct LinearCachedPage: Codable {
    let fetchedAt: Date
    let data: Data
}

private struct LinearReadResult<T: Decodable>: Decodable {
    let data: T?
    let failure: String?
}

private struct LinearSnapshot: Codable {
    var identity: LinearIdentity
    var browseCache: [String: LinearCachedPage]?
    var rows: [LinearNotification] = []
    var syncedAt: Date?
    var read: Set<UUID> = []
    var snoozed: [UUID: Date] = [:]

    mutating func replaceRows(_ notifications: [LinearNotification]) {
        rows = notifications
        let remaining = Set(rows.map(\.id))
        read.formIntersection(remaining)
        snoozed = snoozed.filter { remaining.contains($0.key) && $0.value > .now }
    }
}

@MainActor @Observable
final class LinearStore: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let agent: AgentClient
    private let database: AppDatabase
    private var snapshot: LinearSnapshot?
    private(set) var offlineAsOf: Date?
    private(set) var disconnecting = false
    private(set) var ready = false
    private(set) var canWrite = false
    private(set) var writeRevision = UUID()
    private(set) var authorizing = false
    private(set) var refreshing = false
    private var generation = UUID()
    private var session: ASWebAuthenticationSession?
    private var refreshTask: Task<Void, Never>?
    var error: String?
    var connection: LinearIdentity? { snapshot?.identity }
    var rows: [LinearNotification] { snapshot?.rows ?? [] }
    var syncedAt: Date? { snapshot?.syncedAt }
    var unreadCount: Int { rows.filter { !isRead($0) && !isSnoozed($0) }.count }

    init(agent: AgentClient, database: AppDatabase) {
        self.agent = agent
        self.database = database
    }
    private struct Status: Decodable {
        let connection: LinearIdentity?
        let canWrite: Bool?
    }
    struct WriteScope: Equatable {
        let identity: LinearIdentity
        fileprivate let generation: UUID
    }

    var writeScope: WriteScope? {
        guard !disconnecting, !authorizing, canWrite, let connection else { return nil }
        return WriteScope(identity: connection, generation: generation)
    }

    struct WriteReceipt: Codable {
        let id: String
        let identifier: String?
        let url: URL?
    }

    private struct WriteResult: Decodable {
        struct Payload: Decodable {
            let success: Bool
            let item: WriteReceipt?
        }
        let write: Payload
    }
    private struct Begin: Decodable { let url: URL }
    private struct DisconnectResult: Decodable { let revoked: Bool }

    func restore() async {
        let original = generation
        do {
            let status: Status = try await agent.request("linear.status")
            guard generation == original, !disconnecting else { return }
            let saved = try database.setting("linearInbox", as: LinearSnapshot.self)
            if saved?.identity == status.connection {
                snapshot = saved
            } else {
                try replace(status.connection.map { LinearSnapshot(identity: $0) })
            }
            canWrite = status.canWrite == true
            ready = true
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func replace(_ value: LinearSnapshot?) throws {
        if let value {
            try database.set(value, for: "linearInbox")
        } else {
            try database.deleteSetting("linearInbox")
        }
        snapshot = value
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.mainWindow ?? ASPresentationAnchor()
    }
    static let testClientID = "fb21f47aebbf6016680d40f50aa73444"

    func connect(clientID: String, enableWriting: Bool = false) async {
        guard !authorizing else { return }
        authorizing = true
        defer {
            authorizing = false
            session = nil
        }
        do {
            let start: Begin = try await agent.request(
                "linear.begin",
                params: [
                    "clientID": clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                    "enableWriting": enableWriting,
                ])
            let callback: URL = try await withCheckedThrowingContinuation { continuation in
                let flow = ASWebAuthenticationSession(url: start.url, callbackURLScheme: "fritz") {
                    @Sendable url, error in
                    if let url {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: error ?? AgentFailure(message: "Linear sign-in ended."))
                    }
                }
                session = flow
                flow.presentationContextProvider = self
                if !flow.start() {
                    continuation.resume(throwing: AgentFailure(message: "Could not open Linear sign-in."))
                }
            }
            let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false)
            guard callback.scheme == "fritz", callback.host == "linear",
                callback.path == "/oauth/callback",
                let code = parts?.queryItems?.first(where: { $0.name == "code" })?.value,
                let state = parts?.queryItems?.first(where: { $0.name == "state" })?.value
            else {
                throw AgentFailure(message: "Linear did not authorize this connection.")
            }
            let result: Status = try await agent.request(
                "linear.finish", params: ["code": code, "state": state])
            guard let identity = result.connection else {
                throw AgentFailure(message: "Missing Linear account.")
            }
            resetTasks()
            if connection != identity { try replace(LinearSnapshot(identity: identity)) }
            canWrite = result.canWrite == true
            ready = true
            await refresh(manual: true)
            if enableWriting && !canWrite { error = "Linear did not grant issue and comment access." }
        } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func disconnect() async {
        guard !disconnecting else { return }
        disconnecting = true
        defer { disconnecting = false }
        resetTasks()
        session?.cancel()
        do {
            let result: DisconnectResult = try await agent.request("linear.disconnect")
            snapshot = nil
            canWrite = false
            try replace(nil)
            error =
                result.revoked
                ? nil : "Disconnected locally. Check the authorization in Linear’s application settings."
        } catch { self.error = error.localizedDescription }
    }

    private func resetTasks() {
        offlineAsOf = nil
        generation = UUID()
        hasLiveSnapshot = false
        refreshTask?.cancel()
        refreshTask = nil
        refreshing = false
    }

    func read<T: Codable>(_ method: String, variables: [String: Any] = [:], allowCached: Bool = true) async throws -> T {
        guard !disconnecting, let connection else {
            throw AgentFailure(message: "Connect Linear in Settings.")
        }
        let original = generation
        let response: LinearReadResult<T> = try await agent.request(
            "linear." + method,
            params: [
                "connection": connection.parameters, "variables": variables,
            ])
        guard original == generation, var current = snapshot else { throw CancellationError() }
        try Task.checkCancellation()
        let signature = try JSONSerialization.data(
            withJSONObject: [method, variables], options: [.sortedKeys])
        let key = Data(SHA256.hash(data: signature)).base64EncodedString()
        if response.failure == "reconnect" {
            canWrite = false
            try replace(LinearSnapshot(identity: connection))
            throw AgentFailure(message: "Linear authorization expired. Reconnect in Settings.")
        }
        if response.failure == "unavailable" {
            current.browseCache = nil
            offlineAsOf = nil
            if let id = variables["id"] as? String {
                let issueLookup = method == "issue" || method == "comments"
                let remaining = current.rows.filter { row in
                    if row.issue?.id == id || row.project?.id == id { return false }
                    return !issueLookup || row.issue?.identifier?.caseInsensitiveCompare(id) != .orderedSame
                }
                current.replaceRows(remaining)
            }
            try replace(current)
            throw AgentFailure(message: "This Linear resource is no longer accessible.")
        }
        if response.failure == "offline" {
            if allowCached, method != "inbox", let cached = current.browseCache?[key] {
                offlineAsOf = cached.fetchedAt
                return try JSONDecoder().decode(T.self, from: cached.data)
            }
            throw AgentFailure(message: "Couldn’t reach Linear. Check your connection and refresh.")
        }
        guard let data = response.data else {
            throw AgentFailure(message: "Linear returned an incomplete response.")
        }
        // Chat resolves a write target with a smaller payload than the browser uses.
        // A fresh-only lookup must neither consume nor replace the browser's copy.
        if allowCached, method != "inbox" {
            offlineAsOf = nil
            let encoded = try JSONEncoder().encode(data)
            var cache = current.browseCache ?? [:]
            cache[key] = nil
            if encoded.count <= 256 * 1024 {
                cache[key] = LinearCachedPage(fetchedAt: .now, data: encoded)
            }
            if cache.count > 32, let oldest = cache.min(by: { $0.value.fetchedAt < $1.value.fetchedAt }) {
                cache[oldest.key] = nil
            }
            current.browseCache = cache
            try replace(current)
        }
        return data
    }

    func write(_ method: String, fields: [String: String], as author: LinearIdentity) async throws
        -> WriteReceipt
    {
        guard !disconnecting, !authorizing, canWrite, connection == author else {
            throw AgentFailure(message: "Enable writing for this Linear account in Settings.")
        }
        let original = generation
        let result: LinearReadResult<WriteResult> = try await agent.request(
            "linear." + method, params: ["connection": author.parameters, "variables": fields])
        guard original == generation else { throw CancellationError() }
        switch result.failure {
        case "reconnect":
            canWrite = false
            try replace(LinearSnapshot(identity: author))
            throw AgentFailure(message: "Linear authorization expired. Reconnect in Settings.")
        case "unavailable":
            throw AgentFailure(
                message: "This Linear resource is unavailable or you don’t have permission to change it.")
        case "offline":
            throw AgentFailure(message: "Couldn’t reach Linear. Check your connection and try again.")
        default:
            guard let payload = result.data?.write, payload.success, let item = payload.item else {
                throw AgentFailure(
                    message: "Linear did not confirm the write. Check Linear before trying again.")
            }
            if var current = snapshot {
                current.browseCache = nil
                do { try replace(current) } catch { self.error = error.localizedDescription }
            }
            writeRevision = UUID()
            return item
        }
    }

    func wakeDueSnoozes() {
        guard var current = snapshot, current.snoozed.values.contains(where: { $0 <= .now }) else {
            return
        }
        current.snoozed = current.snoozed.filter { $0.value > .now }
        do { try replace(current) } catch { self.error = error.localizedDescription }
    }

    private var listener: Task<Void, Never>?
    private(set) var hasLiveSnapshot = false

    func startListening() {
        guard listener == nil else { return }
        listener = Task {
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    func stopListening() {
        listener?.cancel()
        listener = nil
        resetTasks()
    }

    func refresh(manual: Bool = false) async {
        guard !disconnecting, !Task.isCancelled, let identity = connection else { return }
        if let refreshTask {
            await refreshTask.value
            return
        }
        if !manual, let syncedAt, Date().timeIntervalSince(syncedAt) < 10 { return }
        let original = generation
        refreshing = true
        let task = Task {
            defer {
                if original == generation {
                    refreshing = false
                    refreshTask = nil
                }
            }
            do {
                var cursor: String?
                var cursors = Set<String>()
                var fetched: [UUID: LinearNotification] = [:]
                repeat {
                    let response: LinearPageResponse<LinearNotification> = try await read(
                        "inbox", variables: cursor.map { ["after": $0] } ?? [:])
                    for row in response.page.nodes { fetched[row.id] = row }
                    guard response.page.pageInfo.hasNextPage else { break }
                    guard let next = response.page.pageInfo.endCursor, cursors.insert(next).inserted else {
                        throw AgentFailure(message: "Linear returned an incomplete Inbox page.")
                    }
                    cursor = next
                } while true
                guard original == generation, var updated = snapshot, updated.identity == identity else {
                    return
                }
                // Linear can reuse the group ID for a new reply. Keep the snooze,
                // but do not carry a local read onto a different comment.
                for row in updated.rows where row.comment?.id != fetched[row.id]?.comment?.id {
                    updated.read.remove(row.id)
                }
                updated.replaceRows(fetched.values.sorted { $0.updatedAt > $1.updatedAt })
                updated.syncedAt = .now
                try replace(updated)
                hasLiveSnapshot = true
                error = nil
            } catch { if original == generation { self.error = error.localizedDescription } }
        }
        refreshTask = task
        await task.value
    }

    // Resolve links against the current workspace only, including previously browsed pages.
    func cachedRecords() -> [LinearRecord] {
        guard let cache = snapshot?.browseCache else { return [] }
        let decoder = JSONDecoder()
        var seen = Set<String>()
        var records: [LinearRecord] = []
        for entry in cache.values.sorted(by: { $0.fetchedAt > $1.fetchedAt }) {
            if let page = try? decoder.decode(LinearPageResponse<LinearRecord>.self, from: entry.data) {
                records += page.page.nodes.filter { seen.insert($0.id).inserted }
            } else if let record = try? decoder.decode(LinearItemResponse<LinearRecord>.self, from: entry.data).item,
                      seen.insert(record.id).inserted {
                records.append(record)
            }
        }
        return records
    }

    func localRead(_ id: UUID) -> Bool { snapshot?.read.contains(id) == true }
    func snoozedUntil(_ id: UUID) -> Date? { snapshot?.snoozed[id] }

    func isRead(_ row: LinearNotification) -> Bool {
        row.readAt != nil || localRead(row.id)
    }
    func isSnoozed(_ row: LinearNotification) -> Bool {
        (snoozedUntil(row.id) ?? .distantPast) > .now
    }
    func triage(_ row: LinearNotification, read: Bool = false, until: Date? = nil) {
        guard var updated = snapshot,
              updated.rows.contains(where: { $0.id == row.id && $0.comment?.id == row.comment?.id }) else { return }
        if read { updated.read.insert(row.id) }
        updated.snoozed[row.id] = until
        do { try replace(updated) } catch { self.error = error.localizedDescription }
    }
}
