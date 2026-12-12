import Foundation

struct GitHubAccount: Decodable, Sendable {
    let id: Int
    let login: String
}

struct GitHubOwner: Decodable, Sendable {
    let login: String
    let type: String
    var isOrganization: Bool { type == "Organization" }
}

struct GitHubRepository: Decodable, Identifiable, Sendable {
    let id: Int
    let name: String
    let owner: GitHubOwner
    let archived: Bool
    var fullName: String { "\(owner.login)/\(name)" }
    var apiPath: String { "/repos/\(fullName)" }
    var url: URL { GitHubClient.webURL(fullName) }
}

struct GitHubPullRequest: Decodable, Identifiable, Sendable {
    struct Login: Decodable, Sendable { let login: String }
    struct Assignees: Decodable, Sendable { let nodes: [Login] }
    struct Rollup: Decodable, Sendable { let state: String }
    struct ReviewRequests: Decodable, Sendable {
        struct Request: Decodable, Sendable {
            struct Reviewer: Decodable, Sendable { let login: String? }
            let requestedReviewer: Reviewer?
        }
        let nodes: [Request]
    }
    struct Repository: Decodable, Sendable { let nameWithOwner: String }

    let id: String
    let number: Int
    let title: String
    let updatedAt: String
    let headRefOid: String
    let headRepository: Repository?
    let repository: Repository
    let author: Login?
    let assignees: Assignees
    let reviewRequests: ReviewRequests
    let reviewDecision: String?
    let statusCheckRollup: Rollup?

    // A title reference is a lookup hint, never authority to read or change an issue.
    var linearIssueKeys: [String] { Self.linearIssueKeys(in: title) }

    static func linearIssueKeys(in title: String) -> [String] {
        var seen = Set<String>()
        return title.matches(of: /\b[A-Z][A-Z0-9]{1,15}-[1-9][0-9]*\b/).compactMap { match in
            let key = String(match.output)
            return seen.insert(key).inserted ? key : nil
        }
    }

    var fullName: String { repository.nameWithOwner }
    var label: String { "\(fullName)#\(number)" }
    var url: URL { GitHubClient.webURL("\(fullName)/pull/\(number)") }
    var checksURL: URL { url.appending(path: "checks") }
    var hasFailingChecks: Bool {
        statusCheckRollup?.state == "FAILURE" || statusCheckRollup?.state == "ERROR"
    }
    var apiPath: String { "/repos/\(fullName)" }

    func isAuthored(by login: String) -> Bool { author?.login.caseInsensitiveCompare(login) == .orderedSame }
    func isAssigned(to login: String) -> Bool {
        assignees.nodes.contains { $0.login.caseInsensitiveCompare(login) == .orderedSame }
    }
    func isReviewRequested(from login: String) -> Bool {
        reviewRequests.nodes.contains { $0.requestedReviewer?.login?.caseInsensitiveCompare(login) == .orderedSame }
    }
}

struct GitHubRun: Decodable, Identifiable, Sendable {
    let id: Int
    let name: String
    let status: String
    let conclusion: String?
    let htmlURL: URL

    enum CodingKeys: String, CodingKey {
        case id, name, status, conclusion
        case htmlURL = "html_url"
    }

    var canRerun: Bool {
        status == "completed" && ["failure", "timed_out", "cancelled"].contains(conclusion ?? "")
    }
}

struct GitHubAPIError: LocalizedError {
    let message: String
    let retryAfter: Date?
    var errorDescription: String? { message }

    init(_ message: String, retryAfter: Date? = nil) {
        self.message = message
        self.retryAfter = retryAfter
    }
}

struct GitHubClient: Sendable {
    private struct Envelope<Value: Decodable>: Decodable {
        let data: Value?
        let errors: [Problem]?
        struct Problem: Decodable { let type: String? }
    }
    private struct PullPage: Decodable {
        struct Repository: Decodable { let pullRequests: Connection }
        struct Connection: Decodable {
            let nodes: [GitHubPullRequest]
            let pageInfo: PageInfo
        }
        struct PageInfo: Decodable {
            let hasNextPage: Bool
            let endCursor: String?
        }
        let repository: Repository?
    }
    private struct Runs: Decodable {
        let workflowRuns: [GitHubRun]
        enum CodingKeys: String, CodingKey { case workflowRuns = "workflow_runs" }
    }
    private struct Empty: Encodable {}

    enum Review: String, Sendable {
        case approve = "APPROVE"
        case requestChanges = "REQUEST_CHANGES"

