import Foundation

enum InboxItem: Identifiable {
    enum ID: Hashable {
        case request(UUID), linear(UUID)
    }

    case request(InboxRequest)
    case linear(LinearNotification)

    var id: ID {
        switch self {
        case .request(let request): .request(request.id)
        case .linear(let row): .linear(row.id)
        }
    }

    static func timeline(requests: [InboxRequest], notifications: [LinearNotification]) -> [Self] {
        let items = requests.map { ($0.updated, Self.request($0)) }
            + notifications.map { ($0.timestamp ?? .distantPast, Self.linear($0)) }
        return items.sorted { $0.0 > $1.0 }.map(\.1)
    }
}

/// Assemble a snapshot only when an item is opened. Filters affect the timeline,
/// while references use the complete, account-scoped sync and browse caches.
final class InboxItemContext: Encodable, Identifiable {
    let id: UUID

    struct PullReference: Encodable {
        let url: URL
        let checksURL: URL
        let pull: GitHubPullRequest?
        let details: GitHubRepairContext?
    }

    struct Notification: Encodable {
        let row: LinearNotification
        let locallyRead: Bool
        let snoozedUntil: Date?
    }

    let request: InboxRequest?
    let notificationID: UUID?
    let github: [PullReference]
    let githubLogin: String?
    let githubSyncedAt: Date?
    let linearIssueKeys: [String]
    let linearRecords: [LinearRecord]
    let linearNotifications: [Notification]
    let linearWorkspace: LinearIdentity?
    let linearSyncedAt: Date?

    @MainActor
    init(item: InboxItem, accountID: Int?, pulls: [GitHubPullRequest],
         login: String? = nil, lastSync: Date? = nil,
         details: [String: GitHubRepairContext] = [:], linear: LinearStore) {
        let text: String
        var source: InboxRequest?
        var pullID: String?
        var recordID: String?
        var primary: LinearNotification?
        var matchesAccount = true
        switch item {
        case .request(let row):
            id = row.id
            source = row
            notificationID = nil
            text = [row.title, row.outcome, row.approval?.destination, row.condition?.tab.url.absoluteString,
                    row.workflow?.subject, row.linearReceipt?.identifier, row.linearReceipt?.url?.absoluteString]
                .compactMap { $0 }.joined(separator: "\n")
            if let alert = row.github {
                pullID = alert.pullID
                matchesAccount = alert.accountID == accountID
            } else if let identity = row.approval?.linearIdentity {
                recordID = row.approval?.linearTarget?.id
                matchesAccount = identity == linear.connection
            }
            switch row.workflow?.trigger {
            case .checks(let account, let id, _):
                matchesAccount = account == accountID
                pullID = id
            case .notification(let identity, let id, _):
                matchesAccount = identity == linear.connection
                recordID = id
            case nil: break
            }
        case .linear(let row):
            id = row.id
            primary = row
            notificationID = row.id
            recordID = (row.issue ?? row.project)?.id
            text = [row.issue?.identifier, row.title, row.comment?.body, row.issue?.description, row.project?.description]
                .compactMap { $0 }.joined(separator: "\n")
        }

        let candidates = matchesAccount ? pulls : []
        var keys = Set(GitHubPullRequest.linearIssueKeys(in: text))
        var urls = Self.pullURLs(in: text)
        let needsRecords = !keys.isEmpty || recordID != nil || pullID != nil || !urls.isEmpty
        let cached = matchesAccount && needsRecords ? linear.cachedRecords() : []
        if let recordID, matchesAccount {
            for record in cached where record.id == recordID {
                if let key = record.identifier { keys.insert(key) }
                if let description = record.description { urls += Self.pullURLs(in: description) }
            }
            for row in linear.rows where row.issue?.id == recordID {
                if let key = row.issue?.identifier { keys.insert(key) }
            }
        }
        var references: [PullReference] = []
        var seen = Set<String>()
        func add(_ url: URL, pull: GitHubPullRequest?) {
            guard seen.insert(url.absoluteString.lowercased()).inserted else { return }
            let context = pull.flatMap { pull -> GitHubRepairContext? in
                guard matchesAccount, let context = details[pull.id], context.headRefOid == pull.headRefOid else { return nil }
                return context
            }
            references.append(PullReference(url: url, checksURL: url.appending(path: "checks"),
                                            pull: pull, details: context))
            if let pull { keys.formUnion(pull.linearIssueKeys) }
            if let context { keys.formUnion(GitHubPullRequest.linearIssueKeys(in: context.body)) }
        }
        if let alert = source?.github {
            let current = candidates.first { $0.id == alert.pullID && (alert.head == nil || $0.headRefOid == alert.head) }
            add(alert.url, pull: current ?? alert.pull)
            // The consolidated reference already contains the saved snapshot.
            if current == nil || current == alert.pull { source?.github?.pull = nil }
        } else if let pullID, let pull = candidates.first(where: { $0.id == pullID }) {
            add(pull.url, pull: pull)
        }
        request = source
        let directKeys = keys
        for url in urls {
            add(url, pull: candidates.first { $0.url.absoluteString.caseInsensitiveCompare(url.absoluteString) == .orderedSame })
        }
        // Only direct references may link additional PRs. Another PR sharing a
        // secondary key on a linked PR is not evidence about this item.
        if pullID == nil && !directKeys.isEmpty {
            for pull in candidates {
                if !directKeys.isDisjoint(with: pull.linearIssueKeys) {
                    add(pull.url, pull: pull)
                } else if let detail = details[pull.id], detail.headRefOid == pull.headRefOid,
                          !directKeys.isDisjoint(with: GitHubPullRequest.linearIssueKeys(in: detail.body)) {
                    add(pull.url, pull: pull)
                }
            }
        }
        github = references
        let includesGitHub = matchesAccount && (pullID != nil || references.contains { $0.pull != nil })
        githubLogin = includesGitHub ? login : nil
        githubSyncedAt = includesGitHub ? lastSync : nil
        // A Linear comment or description can name the PR even when the PR
        // doesn't mention the issue. Only follow links back to the source PR.
        var linkedIDs = Set<String>()
        if matchesAccount, pullID != nil, let url = references.first?.url {
            for record in Self.records(linkingTo: url, rows: linear.rows, cached: cached) {
                linkedIDs.insert(record.id)
                if let key = record.identifier { keys.insert(key) }
            }
        }
        linearIssueKeys = keys.sorted()
        func matches(_ record: LinearRecord) -> Bool {
            record.id == recordID || linkedIDs.contains(record.id) || record.identifier.map(keys.contains) == true
        }
        var rows = primary.map { [$0] } ?? []
        if matchesAccount {
            rows += linear.rows.filter { row in
                row.id != primary?.id && (row.issue.map(matches) == true || row.project.map(matches) == true)
            }
        }
        linearNotifications = rows.map {
            Notification(row: $0, locallyRead: linear.localRead($0.id), snoozedUntil: linear.snoozedUntil($0.id))
        }
        linearRecords = cached.filter(matches)
        let includesLinear = !linearRecords.isEmpty || !rows.isEmpty || (matchesAccount && recordID != nil)
        linearWorkspace = includesLinear ? linear.connection : nil
        linearSyncedAt = includesLinear ? linear.syncedAt : nil
    }

