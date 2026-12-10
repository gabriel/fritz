import Foundation
import Observation
import Security

struct GitHubInboxAlert: Codable, Equatable, Sendable {
    enum Reason: String, Codable, Sendable {
        case assigned, review, failingChecks

        var label: String {
            switch self {
            case .assigned: "Assigned to you"
            case .review: "Review requested"
            case .failingChecks: "Checks failing"
            }
        }
    }

    let accountID: Int
    let repositoryID: Int
    let pullID: String
    let repository: String
    let number: Int
    let reason: Reason
    let head: String?
    var active = true
    var url: URL { GitHubClient.webURL("\(repository)/pull/\(number)") }

    func matches(_ other: Self) -> Bool {
        accountID == other.accountID && pullID == other.pullID && reason == other.reason && head == other.head
    }
}

@MainActor @Observable final class GitHubIntegration {
    struct Scope: Codable {
        var organizations: Set<String> = []
        var repositories: Set<Int> = []
    }

    private let database: AppDatabase
    private let inbox: InboxStore
    private let credentials = GitHubCredentials()
    @ObservationIgnored private var client: GitHubClient?
    @ObservationIgnored private var setupTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var writeTask: Task<Void, Error>?
    @ObservationIgnored private var retryAfter: Date?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var pullsByRepository: [Int: [GitHubPullRequest]] = [:]
    private(set) var account: GitHubAccount?
    private(set) var hasCredential = false
    private(set) var repositories: [GitHubRepository] = []
    private(set) var organizations: [String] = []
    private(set) var scope = Scope()
    private(set) var pulls: [GitHubPullRequest] = []
    private(set) var lastSync: Date?
    private(set) var isConfiguring = false
    private(set) var isSyncing = false
    private(set) var isWriting = false
    private(set) var setupError: String?
    private(set) var syncError: String?

    init(database: AppDatabase, inbox: InboxStore) {
        self.database = database
        self.inbox = inbox
    }

    func start() {
        guard !stopped, setupTask == nil, account == nil else { return }
        do {
            let token = try credentials.load()
            hasCredential = token != nil
            if let token { configure(token: token, save: false) }
        } catch { setupError = error.localizedDescription }
    }

    func stop() {
        stopped = true
        setupTask?.cancel()
        syncTask?.cancel()
        writeTask?.cancel()
    }

