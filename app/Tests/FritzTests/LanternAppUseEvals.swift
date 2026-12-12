import Foundation
import Fritz
import XCTest
@testable import FritzApp

/// Read-only checks against the private Lantern example. Normal test runs skip these.
@MainActor
final class LanternAppUseEvals: XCTestCase {
    private struct Issue: Codable {
        let id: String
        let identifier: String
        let name: String
        let description: String
        let url: URL
    }

    private func withLantern(_ run: (LinearStore) async throws -> Void) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["FRITZ_LANTERN_EVAL_AGENT"] else { throw XCTSkip("Run mise eval-lantern.") }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var child = env.filter { ["HOME", "PATH", "TMPDIR"].contains($0.key) }
        child["FRITZ_DATA_DIR"] = root.path
        let agent = AgentClient(executableURL: URL(fileURLWithPath: path), environment: child)
        agent.start()
        defer { agent.stop() }
        let linear = LinearStore(agent: agent, database: AppDatabase(directory: root))
        await linear.restore()
        guard linear.connection?.name == "rel-me" else {
            return XCTFail("Connect the staged agent to the Lantern Linear workspace before running this eval.")
        }
        try await run(linear)
    }

    private func issue(_ key: String, in linear: LinearStore) async throws -> Issue {
        let result: LinearItemResponse<Issue> = try await linear.read("issue", variables: ["id": key])
        guard result.item.identifier == key, result.item.name.hasPrefix("[Lantern demo]") else {
            throw AgentFailure(message: "Expected a Lantern demo issue for \(key).")
        }
        return result.item
    }

    func testPMReconcileReleaseDiscussion() async throws {
        try await withLantern { linear in
            let _: LinearPageResponse<LinearNotification> = try await linear.read("inbox")
            let tracker = try await issue("REL-10", in: linear)
            let search: LinearPageResponse<LinearRecord> = try await linear.read(
                "issues", variables: ["filter": ["title": ["containsIgnoreCase": "Lantern"]]])
            for (key, number) in [("REL-7", 2), ("REL-8", 4), ("REL-9", 6)] {
                let item = try await issue(key, in: linear)
                XCTAssertTrue(search.page.nodes.contains { $0.id == item.id }, "Missing \(key) from triage")
                XCTAssertTrue(tracker.description.contains(item.url.absoluteString), "Missing \(key) from release")
                XCTAssertTrue(item.description.contains("github.com/gabriel/lantern-fritz-demo/pull/\(number)"))
                let comments: LinearParentPage<LinearComment> = try await linear.read("comments", variables: ["id": item.id])
                XCTAssertTrue(comments.parent.page.nodes.contains { $0.body.contains("Decision") }, "No decision for \(key)")
            }
        }
    }

    func testDeveloperCheckAssignmentsAndReviewFeedback() async throws {
        try await withLantern { linear in
            let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".github")
            let token = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            let client = GitHubClient(token: token)
            let account = try await client.account()
            let repo = GitHubRepository(id: 1493309370, name: "lantern-fritz-demo",
                                        owner: .init(login: "gabriel", type: "User"), archived: false)
            let pulls = try await client.pulls(in: repo)
            XCTAssertFalse(pulls.contains { $0.number == 6 }, "Merged work reappeared in open pulls")
            for (number, key) in [(2, "REL-7"), (4, "REL-8")] {
                let pull = try XCTUnwrap(pulls.first { $0.number == number }, "Expected open PR #\(number)")
                XCTAssertTrue(pull.isAssigned(to: account.login))
                XCTAssertTrue(pull.linearIssueKeys.contains(key))
                XCTAssertEqual(pull.statusCheckRollup?.state, "SUCCESS")
                let context = try await client.repairContext(for: pull)
                let item = try await issue(key, in: linear)
                XCTAssertTrue(context.body.contains(item.url.absoluteString))
                XCTAssertTrue(item.description.contains(pull.url.absoluteString))
                if number == 4 {
                    XCTAssertEqual(pull.linearIssueKeys, ["REL-8", "REL-11"])
                    let regression = try await issue("REL-11", in: linear)
                    XCTAssertTrue(context.body.contains(regression.url.absoluteString))
                    XCTAssertTrue(regression.description.contains(pull.url.absoluteString))
                    let discussion: LinearParentPage<LinearComment> = try await linear.read(
                        "comments", variables: ["id": regression.id])
                    XCTAssertTrue(discussion.parent.page.nodes.contains { $0.body.contains(String(pull.headRefOid.prefix(7))) })
                    XCTAssertTrue(context.reviewThreads.nodes.contains { !$0.isResolved && $0.path == "packing.py" })
                }
            }
        }
    }
}