    private static func records(linkingTo url: URL, rows: [LinearNotification], cached: [LinearRecord]) -> [LinearRecord] {
        func linksToPull(_ text: String?) -> Bool {
            guard let text, text.contains("#") || text.contains("/pull/") else { return false }
            return pullURLs(in: text).contains { $0.absoluteString.caseInsensitiveCompare(url.absoluteString) == .orderedSame }
        }
        let notifications = rows.filter { linksToPull($0.comment?.body) || linksToPull($0.title) }
        return notifications.compactMap { $0.issue ?? $0.project }
            + cached.filter { linksToPull($0.description) || linksToPull($0.name) }
    }

    private static func pullURLs(in text: String) -> [URL] {
        let links = text.matches(of: /https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/([1-9][0-9]*)\b/)
        let labels = text.matches(of: /(?:^|[^\w.\/-])([\w.-]+\/[\w.-]+)#([1-9][0-9]*)\b/)
        return (links + labels).map { GitHubClient.webURL("\($0.1)/pull/\($0.2)") }
    }

    func debugJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(date.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    var messageContext: String {
        var parts: [String] = []
        if let request {
            let pull = request.github == nil ? nil : github.first?.pull
            parts = [pull?.title == request.title ? nil : request.title, request.github?.reason.label,
                     pull == nil ? request.github?.head : nil,
                     request.approval?.destination, request.condition?.tab.url.absoluteString,
                     request.workflow?.label, request.outcome, request.linearReceipt?.url?.absoluteString]
                .compactMap { $0 }
        } else if let row = linearNotifications.first?.row {
            parts.append("Linear · \(row.messageContext)")
        }
        for reference in github {
            if let pull = reference.pull, pull.id == request?.github?.pullID {
                parts.append(pull.messageContext)
            } else if !parts.contains(reference.url.absoluteString) {
                parts.append(reference.url.absoluteString)
            }
        }
        var identifiers = Set<String>()
        let records = linearRecords + linearNotifications.compactMap { $0.row.issue ?? $0.row.project }
        for record in records where identifiers.insert(record.id).inserted {
            if let url = record.url, !parts.contains(where: { $0.contains(url.absoluteString) }) {
                parts.append("\(record.identifier ?? record.name) · \(url.absoluteString)")
            }
        }
        return parts.joined(separator: "\n")
    }
}

extension InboxItem {
    @MainActor func context(in state: FritzState) -> InboxItemContext {
        let account = state.github.account?.id
        var pulls = state.github.pulls
        var ids = Set(pulls.map(\.id))
        // Keep reverse links available before the first live refresh after relaunch.
        for request in state.workspace.inbox.requests {
            guard let alert = request.github, alert.active, alert.accountID == account,
                  let pull = alert.pull, ids.insert(pull.id).inserted else { continue }
            pulls.append(pull)
        }
        return InboxItemContext(item: self, accountID: account, pulls: pulls,
                                login: state.github.account?.login, lastSync: state.github.lastSync,
                                details: state.github.repairContexts, linear: state.linear)
    }
}