        var title: String { self == .approve ? "Approve" : "Request Changes" }
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: RedirectPolicy(), delegateQueue: nil)
    }()

    private let token: String
    init(token: String) { self.token = token }

    static func webURL(_ path: String) -> URL {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "github.com"
        url.path = "/" + path
        return url.url!
    }

    func account() async throws -> GitHubAccount {
        try decode(await request("/user").0)
    }

    func repositories() async throws -> [GitHubRepository] {
        try await pages("/user/repos", query: [.init(name: "sort", value: "full_name")]) {
            try decode($0, as: [GitHubRepository].self)
        }
    }

    func organizations() async throws -> [String] {
        struct Organization: Decodable { let login: String }
        return try await pages("/user/orgs") { try decode($0, as: [Organization].self) }.map(\.login)
    }

    func pulls(in repo: GitHubRepository) async throws -> [GitHubPullRequest] {
        struct Body: Encodable {
            struct Variables: Encodable {
                let owner: String
                let name: String
                let cursor: String?
            }
            let query: String
            let variables: Variables
        }
        var pulls: [GitHubPullRequest] = []
        var cursor: String?
        repeat {
            let body = Body(query: Self.pullQuery, variables: .init(owner: repo.owner.login, name: repo.name, cursor: cursor))
            let (bytes, _) = try await request("/graphql", method: "POST", body: JSONEncoder().encode(body))
            let envelope = try decode(bytes, as: Envelope<PullPage>.self)
            if envelope.errors?.contains(where: { $0.type == "RATE_LIMITED" }) == true {
                throw GitHubAPIError("GitHub’s rate limit was reached. Sync will retry later.",
                                     retryAfter: .now.addingTimeInterval(900))
            }
            guard envelope.errors?.isEmpty != false, let page = envelope.data?.repository?.pullRequests else {
                throw GitHubAPIError("Could not read pull requests for \(repo.fullName). Check repository and token access.")
            }
            pulls.append(contentsOf: page.nodes)
            guard page.pageInfo.hasNextPage else { break }
            guard let next = page.pageInfo.endCursor, next != cursor else {
                throw GitHubAPIError("GitHub returned an invalid pull request page for \(repo.fullName).")
            }
            cursor = next
        } while !Task.isCancelled
        try Task.checkCancellation()
        return pulls
    }

    func runs(for pull: GitHubPullRequest) async throws -> [GitHubRun] {
        try await pages(pull.apiPath + "/actions/runs",
                        query: [.init(name: "head_sha", value: pull.headRefOid)]) {
            try decode($0, as: Runs.self).workflowRuns
        }
    }

    func repairContext(for pull: GitHubPullRequest) async throws -> GitHubRepairContext {
        struct Query: Encodable {
            let query: String
            let variables: [String: String]
        }
        struct NodeResult: Decodable { let node: GitHubRepairContext? }
        let body = Query(query: Self.repairQuery, variables: ["id": pull.id])
        let (bytes, _) = try await request("/graphql", method: "POST", body: JSONEncoder().encode(body))
        let response = try decode(bytes, as: Envelope<NodeResult>.self)
        guard response.errors?.isEmpty != false, let context = response.data?.node else {
            throw GitHubAPIError("Could not load review and check details. Check pull request access and try again.")
        }
        guard context.headRefOid == pull.headRefOid, context.state == "OPEN" else {
            throw GitHubAPIError("The pull request changed on GitHub. Refresh before preparing a repair.")
        }
        return context
    }

    func rerun(_ run: GitHubRun, for pull: GitHubPullRequest) async throws {
        _ = try await request(pull.apiPath + "/actions/runs/\(run.id)/rerun-failed-jobs", method: "POST",
                              body: JSONEncoder().encode(Empty()))
    }

    func comment(_ text: String, on pull: GitHubPullRequest) async throws {
        _ = try await request(pull.apiPath + "/issues/\(pull.number)/comments", method: "POST",
                              body: JSONEncoder().encode(["body": text]))
    }

    func assign(_ assigned: Bool, login: String, pull: GitHubPullRequest) async throws {
        struct Assignment: Decodable { let assignees: [GitHubPullRequest.Login] }
        let (bytes, _) = try await request(pull.apiPath + "/issues/\(pull.number)/assignees",
                                           method: assigned ? "POST" : "DELETE",
                                           body: JSONEncoder().encode(["assignees": [login]]))
        let result = try decode(bytes, as: Assignment.self)
        guard result.assignees.contains(where: { $0.login.caseInsensitiveCompare(login) == .orderedSame }) == assigned else {
            throw GitHubAPIError("GitHub did not update the assignment. Check repository permissions and assignment eligibility.")
        }
    }

    func review(_ review: Review, text: String, pull: GitHubPullRequest) async throws {
        var payload = ["event": review.rawValue, "commit_id": pull.headRefOid]
        if !text.isEmpty { payload["body"] = text }
        _ = try await request(pull.apiPath + "/pulls/\(pull.number)/reviews", method: "POST",
                              body: JSONEncoder().encode(payload))
    }

    func merge(_ pull: GitHubPullRequest) async throws {
        struct Result: Decodable { let merged: Bool }
        let (bytes, _) = try await request(pull.apiPath + "/pulls/\(pull.number)/merge", method: "PUT",
                                           body: JSONEncoder().encode(["sha": pull.headRefOid]))
        guard try decode(bytes, as: Result.self).merged else {
            throw GitHubAPIError("GitHub did not merge this pull request.")
        }
    }

    private func pages<Value>(_ path: String, query: [URLQueryItem] = [],
                              decodePage: (Data) throws -> [Value]) async throws -> [Value] {
        var results: [Value] = []
        var page = 1
        while true {
            let (bytes, response) = try await request(path, query: query + [
                .init(name: "per_page", value: "100"), .init(name: "page", value: String(page))
            ])
            results.append(contentsOf: try decodePage(bytes))
            // Keep the request origin and endpoint fixed across pagination.
            guard response.value(forHTTPHeaderField: "Link")?.contains("rel=\"next\"") == true else { return results }
            page += 1
        }
    }

    private func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET",
                         body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        var url = URLComponents()
        url.scheme = "https"
        url.host = "api.github.com"
        url.path = path
        url.queryItems = query.isEmpty ? nil : query
        guard let endpoint = url.url else { throw GitHubAPIError("Could not build the GitHub request.") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let result: (Data, URLResponse)
        do {
            result = try await Self.session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw GitHubAPIError("Could not reach GitHub. Check your connection and try again.")
        }
        guard let response = result.1 as? HTTPURLResponse else {
            throw GitHubAPIError("GitHub returned an invalid response.")
        }
        let throttled = response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
            || response.value(forHTTPHeaderField: "Retry-After") != nil
        switch response.statusCode {
        case 200..<300: return (result.0, response)
        case 401: throw GitHubAPIError("GitHub rejected the token. Reconnect with a valid token.")
        case 429,
             403 where throttled:
            let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init)
            let retry = seconds.map { Date.now.addingTimeInterval($0) }
                ?? reset.map(Date.init(timeIntervalSince1970:)) ?? .now.addingTimeInterval(300)
            throw GitHubAPIError("GitHub’s rate limit was reached. Sync will retry later.", retryAfter: retry)
        case 405, 409, 422:
            throw GitHubAPIError("GitHub refused the action. Check the pull request, branch rules, and permissions on GitHub.")
        case 403, 404:
            throw GitHubAPIError("GitHub denied access to this resource. Check token permissions and organization SSO.")
        default:
            throw GitHubAPIError("GitHub returned HTTP \(response.statusCode). Check the destination before retrying a write.")
        }
    }

    private func decode<Value: Decodable>(_ bytes: Data, as: Value.Type = Value.self) throws -> Value {
        do { return try JSONDecoder().decode(Value.self, from: bytes) }
        catch { throw GitHubAPIError("GitHub returned an unexpected response.") }
    }

    private static let repairQuery = """
        query FritzRepairContext($id: ID!) {
          node(id: $id) {
            ... on PullRequest {
              headRefOid state body
              reviewThreads(first: 40) {
                nodes {
                  isResolved path line
                  comments(last: 2) { nodes { body author { login } } }
                }
              }
              statusCheckRollup {
                contexts(first: 50) {
                  nodes {
                    ... on CheckRun { name conclusion }
                    ... on StatusContext { context state }
                  }
                }
              }
            }
          }
        }
        """

    private static let pullQuery = """
        query FritzPullRequests($owner: String!, $name: String!, $cursor: String) {
          repository(owner: $owner, name: $name) {
            pullRequests(states: OPEN, first: 50, after: $cursor, orderBy: {field: UPDATED_AT, direction: DESC}) {
              pageInfo { hasNextPage endCursor }
              nodes {
                id number title updatedAt headRefOid headRepository { nameWithOwner }
                repository { nameWithOwner } author { login }
                assignees(first: 20) { nodes { login } }
                reviewRequests(first: 100) { nodes { requestedReviewer { ... on User { login } } } }
                reviewDecision statusCheckRollup { state }
              }
            }
          }
        }
        """
}