    func connect(_ input: String) {
        let token = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            setupError = "Enter a GitHub personal access token."
            return
        }
        configure(token: token, save: true)
    }

    func disconnect() {
        guard !stopped, !isConfiguring, !isWriting else { return }
        do {
            try credentials.remove()
            syncTask?.cancel()
            syncTask = nil
            retryAfter = nil
            isSyncing = false
            hasCredential = false
            client = nil
            account = nil
            repositories = []
            organizations = []
            scope = Scope()
            pullsByRepository = [:]
            pulls = []
            lastSync = nil
            setupError = nil
            syncError = nil
            inbox.reconcileGitHub(accountID: nil, inScope: [], refreshed: [], alerts: [])
        } catch { setupError = error.localizedDescription }
    }

    func reloadRepositories() {
        guard let client, !stopped, !isConfiguring, !isWriting, canRefresh else { return }
        runSetup {
            let catalog = try await self.catalog(using: client)
            try Task.checkCancellation()
            self.applyCatalog(catalog)
            self.restartSync()
        }
    }

    func includes(_ repository: GitHubRepository) -> Bool {
        scope.organizations.contains(repository.owner.login.lowercased()) || scope.repositories.contains(repository.id)
    }

    func includesOrganization(_ login: String) -> Bool { scope.organizations.contains(login.lowercased()) }

    func selectOrganization(_ login: String, include: Bool) {
        var updated = scope
        if include { updated.organizations.insert(login.lowercased()) }
        else { updated.organizations.remove(login.lowercased()) }
        saveScope(updated)
    }

    func selectRepository(_ repository: GitHubRepository, include: Bool) {
        var updated = scope
        if include { updated.repositories.insert(repository.id) }
        else { updated.repositories.remove(repository.id) }
        saveScope(updated)
    }

    var canRefresh: Bool { (retryAfter ?? .distantPast) <= .now }
    var hasSelection: Bool { repositories.contains(where: includes) }
    var selectedRepositories: [GitHubRepository] { repositories.filter { includes($0) } }

    func refresh() {
        guard canRefresh, !isSyncing, !isConfiguring, !isWriting else { return }
        restartSync()
    }

    func runs(for pull: GitHubPullRequest) async throws -> [GitHubRun] {
        let client = try scopedClient(for: pull)
        return try await client.runs(for: pull)
    }

    func repairContext(for pull: GitHubPullRequest) async throws -> GitHubRepairContext {
        let client = try scopedClient(for: pull)
        return try await client.repairContext(for: pull)
    }

    func comment(_ text: String, on pull: GitHubPullRequest) async throws {
        try await write(to: pull) { client in try await client.comment(text, on: pull) }
    }

    func assign(_ assigned: Bool, pull: GitHubPullRequest) async throws {
        guard let account else { throw GitHubAPIError("Connect GitHub in Settings.") }
        try await write(to: pull) { client in try await client.assign(assigned, login: account.login, pull: pull) }
        restartSync()
    }

    func rerun(_ run: GitHubRun, for pull: GitHubPullRequest) async throws {
        guard run.canRerun else { throw GitHubAPIError("This run does not have failed jobs to rerun.") }
        try await write(to: pull) { client in try await client.rerun(run, for: pull) }
    }

    func review(_ review: GitHubClient.Review, text: String, pull: GitHubPullRequest) async throws {
        try await write(to: pull) { client in try await client.review(review, text: text, pull: pull) }
        restartSync()
    }

    func merge(_ pull: GitHubPullRequest) async throws {
        try await write(to: pull) { client in try await client.merge(pull) }
        restartSync()
    }

    private func write(to pull: GitHubPullRequest, action: @escaping @Sendable (GitHubClient) async throws -> Void) async throws {
        guard !isWriting, !isConfiguring else { throw GitHubAPIError("Wait for the current GitHub action to finish.") }
        let client = try scopedClient(for: pull)
        isWriting = true
        let task = Task { try await action(client) }
        writeTask = task
        defer {
            writeTask = nil
            isWriting = false
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private func scopedClient(for pull: GitHubPullRequest) throws -> GitHubClient {
        guard !stopped, let client,
              pulls.contains(where: { $0.id == pull.id && $0.headRefOid == pull.headRefOid }) else {
            throw GitHubAPIError("This pull request has changed or is outside your selected repositories. Refresh and try again.")
        }
        return client
    }

    private func configure(token: String, save: Bool) {
        guard !stopped, !isConfiguring, !isWriting else { return }
        runSetup {
            let client = GitHubClient(token: token)
            let account = try await client.account()
            let catalog = try await self.catalog(using: client)
            let scope: Scope = try self.database.setting(self.scopeKey(account.id)) ?? Scope()
            try Task.checkCancellation()
            if save { try self.credentials.save(token) }
            self.hasCredential = true
            self.client = client
            if account.id != self.account?.id {
                self.pullsByRepository = [:]
                self.lastSync = nil
            }
            self.account = account
            self.scope = scope
            self.retryAfter = nil
            self.applyCatalog(catalog)
            self.restartSync()
        }
    }

    private func runSetup(_ operation: @escaping @MainActor () async throws -> Void) {
        isConfiguring = true
        setupError = nil
        setupTask = Task {
            defer {
                isConfiguring = false
                setupTask = nil
            }
            do { try await operation() }
            catch where Task.isCancelled {}
            catch { setupError = error.localizedDescription }
        }
    }

    private func catalog(using client: GitHubClient) async throws -> ([GitHubRepository], [String]) {
        async let repositoryList = client.repositories()
        async let organizationList = client.organizations()
        let (repositories, organizations) = try await (repositoryList, organizationList)
        // Fine-grained tokens can see repositories even when /user/orgs is empty.
        let owners = repositories.lazy.filter { $0.owner.isOrganization }.map { $0.owner.login }
        var names: [String: String] = [:]
        for name in organizations + Array(owners) { names[name.lowercased()] = name }
        return (repositories.filter { !$0.archived }, names.values.sorted())
    }

    private func applyCatalog(_ catalog: ([GitHubRepository], [String])) {
        repositories = catalog.0
        organizations = catalog.1
    }

    private func scopeKey(_ id: Int) -> String { "githubScope.\(id)" }

    private func saveScope(_ scope: Scope) {
        guard !stopped, !isConfiguring, !isWriting, let account else { return }
        do {
            try database.set(scope, for: scopeKey(account.id))
            self.scope = scope
            setupError = nil
            restartSync()
        } catch { setupError = error.localizedDescription }
    }

    private func restartSync() {
        syncTask?.cancel()
        syncTask = nil
        isSyncing = false
        syncError = nil
        guard !stopped, let client, let account else { return }
        let repositories = selectedRepositories
        let inScope = Set(repositories.map(\.id))
        pullsByRepository = pullsByRepository.filter { inScope.contains($0.key) }
        publishPulls()
        inbox.reconcileGitHub(accountID: account.id, inScope: inScope, refreshed: [], alerts: [])
        guard !repositories.isEmpty else { return }

        syncTask = Task {
            while !Task.isCancelled {
                if let retryAfter, retryAfter > .now {
                    isSyncing = false
                    syncError = "GitHub’s rate limit was reached. Sync will retry later."
                    try? await Task.sleep(for: .seconds(retryAfter.timeIntervalSinceNow))
                    guard !Task.isCancelled else { return }
                }
                isSyncing = true
                var refreshed = Set<Int>()
                var alerts: [(GitHubInboxAlert, String)] = []
                var errors: [String] = []
                for repository in repositories {
                    do {
                        let batch = try await client.pulls(in: repository)
                        try Task.checkCancellation()
                        refreshed.insert(repository.id)
                        pullsByRepository[repository.id] = batch
                        alerts += Self.alerts(for: batch, account: account, repositoryID: repository.id)
                    } catch where Task.isCancelled { return }
                    catch {
                        errors.append("\(repository.fullName): \(error.localizedDescription)")
                        if let retry = (error as? GitHubAPIError)?.retryAfter {
                            retryAfter = retry
                            break
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                publishPulls()
                inbox.reconcileGitHub(accountID: account.id, inScope: inScope, refreshed: refreshed, alerts: alerts)
                if !refreshed.isEmpty { lastSync = .now }
                isSyncing = false
                syncError = errors.isEmpty ? nil : errors.prefix(3).joined(separator: "\n")
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    private func publishPulls() {
        pulls = pullsByRepository.values.flatMap { $0 }.sorted {
            ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id)
        }
    }

    private static func alerts(for pulls: [GitHubPullRequest], account: GitHubAccount,
                               repositoryID: Int) -> [(GitHubInboxAlert, String)] {
        pulls.flatMap { pull in
            var reasons: [GitHubInboxAlert.Reason] = []
            if pull.isAssigned(to: account.login) { reasons.append(.assigned) }
            if pull.isReviewRequested(from: account.login) { reasons.append(.review) }
            if pull.hasFailingChecks, pull.isAuthored(by: account.login) || pull.isAssigned(to: account.login) {
                reasons.append(.failingChecks)
            }
            return reasons.map { reason in
                (GitHubInboxAlert(accountID: account.id, repositoryID: repositoryID, pullID: pull.id,
                                  repository: pull.fullName, number: pull.number, reason: reason,
                                  head: reason == .failingChecks ? pull.headRefOid : nil), pull.title)
            }
        }
    }
}

private struct GitHubCredentials {
    private var query: [String: Any] {
        let namespace = Bundle.main.object(forInfoDictionaryKey: "FritzKeychainService") as? String
            ?? "dev.fritz.provider-credentials"
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: namespace + ".github",
                kSecAttrAccount as String: "token-v1"]
    }

    func load() throws -> String? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, let token = String(data: bytes, encoding: .utf8) else {
            throw GitHubAPIError("Could not read GitHub credentials from Fritz’s Keychain.")
        }
        return token
    }

    func save(_ token: String) throws {
        let values = [kSecValueData as String: Data(token.utf8)]
        let updated = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        let status = updated == errSecItemNotFound
            ? SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil) : updated
        guard status == errSecSuccess else {
            throw GitHubAPIError("Could not save GitHub credentials in Fritz’s Keychain.")
        }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GitHubAPIError("Could not remove GitHub credentials from Fritz’s Keychain.")
        }
    }
}
