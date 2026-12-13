import AppKit
import XCTest
import Fritz
import FritzState
import FritzUpdates
@testable import FritzApp

@MainActor final class WorkspaceTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fritz-workspace-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testSingleConversationRestoresDraftWithoutInheritingFolderAccess() async throws {
        let root = try directory()
        let repository = ProjectRepository(directory: root)
        let legacy = try await repository.createProject(name: "Old", directory: root, defaultDirectory: root)
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restoreConversation()
        let chat = try XCTUnwrap(workspace.selectedChat)
        XCTAssertNil(chat.projectPath)
        XCTAssertNotEqual(chat.threadID, legacy.thread.id)
        chat.draft = "A private draft"
        await workspace.shutdown()

        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await reopened.restoreConversation()
        XCTAssertEqual(reopened.selectedChat?.threadID, chat.threadID)
        XCTAssertEqual(reopened.selectedChat?.draft, "A private draft")
        let selection = try await repository.selection()
        XCTAssertEqual(selection?.thread.id, legacy.thread.id)
        try reopened.appSettings.setDefaultInstructions("Use metric units")
        XCTAssertEqual(reopened.selectedChat?.chatInstructions, "Use metric units")
    }

    func testInboxStartsFolderlessDraftOnceAndRestoresUnfinishedRequests() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        XCTAssertTrue(workspace.inbox.capture("Compare train options", projectID: nil))
        let capture = try XCTUnwrap(workspace.inbox.requests.first)

        await workspace.startInboxChat(capture, projectID: nil)
        let chat = try XCTUnwrap(workspace.selectedChat)
        XCTAssertEqual(chat.draft, "Compare train options")
        XCTAssertNil(chat.projectPath)
        XCTAssertTrue(workspace.sidebarProjects.isEmpty)
        chat.draft = "Compare Saturday trains"
        let saved = await chat.savePreferences()
        XCTAssertTrue(saved)

        let proposal = IntegrationApproval(title: "Create Reminder?", destination: "Test", content: "Send lease",
                                           action: "Create Reminder")
        XCTAssertTrue(workspace.inbox.propose(proposal, projectID: nil, threadID: chat.threadID, entryID: UUID()))
        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await reopened.restore()
        XCTAssertEqual(reopened.inbox.attentionCount, 1)
        XCTAssertEqual(reopened.inbox.requests.first { $0.id == proposal.id }?.status, .interrupted)
        XCTAssertEqual(reopened.inbox.requests.first { $0.id == capture.id }?.startedThreadID, chat.threadID)
        await reopened.startInboxChat(capture, projectID: nil)
        XCTAssertEqual(reopened.selectedChat?.draft, "Compare Saturday trains")
        let chats = try await reopened.repository.threads(in: ProjectRepository.standaloneID, includeArchived: false)
        XCTAssertEqual(chats.rows.map(\.id), [chat.threadID])
    }

    func testLongMessageCapturedInInboxBecomesACompleteDraft() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        let projectID = try await workspace.createProject(name: "Notes", directory: root)
        let threadID = try XCTUnwrap(workspace.selectedThreadID)
        let text = String(repeating: "Synthetic lake note.\n", count: 300) + "Keep the ending."
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture", provider: .openAICompatible, modelID: "fixture"))
        _ = try await workspace.repository.beginTurn(thread: threadID, turn: UUID(), prompt: text,
            preferences: .init(), model: model, projectPath: root.path)
        let entries = try await workspace.repository.transcript(threadID)
        let message = try XCTUnwrap(entries.first { $0.role == "user" })
        XCTAssertTrue(message.hasMoreBody)

        await workspace.captureChatMessage(message, projectID: projectID, threadID: threadID)
        let request = try XCTUnwrap(workspace.inbox.requests.first)
        XCTAssertEqual(request.entryID, message.id)
        XCTAssertEqual(request.threadID, threadID)
        await workspace.startInboxChat(request, projectID: projectID)
        XCTAssertTrue(workspace.selectedChat?.draft == text, "The draft should include the complete saved message.")
    }

    func testLinearInboxKeepsLastCompleteSnapshotUntilAReplacementFinishes() async throws {
        let root = try directory()
        let scenario = root.appendingPathComponent("scenario")
        let original = UUID(), replacement = UUID()
        let script = #"""
        import json, pathlib, sys
        scenario, first, second = sys.argv[1:]
        for line in sys.stdin:
            request = json.loads(line)
            mode = pathlib.Path(scenario).read_text()
            reply = {"id": request["id"], "type": "result"}
            if request["method"] == "linear.status":
                reply["result"] = {"connection": {"organization": "org", "viewer": mode if mode == "other" else "me", "name": "Test"}}
            elif request["params"]["variables"].get("after"):
                reply.update(type="error", message="Page interrupted")
            else:
                reply_id = "reply-2" if mode == "reply" else "reply-1"
                node = {"id": first if mode in ("first", "edit", "reply") else second, "type": "issueCommentMention",
                        "updatedAt": "2026-12-09T15:0" + ("0" if mode == "first" else "1") + ":00Z",
                        "createdAt": "2026-12-09T15:00:00Z",
                        "issue": {"id": "issue-1", "name": "Packing list"},
                        "comment": {"id": reply_id, "body": mode,
                                    "createdAt": "2026-12-09T15:02:00Z" if mode == "reply" else "2026-12-09T15:00:00Z"}}
                page = {"nodes": [node], "pageInfo": {"hasNextPage": mode == "partial", "endCursor": "next"}}
                reply["result"] = {"data": {"page": page}}
            print(json.dumps(reply), flush=True)
        """#
        func select(_ scenarioName: String) throws {
            try scenarioName.write(to: scenario, atomically: true, encoding: .utf8)
        }
        try select("first")
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script, scenario.path, original.uuidString, replacement.uuidString])
        agent.start()
        defer { agent.stop() }
        let database = AppDatabase(directory: root)
        let store = LinearStore(agent: agent, database: database)
        await store.restore()
        await store.refresh()
        let first = try XCTUnwrap(store.rows.first)
        XCTAssertEqual(first.id, original)
        store.triage(first, read: true)
        try select("partial")
        await store.refresh(manual: true)
        XCTAssertNotNil(store.error)
        let reopened = LinearStore(agent: agent, database: database)
        await reopened.restore()
        XCTAssertEqual(reopened.rows.map(\.id), [original])
        XCTAssertEqual(reopened.unreadCount, 0)
        try select("edit")
        await reopened.refresh(manual: true)
        XCTAssertEqual(reopened.rows.first?.comment?.body, "edit")
        XCTAssertEqual(reopened.unreadCount, 0, "Editing the same comment should preserve local triage")
        let identity = try XCTUnwrap(reopened.connection)
        let trigger = ItemWorkflow.Trigger.notification(identity: identity, recordID: "issue-1",
                                                        after: try XCTUnwrap(linearDate("2026-12-09T15:00:30Z")))
        let workflow = ItemWorkflow(trigger: trigger, subject: "Packing list", modelID: "demo", directory: nil, access: .disabled)
        func event() -> ItemWorkflow.Event? {
            workflow.match(account: nil, pulls: [], connection: reopened.connection, notifications: reopened.rows)
        }
        XCTAssertNil(event(), "Editing an old notification must not start a new workflow.")
        reopened.triage(first, until: .now.addingTimeInterval(3600))
        try select("reply")
        await reopened.refresh(manual: true)
        XCTAssertEqual(reopened.rows.first?.id, original)
        let reply = try XCTUnwrap(reopened.rows.first)
        XCTAssertEqual(reply.comment?.id, "reply-2")
        guard case .notification(let match) = event() else { return XCTFail("Missed a new grouped reply") }
        XCTAssertEqual(match.comment?.id, "reply-2")
        XCTAssertFalse(reopened.isRead(reply))
        XCTAssertTrue(reopened.isSnoozed(reply))
        reopened.triage(reply)
        XCTAssertEqual(reopened.unreadCount, 1, "A different reply in the same group needs attention")
        reopened.triage(first, read: true)
        XCTAssertEqual(reopened.unreadCount, 1, "A stale selection must not mark the new reply read")
        try select("second")
        await reopened.refresh(manual: true)
        XCTAssertEqual(reopened.rows.map(\.id), [replacement])
        XCTAssertEqual(reopened.unreadCount, 1)
        try select("other")
        await reopened.restore()
        XCTAssertTrue(reopened.rows.isEmpty)
        XCTAssertNil(workflow.match(account: nil, pulls: [], connection: reopened.connection, notifications: [reply]))
        XCTAssertNil(reopened.syncedAt)
    }

    func testLinearChatWritesRequireApprovalForTheCapturedConnection() async throws {
        let root = try directory()
        let log = root.appendingPathComponent("linear-writes")
        let script = #"""
        import json, pathlib, sys

        writes = pathlib.Path(sys.argv[1])
        identity = {"organization": "org", "viewer": "viewer", "name": "Test"}
        for line in sys.stdin:
            request = json.loads(line)
            method = request["method"]
            if method == "linear.status":
                result = {"connection": identity, "canWrite": identity is not None}
            elif method == "linear.teams":
                result = {"data": {"page": {"nodes": [{"key": "TEST", "name": "Demo", "id": "team-id"}],
                                            "pageInfo": {"hasNextPage": False}}}}
            elif method == "linear.issue":
                result = {"data": {"item": {"id": "issue-id", "identifier": "TEST-12", "name": "Target"}}}
            elif method == "linear.disconnect":
                identity = None
                result = {"revoked": True}
            elif method in ("linear.createIssue", "linear.updateIssue", "linear.createComment"):
                with writes.open("a") as output:
                    output.write(json.dumps(request["params"]["variables"]) + "\n")
                item = {"id": "comment-id"} if method == "linear.createComment" else {"id": "issue-id", "identifier": "TEST-12"}
                result = {"data": {"write": {"success": True, "item": item}}}
            else:
                print(json.dumps({"type": "error", "id": request["id"], "message": "No fixture for " + method}), flush=True)
                continue
            print(json.dumps({"type": "result", "id": request["id"], "result": result}), flush=True)
        """#
        let database = AppDatabase(directory: root)
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script, log.path])
        agent.start()
        defer { agent.stop() }
        let linear = LinearStore(agent: agent, database: database)
        let integrations = DesktopIntegrations(database: database, agent: agent, linear: linear)
        await linear.restore()
        let scope = await integrations.scope()
        let arguments = #"{"issue":"TEST-12","body":"Synthetic test comment"}"#

        let declined = await integrations.execute(.postLinearComment, details: arguments, scope: scope) { approval in
            XCTAssertEqual(approval.destination, "Test · TEST-12 · Target")
            XCTAssertEqual(approval.linearTarget?.id, "issue-id")
            XCTAssertEqual(approval.linearIdentity?.viewer, "viewer")
            XCTAssertEqual(approval.content, "Synthetic test comment")
            return false
        }
        XCTAssertEqual(declined["error"] as? String, "The Linear change was not approved. Do not retry.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))

        let inbox = InboxStore(database: database)
        inbox.restore()
        let created = await integrations.execute(.createLinearIssue,
            details: #"{"teamKey":"TEST","title":"Target","description":"Export maps"}"#, scope: scope) { approval in
                XCTAssertEqual(approval.destination, "Test · TEST · Demo")
                XCTAssertEqual(approval.content, "Target\n\nExport maps")
                return inbox.propose(approval, projectID: nil, threadID: UUID(), entryID: UUID())
                    && inbox.update(approval.id, status: .acting)
            }
        XCTAssertEqual(created["identifier"] as? String, "TEST-12")
        let proposal = try XCTUnwrap(inbox.requests.first)
        inbox.completeApproval(proposal.id, result: created)
        inbox.restore()
        XCTAssertEqual(inbox.requests.first?.linearReceipt?.identifier, "TEST-12")
        XCTAssertEqual(inbox.requests.first?.approval?.linearTarget?.id, "team-id")
        let updated = await integrations.execute(.updateLinearIssue,
            details: #"{"issue":"TEST-12","description":"Preserve duplicate maps"}"#, scope: scope) { approval in
                XCTAssertEqual(approval.destination, "Test · TEST-12 · Target")
                XCTAssertTrue(approval.content.contains("Preserve duplicate maps"))
                return true
            }
        XCTAssertEqual(updated["id"] as? String, "issue-id")
        let approved = await integrations.execute(.postLinearComment, details: arguments, scope: scope) { _ in true }
        XCTAssertEqual(approved["id"] as? String, "comment-id")
        let writes = try String(contentsOf: log, encoding: .utf8)
        let fields = try writes.split(separator: "\n").map { try JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
        XCTAssertEqual(fields.map { $0["teamID"] ?? $0["id"] }, ["team-id", "issue-id", "issue-id"])
        XCTAssertEqual(fields.first?["title"], "Target")
        XCTAssertEqual(fields.compactMap { $0["description"] }, ["Export maps", "Preserve duplicate maps"])
        XCTAssertEqual(fields.last?["body"], "Synthetic test comment")

        let disconnected = await integrations.execute(.postLinearComment, details: arguments, scope: scope) { _ in
            await linear.disconnect()
            return true
        }
        XCTAssertEqual(disconnected["error"] as? String, "Linear write access changed. Start a new turn.")
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), writes)
    }

    func testLinearIssueAfterDeclinedChatPreviewAndLostAccess() async throws {
        let root = try directory()
        let mode = root.appending(path: "mode")
        try "online".write(to: mode, atomically: true, encoding: .utf8)
        let script = #"""
        import json, pathlib, sys, uuid
        issue = {"id": str(uuid.uuid4()), "identifier": "REL-8", "name": "Packing list",
                 "url": "https://linear.app/example/issue/REL-8", "description": "Preserve duplicates. See PR #4."}
        def mention(item):
            return {"id": str(uuid.uuid4()), "type": "issueCommentMention", "issue": item,
                    "comment": {"id": "reply", "body": "Two maps? " * 300 + "Final line", "createdAt": "2026-12-10T10:00:00Z"},
                    "createdAt": "2026-12-10T10:00:00Z", "updatedAt": "2026-12-10T10:00:00Z"}
        rows = [mention(issue), mention(dict(issue, id=str(uuid.uuid4()), identifier="REL-80", url=issue["url"]+"0"))]
        rows[0]["comment"]["body"] += " https://github.com/demo/trails/pull/40/checks demo/trails#40"
        for line in sys.stdin:
            request = json.loads(line)
            mode = pathlib.Path(sys.argv[1]).read_text()
            if request["method"] == "linear.status":
                result = {"connection": {"organization": "org", "viewer": "viewer", "name": "Test"}, "canWrite": True}
            elif request["method"] == "linear.inbox":
                result = {"data": {"page": {"nodes": rows, "pageInfo": {"hasNextPage": False}}}}
            elif request["method"] == "linear.issue":
                result = {"data": {"item": issue}} if mode == "online" else {"failure": mode}
            else:
                print(json.dumps({"type": "error", "id": request["id"], "message": "Unexpected request"}), flush=True)
                continue
            print(json.dumps({"type": "result", "id": request["id"], "result": result}), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script, mode.path])
        agent.start()
        defer { agent.stop() }
        let database = AppDatabase(directory: root)
        let linear = LinearStore(agent: agent, database: database)
        await linear.restore()
        await linear.refresh()
        let mention = try XCTUnwrap(linear.rows.first { $0.issue?.identifier == "REL-8" })
        XCTAssertTrue(mention.messageContext.contains("REL-8"))
        linear.triage(mention, until: .now.addingTimeInterval(3600))
        XCTAssertEqual(linear.unreadCount, 1)

        let key = ["id": "REL-8"]
        let online: LinearItemResponse<LinearRecord> = try await linear.read("issue", variables: key)
        let integrations = DesktopIntegrations(database: database, agent: agent, linear: linear)
        let scope = await integrations.scope()
        let declined = await integrations.execute(.postLinearComment, details: #"{"issue":"REL-8","body":"Ship it"}"#,
                                                   scope: scope) { _ in false }
        XCTAssertEqual(declined["error"] as? String, "The Linear change was not approved. Do not retry.")

        try "offline".write(to: mode, atomically: true, encoding: .utf8)
        let reopened = LinearStore(agent: agent, database: database)
        await reopened.restore()
        XCTAssertTrue(reopened.isSnoozed(mention))
        let pull = try JSONDecoder().decode(GitHubPullRequest.self, from: Data(#"""
            {"id":"pr-4","title":"[REL-8] Fix export","number":4,"updatedAt":"2026-12-10T10:00:00Z",
             "headRefOid":"revision","repository":{"nameWithOwner":"demo/trails"},
             "assignees":{"nodes":[]},"reviewRequests":{"nodes":[]},"statusCheckRollup":{"state":"FAILURE"}}
            """#.utf8))
        let alert = GitHubInboxAlert(accountID: 12, repositoryID: 4, pullID: pull.id, repository: pull.fullName,
                                    number: 4, reason: .failingChecks, head: pull.headRefOid, pull: pull)
        let inbox = InboxStore(database: database)
        inbox.restore()
        inbox.reconcileGitHub(accountID: 12, inScope: [4], refreshed: [4], alerts: [(alert, pull.title)])
        inbox.restore()
        let saved = try XCTUnwrap(inbox.requests.first)
        let context = InboxItemContext(item: .request(saved), accountID: 12, pulls: [], linear: reopened)
        XCTAssertEqual(context.github.first?.pull?.statusCheckRollup?.state, "FAILURE")
        XCTAssertEqual(context.linearNotifications.map(\.row.id), [mention.id])
        XCTAssertNotNil(context.linearNotifications.first?.snoozedUntil)
        XCTAssertEqual(context.linearRecords.first?.description, "Preserve duplicates. See PR #4.")
        XCTAssertTrue(context.messageContext.contains("https://linear.app/example/issue/REL-8"))
        let json = try context.debugJSON()
        XCTAssertTrue(json.contains("Final line"))
        XCTAssertFalse(json.contains("REL-80"))
        let reverse = InboxItemContext(item: .linear(mention), accountID: 12, pulls: [pull], linear: reopened)
        XCTAssertEqual(reverse.github.map(\.url), [GitHubClient.webURL("demo/trails/pull/40"), pull.url])
        XCTAssertTrue(reverse.messageContext.contains("https://github.com/demo/trails/pull/4"))
        XCTAssertFalse(reverse.messageContext.contains("Final line"))
        let linked = GitHubInboxAlert(accountID: 12, repositoryID: 4, pullID: "pr-40", repository: pull.fullName,
                                     number: 40, reason: .review, head: nil)
        let review = InboxRequest(id: UUID(), title: "Check export", projectID: nil, entryID: nil, approval: nil,
                                  status: .captured, github: linked)
        let fromComment = InboxItemContext(item: .request(review), accountID: 12, pulls: [], linear: reopened)
        XCTAssertEqual(fromComment.linearIssueKeys, ["REL-8"])
        XCTAssertEqual(fromComment.linearNotifications.map(\.row.id), [mention.id])
        let switched = InboxItemContext(item: .request(saved), accountID: 17, pulls: [], linear: reopened)
        XCTAssertTrue(switched.linearNotifications.isEmpty)
        reopened.triage(mention)
        XCTAssertEqual(reopened.unreadCount, 2)
        let offline: LinearItemResponse<LinearRecord> = try await reopened.read("issue", variables: key)
        XCTAssertEqual(offline.item.description, online.item.description)
        XCTAssertNotNil(reopened.offlineAsOf)

        try "unavailable".write(to: mode, atomically: true, encoding: .utf8)
        do {
            let _: LinearItemResponse<LinearRecord> = try await reopened.read("issue", variables: key)
            XCTFail("An inaccessible issue must not be shown from cache")
        } catch let error as AgentFailure {
            XCTAssertTrue(error.message.contains("no longer accessible"))
        }
        XCTAssertNil(reopened.offlineAsOf)
        await reopened.restore()
        XCTAssertEqual(reopened.rows.compactMap { $0.issue?.identifier }, ["REL-80"])
        let revoked = InboxItemContext(item: .request(saved), accountID: 12, pulls: [], linear: reopened)
        XCTAssertTrue(revoked.linearRecords.isEmpty)
        XCTAssertTrue(revoked.linearNotifications.isEmpty)
        XCTAssertEqual(reopened.unreadCount, 1)
    }

    func testGitHubReviewFollowsRepositoryRenameDuringSnooze() throws {
        let database = AppDatabase(directory: try directory())
        let inbox = InboxStore(database: database)
        inbox.restore()
        func sync(_ name: String) {
            let alert = GitHubInboxAlert(accountID: 12, repositoryID: 4, pullID: "pull-4",
                                         repository: name, number: 4, reason: .review, head: nil)
            inbox.reconcileGitHub(accountID: 12, inScope: [4], refreshed: [4], alerts: [(alert, "[REL-8] Packing list")])
        }
        sync("demo/trails")
        let id = try XCTUnwrap(inbox.requests.first?.id)
        inbox.snooze(id, until: .now.addingTimeInterval(3600))
        sync("demo/lantern")
        let restored = InboxStore(database: database)
        restored.restore()
        XCTAssertEqual(restored.requests.map(\.id), [id])
        XCTAssertEqual(restored.attentionCount, 0)
        XCTAssertEqual(restored.requests.first?.github?.url.absoluteString, "https://github.com/demo/lantern/pull/4")
        restored.snooze(id, until: nil)
        XCTAssertEqual(restored.attentionCount, 1)
    }

    func testInboxInterleavesSourcesAndKeepsSelectionDistinct() throws {
        let id = UUID()
        let notification = LinearNotification(id: id, type: "issueMention", actor: nil,
            createdAt: "2026-12-10T00:00:00Z", updatedAt: "2026-12-11T12:00:00.123Z",
            readAt: nil, issue: nil, project: nil, comment: nil)
        let date = try XCTUnwrap(notification.timestamp)
        let alert = GitHubInboxAlert(accountID: 12, repositoryID: 4, pullID: "pull-42",
            repository: "example/library", number: 42, reason: .assigned, head: nil)
        let newest = InboxRequest(id: id, title: "Fix tests", projectID: nil, entryID: nil, approval: nil,
            status: .captured, updated: date.addingTimeInterval(1), github: alert)
        let oldest = InboxRequest(id: UUID(), title: "Check release", projectID: nil, entryID: nil, approval: nil,
            status: .captured, updated: date.addingTimeInterval(-1))
        let items = InboxItem.timeline(requests: [newest, oldest], notifications: [notification])
        XCTAssertEqual(items.map(\.id), [.request(id), .linear(id), .request(oldest.id)])
    }

    func testGitHubInboxKeepsReadAssignmentAcrossRestartAndAlertsOnReassignment() throws {
        let root = try directory()
        let alert = GitHubInboxAlert(accountID: 12, repositoryID: 4, pullID: "pull-42",
                                     repository: "example/library", number: 42, reason: .assigned, head: nil)
        let inbox = WorkspaceStore(agent: AgentClient(), dataDirectory: root).inbox
        inbox.reconcileGitHub(accountID: 12, inScope: [4, 5], refreshed: [4], alerts: [(alert, "Fix tests")])
        let originalID = try XCTUnwrap(inbox.requests.first?.id)
        XCTAssertEqual(inbox.attentionCount, 1)
        XCTAssertTrue(inbox.update(originalID, status: .finished))

        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root).inbox
        reopened.reconcileGitHub(accountID: 12, inScope: [4, 5], refreshed: [4], alerts: [(alert, "[APP-42] Fix tests")])
        XCTAssertEqual(reopened.requests.map(\.id), [originalID])
        XCTAssertEqual(reopened.attentionCount, 0)
        XCTAssertEqual(reopened.requests.first?.title, "[APP-42] Fix tests")

        // An incomplete sync of the selected repositories cannot imply unassignment.
        reopened.reconcileGitHub(accountID: 12, inScope: [4, 5], refreshed: [5], alerts: [])
        reopened.reconcileGitHub(accountID: 12, inScope: [4, 5], refreshed: [4], alerts: [(alert, "Fix tests")])
        XCTAssertEqual(reopened.requests.map(\.id), [originalID])

        reopened.reconcileGitHub(accountID: 12, inScope: [4, 5], refreshed: [4, 5], alerts: [])
        reopened.reconcileGitHub(accountID: 12, inScope: [4, 5], refreshed: [4, 5], alerts: [(alert, "Fix tests")])
        XCTAssertEqual(reopened.attentionCount, 1)
        XCTAssertNotEqual(reopened.requests.first?.id, originalID)
        XCTAssertEqual(reopened.requests.first?.github?.url.absoluteString, "https://github.com/example/library/pull/42")

        reopened.reconcileGitHub(accountID: 12, inScope: [5], refreshed: [], alerts: [])
        XCTAssertEqual(reopened.attentionCount, 0)
    }

    func testLinearReferencesInPullTitlesAreDistinctWholeKeys() {
        XCTAssertEqual(GitHubPullRequest.linearIssueKeys(in: "[APP-42] Correct APP-42 and WEB2-71"), ["APP-42", "WEB2-71"])
        XCTAssertTrue(GitHubPullRequest.linearIssueKeys(in: "X_APP-42, APP-1a, v1-3, foo-42").isEmpty)
    }

    func testGitHubRepairRequiresMatchingOriginAndPullHead() async throws {
        let root = try directory()
        @discardableResult
        func git(_ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.currentDirectoryURL = root
            process.arguments = ["-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false",
                                 "-c", "user.name=Fritz Test", "-c", "user.email=fritz@example.test"] + arguments
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        try git(["init", "--quiet"])
        try git(["commit", "--allow-empty", "--quiet", "-m", "PR head"])
        let head = try git(["rev-parse", "HEAD"])
        let pull = try JSONDecoder().decode(GitHubPullRequest.self, from: Data("""
            {
                "statusCheckRollup": {"state": "FAILURE"}, "id": "pr-fixture", "number": 42, "title": "Correct result", "updatedAt": "2026-12-09T01:00:00Z",
                "headRefOid": "\(head)", "repository": {"nameWithOwner": "example/library"},
                "headRepository": {"nameWithOwner": "contributor/library"},
                "assignees": {"nodes": []}, "reviewRequests": {"nodes": []}
            }
            """.utf8))
        func failure(account: Int, excluding head: String?) -> ItemWorkflow.Event? {
            let trigger = ItemWorkflow.Trigger.checks(account: 42, pullID: "pr-fixture", existingFailure: head)
            let workflow = ItemWorkflow(trigger: trigger, subject: pull.label, modelID: "demo",
                                        directory: root.path, access: .readWrite)
            return workflow.match(account: account, pulls: [pull], connection: nil, notifications: [])
        }
        XCTAssertNil(failure(account: 77, excluding: nil))
        XCTAssertNil(failure(account: 42, excluding: head))
        guard case .failure(let match) = failure(account: 42, excluding: "previous") else {
            return XCTFail("A new failing revision should trigger the repair workflow.")
        }
        XCTAssertEqual(match.headRefOid, head)
        try git(["remote", "add", "origin", "https://github.com/example/other.git"])
        do {
            try await GitHubRepair.verifyCheckout(for: pull, in: root.path)
            XCTFail("A matching commit in the wrong repository must be rejected.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Git origin"))
        }

        try git(["remote", "set-url", "origin", "git@github.com:contributor/library.git"])
        try await GitHubRepair.verifyCheckout(for: pull, in: root.path)
        try git(["commit", "--allow-empty", "--quiet", "-m", "Different commit"])
        do {
            try await GitHubRepair.verifyCheckout(for: pull, in: root.path)
            XCTFail("A matching repository on the wrong commit must be rejected.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(String(head.prefix(12))))
        }
    }

    func testInboxConditionPersistsEvidenceAndResolvesOnlyOnce() throws {
        let root = try directory()
        let inbox = WorkspaceStore(agent: AgentClient(), dataDirectory: root).inbox
        let url = try XCTUnwrap(URL(string: "https://reader.example/"))
        let condition = InboxCondition(tab: .init(id: UUID().uuidString, title: "Delivery", url: url),
                                       modelID: "fixture", minutes: 5)
        XCTAssertTrue(inbox.monitor("Tell me when pickup is available", projectID: nil, condition: condition))
        let first = try XCTUnwrap(inbox.beginDueCheck())
        XCTAssertNil(inbox.beginDueCheck())
        XCTAssertTrue(inbox.recordCheck(first, verdict: .init(matched: false, observation: "Mail only")))
        XCTAssertNil(inbox.beginDueCheck())
        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root).inbox
        let waiting = try XCTUnwrap(restored.requests.first)
        XCTAssertEqual(waiting.condition?.tab.id, condition.tab.id)
        XCTAssertEqual(waiting.condition?.observation, "Mail only")
        XCTAssertEqual(waiting.status, .monitoring)
        let match = InboxVerdict(matched: true, observation: "Pickup ready")
        XCTAssertTrue(restored.recordCheck(waiting, verdict: match))
        XCTAssertFalse(restored.recordCheck(waiting, verdict: match))
        XCTAssertEqual(restored.attentionCount, 1)
        XCTAssertEqual(restored.requests.first?.outcome, "Pickup ready")
        XCTAssertNil(restored.beginDueCheck())
    }

    func testInboxConditionRejectsMatchWithoutRead() async throws {
        let script = #"""
        import json, sys
        for line in sys.stdin:
            req = json.loads(line)
            if req["method"] == "chat":
                for event in [{"type":"delta","text":json.dumps({"matched":True,"observation":"Guess"})},{"type":"result","result":{}}]:
                    print(json.dumps(dict(event, id=req["id"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-u", "-c", script])
        agent.start()
        defer { agent.stop() }
        let store = WorkspaceStore(agent: agent, dataDirectory: try directory()).inbox
        let tab = BrowserToolScope.Tab(id: "fixture", title: "Shipment", url: URL(string: "https://reader.example/")!)
        let condition = InboxCondition(tab: tab, modelID: "fixture", minutes: 1)
        XCTAssertTrue(store.monitor("Tell me when the shipment arrives", projectID: nil, condition: condition))
        let request = try XCTUnwrap(store.beginDueCheck())
        let scope = BrowserToolScope(prompt: "", tabs: [tab], observationOnly: true) { _ in nil }
        do {
            _ = try await InboxConditionRunner.evaluate(request: request, condition: condition, scope: scope,
                agent: agent, connection: UUID(), model: "fixture", turn: UUID(), localSession: nil)
            XCTFail("A match requires a successful native read")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("without reading"), error.localizedDescription)
        }
    }

    func testInboxAutoStartSendsOneTurnAndManualCaptureWaits() async throws {
        let script = #"""
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            if request["method"] == "chat":
                model = request["params"]["model"]
                for event in [{"type": "delta", "text": model}, {"type": "result", "result": {}}]:
                    print(json.dumps(dict(event, id=request["id"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: try directory())
        await workspace.restore()
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture",
                                                                   provider: .openAICompatible, modelID: "inbox-model"))
        let captured = await workspace.submitInboxRequest("Compare train options", projectID: nil,
                                                          model: nil, autoStart: false)
        XCTAssertTrue(captured)
        XCTAssertEqual(workspace.inbox.requests.first?.status, .captured)
        XCTAssertNil(workspace.selectedChat)

        agent.start()
        let started = await workspace.submitInboxRequest("Compare buses", projectID: nil,
                                                         model: model, autoStart: true)
        XCTAssertTrue(started)
        let chat = try XCTUnwrap(workspace.selectedChat)
        let deadline = ContinuousClock.now + .seconds(3)
        while chat.isResponding && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let transcript = try await workspace.repository.transcript(chat.threadID)
        XCTAssertEqual(transcript.filter { $0.role == "user" }.map(\.content), ["Compare buses"])
        XCTAssertEqual(transcript.first?.content, "inbox-model")
        XCTAssertTrue(transcript.first?.isComplete == true)
        XCTAssertEqual(workspace.inbox.requests.first?.startedThreadID, chat.threadID)

        chat.draft = "Keep this draft"
        workspace.showInbox()
        let identity = LinearIdentity(organization: "test", viewer: "me", name: "Team")
        let trigger = ItemWorkflow.Trigger.notification(identity: identity, recordID: "42", after: .now)
        let workflow = ItemWorkflow(trigger: trigger, subject: "Test", modelID: model.id, directory: nil, access: .disabled)
        XCTAssertTrue(workspace.inbox.watch("Summarize", projectID: nil, workflow: workflow))
        workspace.inbox.restore()
        let request = try XCTUnwrap(workspace.inbox.requests.first)
        try await workspace.runWorkflow(request, draft: "Summarize the reply", model: model, integrations: nil) { true }
        XCTAssertEqual(workspace.destination, .inbox)
        XCTAssertEqual(workspace.selectedChat?.draft, "Keep this draft")
        let selected = try await workspace.repository.selection()
        XCTAssertEqual(selected?.thread.id, chat.threadID)
        workspace.inbox.restore()
        XCTAssertEqual(workspace.inbox.requests.first?.status, .started)
        XCTAssertEqual(workspace.inbox.requests.first?.startedThreadID, request.id)
        do {
            try await workspace.runWorkflow(request, draft: "Repeated event", model: model, integrations: nil) { true }
            XCTFail("A repeated sync must not start a second turn.")
        } catch {
            XCTAssertEqual(workspace.inbox.requests.first?.status, .started)
        }
        await workspace.openInboxChat(request.id, entryID: nil)
        let background = try XCTUnwrap(workspace.selectedChat)
        let timeout = ContinuousClock.now + .seconds(3)
        while background.isResponding && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        let messages = try await workspace.repository.transcript(request.id)
        XCTAssertEqual(messages.filter { $0.role == "user" }.map(\.content), ["Summarize the reply"])
        XCTAssertEqual(messages.first?.content, "inbox-model")
    }

    func testFolderlessChatCanResearchWithoutMentioningATab() async throws {
        let script = #"""
        import json, sys
        def emit(request, **event):
            print(json.dumps(dict(event, id=request)), flush=True)
        for line in sys.stdin:
            request = json.loads(line)
            params = request["params"]
            if request["method"] == "chat":
                tools = params.get("desktopTools", [])
                if "search_web" in tools and "read_web_result" in tools and not params.get("browserTabs"):
                    emit(request["id"], type="host_tool_call", toolCallId="stale", name="read_web_result",
                         details=json.dumps({"id": "previous-turn-result"}))
                else:
                    emit(request["id"], type="delta", text="Missing web research tools")
                    emit(request["id"], type="result", result={})
            elif request["method"] == "chat.toolResult":
                emit(params["requestId"], type="delta", text=params["result"]["error"])
                emit(params["requestId"], type="result", result={})
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: try directory())
        await workspace.restore()
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture",
                                                                   provider: .openAICompatible, modelID: "fixture"))
        _ = await workspace.submitInboxRequest("Find new indie music on the web", projectID: nil,
                                               model: model, autoStart: true)
        let chat = try XCTUnwrap(workspace.selectedChat)
        let deadline = ContinuousClock.now + .seconds(3)
        while chat.isResponding && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(chat.projectPath)
        XCTAssertEqual(chat.messages.last?.content, "Choose a result ID from this turn.")
    }

    func testInboxAnswerResumesOnlyAnActiveTurnOnce() async throws {
        let root = try directory()
        let script = #"""
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            if request["method"] == "chat":
                if "ask_user" in request["params"].get("desktopTools", []):
                    print(json.dumps({"id": request["id"], "type": "host_tool_call", "toolCallId": "question-1",
                        "name": "ask_user", "details": json.dumps({"question": "Which itinerary?"})}), flush=True)
            if request["method"] == "chat.toolResult":
                params = request["params"]
                assert params["toolCallId"] == "question-1"
                for event in [{"type": "delta", "text": params["result"]["answer"]}, {"type": "result", "result": {}}]:
                    print(json.dumps(dict(event, id=params["requestId"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root)
        await workspace.restore()
        let project = try await workspace.createProject(name: "Trip", directory: root)
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Fixture",
                                                                   provider: .openAICompatible, modelID: "fixture")))
        let completed = expectation(description: "Chat turn completed")
        chat.onIdle = { completed.fulfill() }
        chat.draft = "Estimate my trip"
        chat.send()
        func nextQuestion() async throws -> InboxRequest {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                if let pending = workspace.inbox.requests.first(where: { $0.status == .pending }) { return pending }
                try await Task.sleep(for: .milliseconds(10))
            }
            return try XCTUnwrap(workspace.inbox.requests.first(where: { $0.status == .pending }))
        }
        let question = try await nextQuestion()
        XCTAssertEqual(question.projectID, project)
        XCTAssertEqual(question.entryID, chat.activeEntryID)
        workspace.showInbox()
        workspace.resolveInboxApproval(question, approved: true, answer: "Saturday")
        chat.resolveIntegration(question.id, approved: true, answer: "Sunday")
        await fulfillment(of: [completed], timeout: 3)
        XCTAssertEqual(chat.messages.last?.content, "Saturday")
        XCTAssertEqual(workspace.inbox.attentionCount, 0)
        XCTAssertEqual(workspace.inbox.requests.first?.outcome, "Saturday")

        let disconnected = expectation(description: "Disconnected turn ended")
        chat.onIdle = { disconnected.fulfill() }
        chat.draft = "Estimate another trip"
        chat.send()
        let staleQuestion = try await nextQuestion()
        agent.stop()
        workspace.resolveInboxApproval(staleQuestion, approved: true, answer: "Friday")
        await fulfillment(of: [disconnected], timeout: 3)
        XCTAssertEqual(workspace.inbox.requests.first?.status, .interrupted)
        XCTAssertEqual(workspace.inbox.attentionCount, 1)
    }

    func testChatAccessOverridesSurviveReopeningAndInheritedChatsFollowSettings() async throws {
        let root = try directory()
        let repository = ProjectRepository(directory: root)
        let first = try await repository.createProject(name: "Project", directory: root, defaultDirectory: root)
        let second = try await repository.createThread(in: first.project.id)
        let script = #"""
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            assert request["method"] == "chat"
            print(json.dumps({"id": request["id"], "type": "delta", "text": request["params"]["projectAccess"]}), flush=True)
            print(json.dumps({"id": request["id"], "type": "result", "result": {}}), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let model = ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible, modelID: "fixture"))
        let settings = AppSettings(database: AppDatabase(directory: root))
        try settings.setDefaultProjectAccess(.readWrite)

        func openChat(_ selection: ProjectSelection, settings: AppSettings) async -> ChatStore {
            let chat = ChatStore(agent: agent, repository: repository, threadID: selection.thread.id,
                                 projectPath: selection.project.directory, appSettings: settings)
            await chat.restore()
            chat.select(model)
            return chat
        }

        func send(_ chat: ChatStore, expecting access: ProjectAccess) async {
            let completed = expectation(description: "Chat finishes with \(access.title) access")
            chat.onIdle = { completed.fulfill() }
            chat.draft = "Check access"
            chat.send()
            await fulfillment(of: [completed], timeout: 3)
            XCTAssertNil(chat.error)
            XCTAssertEqual(chat.messages.last?.content, access.rawValue)
        }

        let overridden = await openChat(first, settings: settings)
        let inherited = await openChat(second, settings: settings)
        overridden.projectAccessOverride = .disabled
        let saved = await overridden.savePreferences()
        XCTAssertTrue(saved)
        await send(inherited, expecting: .readWrite)

        let reopenedSettings = AppSettings(database: AppDatabase(directory: root))
        try reopenedSettings.setDefaultProjectAccess(.commands)
        let reopenedOverride = await openChat(first, settings: reopenedSettings)
        let reopenedInherited = await openChat(second, settings: reopenedSettings)
        await send(reopenedOverride, expecting: .disabled)
        await send(reopenedInherited, expecting: .commands)

        try reopenedSettings.setDefaultProjectAccess(.readOnly)
        reopenedOverride.projectAccessOverride = nil
        await send(reopenedOverride, expecting: .readOnly)
        let reset = await openChat(first, settings: reopenedSettings)
        try reopenedSettings.setDefaultProjectAccess(.readWrite)
        await send(reset, expecting: .readWrite)
    }

    func testAttachmentDraftAndSentSnapshotSurviveReopening() async throws {
        let root = try directory()
        let repository = ProjectRepository(directory: root)
        let selection = try await repository.createProject(name: "Notes", directory: root, defaultDirectory: root)
        let thread = selection.thread.id
        let file = root.appendingPathComponent("project-notes.md")
        try Data("Use the Tuesday schedule.".utf8).write(to: file)
        let attachment = try await ChatAttachment.read(file, projectPath: selection.project.directory)
        try await repository.save(preferences: ChatPreferences(attachments: [attachment]), for: thread)
        try FileManager.default.removeItem(at: file)

        let reopened = ProjectRepository(directory: root)
        let draft = try await reopened.preferences(for: thread)
        let files = try XCTUnwrap(draft?.attachments)
        let model = ChatModelOption(connection: ProviderConnection(name: "Test", provider: .openAICompatible,
            baseURL: "http://localhost:1234/v1", modelID: "fixture"))
        let turn = UUID()
        let sent = try await reopened.beginTurn(thread: thread, turn: turn, prompt: "", preferences: .init(),
            model: model, projectPath: selection.project.directory, attachments: files)
        XCTAssertTrue(try XCTUnwrap(sent.context.last).content.contains("Use the Tuesday schedule."))
        try await reopened.checkpoint(turn: turn, text: "Tuesday.", terminal: .init(
            complete: true, provider: model.provider, modelID: model.modelID))

        let restored = ProjectRepository(directory: root)
        let transcript = try await restored.transcript(thread)
        let user = try XCTUnwrap(transcript.first { $0.role == "user" })
        XCTAssertEqual(user.attachmentNames, ["project-notes.md"])
        XCTAssertEqual(user.content, "")
        let clearedDraft = try await restored.preferences(for: thread)
        XCTAssertNil(clearedDraft?.attachments)
        let next = try await restored.beginTurn(thread: thread, turn: UUID(), prompt: "Which day?", preferences: .init(),
            model: model, projectPath: selection.project.directory)
        XCTAssertTrue(try XCTUnwrap(next.context.first).content.contains("Use the Tuesday schedule."))
    }

    func testUnsupportedPhotoWarningClearsWhenTheDraftCanBeSent() async throws {
        let root = try directory()
        let repository = ProjectRepository(directory: root)
        let selection = try await repository.createProject(name: "Photos", directory: root, defaultDirectory: root)
        let thread = selection.thread.id
        let photo = ChatInputImage(mediaType: "image/jpeg", base64: "AA==")
        let first = ChatAttachment(name: "first.jpg", payload: .image(photo))
        let second = ChatAttachment(name: "second.jpg", payload: .image(photo))
        let notes = ChatAttachment(name: "notes.txt", payload: .text("Test notes"))
        try await repository.save(preferences: ChatPreferences(draft: "Read the attachments",
            attachments: [first, second, notes]), for: thread)

        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/bin/cat"), arguments: [])
        agent.start()
        defer { agent.stop() }
        let chat = ChatStore(agent: agent, repository: repository, threadID: thread)
        await chat.restore()
        let local = ChatModelOption(connection: ProviderConnection(name: "Local", provider: .fritz,
            modelID: "ollama-stablelm2-latest-85fc69561fdc"))
        let vision = ChatModelOption(connection: ProviderConnection(name: "Vision", provider: .openAI, modelID: "gpt-4o"))

        chat.select(local)
        chat.send()
        XCTAssertNotNil(chat.error)
        XCTAssertFalse(chat.isResponding)
        chat.removeAttachment(first.id)
        XCTAssertNotNil(chat.error)
        chat.select(vision)
        XCTAssertNil(chat.error)

        chat.select(local)
        chat.send()
        XCTAssertNotNil(chat.error)
        chat.removeAttachment(second.id)
        XCTAssertNil(chat.error)
        XCTAssertEqual(chat.draft, "Read the attachments")
        XCTAssertEqual(chat.attachments, [notes])
    }

    func testArchiveRestoreAndDeletionPersistWithoutLosingOtherThreads() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        let project = try await workspace.createProject(name: "Example", directory: root)
        let first = try XCTUnwrap(workspace.selectedThreadID)
        workspace.selectedChat?.draft = "Keep this draft"
        await workspace.setArchived(first, true)
        XCTAssertNil(workspace.selectedThreadID)
        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await restored.restore()
        let archived = try await restored.repository.archivedChats()
        XCTAssertEqual(archived.rows.map(\.id), [first])
        await restored.select(first)
        XCTAssertEqual(restored.selectedThread?.isArchived, true)
        XCTAssertTrue(restored.sidebarThreadPage(in: project).rows.isEmpty)
        await restored.setArchived(first, false)
        XCTAssertEqual(restored.selectedThread?.isArchived, false)
        XCTAssertEqual(restored.sidebarThreadPage(in: project).rows.map(\.id), [first])
        let afterRestore = try await restored.repository.archivedChats()
        XCTAssertTrue(afterRestore.rows.isEmpty)
        XCTAssertEqual(restored.selectedChat?.draft, "Keep this draft")
        await restored.createThread(in: project)
        let second = try XCTUnwrap(restored.selectedThreadID)
        await restored.deleteThread(first)
        let deleted = try await restored.repository.preferences(for: first)
        let remaining = try await restored.repository.threads(in: project, includeArchived: true)
        XCTAssertNil(deleted)
        XCTAssertEqual(remaining.rows.map(\.id), [second])
    }

    func testPastChatSourceLinksRespectProjectArchiveAndDeletion() async throws {
        let root = try directory()
        let otherFolder = try directory()
        let repository = ProjectRepository(directory: root)
        let source = try await repository.createProject(name: "Allowed", directory: root, defaultDirectory: root)
        let other = try await repository.createProject(name: "Other", directory: otherFolder, defaultDirectory: otherFolder)
        let current = try await repository.createThread(in: source.project.id)

        let canOpen = try await repository.canOpenPastChat(source.thread.id, from: current.thread.id)
        let outsideProject = try await repository.canOpenPastChat(other.thread.id, from: current.thread.id)
        XCTAssertTrue(canOpen)
        XCTAssertFalse(outsideProject)
        try await repository.archive(source.thread.id, archived: true)
        let archived = try await repository.canOpenPastChat(source.thread.id, from: current.thread.id)
        XCTAssertFalse(archived)
        try await repository.delete(source.thread.id)
        let deleted = try await repository.canOpenPastChat(source.thread.id, from: current.thread.id)
        XCTAssertFalse(deleted)
    }

    func testNewChatsKeepInstructionsFromTheirCreationAfterReopening() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        try workspace.appSettings.setDefaultInstructions("First default.")
        let project = try await workspace.createProject(name: "Example", directory: root)
        let first = try XCTUnwrap(workspace.selectedThreadID)
        try await workspace.setProjectInstructions(project, input: "Use project terminology.")

        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await reopened.restore()
        XCTAssertEqual(reopened.selectedThread?.id, first)
        XCTAssertEqual(reopened.selectedThread?.instructions, "First default.")
        await reopened.createThread(in: project)
        let second = try XCTUnwrap(reopened.selectedThreadID)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(reopened.selectedThread?.instructions, "First default.\n\nUse project terminology.")

        try reopened.appSettings.setDefaultInstructions("New default.")
        try await reopened.setProjectInstructions(project, input: "")
        await reopened.createThread(in: project)
        XCTAssertEqual(reopened.selectedThread?.instructions, "New default.")
        await reopened.select(second)
        XCTAssertEqual(reopened.selectedThread?.instructions, "First default.\n\nUse project terminology.")
    }

    func testArchivedChatsPageAcrossProjectsByLatestActivity() async throws {
        let root = try directory()
        let otherFolder = try directory()
        let repository = ProjectRepository(directory: root)
        let early = try await repository.createProject(name: "Early project", directory: root, defaultDirectory: root)
        let later = try await repository.createProject(name: "Later project", directory: otherFolder, defaultDirectory: otherFolder)
        try await repository.archive(early.thread.id, archived: true)
        try await repository.archive(later.thread.id, archived: true)
        var laterArchives = [later.thread.id]
        for _ in 0..<ProjectRepository.sidebarPageSize {
            let chat = try await repository.createThread(in: later.project.id)
            try await repository.archive(chat.thread.id, archived: true)
            laterArchives.append(chat.thread.id)
        }
        _ = try await repository.createThread(in: early.project.id)

        // Assign distinct activity times independent of thread creation order,
        // with a tie across the pagination boundary.
        let seed = Process()
        seed.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        seed.arguments = [root.appendingPathComponent("projects.sqlite").path, """
            UPDATE threads SET updated_at = 100;
            UPDATE threads SET updated_at = 200 WHERE id = '\(early.thread.id.uuidString)';
            """]
        try seed.run()
        seed.waitUntilExit()
        XCTAssertEqual(seed.terminationStatus, 0)

        let first = try await repository.archivedChats()
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(first.rows.first?.id, early.thread.id)
        XCTAssertEqual(first.rows.first?.projectName, "Early project")
        let cursor = try XCTUnwrap(first.rows.last)
        let last = try await repository.archivedChats(before: cursor)
        XCTAssertFalse(last.hasMore)
        XCTAssertEqual((first.rows + last.rows).map(\.id), [early.thread.id] + laterArchives.reversed())
    }

    func testMissingProjectKeepsThreadsAccessibleAndRepairRebindsSelectedChat() async throws {
        let root = try directory()
        let folder = root.appendingPathComponent("Project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        let id = try await workspace.createProject(name: "Example", directory: folder)
        let first = try XCTUnwrap(workspace.selectedThreadID)
        workspace.selectedChat?.draft = "Retained"
        await workspace.createThread(in: id)
        let second = try XCTUnwrap(workspace.selectedThreadID)

        try FileManager.default.removeItem(at: folder)
        await workspace.refreshAvailability()
        XCTAssertFalse(workspace.canCreateThread)
        await workspace.createThread(in: id)
        XCTAssertEqual(workspace.sidebarThreadPage(in: id).rows.map(\.id), [first, second])
        await workspace.select(first)
        XCTAssertEqual(workspace.selectedThreadID, first)
        XCTAssertEqual(workspace.selectedChat?.draft, "Retained")
        await workspace.deleteThread(second)
        XCTAssertEqual(workspace.sidebarThreadPage(in: id).rows.map(\.id), [first])

        let missingFolderWorkspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await missingFolderWorkspace.restore()
        XCTAssertEqual(missingFolderWorkspace.selectedThreadID, first)
        XCTAssertEqual(missingFolderWorkspace.selectedChat?.draft, "Retained")
        await workspace.repairProject(id, directory: nil)
        XCTAssertEqual(workspace.selectedChat?.draft, "Retained")
        let replacement = root.appendingPathComponent("Replacement")
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        await workspace.repairProject(id, directory: replacement)
        XCTAssertEqual(workspace.selectedChat?.projectPath, replacement.path)
        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await restored.restore()
        XCTAssertEqual(restored.selectedProject?.directory, replacement.path)
    }

    func testDeletingProjectRemovesItsThreadsButKeepsItsFilesAndOtherProjects() async throws {
        let root = try directory()
        let folder = root.appendingPathComponent("Project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("keep.txt")
        try Data("Keep me".utf8).write(to: file)

        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        let other = try await workspace.createProject(name: "Other", directory: root)
        let otherThread = try XCTUnwrap(workspace.selectedThreadID)
        workspace.selectedChat?.draft = "Other draft"

        let project = try await workspace.createProject(name: "Remove", directory: folder)
        let archived = try XCTUnwrap(workspace.selectedThreadID)
        let model = ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible, modelID: "fixture"))
        _ = try await workspace.repository.beginTurn(thread: archived, turn: UUID(), prompt: "Saved message",
            preferences: .init(), model: model, projectPath: workspace.selectedProject?.directory)
        await workspace.setArchived(archived, true)
        await workspace.createThread(in: project)
        let active = try XCTUnwrap(workspace.selectedThreadID)
        workspace.selectedChat?.draft = "Delete this draft"

        await workspace.deleteProject(project)

        XCTAssertEqual(workspace.sidebarProjects.map(\.id), [other])
        XCTAssertNil(workspace.selectedThreadID)
        XCTAssertTrue(workspace.sidebarThreadPage(in: project).rows.isEmpty)
        XCTAssertEqual(workspace.sidebarThreadPage(in: other).rows.map(\.id), [otherThread])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Keep me")

        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await restored.restore()
        XCTAssertNil(restored.selectedThreadID)
        let deletedThreads = try await restored.repository.threads(in: project, includeArchived: true)
        let deletedTranscript = try await restored.repository.transcript(archived)
        let deletedDraft = try await restored.repository.preferences(for: active)
        XCTAssertTrue(deletedThreads.rows.isEmpty)
        XCTAssertTrue(deletedTranscript.isEmpty)
        XCTAssertNil(deletedDraft)
        await restored.select(otherThread)
        XCTAssertEqual(restored.selectedChat?.draft, "Other draft")
    }

    func testProjectsThreadsAndSelectionSurviveRestart() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        let projectID = try await workspace.createProject(name: "Example", directory: root)
        let first = try XCTUnwrap(workspace.selectedThreadID)
        let firstChat = try XCTUnwrap(workspace.selectedChat)
        firstChat.draft = "First draft"
        let model = ChatModelOption(connection: ProviderConnection(name: "Test", provider: .openAI, modelID: "gpt-5"))
        firstChat.select(model)
        await workspace.createThread(in: projectID)
        let second = try XCTUnwrap(workspace.selectedThreadID)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(workspace.selectedChat?.draft.isEmpty == true)
        workspace.selectedChat?.synchronizeModel(models: [model])
        XCTAssertNil(workspace.selectedChat?.selectedModel)
        workspace.selectedChat?.draft = "Second draft"
        await workspace.renameThread(second, to: "Investigate a failure")
        await workspace.select(first)
        await workspace.shutdown()
        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await restored.restore()
        XCTAssertEqual(restored.sidebarThreadPage(in: projectID).rows.count, 2)
        XCTAssertEqual(restored.selectedThreadID, first)
        XCTAssertEqual(restored.sidebarThreadPage(in: projectID).rows.last?.title, "Investigate a failure")
        XCTAssertEqual(restored.selectedChat?.draft, "First draft")
        restored.selectedChat?.synchronizeModel(models: [model])
        XCTAssertEqual(restored.selectedChat?.selectedModel, model)
        await restored.select(second)
        XCTAssertEqual(restored.selectedChat?.draft, "Second draft")
    }

    func testProjectChatListsStayVisibleUntilIndividuallyCollapsed() async throws {
        let root = try directory()
        let secondFolder = root.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        let first = try await workspace.createProject(name: "First", directory: root)
        let firstChat = try XCTUnwrap(workspace.selectedThreadID)
        let second = try await workspace.createProject(name: "Second", directory: secondFolder)
        let secondChat = try XCTUnwrap(workspace.selectedThreadID)

        XCTAssertEqual(workspace.sidebarThreadPage(in: first).rows.map(\.id), [firstChat])
        XCTAssertEqual(workspace.sidebarThreadPage(in: second).rows.map(\.id), [secondChat])

        workspace.setExpanded(false, projectID: second)
        XCTAssertEqual(workspace.selectedThreadID, secondChat)
        XCTAssertTrue(workspace.sidebarThreadPage(in: second).rows.isEmpty)
        workspace.setExpanded(true, projectID: second)
        XCTAssertEqual(workspace.sidebarThreadPage(in: second).rows.map(\.id), [secondChat])

        workspace.setExpanded(false, projectID: first)
        await workspace.select(firstChat)
        XCTAssertEqual(workspace.selectedThreadID, firstChat)
        XCTAssertTrue(workspace.sidebarThreadPage(in: first).rows.isEmpty)
        XCTAssertEqual(workspace.sidebarThreadPage(in: second).rows.map(\.id), [secondChat])

        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await restored.restore()
        XCTAssertEqual(restored.selectedThreadID, firstChat)
        XCTAssertTrue(restored.sidebarThreadPage(in: first).rows.isEmpty)
        XCTAssertEqual(restored.sidebarThreadPage(in: second).rows.map(\.id), [secondChat])
        restored.setExpanded(true, projectID: first)
        XCTAssertEqual(restored.sidebarThreadPage(in: first).rows.map(\.id), [firstChat])
        XCTAssertEqual(restored.sidebarThreadPage(in: second).rows.map(\.id), [secondChat])
    }

    func testLegacyWorkspaceDataIsIgnoredButSettingsSurvive() async throws {
        let root = try directory()
        let file = root.appendingPathComponent("workspace.sqlite")
        let old = try StateDatabase(url: file, migrations: ["""
            CREATE TABLE projects (payload TEXT NOT NULL);
            INSERT INTO projects VALUES ('old project');
            CREATE TABLE settings (key TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL);
            INSERT INTO settings VALUES ('appearance', '"dark"');
            """], schema: ["projects": ["payload"], "settings": ["key", "payload"]])
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        XCTAssertTrue(workspace.projects.isEmpty)
        XCTAssertTrue(workspace.canSave)
        XCTAssertEqual(AppSettings(database: workspace.database).appearance, "dark")
        try await workspace.createProject(name: "Fresh", directory: root)
        XCTAssertEqual(try old.query("SELECT payload FROM projects"), [["payload": .text("old project")]])
        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await restored.restore()
        XCTAssertEqual(restored.projects.first?.name, "Fresh")
    }

    func testUnreadableWorkspaceCannotBeOverwritten() async throws {
        let root = try directory()
        let file = root.appendingPathComponent("projects.sqlite")
        try Data("invalid".utf8).write(to: file)
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        XCTAssertFalse(workspace.canSave)
        XCTAssertNotNil(workspace.error)
        do {
            try await workspace.createProject(name: "New", directory: root)
            XCTFail("An unreadable workspace must reject writes.")
        } catch {}
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "invalid")
    }

    func testDuplicateProjectFolderIsRejected() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        try await workspace.createProject(name: "One", directory: root)
        do {
            try await workspace.createProject(name: "Two", directory: root.appendingPathComponent("."))
            XCTFail("Normalized duplicate folder was accepted.")
        } catch { XCTAssertEqual(error.localizedDescription, "This folder is already in your projects.") }
        XCTAssertEqual(workspace.projects.count, 1)
    }

    func testDefaultProjectFolderNamesStayWithinDocumentsFritz() {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Fritz")
        for (name, leaf) in [
            ("  My Project  ", "My-Project"),
            ("Notes/2026: plans\\draft?*<>|\"", "Notes-2026-plans-draft-"),
            ("Two\twords\nnext\u{0000}part", "Two-words-next-part"),
            ("../Outside", "-Outside"), (".", "Project"), ("..", "Project"),
            ("Café 日記", "Café-日記"),
        ] {
            XCTAssertEqual(WorkspaceStore.defaultProjectDirectory(name: name).path,
                           root.appendingPathComponent(leaf).path, name)
        }
    }

    func testDefaultFolderIsCreatedAndPersistedAcrossLaunch() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restore()
        let name = "Fritz-test-\(UUID()) My/Project"
        let folder = WorkspaceStore.defaultProjectDirectory(name: name)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let project = try await workspace.createProject(name: name)
        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await restored.restore()
        XCTAssertEqual(restored.selectedProject?.id, project)
        XCTAssertEqual(restored.selectedChat?.projectPath, folder.resolvingSymlinksInPath().path)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testLocalModelStaysLoadedAcrossProjectAndModelSelectionChanges() async throws {
        let root = try directory()
        let otherFolder = try directory()
        let script = #"""
        import json, sys
        session = None
        project_paths = iter(sys.argv[1:])
        for line in sys.stdin:
            request = json.loads(line)
            params = request["params"]
            if request["method"] == "chat.startLocal":
                assert session is None, "Expected both projects to reuse the same model runtime"
                session = request["id"]
                events = [{"type": "activity", "contextTokens": 8192}]
            elif request["method"] == "chat":
                assert params["localSessionId"] == session
                assert params["projectPath"] == next(project_paths)
                assert [message["content"] for message in params["messages"]] == ["First message"]
                events = [{"type": "delta", "text": "Ready"}, {"type": "result", "result": {}}]
            else:
                raise AssertionError(request)
            for event in events:
                print(json.dumps(dict(event, id=request["id"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script, root.resolvingSymlinksInPath().path,
                                            otherFolder.resolvingSymlinksInPath().path],
                                environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root)
        await workspace.restore()
        _ = try await workspace.createProject(name: "First", directory: root)
        let first = try XCTUnwrap(workspace.selectedChat)
        let modelID = "inkling-2-mini-iq4_nl"
        let firstModel = ChatModelOption(connection: ProviderConnection(name: "First", provider: .fritz, modelID: modelID))
        let secondModel = ChatModelOption(connection: ProviderConnection(name: "Second", provider: .fritz, modelID: modelID))
        let otherModel = ChatModelOption(connection: ProviderConnection(name: "Other", provider: .fritz, modelID: "inkling-2-mini-ud-iq3_xxs"))

        first.select(firstModel)
        first.draft = "First message"
        let firstCompleted = expectation(description: "First chat completes")
        first.onIdle = { firstCompleted.fulfill() }
        first.send()
        await fulfillment(of: [firstCompleted], timeout: 3)
        XCTAssertNil(first.error)
        XCTAssertEqual(first.messages.last?.content, "Ready")

        _ = try await workspace.createProject(name: "Second", directory: otherFolder)
        let second = try XCTUnwrap(workspace.selectedChat)
        second.select(secondModel)
        XCTAssertEqual(second.localModelStatus?.phase, .loaded)
        second.select(otherModel)
        second.select(secondModel)
        XCTAssertEqual(second.localModelStatus?.phase, .loaded)
        second.draft = "First message"
        let secondCompleted = expectation(description: "Second chat completes with the resident model")
        second.onIdle = { secondCompleted.fulfill() }
        second.send()
        await fulfillment(of: [secondCompleted], timeout: 3)
        XCTAssertNil(second.error)
        XCTAssertEqual(second.messages.last?.content, "Ready")
    }

    func testAutomaticLocalContextFitTracksCacheModeAndIgnoresFixedBudgets() async throws {
        let root = try directory()
        let script = #"""
        import json, sys
        starts = iter([
            ("inkling-2-mini-iq4_nl", None, False, 8192),
            ("inkling-2-mini-iq4_nl", 32768, False, 32768),
            ("inkling-2-mini-iq4_nl", None, True, 16384),
            ("inkling-2-mini-ud-iq3_xxs", None, False, 12288),
            ("inkling-2-mini-iq4_nl", None, True, None),
        ])
        sessions = set()
        for line in sys.stdin:
            request = json.loads(line)
            if request["method"] == "chat.startLocal":
                model, budget, quantized, window = next(starts)
                params = request["params"]
                assert params["model"] == model
                assert params["context"].get("contextTokens") == budget
                assert params["quantizeKVCache"] == quantized
                assert not sessions, "Previous session must stop before starting another"
                if window is None:
                    print(json.dumps({"id": request["id"], "type": "error", "message": "Fixture could not load weights"}), flush=True)
                    continue
                sessions.add(request["id"])
                print(json.dumps({"id": request["id"], "type": "activity", "contextTokens": window}), flush=True)
            elif request["method"] == "cancel":
                request_id = request["params"]["requestId"]
                if request_id in sessions:
                    sessions.remove(request_id)
                    print(json.dumps({"id": request_id, "type": "cancelled"}), flush=True)
            elif request["method"] == "chat":
                assert request["params"]["localSessionId"] in sessions
                for event in [
                    {"type": "delta", "text": "Ready"},
                    {"type": "result", "result": {}},
                ]:
                    print(json.dumps(dict(event, id=request["id"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let localChat = LocalChatRuntime(agent: agent)
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root, localChat: localChat)
        await workspace.restore()
        _ = try await workspace.createProject(name: "Test", directory: root)
        let chat = try XCTUnwrap(workspace.selectedChat)
        let modelID = "inkling-2-mini-iq4_nl"
        let otherModelID = "inkling-2-mini-ud-iq3_xxs"
        let models = [modelID, otherModelID].map {
            ChatModelOption(connection: ProviderConnection(name: "Fixture", provider: .fritz, modelID: $0))
        }

        for (index, budget, quantized) in [(0, 0, false), (0, 32768, false), (0, 0, true), (1, 0, true)] {
            chat.select(models[index])
            workspace.appSettings.harness.contextTokens = budget
            workspace.appSettings.quantizedKVCacheModelIDs = quantized ? [modelID] : []
            chat.draft = "Check local context"
            XCTAssertTrue(chat.canSend)

            let completed = expectation(description: "Fixture chat completed")
            chat.onIdle = { completed.fulfill() }
            chat.send()
            await fulfillment(of: [completed], timeout: 3)
            XCTAssertNil(chat.error)
            XCTAssertEqual(chat.localModelStatus?.phase, .loaded)
            XCTAssertEqual(chat.messages.last?.content, "Ready")
            XCTAssertEqual(chat.draft, "")
            if index == 0 && !quantized { chat.stopLocalModel() }
        }

        XCTAssertEqual(localChat.automaticContextFits[false]?[modelID], 8192)
        XCTAssertEqual(localChat.automaticContextFits[true]?[modelID], 16384)
        XCTAssertEqual(localChat.automaticContextFits[false]?[otherModelID], 12288)

        let previousMessages = chat.messages
        chat.select(models[0])
        chat.draft = "Keep this draft if loading fails"
        let failed = expectation(description: "Fixture startup failed")
        chat.onIdle = { failed.fulfill() }
        chat.send()
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertEqual(chat.error, "Fixture could not load weights")
        XCTAssertEqual(chat.draft, "Keep this draft if loading fails")
        XCTAssertEqual(chat.messages, previousMessages)
        XCTAssertTrue(chat.canSend)
    }

    func testUserStopAndProviderFailureRemainDistinctAfterReload() async throws {
        let root = try directory()
        let repository = ProjectRepository(directory: root)
        let selection = try await repository.createProject(name: "Test", directory: root, defaultDirectory: root)
        let script = #"""
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            if request["method"] == "chat":
                if request["params"]["messages"][-1]["content"] == "Measure context":
                    events = [
                        {"type": "delta", "text": "Completed reply"},
                        {"type": "context_usage", "usedContextTokens": 512, "contextTokens": 4096},
                        {"type": "result", "result": {}},
                    ]
                else:
                    events = [
                        {"type": "delta", "text": "Saved partial reply"},
                        {"type": "error", "message": "Provider disconnected"},
                    ]
                for event in events:
                    print(json.dumps(dict(event, id=request["id"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }

        let chat = ChatStore(agent: agent, repository: repository, threadID: selection.thread.id,
                             projectPath: selection.project.directory)
        await chat.restore()
        let model = ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible, modelID: "fixture"))
        chat.select(model)
        let measured = expectation(description: "Context was measured on a completed reply")
        chat.onIdle = { measured.fulfill() }
        chat.draft = "Measure context"
        chat.send()
        await fulfillment(of: [measured], timeout: 2)
        XCTAssertEqual(chat.contextUsage?.used, 512)

        for stopsByUser in [true, false] {
            let completed = expectation(description: stopsByUser ? "User stop was saved" : "Provider interruption was saved")
            chat.onIdle = { completed.fulfill() }
            chat.onFirstPrompt = stopsByUser ? { [weak chat] in chat?.stopByUser() } : nil
            chat.draft = "Test response"
            chat.send()
            await fulfillment(of: [completed], timeout: 2)
            XCTAssertEqual(chat.messages.last?.wasStoppedByUser, stopsByUser)
        }

        let restored = ChatStore(agent: agent, repository: ProjectRepository(directory: root),
                                 threadID: selection.thread.id, projectPath: selection.project.directory)
        await restored.restore()
        restored.synchronizeModel(models: [model])
        let responses = restored.messages.filter { $0.role == "assistant" && !$0.isComplete }
        XCTAssertEqual(responses.map(\.wasStoppedByUser), [true, false])
        XCTAssertEqual(responses.map(\.failureMessage), [nil, "Provider disconnected"])
        XCTAssertEqual(responses.map(\.content), ["", "Saved partial reply"])
        XCTAssertTrue(responses.allSatisfy { $0.elapsedTime != nil })
        XCTAssertEqual(restored.contextUsage?.used, 512)
    }

    func testInterruptedTurnRetainsTextAndReceiptsAndDoesNotReplayUnknownOutcome() async throws {
        let root = try directory()
        let repository = ProjectRepository(directory: root)
        let item = try await repository.createProject(name: "Test", directory: root, defaultDirectory: root)
        let id = item.thread.id
        let turn = UUID()
        let model = ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible, modelID: "fixture"))
        _ = try await repository.beginTurn(thread: id, turn: turn, prompt: "Hello", preferences: .init(),
                                           model: model, projectPath: item.project.directory)
        try await repository.checkpoint(turn: turn, text: "Partial", tool: .init(id: "call", name: "edit_file",
                                                                                summary: "hello.txt", arguments: "{}"))
        let restored = ProjectRepository(directory: root)
        let entries = try await restored.transcript(id)
        XCTAssertEqual(entries.map(\.content), ["Partial", "Hello"])
        XCTAssertFalse(try XCTUnwrap(entries.first).isComplete)
        let receipt = try await restored.tool(turn, callID: "call")
        XCTAssertNil(receipt?.success)
        let next = try await restored.beginTurn(thread: id, turn: UUID(), prompt: "Continue",
                                                preferences: .init(), model: model, projectPath: item.project.directory)
        XCTAssertTrue(next.context.contains { $0.content.contains("Outcome unknown") })
        XCTAssertTrue(next.context.allSatisfy { $0.tools.isEmpty })
        try await restored.delete(id)
        let deleted = try await restored.transcript(id)
        let deletedReceipt = try await restored.tool(turn, callID: "call")
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertNil(deletedReceipt)
    }

    func testLargeWorkspaceLoadsRecentAndDeepPagesAndLazilyLoadsLargePayloads() async throws {
        let root = try directory()
        let initializer = ProjectRepository(directory: root)
        _ = try await initializer.projects()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tests/fixtures/large_workspace.sql")
        let seed = Process()
        seed.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        seed.arguments = [root.appendingPathComponent("projects.sqlite").path]
        seed.standardInput = try FileHandle(forReadingFrom: fixture)
        try seed.run()
        seed.waitUntilExit()
        XCTAssertEqual(seed.terminationStatus, 0)

        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        let start = ContinuousClock.now
        await workspace.restore()
        let restoreTime = start.duration(to: .now)
        XCTAssertNil(workspace.error)
        XCTAssertEqual(workspace.projects.count, 50)
        XCTAssertTrue(workspace.hasMoreProjects)
        let selectedProjectID = try XCTUnwrap(workspace.selectedProject?.id)
        XCTAssertTrue(workspace.sidebarThreadPage(in: selectedProjectID).hasMore)
        XCTAssertEqual(workspace.selectedProject?.name, "Fixture Project 5000")
        let chat = try XCTUnwrap(workspace.selectedChat)
        XCTAssertEqual(chat.draft, "Fixture draft")
        XCTAssertEqual(chat.messages.map(\.sequence), Array(99961...100000))
        await chat.older()
        XCTAssertEqual(chat.messages.first?.sequence, 99921)
        let last = try XCTUnwrap(chat.messages.last)
        XCTAssertTrue(last.hasMoreBody)
        XCTAssertLessThan(chat.messages.reduce(0) { $0 + $1.content.utf8.count }, 256 * 1024)
        let body = try await workspace.repository.body(last.id, from: 12)
        XCTAssertEqual(body.reduce(0) { $0 + $1.utf8.count }, 4 * 64 * 1024)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let copied = try await ChatResponseClipboard.copy(last, from: workspace.repository, to: pasteboard)
        XCTAssertTrue(copied)
        XCTAssertEqual(pasteboard.string(forType: .string)?.utf8.count, 1_048_576)
        let tool = try await workspace.repository.tool(last.id, callID: "fixture-tool")
        XCTAssertEqual(tool?.result?.utf8.count, 32000)
        for _ in 0..<6 { await chat.older() }
        XCTAssertEqual(chat.messages.count, 120)
        XCTAssertEqual(chat.messages.first?.sequence, 99681)
        XCTAssertTrue(chat.hasNewer)
        await chat.newer()
        XCTAssertEqual(chat.messages.first?.sequence, 99721)
        await chat.latest()
        XCTAssertEqual(chat.messages.map(\.sequence), Array(99961...100000))

        let thread = try XCTUnwrap(workspace.selectedThreadID)
        var latencies: [Duration] = []
        for cursor: Int64 in [99960, 90001, 80001, 70001, 60001, 50001, 40001, 30001, 20001, 10001, 1001] {
            let start = ContinuousClock.now
            let page = try await workspace.repository.transcript(thread, before: cursor)
            latencies.append(start.duration(to: .now))
            XCTAssertEqual(page.prefix(40).map(\.sequence), Array((cursor-40..<cursor).reversed()))
        }
        print("Large workspace restore: \(restoreTime). Warm transcript page p95: \(latencies.sorted().last ?? .zero).")
        await workspace.pageProjects(forward: true)
        XCTAssertEqual(workspace.projects.first?.position, 51)
        XCTAssertEqual(workspace.selectedThreadID, thread)
        await workspace.pageThreads(in: selectedProjectID, forward: true)
        let nextPage = workspace.sidebarThreadPage(in: selectedProjectID)
        XCTAssertEqual(nextPage.cursors.count, 2)
        XCTAssertTrue(nextPage.rows.allSatisfy { !$0.isArchived })

        let model = ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible, modelID: "fixture"))
        let prepared = try await workspace.repository.beginTurn(thread: thread, turn: UUID(), prompt: "Continue",
                                                                 preferences: .init(), model: model, projectPath: nil)
        XCTAssertEqual(prepared.sequence, 100001)
        XCTAssertLessThan(try JSONEncoder().encode(prepared.context).count, 1_000_000)
        XCTAssertEqual(prepared.context.last?.content, "Continue")
    }
    func testCompactedContextIsRestoredForTheSameHarnessSettings() async throws {
        let root = try directory()
        let repository = ProjectRepository(directory: root)
        let project = try await repository.createProject(name: "Test", directory: nil, defaultDirectory: root)
        let thread = project.thread.id
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture", provider: .openAICompatible, modelID: "fixture"))
        let first = UUID()
        let history = String(repeating: "An earlier itinerary. ", count: 1_000)
        _ = try await repository.beginTurn(thread: thread, turn: first, prompt: history, preferences: .init(),
                                           model: model, projectPath: project.project.directory, contextKey: "settings-a")
        let terminal = TurnMetadata(complete: true, provider: model.provider, modelID: model.modelID)
        try await repository.checkpoint(turn: first, text: "Earlier response", terminal: terminal)
        let second = UUID()
        let full = try await repository.beginTurn(thread: thread, turn: second, prompt: "Second question",
                                                   preferences: .init(), model: model,
                                                   projectPath: project.project.directory, contextKey: "settings-a")
        XCTAssertEqual(full.context.first?.content, history)
        try await repository.saveContextSummary(thread: thread, key: "settings-a",
                                                through: full.sequence - 1, summary: "Saved context")
        try await repository.checkpoint(turn: second, text: "Second response", terminal: terminal)

        let restored = ProjectRepository(directory: root)
        let preview = try await restored.previewContext(thread: thread, prompt: "Third question", attachments: [],
                                                        model: model, projectPath: project.project.directory, contextKey: "settings-a")
        let third = UUID()
        let compacted = try await restored.beginTurn(thread: thread, turn: third, prompt: "Third question",
                                                      preferences: .init(), model: model,
                                                      projectPath: project.project.directory, contextKey: "settings-a")
        XCTAssertEqual(preview.map(\.content), compacted.context.map(\.content))
        XCTAssertEqual(preview.map(\.contextTitle), ["Compacted history", "User", "Assistant", "User"])
        XCTAssertTrue(compacted.hasPreviousSummary)
        XCTAssertEqual(compacted.context.map(\.content), ["Saved context", "Second question", "Second response", "Third question"])
        try await restored.checkpoint(turn: third, text: "Third response", terminal: terminal)
        let changed = try await restored.beginTurn(thread: thread, turn: UUID(), prompt: "Fourth question",
                                                    preferences: .init(), model: model,
                                                    projectPath: project.project.directory, contextKey: "settings-b")
        XCTAssertFalse(changed.hasPreviousSummary)
        XCTAssertEqual(changed.context.first?.content, history)
    }

    func testOpenUIPromptDefaultsOnAndAppliesToExistingChats() async throws {
        let root = try directory()
        let script = #"""
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            if request["method"] == "chat":
                text = request["params"].get("openUIInstructions", "No OpenUI prompt")
                for event in [{"type": "delta", "text": text}, {"type": "result", "result": {}}]:
                    print(json.dumps(dict(event, id=request["id"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root)
        await workspace.restore()
        _ = try await workspace.createProject(name: "Test", directory: root)
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Fixture",
                                                                   provider: .openAICompatible, modelID: "fixture")))

        func sendAndExpect(_ text: String) async {
            chat.draft = "Show a comparison"
            let completed = expectation(description: "Chat turn completed")
            chat.onIdle = { completed.fulfill() }
            chat.send()
            await fulfillment(of: [completed], timeout: 3)
            XCTAssertNil(chat.error)
            XCTAssertEqual(chat.messages.last?.content, text)
        }

        await sendAndExpect(AppSettings.builtInOpenUIInstructions)

        let customPrompt = "Use OpenUI for short comparison tables."
        try workspace.appSettings.setOpenUIInstructions(customPrompt)
        XCTAssertThrowsError(try workspace.appSettings.setOpenUIInstructions(String(repeating: "é", count: 4097)))
        await sendAndExpect(customPrompt)
        let reopened = AppSettings(database: AppDatabase(directory: root))
        XCTAssertTrue(reopened.isOpenUIEnabled)
        XCTAssertEqual(reopened.openUIInstructions, customPrompt)

        workspace.appSettings.isOpenUIEnabled = false
        await sendAndExpect("No OpenUI prompt")
        workspace.appSettings.isOpenUIEnabled = true
        await sendAndExpect(customPrompt)
        try workspace.appSettings.setOpenUIInstructions("")
        await sendAndExpect("No OpenUI prompt")
    }

    func testSettingsAndRecentsAreIsolatedAndSurviveRestart() throws {
        let root = try directory()
        let database = AppDatabase(directory: root)
        let settings = AppSettings(database: database)
        settings.appearance = "dark"
        settings.webSearchEngine = .google
        settings.updateChannel = "beta"
        settings.selectedTab = "harness"
        settings.harness.automaticCompaction = false
        settings.harness.contextTokens = 32_768
        settings.harness.reserveTokens = 4_096
        settings.harness.keepRecentTokens = 8_192
        let previous = AppSettings(database: AppDatabase(directory: root))
        XCTAssertTrue(previous.quantizedKVCacheModelIDs.isEmpty)
        XCTAssertEqual(previous.harness.contextTokens, 32_768)
        settings.quantizedKVCacheModelIDs = ["inkling-2-mini-iq4_nl"]
        let providers = ProviderStore(agent: AgentClient(), database: database)
        providers.record(ChatModelOption(id: "chosen", displayName: "Chosen", provider: .openAI, modelID: "gpt-5"))
        let restoredDatabase = AppDatabase(directory: root)
        let restored = AppSettings(database: restoredDatabase)
        XCTAssertEqual(restored.appearance, "dark")
        XCTAssertEqual(restored.webSearchEngine, .google)
        XCTAssertEqual(restored.updateChannel, "beta")
        XCTAssertEqual(restored.selectedTab, "harness")
        XCTAssertEqual(restored.harness, settings.harness)
        XCTAssertEqual(restored.quantizedKVCacheModelIDs, ["inkling-2-mini-iq4_nl"])
        XCTAssertEqual(ProviderStore(agent: AgentClient(), database: restoredDatabase).recentIDs, ["chosen"])
        let separate = AppSettings(database: AppDatabase(directory: try directory()))
        XCTAssertEqual(separate.appearance, "system")
        XCTAssertEqual(separate.webSearchEngine, .duckDuckGo)
        XCTAssertEqual(separate.updateChannel, "release")
        XCTAssertTrue(separate.quantizedKVCacheModelIDs.isEmpty)
    }

    func testProviderCategoriesDistinguishCustomEndpointsAndHostedPresets() {
        XCTAssertTrue(AIProviderCategory.system1.contains(.adapter(.jev)))
        XCTAssertTrue(AIProviderCategory.system1.contains(.adapter(.ollaya)))
        XCTAssertFalse(AIProviderCategory.system1.contains(.adapter(.openAI)))
        XCTAssertFalse(AIProviderCategory.local.contains(.adapter(.ollama)))
        XCTAssertTrue(AIProviderCategory.remote.contains(.adapter(.ollama)))
        XCTAssertTrue(AIProviderCategory.hosted.contains(.fireworks))
        XCTAssertFalse(AIProviderCategory.custom.contains(.fireworks))
        XCTAssertTrue(AIProviderCategory.custom.contains(.adapter(.openAICompatible)))
        XCTAssertTrue(AIProviderCategory.frontier.contains(.adapter(.anthropic)))
    }
}
