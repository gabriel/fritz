import AppKit
import Observation
import ScreenCaptureKit
import SwiftUI
import Synchronization
import XCTest
import Fritz
import FritzState
import FritzUI
import FritzUpdates
@testable import FritzApp

extension ChatRepository {
    func createTestChat() throws -> UUID {
        let project = try saveProject(FritzProject(name: "Fixture"), creatingFolder: false, firstChat: ChatPreferences())
        return try XCTUnwrap(currentSession(in: project.id))
    }
}

private extension WorkspaceStore {
    func openTestProject() async throws {
        await restoreConversation()
        var project = FritzProject(name: "Fixture")
        project.configuration.orchestration.enabled = false
        try await saveProject(project, creatingFolder: false)
    }
}

@MainActor final class WorkspaceTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fritz-workspace-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testWhatsAppToolsRespectGroupAccessAndApproveOneExactRecipient() async throws {
        let script = #"""
        import json, sys
        groups = [
            dict(id="1@g.us", name="Team", read=True, write=False),
            dict(id="2@g.us", name="Team", read=False, write=True),
            dict(id="3@g.us", name="Team", read=True, write=True),
        ]
        for line in sys.stdin:
            request = json.loads(line)
            params = request["params"]
            if params["path"] == "whatsapp":
                result = dict(connection=dict(phase="connected", enabled=True, saved=True,
                                              group_access=groups, remote_epoch="revision"))
            elif params["path"] == "whatsapp/groups/messages":
                assert params["body"] == dict(id="1@g.us", expectedEpoch="revision")
                result = dict(messages=[dict(timestamp=123, from_me=False, text="Team update")])
            else:
                assert params["path"] == "whatsapp/send"
                assert params["body"] == dict(text="Thanks", expectedDestinationId="3@g.us", expectedEpoch="revision")
                result = {}
            print(json.dumps(dict(id=request["id"], type="result", result=result)), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let integrations = DesktopIntegrations(database: AppDatabase(directory: try directory()), agent: agent)
        let scope = await integrations.scope()
        var approvals: [IntegrationApproval] = []
        func call(_ tool: DesktopIntegrations.Tool, _ details: String) async -> [String: Any] {
            await integrations.execute(tool, details: details, scope: scope) { approval in
                approvals.append(approval)
                return true
            }
        }

        let listing = await call(.listWhatsAppGroups, "{}")
        let groups = try XCTUnwrap(listing["groups"] as? [[String: Any]])
        XCTAssertEqual(groups.compactMap { $0["groupId"] as? String }, ["1@g.us", "2@g.us", "3@g.us"])
        let read = await call(.readWhatsAppMessages, #"{"groupId":"1@g.us"}"#)
        let messages = try XCTUnwrap(read["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["text"] as? String, "Team update")
        let denied = await call(.readWhatsAppMessages, #"{"groupId":"2@g.us"}"#)
        XCTAssertNotNil(denied["error"])
        for details in [#"{"channel":"whatsapp","text":"Thanks"}"#,
                        #"{"channel":"whatsapp","groupId":"1@g.us","text":"Thanks"}"#] {
            let blocked = await call(.sendMessage, details)
            XCTAssertNotNil(blocked["error"])
        }
        XCTAssertTrue(approvals.isEmpty)
        let sent = await call(.sendMessage, #"{"channel":"whatsapp","groupId":"3@g.us","text":"Thanks"}"#)
        XCTAssertEqual(sent["sent"] as? Bool, true)
        XCTAssertEqual(approvals.map(\.destination), ["WhatsApp · Team (3@g.us)"])
    }

    func testFirstProjectKeepsEditsAcrossStepsAndDoesNotReopenAfterDismissal() async throws {
        let state = FritzState(profile: .primary, root: try directory())
        await state.workspace.restoreConversation()
        state.offerFirstProject()
        let request = try XCTUnwrap(state.projectEditor)
        XCTAssertTrue(request.creating)
        XCTAssertEqual(request.draft.name, "First Project")
        XCTAssertEqual(request.selectedFolder?.lastPathComponent, "First-Project")

        let existing = [FritzProject(name: "Work")]
        request.draft.name = " work "
        await request.continueToModel(among: existing)
        XCTAssertFalse(request.choosingModel)
        XCTAssertFalse(request.errors.pending.isEmpty)

        request.draft.name = "  Trips  "
        let directoryMenu = ProjectDirectoryMenu(request: request) { XCTFail("Unexpected directory chooser") }
        let menu = NSHostingMenu(rootView: directoryMenu.actions)
        menu.update()
        let noDirectory = try XCTUnwrap(menu.item(withTitle: "No Directory"))
        XCTAssertTrue(noDirectory.isEnabled)
        menu.performActionForItem(at: menu.index(of: noDirectory))
        await request.continueToModel(among: existing)
        XCTAssertTrue(request.choosingModel)
        XCTAssertTrue(request.errors.pending.isEmpty)
        XCTAssertTrue(request.draft.configuration.orchestration.enabled)
        XCTAssertFalse(request.draft.configuration.orchestration.workers)
        request.draft.configuration.orchestration.enabled = false
        request.back()
        XCTAssertFalse(request.choosingModel)
        XCTAssertEqual(request.draft.name, "Trips")
        XCTAssertNil(request.selectedFolder)
        await request.continueToModel(among: existing)
        XCTAssertTrue(request.choosingModel)
        XCTAssertFalse(request.draft.configuration.orchestration.enabled)

        state.projectEditor = nil
        state.offerFirstProject()
        XCTAssertNil(state.projectEditor)
        XCTAssertTrue(state.workspace.projects.isEmpty)
        await state.workspace.switchChat()
        XCTAssertNil(state.workspace.selectedChat)
        XCTAssertFalse(state.workspace.canStartChat)
        XCTAssertFalse(state.workspace.canSwitchChat)

        try await state.workspace.saveProject(request.draft, creatingFolder: false)
        XCTAssertEqual(state.workspace.selectedChat?.project?.id, request.draft.id)
        XCTAssertTrue(state.workspace.canSwitchChat)
    }

    func testNewProjectFollowsFolderChangesUntilNamedManually() async throws {
        let root = try directory()
        let state = FritzState(profile: .primary, root: root)
        await state.workspace.restoreConversation()
        state.offerFirstProject()
        let request = try XCTUnwrap(state.projectEditor)
        let trips = root.appendingPathComponent("Trips 2.0", isDirectory: true)
        let work = root.appendingPathComponent("Work", isDirectory: true)
        try FileManager.default.createDirectory(at: trips, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        request.chooseFolder(trips)
        XCTAssertEqual(request.draft.name, "Trips 2.0")
        request.chooseFolder(work)
        XCTAssertEqual(request.draft.name, "Work")
        await request.continueToModel(among: [FritzProject(name: "Work")])
        XCTAssertFalse(request.choosingModel)
        XCTAssertFalse(request.errors.pending.isEmpty)

        request.draft.name = "Travel"
        request.chooseFolder(trips)
        XCTAssertEqual(request.draft.name, "Travel")
        let directoryMenu = ProjectDirectoryMenu(request: request) { XCTFail("Unexpected directory chooser") }
        let menu = NSHostingMenu(rootView: directoryMenu.actions)
        menu.update()
        let useFolderName = try XCTUnwrap(menu.item(withTitle: "Use Folder Name"))
        menu.performActionForItem(at: menu.index(of: useFolderName))
        await request.continueToModel(among: state.workspace.projects)
        XCTAssertTrue(request.choosingModel)
        _ = try await request.save(in: state.workspace, orchestration: request.draft.configuration.orchestration)
        let saved = try XCTUnwrap(state.workspace.selectedChat?.project)
        XCTAssertEqual(saved.name, "Trips 2.0")
        XCTAssertEqual(saved.folder, trips.resolvingSymlinksInPath().standardizedFileURL)
        await state.workspace.shutdown()
    }

    func testContinueRejectsUnavailableAndAssignedFoldersBeforeModelSetup() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restoreConversation()
        let request = ProjectEditorRequest(newProjectWith: workspace.appSettings, suggestedName: "Trips")
        let folder = root.appending(path: "Documents", directoryHint: .isDirectory)
        let existing = [FritzProject(name: "Work", folder: root.resolvingSymlinksInPath().standardizedFileURL)]
        let alias = root.appending(path: "Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        let file = root.appending(path: "notes.txt")
        try Data().write(to: file)
        request.draft.name = "Travel"
        for invalid in [folder, file, alias] {
            request.chooseFolder(invalid)
            await request.continueToModel(among: existing)
            XCTAssertFalse(request.choosingModel)
            XCTAssertEqual(request.errors.pending.count, 1)
        }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        request.chooseFolder(folder)
        XCTAssertTrue(request.errors.pending.isEmpty)
        await request.continueToModel(among: existing)
        XCTAssertTrue(request.choosingModel)
        request.draft.configuration.orchestration.enabled = false

        try FileManager.default.removeItem(at: folder)
        do {
            _ = try await request.save(in: workspace, orchestration: request.draft.configuration.orchestration)
            XCTFail("A missing chosen directory must not be recreated.")
        } catch is FritzProject.FolderError {
            XCTAssertFalse(request.choosingModel)
            XCTAssertFalse(request.draft.configuration.orchestration.enabled)
            XCTAssertEqual(request.draft.name, "Travel")
            XCTAssertTrue(workspace.projects.isEmpty)
        }
        await workspace.shutdown()
    }

    func testDefaultFolderIsCreatedOnlyOnSaveAndReusedWithItsContents() throws {
        let root = try directory()
        let folder = root.appending(path: "Fritz/Trips", directoryHint: .isDirectory)
        try FritzProject.FolderMode.checkDefault.prepare(folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().path))
        try FritzProject.FolderMode.createDefault.prepare(folder)
        let file = folder.appending(path: "notes.txt")
        let notes = Data("Packing list".utf8)
        try notes.write(to: file)
        try FritzProject.FolderMode.checkDefault.prepare(folder)
        try FritzProject.FolderMode.createDefault.prepare(folder)
        XCTAssertEqual(try Data(contentsOf: file), notes)
        XCTAssertThrowsError(try FritzProject.FolderMode.checkDefault.prepare(file))
        let broken = root.appending(path: "Broken", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: root.appending(path: "Missing").path)
        XCTAssertThrowsError(try FritzProject.FolderMode.checkDefault.prepare(broken))
    }

    func testProjectFolderChoiceFollowsTheNameOnlyForTheDefault() throws {
        let folder = try directory()
        let request = ProjectEditorRequest(newProjectWith: AppSettings(database: AppDatabase(directory: try directory())))
        request.chooseFolder(folder)
        XCTAssertEqual(request.draft.name, folder.lastPathComponent)
        XCTAssertEqual(request.selectedFolder, folder)
        request.folderChoice = .none
        XCTAssertNil(request.selectedFolder)
        request.folderChoice = .suggested
        request.draft.name = "Spring Trip"
        XCTAssertEqual(request.selectedFolder?.lastPathComponent, "Spring-Trip")
        request.folderChoice = .existing
        XCTAssertEqual(request.selectedFolder, folder)

        let settings = ProjectEditorRequest(project: FritzProject(name: "Trip", folder: folder))
        settings.draft.name = "Renamed"
        XCTAssertEqual(settings.selectedFolder, folder)
        settings.chooseFolder(try directory())
        XCTAssertEqual(settings.draft.name, "Renamed")
        XCTAssertNil(ProjectEditorRequest(project: FritzProject(name: "Notes")).selectedFolder)
    }

    func testResizingKeepsBothProjectColumnsInsideTheWindow() async throws {
        let profile = DataProfile(id: UUID(), name: "Window fixture")
        let state = FritzState(profile: profile, root: try directory())
        let suite = try XCTUnwrap(profile.preferencesSuite)
        let tabs = state.browserTabs
        defer {
            tabs.shutDown()
            state.preferences.removePersistentDomain(forName: suite)
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasSuffix(state.sidebarAutosaveName) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        try await state.workspace.openTestProject()
        let chat = try XCTUnwrap(state.workspace.selectedChat)
        let model = ChatModelOption(id: "test", displayName: "Qwen4 35B-A3B (IQ3_XXS)",
                                    provider: .fritz, modelID: "test", connectionID: UUID())
        chat.select(model)
        chat.draft = "Keep this draft"

        let actions = WorkspaceWindowActions()
        let controller = WorkspaceWindowController(preferences: state.preferences, browser: tabs.sidebar, actions: actions) {
            FritzWorkspaceView(state: state, actions: actions)
        }
        let window = try XCTUnwrap(controller.window)
        let host = try XCTUnwrap(window.contentView)
        let previews = ProcessInfo.processInfo.environment["CATALOG_PREVIEW_DIRECTORY"]
        let offscreen = NSPoint(x: -10_000, y: -10_000)
        if previews == nil { window.setFrameOrigin(offscreen) }
        window.orderBack(nil)
        defer { controller.close() }

        func layoutUntil(_ condition: () -> Bool, diagnostic: () -> String = { "" },
                         file: StaticString = #filePath, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                host.layoutSubtreeIfNeeded()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(10))
            } while ContinuousClock.now < deadline
            XCTFail("Workspace did not finish updating: \(diagnostic())", file: file, line: line)
        }

        try await layoutUntil { window.toolbar?.items.isEmpty == false && actions.split != nil }
        XCTAssertEqual(window.toolbarStyle, .unified)
        XCTAssertEqual(window.titleVisibility, .visible)
        let columns = try XCTUnwrap(actions.split)
        XCTAssertEqual(columns.splitViewItems.count, 2)
        let sidebarItem = try XCTUnwrap(columns.splitViewItems.first)
        let split = columns.splitView
        split.setPosition(316, ofDividerAt: 0)
        let sidebar = try XCTUnwrap(split.arrangedSubviews.first)
        let chatPane = try XCTUnwrap(split.arrangedSubviews.last)
        let frameDiagnostics = {
            "window=\(host.bounds), split=\(split.bounds), sidebar=\(sidebar.frame), " +
                "chat=\(chatPane.frame), sidebarCollapsed=\(sidebarItem.isCollapsed)"
        }
        func checkHeader() throws {
            let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
            let trafficLight = close.convert(close.bounds, to: nil)
            let sidebarFrame = sidebar.convert(sidebar.bounds, to: nil)
            XCTAssertTrue(sidebarFrame.contains(trafficLight),
                          "Sidebar \(sidebarFrame) must extend behind window controls \(trafficLight) at \(window.frame.width)")
            XCTAssertEqual(window.title, "Fixture")
            let toolbar = try XCTUnwrap(window.toolbar)
            for label in ["Toggle Sidebar", "New Project", "New Chat", "Previous Chats"] {
                XCTAssertTrue(toolbar.items.contains { $0.label == label }, "Missing toolbar item: \(label)")
            }
            let projects = sidebarItem.viewController.view
            let safeArea = projects.convert(projects.safeAreaRect, to: nil)
            XCTAssertLessThanOrEqual(safeArea.maxY, window.contentLayoutRect.maxY + 1,
                                     "Project rows must stay below the toolbar")
        }

        let shared = ComputerWindow(title: "Notes — Packing list for a weekend trip to the coast",
                                    available: { false }, scan: { .init() })
        chat.shareWindow(shared)
        for width: CGFloat in [792, 540, 960] {
            window.appearance = NSAppearance(named: width == 792 ? .aqua : .darkAqua)
            window.setContentSize(NSSize(width: width, height: 680))
            try await layoutUntil({
                window.layoutIfNeeded()
                return host.bounds.width == width && split.bounds.width == width
            }, diagnostic: frameDiagnostics)
            try checkHeader()
            let left = sidebar.convert(sidebar.bounds, to: host)
            let right = chatPane.convert(chatPane.bounds, to: host)
            XCTAssertGreaterThanOrEqual(left.width, ChatLayout.minimumSidebarWidth)
            XCTAssertLessThanOrEqual(left.width, ChatLayout.maximumSidebarWidth)
            XCTAssertGreaterThanOrEqual(left.minX, 0, "Sidebar clipped at \(width)")
            XCTAssertLessThanOrEqual(right.maxX, width, "Chat clipped at \(width)")
            // The native detail background can extend under the sidebar.
            let visibleChatWidth = min(width, right.maxX) - max(left.maxX, right.minX)
            XCTAssertGreaterThanOrEqual(visibleChatWidth, ChatLayout.minimumDetailWidth, "Composer squeezed at \(width)")
            if let previews {
                try await saveWorkspacePreviews(window, directory: previews)
            }
            XCTAssertTrue(chat.computerWindow === shared, "Lost the shared window at \(width)")
        }
        chat.removeWindow()
        if let previews, ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" {
            try await saveScrolledPreviews(window, pane: chatPane, chat: chat, model: model, directory: previews)
        }

        window.setFrameOrigin(offscreen)
        window.setContentSize(NSSize(width: 960, height: 680))
        host.layoutSubtreeIfNeeded()
        split.setPosition(316, ofDividerAt: 0)
        host.layoutSubtreeIfNeeded()
        let originalWidth = chatPane.frame.width
        func toggleSidebarAndWait(isCollapsed expectedCollapsed: Bool) async throws {
            await withCheckedContinuation { continuation in
                NSAnimationContext.runAnimationGroup { _ in
                    actions.toggleSidebar()
                } completionHandler: {
                    continuation.resume()
                }
            }
            try await layoutUntil({
                guard sidebarItem.isCollapsed == expectedCollapsed else { return false }
                if expectedCollapsed {
                    return chatPane.frame.width >= split.bounds.width - 1 &&
                        (sidebar.isHiddenOrHasHiddenAncestor || sidebar.window == nil)
                }
                return sidebar.window === window && !sidebar.isHiddenOrHasHiddenAncestor &&
                    abs(chatPane.frame.width - originalWidth) <= 1
            }, diagnostic: frameDiagnostics)
        }
        try await toggleSidebarAndWait(isCollapsed: true)
        try await toggleSidebarAndWait(isCollapsed: false)
        try checkHeader()
        XCTAssertTrue(actions.split === columns)
        XCTAssertTrue(state.workspace.selectedChat === chat)
        XCTAssertEqual(chat.draft, "Keep this draft")

        let folder = try directory()
        chat.contextFolder = folder
        try await layoutUntil { window.representedURL == folder }
        XCTAssertEqual(window.title, "Fixture")
        chat.contextFolder = nil
        try await layoutUntil { window.representedURL == nil }

        tabs.newTab()
        let page = try XCTUnwrap(tabs.selectedTab?.page)
        for width: CGFloat in [960, 720] {
            window.setContentSize(NSSize(width: width, height: 680))
            host.layoutSubtreeIfNeeded()
            let original = window.frame
            let projects = sidebar.convert(sidebar.bounds, to: host)
            let conversation = chatPane.convert(chatPane.bounds, to: host)

            tabs.sidebar.show()
            try await layoutUntil { page.view.window === window && actions.browser != nil }
            let expanded = window.frame
            XCTAssertGreaterThan(expanded.width, original.width)
            XCTAssertEqual(expanded.origin, original.origin)
            XCTAssertEqual(expanded.height, original.height)
            XCTAssertEqual(sidebar.convert(sidebar.bounds, to: host), projects)
            XCTAssertEqual(chatPane.convert(chatPane.bounds, to: host), conversation)
            XCTAssertTrue(page.view.window === window)
            tabs.sidebar.show()
            XCTAssertEqual(window.frame, expanded, "Opening a preview must not grow the window twice")

            tabs.sidebar.toggle()
            try await layoutUntil { page.view.window == nil && actions.browser == nil }
            XCTAssertEqual(window.frame, original)
            XCTAssertEqual(sidebar.convert(sidebar.bounds, to: host), projects)
            XCTAssertEqual(chatPane.convert(chatPane.bounds, to: host), conversation)
            XCTAssertNil(page.view.window)
        }
    }

    private func saveScrolledPreviews(_ window: NSWindow, pane: NSView, chat: ChatStore,
                                      model: ChatModelOption, directory: String) async throws {
        let exchanges = [
            ("What should I pack for a weekend on the coast?", """
            ## Packing for the coast

            Pack for wind and a little rain, even if the forecast looks clear.

            - A light rain shell and a warm sweater
            - Walking shoes with good grip
            - Water, sunscreen and a small daypack
            """),
            ("Any ideas for a picnic lunch?", """
            Try a hummus wrap with cucumber and carrots. Bring an apple and a few crackers.

            Keep the dressing in a separate jar so the wrap stays crisp.
            """),
            ("What should we do before the ferry?", """
            ## Sunday morning

            Start with a walk along the harbor. Stop at the bakery for coffee and take a bench by the pier.

            Leave time to pick up your bags and check in at the terminal.
            """),
            ("Can you suggest a rainy day option?", "Visit the maritime museum and have lunch by the waterfront.")
        ]
        for (prompt, reply) in exchanges {
            let turn = UUID()
            _ = try await chat.repository.beginTurn(thread: chat.threadID, turn: turn, prompt: prompt,
                                                     preferences: .init(), model: model)
            try await chat.repository.checkpoint(turn: turn, text: reply, terminal: .init(
                complete: true, provider: model.provider, modelID: model.modelID))
        }
        await chat.latest()
        try await Task.sleep(for: .milliseconds(250))
        func transcript(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.height > pane.bounds.height / 2 { return scroll }
            for child in view.subviews {
                if let scroll = transcript(in: child) { return scroll }
            }
            return nil
        }
        let scroll = try XCTUnwrap(transcript(in: pane))
        XCTAssertEqual(scroll.convert(scroll.bounds, to: nil).maxY, window.frame.height, accuracy: 1,
                       "The transcript should extend behind the toolbar")
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 100))
        scroll.reflectScrolledClipView(clip)
        let offset = clip.bounds.origin
        XCTAssertGreaterThan(offset.y, 0)

        // Only CI captures these under the runner's GUI session lock. Warp without
        // posting any system events and deliver mouse movement to our own window.
        let screenTop = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let original = try XCTUnwrap(CGEvent(source: nil)).location
        let app = NSApplication.shared
        let policy = app.activationPolicy()
        if policy == .prohibited { app.setActivationPolicy(.accessory) }
        defer {
            XCTAssertEqual(CGWarpMouseCursorPosition(original), .success)
            window.orderBack(nil)
            if policy == .prohibited { app.setActivationPolicy(policy) }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate()
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(250))
        let header = window.frame.height - window.contentLayoutRect.maxY
        let detail = pane.convert(pane.bounds, to: nil)
        for (name, depth) in [("chat", header + 110), ("toolbar", header / 2)] {
            let point = NSPoint(x: detail.midX + 65, y: window.frame.height - depth)
            let screenPoint = window.convertPoint(toScreen: point)
            let target = CGPoint(x: screenPoint.x, y: screenTop - screenPoint.y)
            XCTAssertEqual(CGWarpMouseCursorPosition(target), .success)
            let move = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            window.sendEvent(move)
            try await Task.sleep(for: .milliseconds(350))
            let location = window.mouseLocationOutsideOfEventStream
            XCTAssertEqual(location.x, point.x, accuracy: 1)
            XCTAssertEqual(location.y, point.y, accuracy: 1)
            XCTAssertEqual(clip.bounds.origin, offset)
            let (image, _) = try await captureWorkspace(window, showsCursor: true)
            let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: URL(filePath: directory).appending(path: "fritz-scrolled-\(name).png"))
        }
    }

    // cacheDisplay omits native glass. Capture only this process's fixture window.
    private func saveWorkspacePreviews(_ window: NSWindow, directory: String) async throws {
        // Wait for the resized frame and appearance to reach WindowServer.
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let (image, scale) = try await captureWorkspace(window)
        for (name, y, height) in [("header", 0, 150 * scale), ("composer", CGFloat(image.height) - 210 * scale, 210 * scale)] {
            let strip = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: y, width: CGFloat(image.width), height: height)))
            let data = try XCTUnwrap(NSBitmapImageRep(cgImage: strip).representation(using: .png, properties: [:]))
            try data.write(to: URL(filePath: directory).appending(path: "fritz-\(name)-\(Int(window.frame.width)).png"))
        }
    }

    // ScreenCaptureKit can tear down a session before the first frame arrives.
    // Retry only the capture of the same live window, never the layout checks.
    private func captureWorkspace(_ window: NSWindow, showsCursor: Bool = false) async throws -> (CGImage, CGFloat) {
        let id = CGWindowID(window.windowNumber)
        for attempt in 1...2 {
            do {
                return try await captureWindow(id, size: window.frame.size, showsCursor: showsCursor)
            } catch {
                try Task.checkCancellation()
                guard window.windowNumber == Int(id), window.isVisible else { throw error }
                print("Workspace capture \(attempt) failed (\(error)). Retrying the same window.")
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        return try await captureWindow(id, size: window.frame.size, showsCursor: showsCursor)
    }

    private enum CaptureError: Error { case missingWindow(CGWindowID) }

    private func captureWindow(_ id: CGWindowID, size: NSSize, showsCursor: Bool) async throws -> (CGImage, CGFloat) {
        let content = try await SCShareableContent.currentProcess
        guard let fixture = content.windows.first(where: {
            $0.windowID == id && $0.frame.size == size &&
                $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
        }) else { throw CaptureError.missingWindow(id) }
        let filter = SCContentFilter(desktopIndependentWindow: fixture)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(fixture.frame.width * scale)
        config.height = Int(fixture.frame.height * scale)
        config.showsCursor = showsCursor
        config.ignoreShadowsSingleWindow = true
        config.includeChildWindows = false
        defer { withExtendedLifetime((content, fixture, filter, config)) {} }
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (image, scale)
    }

    func testBrowserMeasuresEachWorkspaceWindowWhenAlreadyPresented() throws {
        let tabs = BrowserTabs(database: AppDatabase(directory: try directory()))
        defer { tabs.shutDown() }
        let actions = WorkspaceWindowActions()
        let suite = "dev.fritz.tests.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }

        func makeController() -> WorkspaceWindowController {
            WorkspaceWindowController(preferences: preferences, browser: tabs.sidebar, actions: actions) {
                BrowserWorkspace(tabs: tabs, actions: actions) { _ in Color.clear }
            }
        }

        for width: CGFloat in [720, 960] {
            let original = makeController()
            let window = try XCTUnwrap(original.window)
            window.orderBack(nil)
            window.setContentSize(NSSize(width: width, height: 680))
            window.setFrameOrigin(try XCTUnwrap(window.screen).visibleFrame.origin)
            let baseline = window.frame
            original.close()
            XCTAssertFalse(actions.isOpen)

            // The menu can ask for the browser before a workspace exists.
            tabs.sidebar.show()
            let presented = makeController()
            let expandedWindow = try XCTUnwrap(presented.window)
            expandedWindow.orderBack(nil)
            let expanded = expandedWindow.frame
            XCTAssertGreaterThan(expanded.width, baseline.width)
            XCTAssertEqual(tabs.sidebar.reservedWidth, expanded.width - baseline.width)
            presented.close()
            XCTAssertEqual(tabs.sidebar.reservedWidth, 0)
            XCTAssertNil(tabs.sidebar.windowController)
            XCTAssertNil(actions.browser)

            let reopened = makeController()
            defer { reopened.close() }
            let restored = try XCTUnwrap(reopened.window)
            restored.orderBack(nil)
            XCTAssertTrue(actions.isOpen)
            XCTAssertEqual(restored.frame.width, expanded.width, "Restoring must not expand the window twice")
            let origin = restored.frame.origin
            tabs.sidebar.toggle()
            XCTAssertEqual(restored.frame.size, baseline.size)
            XCTAssertEqual(restored.frame.origin, origin)
        }
    }

    func testRestoresDraftWithoutInheritingLegacyHistoryOrFolderAccess() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        try await workspace.openTestProject()
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.draft = "A private draft"
        await workspace.shutdown()

        // A legacy selection must never redirect the new chat to a folder.
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        old.arguments = [root.appendingPathComponent("projects.sqlite").path, """
            INSERT INTO projects(id, name, directory, created_at) VALUES ('old', 'Old', '/tmp', 1);
            INSERT INTO threads(id, project_id, title, created_at, updated_at)
                VALUES ('00000000-0000-4000-8000-000000000001', 'old', 'Old', 1, 1);
            UPDATE navigation SET thread_id = '00000000-0000-4000-8000-000000000001';
            """]
        try old.run()
        old.waitUntilExit()
        XCTAssertEqual(old.terminationStatus, 0)

        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await reopened.restoreConversation()
        XCTAssertEqual(reopened.selectedChat?.threadID, chat.threadID)
        XCTAssertEqual(reopened.selectedChat?.draft, "A private draft")
        let history = try await reopened.repository.previousSessions()
        XCTAssertTrue(history.isEmpty)
        try reopened.appSettings.setDefaultInstructions("Use metric units")
        XCTAssertEqual(reopened.selectedChat?.chatInstructions, "Use metric units")
    }

    func testTypingWithinAnOrdinaryDraftKeepsChatControlsStableAndSavesLatestText() async throws {
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: try directory())
        try await workspace.openTestProject()
        let chat = try XCTUnwrap(workspace.selectedChat)
        XCTAssertFalse(workspace.canStartChat)
        chat.editDraft(ChatMentionDraft(text: "/memories"))
        XCTAssertTrue(chat.canSubmitMemoryRequest)
        chat.editDraft(ChatMentionDraft(text: "Plan"))
        XCTAssertFalse(chat.canSubmitMemoryRequest)
        XCTAssertTrue(workspace.canStartChat)

        // Assert invalidation directly, independent of runner speed or frame timing.
        withObservationTracking {
            _ = workspace.canStartChat
            _ = chat.canSend
            _ = chat.canSubmitMemoryRequest
        } onChange: {
            XCTFail("Ordinary typing invalidated the New Chat or Send controls.")
        }
        chat.editDraft(ChatMentionDraft(text: "Plan a trip"))
        await chat.savePreferences()
        let saved = try await workspace.repository.preferences(for: chat.threadID)
        XCTAssertEqual(saved?.draft, "Plan a trip")
    }

    func testMemoryDraftLimitsCreditTheEntryBeingEdited() {
        typealias Entry = FritzMemorySettingsView.Entry
        typealias MemoryList = FritzMemorySettingsView.MemoryList

        let full = MemoryList(entries: (0..<24).map { Entry(text: "Fact \($0)") })
        XCTAssertNotNil(full.warning(for: Entry(text: "One more")))
        let replacement = Entry(id: full.entries[0].id, text: String(repeating: "é", count: 512))
        XCTAssertNil(full.warning(for: replacement))
        XCTAssertNotNil(full.warning(for: Entry(id: replacement.id, text: replacement.text + "x")))

        let large = (0..<3).map { _ in Entry(text: String(repeating: "a", count: 1024)) }
        let original = Entry(text: String(repeating: "b", count: 1020))
        let almostFull = MemoryList(entries: large + [original])
        XCTAssertNil(almostFull.warning(for: Entry(text: "  cafe\n")))
        XCTAssertNotNil(almostFull.warning(for: Entry(text: "café")))
        XCTAssertNil(almostFull.warning(for: Entry(id: original.id, text: replacement.text)))
    }

    func testAutomaticMemoriesUseOnlyNewUserTextAfterSuccessfulOptedInTurns() async throws {
        let script = #"""
        import json, sys
        calls = []
        for line in sys.stdin:
            request = json.loads(line)
            params = request["params"]
            def emit(**event):
                print(json.dumps(dict(event, id=request["id"])), flush=True)
            if request["method"] == "chat":
                emit(type="delta", text="Assistant text.")
                if params["messages"][-1]["content"] == "This turn fails.":
                    emit(type="error", message="Interrupted.")
                else:
                    emit(type="result", result={})
            elif request["method"] == "memory.generate":
                calls.append(params)
                emit(type="result", result={"added":True})
            elif request["method"] == "calls":
                emit(type="result", result=calls)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let root = try directory()
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root)
        try await workspace.openTestProject()
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible,
                                                                  modelID: "fixture")))
        func send(_ message: String) async {
            let done = expectation(description: "Chat idle")
            chat.onIdle = { done.fulfill() }
            chat.draft = message
            chat.send()
            await fulfillment(of: [done], timeout: 3)
        }
        await send("I prefer coffee.")
        workspace.appSettings.automaticMemories = true
        workspace.appSettings.decisionModel = "local:laya-en"
        XCTAssertTrue(AppSettings(database: workspace.database).automaticMemories)
        await send("This turn fails.")
        await send("My password is a test value.")
        // The opt-out applies to the whole message, even after the four-sentence limit.
        await send("I live in Oslo. I like tea. I prefer trains. I like snow. Please don’t remember any of this.")
        await send("Do not save this to memory. My favorite color is red.")
        await send("My favorite city is Kyoto. Can you keep this out of memory?")
        await send("I don’t want you to save this. My nearest station is Lakeside.")

        let file = root.appendingPathComponent("note.txt")
        try Data("Attachment text.".utf8).write(to: file)
        let imported = expectation(description: "Attachment loaded")
        chat.onIdle = { imported.fulfill() }
        chat.addAttachments([file])
        await fulfillment(of: [imported], timeout: 3)
        XCTAssertEqual(chat.attachments.count, 1)
        let refreshed = expectation(description: "Memory list refreshed")
        withObservationTracking {
            _ = workspace.appSettings.memoryGeneration.revision
        } onChange: { refreshed.fulfill() }
        await send("I prefer tea. What do you recommend?")
        await fulfillment(of: [refreshed], timeout: 3)
        struct Call: Decodable {
            let decisionModel: String
            let candidates: [String]
        }
        let calls: [Call] = try await agent.request("calls")
        XCTAssertEqual(calls.map(\.decisionModel), ["local:laya-en"])
        XCTAssertEqual(calls.map(\.candidates), [["I prefer tea."]])
        await workspace.shutdown()
    }

    func testNewProjectsOfferBundledOrchestrationWithoutWorkerAccess() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restoreConversation()
        try await workspace.saveProject(FritzProject(name: "Planning"), creatingFolder: false)
        let settings = workspace.appSettings
        let chat = try XCTUnwrap(workspace.selectedChat)
        let model = ChatModelOption(connection: ProviderConnection(name: "Chat", provider: .openAICompatible, modelID: "test"))
        func parameters() throws -> [String: Any] {
            try chat.contextOptions.parameters(model: model, messages: [], browser: nil, calendar: nil, integrations: nil)
        }
        let request = #"{"name":"orchestration"}"#
        let skill = try ChatSkill.orchestration.get()
        XCTAssertThrowsError(try settings.setSkills([skill]))
        let initial = try parameters()
        XCTAssertEqual(initial["skills"] as? [String: String], ["orchestration": skill.description])
        XCTAssertNil(initial["workerAgents"])
        XCTAssertNil(initial["workerRouting"])

        var morning = ChatSkill.morningBriefing
        morning.enabled = true
        try settings.setSkills([morning])
        settings.disabledToolGroups.insert(.skills)
        var project = try XCTUnwrap(chat.project)
        let snapshot = chat.contextOptions
        let enabled = try parameters()
        XCTAssertEqual(enabled["skills"] as? [String: String], ["orchestration": skill.description])
        XCTAssertNil(enabled["workerAgents"])
        XCTAssertNil(enabled["workerRouting"])
        XCTAssertFalse(enabled.values.compactMap { $0 as? String }.contains { $0.contains(skill.instructions) })
        XCTAssertEqual(chat.contextOptions.loadSkill(request)["instructions"] as? String, skill.instructions)
        let restored = AppSettings(database: AppDatabase(directory: root))
        XCTAssertEqual(restored.skills, [morning])

        settings.disabledToolGroups.remove(.skills)
        XCTAssertEqual(chat.contextOptions.skills.map(\.name), [morning.name, skill.name])
        project.configuration.orchestration.skill = false
        try await workspace.saveProject(project, creatingFolder: false)
        XCTAssertEqual(chat.contextOptions.skills, [morning])
        XCTAssertNotNil(chat.contextOptions.loadSkill(request)["error"])
        XCTAssertEqual(snapshot.loadSkill(request)["instructions"] as? String, skill.instructions)
        await workspace.shutdown()
    }

    func testProjectEditorSavesOrchestrationAndRevokesUnavailableWorkers() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restoreConversation()
        let model = ChatModelOption(connection: ProviderConnection(name: "Worker", provider: .openAICompatible, modelID: "worker"))
        workspace.appSettings.workerModels = { [model] }
        workspace.appSettings.decisionToolEnabled = true
        let decisionID = "remote:\(UUID().uuidString.lowercased())"
        let inventory = DecisionModelInventory(models: [
            .init(id: decisionID, name: "Decision", modelId: "gpt-6-luna")
        ])
        @Bindable var editor = ProjectEditorRequest(newProjectWith: workspace.appSettings, suggestedName: "Planning")
        editor.folderChoice = .none
        editor.draft.configuration.orchestration.routing.localOnlySources = ["mail"]
        let controls = OrchestrationControls(settings: workspace.appSettings, setup: $editor.draft.configuration.orchestration,
                                             plan: model, inventory: inventory, catalog: RemoteModelCatalog())
        _ = try await editor.save(in: workspace, model: model, orchestration: controls.proposal)
        let chat = try XCTUnwrap(workspace.selectedChat)
        let params = try chat.contextOptions.parameters(model: model, messages: [], browser: nil, calendar: nil, integrations: nil)
        XCTAssertEqual((params["workerRouting"] as? [String: Any])?["decisionModel"] as? String, decisionID)
        XCTAssertEqual(chat.contextOptions.skills.map(\.name), ["orchestration"])
        XCTAssertTrue(chat.contextOptions.workerAgentsEnabled)
        workspace.appSettings.workerModels = { [] }
        XCTAssertFalse(chat.contextOptions.workerAgentsEnabled)
        XCTAssertEqual(chat.orchestrationSetup?.workers, true)
        @Bindable var edit = ProjectEditorRequest(project: try XCTUnwrap(chat.project))
        let change = OrchestrationControls(settings: workspace.appSettings, setup: $edit.draft.configuration.orchestration,
                                           plan: model, inventory: inventory, catalog: RemoteModelCatalog())
        edit.draft.configuration.orchestration.enabled = false
        _ = try await edit.save(in: workspace, orchestration: change.proposal)
        await workspace.shutdown()

        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        restored.appSettings.workerModels = { [model] }
        await restored.restoreConversation()
        let resumed = try XCTUnwrap(restored.selectedChat)
        XCTAssertTrue(resumed.contextOptions.skills.isEmpty)
        XCTAssertFalse(resumed.contextOptions.workerAgentsEnabled)
        XCTAssertTrue(restored.appSettings.decisionToolEnabled)
        XCTAssertEqual(resumed.contextOptions.workerRouting.defaultModel, WorkerRouting.Target.from(model))
        XCTAssertEqual(resumed.contextOptions.workerRouting.localOnlySources, ["mail"])
        @Bindable var reopen = ProjectEditorRequest(project: try XCTUnwrap(resumed.project))
        reopen.draft.configuration.orchestration.enabled = true
        let enabled = OrchestrationControls(settings: restored.appSettings, setup: $reopen.draft.configuration.orchestration,
                                            plan: model, inventory: inventory, catalog: RemoteModelCatalog())
        XCTAssertFalse(resumed.contextOptions.workerAgentsEnabled)
        _ = try await reopen.save(in: restored, orchestration: enabled.proposal)
        XCTAssertEqual(resumed.contextOptions.skills.map(\.name), ["orchestration"])
        XCTAssertTrue(resumed.contextOptions.workerAgentsEnabled)
        XCTAssertEqual(resumed.contextOptions.workerRouting.localOnlySources, ["mail"])
        await restored.shutdown()
    }

    func testProviderPresetReplacesLocalRolesOnOneConnectionAndPreservesCustomChoice() throws {
        let settings = AppSettings(database: AppDatabase(directory: try directory()))
        let connection = ProviderConnection(name: "Work", provider: .openAI, modelID: "gpt-6.2-sol")
        let worker = ChatModelOption(connection: connection)
        let plan = ChatModelOption(connection: connection, model: .init(id: "gpt-6.3-astra", displayName: "Astra"))
        let fast = ChatModelOption(connection: connection, model: .init(id: "gpt-6-luna", displayName: "Luna"))
        let other = ChatModelOption(connection: ProviderConnection(name: "Personal", provider: .openAI, modelID: plan.modelID))
        let local = ChatModelOption(connection: ProviderConnection(name: "Local", provider: .fritz, modelID: "installed"))
        let models = [other, local, worker, plan, fast]
        settings.workerModels = { models }
        let decision = "remote:\(connection.id.uuidString.lowercased())"
        let inventory = DecisionModelInventory(models: [
            .init(id: "local:laya-en", name: "Laya", modelId: "laya-en"),
            .init(id: decision, name: connection.name, modelId: fast.modelID)
        ])
        @Bindable var request = ProjectEditorRequest(newProjectWith: settings)
        request.draft.configuration.orchestration.routing.localOnlySources = ["mail"]
        request.apply(.init(plan: local, worker: local, fast: local, decision: "local:laya-en"))
        let selected = try XCTUnwrap(OrchestrationPresets.providerPlan(for: .adapter(.openAI), current: worker, in: models))
        XCTAssertEqual(selected.id, plan.id)
        request.applyProviderPreset()
        let controls = OrchestrationControls(settings: settings, setup: $request.draft.configuration.orchestration,
                                             plan: selected, inventory: inventory, catalog: RemoteModelCatalog())
        let proposed = controls.proposal
        XCTAssertEqual(controls.providerPreset(for: proposed.routing, in: models), .adapter(.openAI))
        XCTAssertTrue(proposed.workers)
        XCTAssertEqual(proposed.routing.defaultModel?.id, worker.id)
        XCTAssertEqual(proposed.routing.fast?.id, fast.id)
        XCTAssertEqual(proposed.routing.decisionModel, decision)
        XCTAssertEqual(proposed.routing.localOnlySources, ["mail"])
        let params = try XCTUnwrap(proposed.routing.parameters(for: selected))
        XCTAssertEqual((params["reasoning"] as? [String: String])?["model"], plan.modelID)
        XCTAssertNil(proposed.routing.parameters(for: local))

        request.draft.configuration.orchestration = proposed
        request.draft.configuration.orchestration.routing.fast = .from(other)
        XCTAssertNil(controls.providerPreset(for: controls.proposal.routing, in: models))
        request.draft.configuration.orchestration = proposed
        request.draft.configuration.orchestration.customPreset = true
        let saved = try JSONEncoder().encode(controls.proposal)
        let restored = try JSONDecoder().decode(OrchestrationSetup.self, from: saved)
        let reopened = OrchestrationControls(settings: settings, setup: .constant(restored),
                                             plan: selected, inventory: inventory, catalog: RemoteModelCatalog())
        XCTAssertNil(reopened.providerPreset(for: reopened.proposal.routing, in: models))
        XCTAssertEqual(reopened.proposal.routing, proposed.routing)
    }

    func testLocalPresetsKeepDelegatedRolesOnDeviceAcrossSaves() throws {
        let settings = AppSettings(database: AppDatabase(directory: try directory()))
        let remote = ProviderConnection(name: "Remote", provider: .openAI, modelID: "gpt-6.2-sol")
        let sol = ChatModelOption(connection: remote)
        let astra = ChatModelOption(connection: remote, model: .init(id: "gpt-6.3-astra", displayName: "Astra"))
        let local = ChatModelOption(connection: ProviderConnection(name: "Local", provider: .fritz,
                                                                   modelID: "inkling-2-mini-iq4_nl"))
        let small = ChatModelOption(connection: ProviderConnection(name: "Small", provider: .fritz,
                                                                   modelID: "qwen2.5-1.5b-instruct-q4_k_m"))
        let models = [sol, local, small, astra]
        settings.workerModels = { models }
        settings.decisionModel = "remote:\(remote.id)"
        let inventory = DecisionModelInventory(models: [
            .init(id: settings.decisionModel, name: "Remote", modelId: "gpt-6-luna"),
            .init(id: "local:laya-en", name: "Laya English", modelId: "laya-en"),
        ])
        let presets = OrchestrationPresets(plan: sol, workerID: local.id, models: models,
                                           catalog: NativeModelDescriptor.catalog, inventory: inventory)
        @Bindable var request = ProjectEditorRequest(newProjectWith: settings)
        request.draft.configuration.orchestration.routing.localOnlySources = ["mail"]
        request.draft.configuration.orchestration.routing.reasoning = .from(sol)
        let selections = try [(XCTUnwrap(presets.hybrid), astra, true), (XCTUnwrap(presets.routed), local, true),
                              (XCTUnwrap(presets.local), local, false)]
        for (preset, plan, routed) in selections {
            XCTAssertEqual(preset.plan.id, plan.id)
            request.apply(preset)
            let controls = OrchestrationControls(settings: settings, setup: $request.draft.configuration.orchestration,
                                                 plan: preset.plan, inventory: inventory, catalog: RemoteModelCatalog())
            XCTAssertFalse(request.draft.configuration.orchestration.workers)
            let saved = try JSONDecoder().decode(OrchestrationSetup.self, from: JSONEncoder().encode(controls.proposal))
            XCTAssertTrue(saved.workers)
            let reopened = OrchestrationControls(settings: settings, setup: .constant(saved),
                                                 plan: preset.plan, inventory: inventory, catalog: RemoteModelCatalog())
            XCTAssertEqual(reopened.proposal, saved)
            let params = try XCTUnwrap(saved.routing.parameters(for: preset.plan))
            XCTAssertEqual(params["localOnlySources"] as? [String], ["mail"])
            XCTAssertEqual((params["defaultModel"] as? [String: String])?["model"], local.modelID)
            XCTAssertNil(params["reasoning"], "Complex work must stay with the local worker")
            if plan.id == local.id { XCTAssertNil(saved.routing.parameters(for: astra)) }
            if !routed {
                XCTAssertNil(params["decisionModel"])
                XCTAssertNil(params["fast"])
            } else {
                XCTAssertEqual(params["decisionModel"] as? String, "local:laya-en")
                XCTAssertEqual((params["fast"] as? [String: String])?["model"], small.modelID)
                XCTAssertFalse(saved.routing.available(in: [local, astra]))
            }
        }
        XCTAssertFalse(settings.decisionToolEnabled)
    }

    func testHybridWithoutLocalRouterUsesFixedWorkersEvenWithRemoteDecisions() throws {
        let remote = ChatModelOption(connection: ProviderConnection(name: "Remote", provider: .anthropic, modelID: "custom"))
        let local = ChatModelOption(connection: ProviderConnection(name: "Local", provider: .fritz, modelID: "installed"))
        let inventory = DecisionModelInventory(models: [.init(id: "remote:test", name: "Luna", modelId: "gpt-6-luna")])
        let presets = OrchestrationPresets(plan: local, workerID: nil, models: [remote, local],
                                           catalog: [], inventory: inventory)
        XCTAssertNil(presets.routed)
        let hybrid = try XCTUnwrap(presets.hybrid)
        XCTAssertNil(hybrid.decision)
        XCTAssertNil(hybrid.fast)
        XCTAssertEqual(hybrid.worker.id, local.id)
        XCTAssertEqual(hybrid.plan.id, remote.id)
        let settings = AppSettings(database: AppDatabase(directory: try directory()))
        settings.workerModels = { [remote, local] }
        @Bindable var request = ProjectEditorRequest(newProjectWith: settings)
        request.apply(hybrid)
        let setup = OrchestrationControls(settings: settings, setup: $request.draft.configuration.orchestration,
                                          plan: remote, inventory: inventory, catalog: RemoteModelCatalog()).proposal
        XCTAssertTrue(setup.workers)
        let params = try XCTUnwrap(setup.routing.parameters(for: remote))
        XCTAssertNil(params["decisionModel"])
        XCTAssertNil(params["reasoning"])
        let catalogOnly = ChatModelOption(id: "catalog:local", displayName: "Local", provider: .fritz, modelID: "local")
        let uninstalled = OrchestrationPresets(plan: remote, workerID: nil, models: [remote, catalogOnly],
                                               catalog: [], inventory: inventory)
        XCTAssertNil(uninstalled.hybrid)
        XCTAssertNil(uninstalled.local)
    }

    func testRoutedPlanFollowsChatWithoutChangingApprovedWorkers() throws {
        let database = AppDatabase(directory: try directory())
        let settings = AppSettings(database: database)
        let connection = ProviderConnection(name: "Chat", provider: .openAI, modelID: "gpt-6.3-astra")
        let plan = ChatModelOption(connection: connection)
        let worker = ChatModelOption(connection: connection, model: .init(id: "gpt-6.2-sol", displayName: "Sol"))
        let fast = ChatModelOption(connection: connection, model: .init(id: "gpt-6-luna", displayName: "Luna"))
        let mini = ChatModelOption(connection: connection, model: .init(id: "gpt-5.4-mini", displayName: "Mini"))
        let other = ChatModelOption(connection: ProviderConnection(name: "Other", provider: .openAI, modelID: fast.modelID))
        let models = [other, plan, mini, fast, worker]
        let decisionID = "remote:\(connection.id.uuidString.lowercased())"
        let inventory = DecisionModelInventory(models: [
            .init(id: "local:laya-en", name: "Laya English", modelId: "laya-en"),
            .init(id: decisionID, name: connection.name, modelId: "gpt-6-luna"),
        ])
        @Bindable var request = ProjectEditorRequest(newProjectWith: settings)
        let controls = OrchestrationControls(settings: settings, setup: $request.draft.configuration.orchestration,
                                             plan: plan, inventory: inventory, catalog: RemoteModelCatalog())
        settings.workerModels = { [plan, other] }
        let limited = controls.proposal.routing
        XCTAssertEqual(limited.defaultModel?.id, plan.id)
        XCTAssertNil(limited.fast, "Luna belongs to a different connection")
        settings.workerModels = { models }
        XCTAssertNil(request.draft.configuration.orchestration.routing.defaultModel)
        request.draft.configuration.orchestration.routing.fast = .from(mini)
        XCTAssertEqual(controls.proposal.routing.fast?.id, mini.id)
        request.draft.configuration.orchestration.routing.fast = .from(fast)
        let unavailable = OrchestrationControls(settings: settings, setup: $request.draft.configuration.orchestration,
                                                plan: plan, inventory: .init(models: []), catalog: RemoteModelCatalog())
        XCTAssertTrue(unavailable.proposal.skill)
        XCTAssertFalse(unavailable.proposal.workers)
        XCTAssertFalse(settings.decisionToolEnabled)
        let balanced = try XCTUnwrap(controls.proposal.routing.parameters(for: plan))
        XCTAssertEqual(balanced["optimization"] as? String, "balanced")
        XCTAssertEqual(balanced["defaultModel"] as? [String: String], ["connectionId": connection.id.uuidString, "model": worker.modelID])
        // An older project could have a separately pinned complex-task model.
        request.draft.configuration.orchestration.routing.reasoning = .from(worker)
        request.draft.configuration.orchestration.routing.defaultModel = .from(mini)
        request.draft.configuration.orchestration.routing.optimization = .cost
        let draft = controls.proposal

        var restored = try JSONDecoder().decode(OrchestrationSetup.self, from: JSONEncoder().encode(draft))
        XCTAssertTrue(restored.workers)
        let params = try XCTUnwrap(restored.routing.parameters(for: other))
        XCTAssertEqual(params["optimization"] as? String, "cost")
        XCTAssertEqual(params["decisionModel"] as? String, decisionID)
        let otherID = try XCTUnwrap(other.connectionID)
        XCTAssertEqual(params["reasoning"] as? [String: String], ["connectionId": otherID.uuidString, "model": other.modelID])
        XCTAssertEqual(params["defaultModel"] as? [String: String], ["connectionId": connection.id.uuidString, "model": mini.modelID])
        XCTAssertEqual(params["fast"] as? [String: String], ["connectionId": connection.id.uuidString, "model": fast.modelID])

        let local = ChatModelOption(connection: ProviderConnection(name: "Local", provider: .fritz, modelID: "fixture"))
        XCTAssertNil(restored.routing.parameters(for: local))
        restored.routing.includeLocalChats = true
        let localPolicy = try XCTUnwrap(restored.routing.parameters(for: local))
        XCTAssertEqual((localPolicy["reasoning"] as? [String: String])?["model"], "fixture")
    }

    func testOrchestrationMovesOnlyBundledCopiesAndPreservesImports() throws {
        var bundled = try ChatSkill.orchestration.get()
        bundled.enabled = true
        for path in ["Project Settings → Advanced", "Settings → Orchestration → Advanced"] {
            let database = AppDatabase(directory: try directory())
            let previous = ChatSkill(name: bundled.name, description: bundled.description, instructions:
                bundled.instructions.replacingOccurrences(of: "Project Settings → Enable Orchestration and review Models",
                                                          with: "\(path) → Model Roles and Worker Agents"), enabled: true)
            try database.set([previous], for: "skills")
            let migrated = AppSettings(database: database)
            XCTAssertFalse(migrated.hasOrchestrationConflict)
            XCTAssertEqual(migrated.activeSkills(for: migrated.legacyOrchestration), [bundled])
            XCTAssertTrue(AppSettings(database: database).legacyOrchestration.skill)
        }

        let custom = ChatSkill(name: bundled.name, description: "Custom", instructions: "Plan only.")
        let other = AppDatabase(directory: try directory())
        try other.set([custom], for: "skills")
        let existing = AppSettings(database: other)
        XCTAssertTrue(existing.hasOrchestrationConflict)
        XCTAssertTrue(existing.skills.contains(custom))
        XCTAssertFalse(ProjectEditorRequest(newProjectWith: existing).draft.configuration.orchestration.enabled)
        XCTAssertTrue(existing.activeSkills(for: existing.legacyOrchestration).isEmpty)
    }

    func testBundledSkillsStartDisabledAndLoadOnRequestAfterEnabling() async throws {
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: try directory())
        try await workspace.openTestProject()
        let chat = try XCTUnwrap(workspace.selectedChat)
        let settings = workspace.appSettings
        let initial = chat.contextOptions
        XCTAssertTrue(settings.skills.contains(.morningBriefing))
        var skills = settings.skills
        for name in ["browser-use", "computer-use"] {
            let index = try XCTUnwrap(skills.firstIndex { $0.name == name })
            let request = #"{"name":"\#(name)"}"#
            XCTAssertNotNil(initial.loadSkill(request)["error"])
            skills[index].enabled = true
            try settings.setSkills(skills)
            XCTAssertEqual(chat.contextOptions.loadSkill(request)["instructions"] as? String, skills[index].instructions)
        }
        await workspace.shutdown()
    }

    func testBundledSkillUpgradePreservesImportsCapacityAndRemovals() throws {
        let database = AppDatabase(directory: try directory())
        let custom = ChatSkill(name: "browser-use", description: "Custom", instructions: "Read only.", enabled: true)
        let imports = [custom] + (1..<ChatSkill.maximumCount).map {
            ChatSkill(name: "custom-\($0)", description: "Example", instructions: "Summarize.")
        }
        try database.set(imports, for: "skills")
        let full = AppSettings(database: database)
        XCTAssertEqual(full.skills, imports)
        try full.setSkills(Array(imports.dropLast()))

        let upgraded = AppSettings(database: database)
        XCTAssertEqual(upgraded.activeSkills(for: nil), [custom])
        XCTAssertEqual(upgraded.skills.count, ChatSkill.maximumCount)
        XCTAssertTrue(upgraded.skills.contains { $0.name == "computer-use" && !$0.enabled })
        try upgraded.setSkills([])
        XCTAssertTrue(AppSettings(database: database).skills.isEmpty)
    }

    func testWorkspaceSkillsAdvertiseMetadataAndServeOnlyEnabledCopiesForThisTurn() async throws {
        let folder = try directory()
        let skillFolder = folder.appendingPathComponent("trip-plan")
        try FileManager.default.createDirectory(at: skillFolder, withIntermediateDirectories: false)
        let file = skillFolder.appendingPathComponent("SKILL.md")
        try """
        ---
        name: trip-plan
        description: >-
          Plan a
          short trip.
        ---
        Ask for the ferry route.
        """.write(to: file, atomically: true, encoding: .utf8)
        var skills = try await ChatSkill.discover(in: folder)
        let root = try directory()
        let settings = AppSettings(database: AppDatabase(directory: root))
        try settings.setSkills(skills)
        XCTAssertFalse(try XCTUnwrap(settings.skills.first).enabled)
        skills[0].enabled = true
        try settings.setSkills(skills + [.morningBriefing])
        XCTAssertThrowsError(try settings.setSkills(skills + skills))
        try FileManager.default.removeItem(at: file)

        let script = #"""
        import json, sys
        def emit(request, **event):
            print(json.dumps(dict(event, id=request)), flush=True)
        for line in sys.stdin:
            request = json.loads(line)
            params = request["params"]
            if request["method"] == "chat":
                assert params["skills"] == {"trip-plan": "Plan a short trip."}
                assert "load_skill" in params["desktopTools"]
                assert "ferry route" not in json.dumps(params)
                emit(request["id"], type="host_tool_call", toolCallId="disabled", name="load_skill",
                     details=json.dumps({"name": "morning-briefing"}))
            elif request["method"] == "chat.toolResult":
                turn = params["requestId"]
                if params["toolCallId"] == "disabled":
                    assert "error" in params["result"]
                    emit(turn, type="tool_start", toolCallId="load", name="load_skill", details="{}")
                    emit(turn, type="host_tool_call", toolCallId="copy", name="load_skill",
                         details=json.dumps({"name": "trip-plan"}))
                else:
                    emit(turn, type="tool_end", toolCallId="load", name="load_skill", success=True, details="Completed.")
                    emit(turn, type="delta", text=params["result"]["instructions"])
                    emit(turn, type="result", result={})
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root)
        try await workspace.openTestProject()
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Test", provider: .openAICompatible, modelID: "fixture")))
        chat.draft = "/trip-plan"
        let completed = expectation(description: "Chat completes")
        chat.onIdle = { completed.fulfill() }
        chat.send()
        workspace.appSettings.disabledToolGroups.insert(.skills)
        await fulfillment(of: [completed], timeout: 3)
        XCTAssertEqual(chat.messages.last?.content, "Ask for the ferry route.")
        let history = try await chat.previewContext(prompt: "Continue")
        XCTAssertEqual(history.map(\.content), ["/trip-plan", "Ask for the ferry route.", "Continue"])
        XCTAssertTrue(history.flatMap(\.tools).isEmpty)
        let options = chat.contextOptions
        let params = try options.parameters(model: chat.selectedModel, messages: history, browser: nil,
                                            calendar: nil, integrations: nil)
        XCTAssertNil(params["skills"])
        XCTAssertFalse(try XCTUnwrap(params["desktopTools"] as? [String]).contains("load_skill"))
        XCTAssertNotNil(options.loadSkill(#"{"name":"trip-plan"}"#)["error"])
        await workspace.shutdown()
    }

    func testSkillDiscoveryRejectsLinkedFilesInvalidHeadersAndOversizedInstructions() async throws {
        let folder = try directory()
        let file = folder.appendingPathComponent("SKILL.md")
        let header = "---\nname: sample\ndescription: Example\n---\n"
        let other = try directory().appendingPathComponent("source.md")
        try (header + "Private").write(to: other, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        func assertRejected() async {
            do {
                _ = try await ChatSkill.discover(in: folder)
                XCTFail("Expected the import to fail.")
            } catch {}
        }
        await assertRejected()
        try FileManager.default.removeItem(at: file)
        for text in [header, header + String(repeating: "é", count: 16384),
                     "---\nname: ../other\ndescription: Example\n---\nBody",
                     "---\nname: sample\nname: another\ndescription: Example\n---\nBody"] {
            try text.write(to: file, atomically: true, encoding: .utf8)
            await assertRejected()
        }
    }

    func testNewChatKeepsDraftPrivateAndRecallsPreviousMessagesOnlyThroughTool() async throws {
        let script = #"""
        import json, sys
        def emit(request, **event):
            print(json.dumps(dict(event, id=request)), flush=True)
        for line in sys.stdin:
            request = json.loads(line)
            params = request["params"]
            if request["method"] == "chat":
                assert "search_past_chats" in params["desktopTools"]
                assert "list_projects" not in params["desktopTools"]
                assert [m["content"] for m in params["messages"]] == ["What was our plan?"]
                # A stale tool call cannot inspect other projects from a project chat.
                emit(request["id"], type="host_tool_call", toolCallId="list", name="list_projects", details="{}")
            elif request["method"] == "chat.toolResult":
                result = params["result"]
                assert "unsent" not in json.dumps(result)
                if params["toolCallId"] == "list":
                    assert "error" in result and "projects" not in result
                    emit(params["requestId"], type="host_tool_call", toolCallId="find", name="search_past_chats",
                         details=json.dumps({"query": "ferry"}))
                elif params["toolCallId"] == "find":
                    match, = result["chats"]
                    emit(params["requestId"], type="host_tool_call", toolCallId="read", name="search_past_chats",
                         details=json.dumps({"chatId": match["chatId"], "cursor": match["cursor"]}))
                else:
                    emit(params["requestId"], type="delta", text=result["messages"][0]["text"])
                    emit(params["requestId"], type="result", result={})
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let root = try directory()
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root)
        try await workspace.openTestProject()
        let first = try XCTUnwrap(workspace.selectedChat)
        let model = ChatModelOption(connection: ProviderConnection(name: "Test", provider: .openAICompatible, modelID: "fixture"))
        let turn = UUID()
        _ = try await workspace.repository.beginTurn(thread: first.threadID, turn: turn, prompt: "Plan a trip",
                                                       preferences: .init(), model: model)
        try await workspace.repository.checkpoint(turn: turn, text: "Ferry at noon.", terminal: .init(
            complete: true, provider: model.provider, modelID: model.modelID))
        first.select(model)
        first.draft = "unsent question"
        await workspace.switchChat()
        let second = try XCTUnwrap(workspace.selectedChat)
        XCTAssertNotEqual(second.threadID, first.threadID)
        XCTAssertTrue(second.draft.isEmpty)
        second.synchronizeModel(models: [model])
        let completed = expectation(description: "Recall completed")
        second.onIdle = { completed.fulfill() }
        second.draft = "What was our plan?"
        second.send()
        await workspace.switchChat(to: first.threadID)
        XCTAssertTrue(workspace.selectedChat === second)
        await fulfillment(of: [completed], timeout: 3)
        XCTAssertEqual(second.messages.last?.content, "Ferry at noon.")
        second.draft = "Another question"
        await workspace.switchChat(to: first.threadID)
        XCTAssertEqual(workspace.selectedChat?.draft, "unsent question")
        XCTAssertEqual(workspace.selectedChat?.messages.first?.content, "Plan a trip")
        await workspace.shutdown()

        let reopened = WorkspaceStore(agent: agent, dataDirectory: root)
        await reopened.restoreConversation()
        XCTAssertEqual(reopened.selectedChat?.threadID, first.threadID)
        await reopened.switchChat(to: second.threadID)
        XCTAssertEqual(reopened.selectedChat?.draft, "Another question")
    }

    func testSearchRecoversOriginalTextAfterCompactionAndRespectsHistoryControls() async throws {
        let script = #"""
        import json, sys
        def emit(request, **event):
            print(json.dumps(dict(event, id=request)), flush=True)
        def done(request, text):
            emit(request, type="delta", text=text)
            emit(request, type="result", result={})
        def search(request, call, **args):
            emit(request, type="host_tool_call", toolCallId=call, name="search_this_chat",
                 details=json.dumps(dict(query="ferry", **args)))
        for line in sys.stdin:
            request = json.loads(line)
            params = request["params"]
            if request["method"] == "chat":
                question = params["messages"][-1]["content"]
                if question == "Continue":
                    emit(request["id"], type="context_compacted", prefixMessages=len(params["messages"]) - 1, summary="Trip planning")
                    done(request["id"], "OK")
                    continue
                assert params["context"]["hasPreviousSummary"] and "N602" not in json.dumps(params)
                enabled = question == "Which ferry?"
                assert ("search_this_chat" in params["desktopTools"]) == enabled
                search(request["id"], "first" if enabled else "stale")
            elif request["method"] == "chat.toolResult":
                turn = params["requestId"]
                result = params["result"]
                if params["toolCallId"] == "stale":
                    assert "error" in result and "matches" not in result
                    done(turn, "Blocked")
                elif params["toolCallId"] == "first":
                    assert [m["sequence"] for m in result["matches"]] == [5, 4, 3, 2]
                    assert result["matches"][1]["role"] == "assistant"
                    assert all(m["sentUTC"] for m in result["matches"])
                    search(turn, "older", cursor=result["nextCursor"])
                elif params["toolCallId"] == "older":
                    match, = result["matches"]
                    assert "nextCursor" not in result and match["role"] == "user"
                    assert "Ferry N602" in match["excerpt"] and len(match["excerpt"]) <= 384
                    search(turn, "forged", cursor="999999")
                else:
                    assert "error" in result
                    done(turn, "Found original")
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: try directory())
        try await workspace.openTestProject()
        let chat = try XCTUnwrap(workspace.selectedChat)
        let model = ChatModelOption(connection: ProviderConnection(name: "Test", provider: .openAICompatible, modelID: "fixture"))
        chat.select(model)
        // The oldest match straddles two body chunks, well past the preview.
        for (index, prompt) in [String(repeating: "x", count: ChatRepository.bodyChunkBytes - 2) + "Ferry N602",
                                "Ferry timetable", "Ferry ticket"].enumerated() {
            let turn = UUID()
            _ = try await chat.repository.beginTurn(thread: chat.threadID, turn: turn, prompt: prompt, preferences: .init(), model: model)
            try await chat.repository.checkpoint(turn: turn, text: "Ferry status", terminal: .init(
                complete: index != 2, provider: model.provider, modelID: model.modelID))
        }
        func send(_ prompt: String, expecting answer: String) async {
            let idle = expectation(description: prompt)
            chat.onIdle = { idle.fulfill() }
            chat.draft = prompt
            chat.send()
            await fulfillment(of: [idle], timeout: 5)
            XCTAssertEqual(chat.messages.last?.content, answer)
        }
        await send("Continue", expecting: "OK")
        await send("Which ferry?", expecting: "Found original")
        try chat.historyEdits.set("Edited", for: .message(nil, "Trip planning"))
        await send("Edited history", expecting: "Blocked")
        chat.historyEdits = .init()
        workspace.appSettings.disabledToolGroups.insert(.history)
        await send("Disabled history", expecting: "Blocked")
        await workspace.shutdown()
    }

    func testHistoryPagesRespectArchiveAndDeletionEvenWithSavedIDs() async throws {
        let root = try directory()
        let repository = ChatRepository(directory: root)
        let old = try await repository.createTestChat()
        let turn = UUID()
        let model = ChatModelOption(connection: ProviderConnection(name: "Test", provider: .openAICompatible, modelID: "fixture"))
        _ = try await repository.beginTurn(thread: old, turn: turn, prompt: "Travel", preferences: .init(), model: model)
        let reply = String(repeating: "🌊", count: 2500)
        try await repository.checkpoint(turn: turn, text: reply, terminal: .init(
            complete: true, provider: model.provider, modelID: model.modelID))
        let read = "{\"chatId\":\"\(old.uuidString)\"}"
        let active = await repository.searchPastChats(read, excluding: old)
        XCTAssertNotNil(active["error"])
        let query = #"{"query":"Travel"}"#
        let selected = await repository.searchThisChat(query, thread: old, before: 3)
        XCTAssertEqual((selected["matches"] as? [[String: Any]])?.count, 1)
        let projectID = try await repository.projectID(for: old)
        let current = try await repository.newSession(preferences: .init(), projectID: projectID)
        // Even an unarchived chat in the same project cannot be searched
        // with a stale current-chat binding after navigation.
        let switched = await repository.searchThisChat(query, thread: old, before: 3)
        XCTAssertTrue(try XCTUnwrap(switched["matches"] as? [[String: Any]]).isEmpty)
        let first = await repository.searchPastChats(read, excluding: current)
        let cursor = try XCTUnwrap(first["nextCursor"] as? String)
        let more = "{\"chatId\":\"\(old.uuidString)\",\"cursor\":\"\(cursor)\"}"
        try await repository.updateSession(old, action: .archive)
        let reopened = ChatRepository(directory: root)
        let saved = try await reopened.currentSession(in: projectID)
        XCTAssertEqual(saved, current)
        let history = try await reopened.previousSessions()
        XCTAssertEqual(history.filter(\.archived).map(\.title), ["Travel"])
        let hidden = await reopened.searchPastChats("{}", excluding: current)
        XCTAssertEqual((hidden["chats"] as? [[String: String]])?.count, 0)
        let denied = await reopened.searchPastChats(more, excluding: current)
        XCTAssertNotNil(denied["error"])
        try await reopened.updateSession(old, action: .restore)
        let last = await reopened.searchPastChats(more, excluding: current)
        let parts = try [first, last].flatMap { try XCTUnwrap($0["messages"] as? [[String: Any]]) }
        XCTAssertEqual(parts.compactMap { $0["text"] as? String }.joined(), "Travel" + reply)
        try await reopened.updateSession(old, action: .delete)
        let removed = await reopened.searchPastChats(read, excluding: current)
        XCTAssertNotNil(removed["error"])
        let body = try await reopened.fullBody(turn)
        let preferences = try await reopened.preferences(for: old)
        XCTAssertTrue(body.isEmpty)
        XCTAssertNil(preferences)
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
        try await workspace.openTestProject()
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture",
                                            provider: .openAICompatible, modelID: "fixture"))
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.select(model)
        chat.draft = "Find new indie music on the web"
        chat.send()
        let deadline = ContinuousClock.now + .seconds(3)
        while chat.isResponding && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(chat.messages.last?.content, "Choose a result ID from this turn.")
    }

    func testSharedWindowExpiresAtTurnEndAndStopCancelsPendingPress() async throws {
        let script = #"""
        import json, sys
        def emit(turn, **event):
            print(json.dumps(dict(event, id=turn)), flush=True)
        for line in sys.stdin:
            req = json.loads(line)
            params = req["params"]
            if req["method"] == "chat":
                turn = req["id"]
                shared = params["messages"][-1]["content"] != "Later"
                tools = {"inspect_window", "press_control", "set_field"}
                assert tools.intersection(params["desktopTools"]) == (tools if shared else set())
                assert "Notes — Trip" not in json.dumps(params, ensure_ascii=False)
                emit(turn, type="host_tool_call", toolCallId="read", name="inspect_window", details="{}")
            elif req["method"] == "chat.toolResult":
                reply = params["result"]
                if not shared:
                    assert "error" in reply and "items" not in reply
                    answer = "No access"
                elif params["toolCallId"] == "read":
                    button, = reply["items"]
                    assert button["label"] == "Save"
                    emit(turn, type="host_tool_call", toolCallId="press", name="press_control",
                         details=json.dumps({"id": button["id"]}))
                    continue
                else:
                    assert reply["pressed"]
                    answer = "Pressed"
                emit(turn, type="delta", text=answer)
                emit(turn, type="result", result={})
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: try directory())
        try await workspace.openTestProject()
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Fixture",
                                                                   provider: .openAICompatible, modelID: "fixture")))
        let presses = Mutex(0)
        func share() {
            chat.shareWindow(ComputerWindow(title: "Notes — Trip", available: { true }) {
                let save = ComputerWindow.State(snapshot: .init(role: "AXButton", name: "Save",
                    frame: [1, 2, 48, 24], enabled: true, pid: 42), label: "Save", value: nil, action: .press)
                return .init(controls: [.init(state: save, read: { save }, perform: { _ in
                    presses.withLock { $0 += 1 }
                    return true
                })])
            })
        }
        workspace.appSettings.disabledToolGroups.insert(.computer)
        share()
        XCTAssertNil(chat.computerWindow)
        workspace.appSettings.disabledToolGroups.remove(.computer)
        share()
        XCTAssertNotNil(chat.computerWindow)
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Other",
                                                                   provider: .openAICompatible, modelID: "other")))
        XCTAssertNil(chat.computerWindow, "Switching providers should revoke a draft's window grant")
        for prompt in ["Save", "Later", "Cancel"] {
            if prompt != "Later" { share() }
            let done = expectation(description: prompt)
            chat.onIdle = { done.fulfill() }
            chat.draft = prompt
            chat.send()
            if prompt != "Later" {
                let deadline = ContinuousClock.now + .seconds(3)
                while chat.integrationApproval == nil && chat.isResponding && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                let approval = try XCTUnwrap(chat.integrationApproval)
                XCTAssertEqual(approval.destination, "Notes — Trip")
                XCTAssertTrue(approval.title.contains("Save"))
                if prompt == "Cancel" { chat.removeWindow() }
                chat.resolveIntegration(approval.id, approved: true)
            }
            await fulfillment(of: [done], timeout: 3)
            XCTAssertNil(chat.computerWindow)
            XCTAssertNil(chat.integrationApproval)
            XCTAssertEqual(presses.withLock { $0 }, 1)
            if prompt == "Later" { XCTAssertEqual(chat.messages.last?.content, "No access") }
        }
        await workspace.shutdown()
    }

    func testInlineAnswerResumesOnlyAnActiveTurnOnce() async throws {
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
        try await workspace.openTestProject()
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Fixture",
                                                                   provider: .openAICompatible, modelID: "fixture")))
        let completed = expectation(description: "Chat turn completed")
        chat.onIdle = { completed.fulfill() }
        chat.draft = "Estimate my trip"
        chat.send()
        func nextQuestion() async throws -> IntegrationApproval {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                if let pending = chat.integrationApproval { return pending }
                try await Task.sleep(for: .milliseconds(10))
            }
            return try XCTUnwrap(chat.integrationApproval)
        }
        let question = try await nextQuestion()
        XCTAssertTrue(question.isQuestion)
        chat.resolveIntegration(question.id, approved: true, answer: "Saturday")
        chat.resolveIntegration(question.id, approved: true, answer: "Sunday")
        await fulfillment(of: [completed], timeout: 3)
        XCTAssertEqual(chat.messages.last?.content, "Saturday")

        let disconnected = expectation(description: "Disconnected turn ended")
        chat.onIdle = { disconnected.fulfill() }
        chat.draft = "Estimate another trip"
        chat.send()
        let staleQuestion = try await nextQuestion()
        agent.stop()
        chat.resolveIntegration(staleQuestion.id, approved: true, answer: "Friday")
        await fulfillment(of: [disconnected], timeout: 3)
        XCTAssertNil(chat.integrationApproval)
        XCTAssertNotEqual(chat.messages.last?.content, "Friday")
    }

    func testAttachmentDraftAndSentSnapshotSurviveReopening() async throws {
        let root = try directory()
        let repository = ChatRepository(directory: root)
        let thread = try await repository.createTestChat()
        let file = root.appendingPathComponent("project-notes.md")
        try Data("Use the Monday schedule.".utf8).write(to: file)
        let attachment = try await ChatAttachment.read(file)
        try await repository.save(preferences: ChatPreferences(attachments: [attachment]), for: thread)
        let chat = ChatStore(agent: AgentClient(), repository: repository, threadID: thread)
        await chat.restore()
        XCTAssertThrowsError(try chat.editAttachment(attachment, text: String(repeating: "é", count: 65_537)))
        try chat.editAttachment(attachment, text: "Use the Tuesday schedule.")
        let saved = await chat.savePreferences()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Use the Monday schedule.")
        try FileManager.default.removeItem(at: file)

        let reopened = ChatRepository(directory: root)
        let draft = try await reopened.preferences(for: thread)
        let files = try XCTUnwrap(draft?.attachments)
        let model = ChatModelOption(connection: ProviderConnection(name: "Test", provider: .openAICompatible,
            baseURL: "http://localhost:1234/v1", modelID: "fixture"))
        let turn = UUID()
        let sent = try await reopened.beginTurn(thread: thread, turn: turn, prompt: "", preferences: .init(),
            model: model, attachments: files)
        XCTAssertTrue(try XCTUnwrap(sent.context.last).content.contains("Use the Tuesday schedule."))
        try await reopened.checkpoint(turn: turn, text: "Tuesday.", terminal: .init(
            complete: true, provider: model.provider, modelID: model.modelID))

        let restored = ChatRepository(directory: root)
        let transcript = try await restored.transcript(thread)
        let user = try XCTUnwrap(transcript.first { $0.role == "user" })
        XCTAssertEqual(user.attachmentNames, ["project-notes.md"])
        let work = try await restored.work(thread)
        XCTAssertEqual(work.tasks.first?.title, "project-notes.md")
        XCTAssertEqual(work.artifacts.first?.source.id, user.id)
        XCTAssertEqual(work.artifacts.first?.title, "project-notes.md")
        XCTAssertEqual(user.content, "")
        let clearedDraft = try await restored.preferences(for: thread)
        XCTAssertNil(clearedDraft?.attachments)
        let next = try await restored.beginTurn(thread: thread, turn: UUID(), prompt: "Which day?", preferences: .init(),
            model: model)
        XCTAssertTrue(try XCTUnwrap(next.context.first).content.contains("Use the Tuesday schedule."))
    }

    func testUnsupportedPhotoWarningClearsWhenTheDraftCanBeSent() async throws {
        let root = try directory()
        let repository = ChatRepository(directory: root)
        let thread = try await repository.createTestChat()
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
        try await workspace.openTestProject()
        XCTAssertTrue(workspace.canSave)
        XCTAssertEqual(AppSettings(database: workspace.database).appearance, "dark")
        XCTAssertEqual(try old.query("SELECT payload FROM projects"), [["payload": .text("old project")]])
        let restored = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await restored.restoreConversation()
        XCTAssertEqual(restored.selectedChat?.threadID, workspace.selectedChat?.threadID)
    }

    func testUnreadableWorkspaceCannotBeOverwritten() async throws {
        let root = try directory()
        let file = root.appendingPathComponent("projects.sqlite")
        try Data("invalid".utf8).write(to: file)
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restoreConversation()
        XCTAssertFalse(workspace.canSave)
        XCTAssertNotNil(workspace.error)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "invalid")
    }

    func testLocalModelStaysLoadedAcrossModelSelectionChanges() async throws {
        let root = try directory()
        let script = #"""
        import json, sys
        session = None
        for line in sys.stdin:
            request = json.loads(line)
            params = request["params"]
            if request["method"] == "chat.startLocal":
                assert session is None, "Expected both turns to reuse the same model runtime"
                session = request["id"]
                events = [{"type": "activity", "contextTokens": 8192}]
            elif request["method"] == "chat":
                assert params["localSessionId"] == session
                assert not {"projectPath", "projectAccess", "recallPastChats", "folderPath"} & params.keys()
                assert params["messages"][-1]["content"] == "First message"
                events = [{"type": "delta", "text": "Ready"}, {"type": "result", "result": {}}]
            elif request["method"] == "cancel" and params["requestId"] == session:
                print(json.dumps({"id": session, "type": "cancelled"}), flush=True)
                continue
            else:
                raise AssertionError(request)
            for event in events:
                print(json.dumps(dict(event, id=request["id"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script],
                                environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root)
        try await workspace.openTestProject()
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

        let second = try XCTUnwrap(workspace.selectedChat)
        second.select(secondModel)
        XCTAssertEqual(second.localModelStatus?.phase, .loaded)
        second.select(otherModel)
        XCTAssertEqual(second.runningLocalModelID, modelID)
        second.select(secondModel)
        XCTAssertEqual(second.localModelStatus?.phase, .loaded)
        second.draft = "First message"
        let secondCompleted = expectation(description: "Second chat completes with the resident model")
        second.onIdle = { secondCompleted.fulfill() }
        second.send()
        await fulfillment(of: [secondCompleted], timeout: 3)
        XCTAssertNil(second.error)
        XCTAssertEqual(second.messages.last?.content, "Ready")
        second.stopLocalModel()
        XCTAssertNil(second.runningLocalModelID)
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
                assert "allowMemoryOvercommit" not in params
                assert not sessions, "Previous session must stop before starting another"
                if window is None:
                    print(json.dumps({"id": request["id"], "type": "error", "message": "Fixture could not load weights"}), flush=True)
                    continue
                sessions.add(request["id"])
                memory = {"weightBytes": 5000000000, "contextBytes": 800000000, "computeBytes": 100000000,
                          "mappedBytes": 2000000000, "contextTokens": window, "quantized": quantized}
                print(json.dumps({"id": request["id"], "type": "activity", "contextTokens": window, "modelMemory": memory}), flush=True)
            elif request["method"] == "cancel":
                request_id = request["params"]["requestId"]
                if request_id in sessions:
                    sessions.remove(request_id)
                    print(json.dumps({"id": request_id, "type": "cancelled"}), flush=True)
            elif request["method"] == "chat":
                assert request["params"]["localSessionId"] in sessions
                if window == 12288:
                    memory.update(contextTokens=65536, quantized=True)
                    print(json.dumps({"id": request["id"], "type": "activity", "contextTokens": 65536,
                                      "message": "Local context", "modelMemory": memory}), flush=True)
                for event in [
                    {"type": "usage", "usage": {"input_tokens": 300, "cached_input_tokens": 220, "output_tokens": 1,
                      "local_timing": {"firstText": 0.125, "elapsed": 0.25}}},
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
        try await workspace.openTestProject()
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
            let memory = try XCTUnwrap(chat.localModelStatus?.memory)
            XCTAssertEqual(memory.bufferBytes, 5_900_000_000, "On-demand weights must stay outside the allocation total")
            XCTAssertEqual(memory.quantized, index == 1 || quantized)
            if index == 1 {
                XCTAssertEqual(memory.contextTokens, 65_536)
                XCTAssertFalse(workspace.appSettings.quantizedKVCacheModelIDs.contains(otherModelID))
            }
            let timing = try XCTUnwrap(chat.localModelStatus?.lastTiming)
            XCTAssertEqual(timing.firstText, 0.125)
            XCTAssertEqual(timing.elapsed, 0.25)
            XCTAssertEqual(memory.contextTokens, localChat.current?.contextTokens)
            XCTAssertEqual(chat.localModelStatus?.lastUsage?.cachedInputTokens, 220)
            XCTAssertEqual(chat.messages.last?.content, "Ready")
            XCTAssertEqual(chat.draft, "")
            if index == 0 && !quantized { chat.stopLocalModel() }
        }

        XCTAssertEqual(localChat.automaticContextFits[false]?[modelID], 8192)
        XCTAssertEqual(localChat.automaticContextFits[true]?[modelID], 16384)
        XCTAssertEqual(localChat.automaticContextFits[false]?[otherModelID], 12288)
        XCTAssertEqual(localChat.automaticContextFits[true]?[otherModelID], 65_536)

        let previousMessages = chat.messages
        chat.select(models[0])
        chat.draft = "Keep this draft if loading fails"
        let failed = expectation(description: "Fixture startup failed")
        chat.onIdle = { failed.fulfill() }
        chat.send()
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertEqual(chat.error, "Fixture could not load weights")
        XCTAssertNil(chat.localModelStatus?.memory)
        XCTAssertEqual(chat.draft, "Keep this draft if loading fails")
        XCTAssertEqual(chat.messages, previousMessages)
        XCTAssertTrue(chat.canSend)
    }

    func testLocalPressureRestoresOnlyAnUnansweredUneditedDraft() async throws {
        let cases = [("Unanswered", "Unanswered"), ("Already typing", "Next draft"),
                     ("Typed then cleared", ""), ("Partial", "")]
        for (prompt, expected) in cases {
            let root = try directory()
            let script = #"""
            import json, sys
            for line in sys.stdin:
                request = json.loads(line)
                if request["method"] == "chat.startLocal":
                    start = request["id"]
                    print(json.dumps({"id": start, "type": "activity", "contextTokens": 32768}), flush=True)
                elif request["method"] == "chat":
                    if request["params"]["messages"][-1]["content"] == "Partial":
                        print(json.dumps({"id": request["id"], "type": "delta", "text": "Keep this text"}), flush=True)
                    for stream in [request["id"], start]:
                        print(json.dumps({"id": stream, "type": "error", "message": "Memory stop",
                                          "memoryPressure": True}), flush=True)
            """#
            let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                    arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
            agent.start()
            defer { agent.stop() }
            let workspace = WorkspaceStore(agent: agent, dataDirectory: root, localChat: LocalChatRuntime(agent: agent))
            try await workspace.openTestProject()
            let chat = try XCTUnwrap(workspace.selectedChat)
            chat.select(ChatModelOption(connection: ProviderConnection(name: "Fixture", provider: .fritz,
                                                                      modelID: "inkling-2-mini-iq4_nl")))
            chat.draft = prompt
            let idle = expectation(description: prompt)
            chat.onIdle = { idle.fulfill() }
            if prompt == "Unanswered" || prompt == "Typed then cleared" {
                chat.onFirstPrompt = { [weak chat] in
                    // The field can send the same empty value back after the store clears it.
                    if prompt == "Typed then cleared" { chat?.editDraft(ChatMentionDraft(text: "New idea")) }
                    chat?.editDraft(ChatMentionDraft())
                }
            }
            chat.send()
            if prompt == "Already typing" { chat.draft = "Next draft" }
            await fulfillment(of: [idle], timeout: 4)
            XCTAssertEqual(chat.draft, expected, prompt)
            XCTAssertEqual(chat.messages.last?.failureMessage, "Memory stop")
            if prompt == "Partial" { XCTAssertEqual(chat.messages.last?.content, "Keep this text") }
        }
    }

    func testUserStopAndProviderFailureRemainDistinctAfterReload() async throws {
        let root = try directory()
        let repository = ChatRepository(directory: root)
        let selection = try await repository.createTestChat()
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

        let chat = ChatStore(agent: agent, repository: repository, threadID: selection)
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

        let restored = ChatStore(agent: agent, repository: ChatRepository(directory: root),
                                 threadID: selection)
        await restored.restore()
        restored.synchronizeModel(models: [model])
        let responses = restored.messages.filter { $0.role == "assistant" && !$0.isComplete }
        XCTAssertEqual(responses.map(\.wasStoppedByUser), [true, false])
        XCTAssertEqual(responses.map(\.failureMessage), [nil, "Provider disconnected"])
        XCTAssertEqual(responses.map(\.content), ["", "Saved partial reply"])
        XCTAssertTrue(responses.allSatisfy { $0.elapsedTime != nil })
        XCTAssertEqual(restored.contextUsage?.used, 512)
        let work = try await restored.repository.work(selection)
        XCTAssertEqual(work.tasks.map(\.detail), ["Failed", "Stopped", "Answered"])
    }

    func testChatWorkSeparatesChecklistsFromCodeAndIncludesOnlySuccessfulOutputs() async throws {
        let repository = ChatRepository(directory: try directory())
        let thread = try await repository.createTestChat()
        let turn = UUID()
        let model = ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .ollama, modelID: "local"))
        let request = try await repository.beginTurn(thread: thread, turn: turn, prompt: "Plan my trip",
                                                     preferences: .init(), model: model)
        for tool in [
            ChatToolActivity(id: "file", name: "create_file", summary: "Create trip.md", success: true),
            ChatToolActivity(id: "edit", name: "edit_file", summary: "Edit notes.md", success: false),
            ChatToolActivity(id: "read", name: "read_file", summary: "Read notes.md", success: true),
            ChatToolActivity(id: "draft", name: "draft_mail", summary: "Draft"),
        ] {
            try await repository.checkpoint(turn: turn, text: "", tool: tool)
        }
        let active = try await repository.work(thread, active: turn)
        XCTAssertEqual(active.tasks.first?.source.id, request.user)
        XCTAssertEqual(active.tasks.first?.detail, "Running")
        XCTAssertEqual(active.artifacts.map(\.title), ["Create trip.md"])

        try await repository.checkpoint(turn: turn, text: """
            - [x] Pick dates
            - [ ] Reserve seats
            ```markdown
            - [ ] Example only
            ```
            ```openui-lang
            root = Card([])
            ```
            """, terminal: .init(complete: true, provider: model.provider, modelID: model.modelID))
        let page = try await repository.work(thread)
        XCTAssertEqual(page.tasks.map(\.title), ["Plan my trip", "Pick dates", "Reserve seats"])
        XCTAssertEqual(page.tasks.map(\.detail), ["Answered", "Checked", "Unchecked"])
        XCTAssertEqual(page.artifacts.map(\.title), ["markdown code", "OpenUI", "Create trip.md"])
        XCTAssertTrue(page.artifacts.allSatisfy { $0.source.id == turn })

        let project = try await repository.projectID(for: thread)
        let other = try await repository.newSession(preferences: .init(), projectID: project)
        let empty = try await repository.work(other)
        XCTAssertTrue(empty.tasks.isEmpty && empty.artifacts.isEmpty)
    }

    func testInterruptedTurnRetainsTextAndReceiptsAndDoesNotReplayUnknownOutcome() async throws {
        let root = try directory()
        let repository = ChatRepository(directory: root)
        let id = try await repository.createTestChat()
        let turn = UUID()
        let model = ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible, modelID: "fixture"))
        _ = try await repository.beginTurn(thread: id, turn: turn, prompt: "Hello", preferences: .init(),
                                           model: model)
        try await repository.checkpoint(turn: turn, text: "Partial", tool: .init(id: "call", name: "edit_file",
                                                                                summary: "hello.txt", arguments: "{}"))
        let restored = ChatRepository(directory: root)
        let entries = try await restored.transcript(id)
        XCTAssertEqual(entries.map(\.content), ["Partial", "Hello"])
        XCTAssertFalse(try XCTUnwrap(entries.first).isComplete)
        let receipt = try await restored.tool(turn, callID: "call")
        XCTAssertNil(receipt?.success)
        let next = try await restored.beginTurn(thread: id, turn: UUID(), prompt: "Continue",
                                                preferences: .init(), model: model)
        XCTAssertTrue(next.context.contains { $0.content.contains("Outcome unknown") })
        XCTAssertTrue(next.context.allSatisfy { $0.tools.isEmpty })
        try await restored.clear(id)
        let deleted = try await restored.transcript(id)
        let deletedReceipt = try await restored.tool(turn, callID: "call")
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertNil(deletedReceipt)
    }

    func testLargeWorkspaceLoadsRecentAndDeepPagesAndLazilyLoadsLargePayloads() async throws {
        let root = try directory()
        let initializer = ChatRepository(directory: root)
        _ = try await initializer.restoreProjects(inherited: nil)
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
        await workspace.restoreConversation()
        let restoreTime = start.duration(to: .now)
        XCTAssertNil(workspace.error)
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

        let thread = try XCTUnwrap(workspace.selectedChat?.threadID)
        let recent = try await workspace.repository.work(thread)
        let older = try await workspace.repository.work(thread, before: XCTUnwrap(recent.before))
        let target = try XCTUnwrap(older.tasks.last)
        XCTAssertEqual(target.title, "Fixture message 99921")
        XCTAssertFalse(chat.messages.contains { $0.id == target.source.id })
        let revealed = await chat.reveal(target.source)
        XCTAssertTrue(revealed)
        XCTAssertTrue(chat.messages.contains { $0.id == target.source.id && $0.content == target.title })
        XCTAssertTrue(chat.hasOlder && chat.hasNewer)

        var latencies: [Duration] = []
        for cursor: Int64 in [99960, 90001, 80001, 70001, 60001, 50001, 40001, 30001, 20001, 10001, 1001] {
            let start = ContinuousClock.now
            let page = try await workspace.repository.transcript(thread, before: cursor)
            latencies.append(start.duration(to: .now))
            XCTAssertEqual(page.prefix(40).map(\.sequence), Array((cursor-40..<cursor).reversed()))
        }
        print("Large workspace restore: \(restoreTime). Warm transcript page p95: \(latencies.sorted().last ?? .zero).")

        let model = ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible, modelID: "fixture"))
        let prepared = try await workspace.repository.beginTurn(thread: thread, turn: UUID(), prompt: "Continue",
                                                                 preferences: .init(), model: model)
        XCTAssertEqual(prepared.sequence, 100001)
        XCTAssertLessThan(try JSONEncoder().encode(prepared.context).count, 1_000_000)
        XCTAssertEqual(prepared.context.last?.content, "Continue")
    }
    func testCompactedContextIsRestoredForTheSameHarnessSettings() async throws {
        let root = try directory()
        let repository = ChatRepository(directory: root)
        let thread = try await repository.createTestChat()
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture", provider: .openAICompatible, modelID: "fixture"))
        let first = UUID()
        let history = String(repeating: "An earlier itinerary. ", count: 1_000)
        _ = try await repository.beginTurn(thread: thread, turn: first, prompt: history, preferences: .init(),
                                           model: model, contextKey: "settings-a")
        let terminal = TurnMetadata(complete: true, provider: model.provider, modelID: model.modelID)
        try await repository.checkpoint(turn: first, text: "Earlier response", terminal: terminal)
        let second = UUID()
        let full = try await repository.beginTurn(thread: thread, turn: second, prompt: "Second question",
                                                   preferences: .init(), model: model, contextKey: "settings-a")
        XCTAssertEqual(full.context.first?.content, history)
        try await repository.saveContextSummary(thread: thread, key: "settings-a",
                                                through: full.sequence - 1, summary: "Saved context")
        try await repository.checkpoint(turn: second, text: "Second response", terminal: terminal)

        let restored = ChatRepository(directory: root)
        let preview = try await restored.previewContext(thread: thread, prompt: "Third question", attachments: [],
                                                        model: model, contextKey: "settings-a")
        let third = UUID()
        let compacted = try await restored.beginTurn(thread: thread, turn: third, prompt: "Third question",
                                                      preferences: .init(), model: model, contextKey: "settings-a")
        XCTAssertEqual(preview.map(\.content), compacted.context.map(\.content))
        XCTAssertEqual(preview.map(\.contextTitle), ["Compacted history", "User", "Assistant", "User"])
        XCTAssertTrue(compacted.hasPreviousSummary)
        XCTAssertEqual(compacted.context.map(\.content), ["Saved context", "Second question", "Second response", "Third question"])
        try await restored.checkpoint(turn: third, text: "Third response", terminal: terminal)
        let changed = try await restored.beginTurn(thread: thread, turn: UUID(), prompt: "Fourth question",
                                                    preferences: .init(), model: model, contextKey: "settings-b")
        XCTAssertFalse(changed.hasPreviousSummary)
        XCTAssertEqual(changed.context.first?.content, history)
    }

    func testWorkerAgentsRequireExplicitSelectionEvenAfterUpgrade() throws {
        let database = AppDatabase(directory: try directory())
        try database.set(true, for: "workerAgentsEnabled")
        let settings = AppSettings(database: database)
        let local = ProviderConnection(name: "Local", provider: .fritz, modelID: "fixture")
        let model = ChatModelOption(connection: local)
        var policy = settings.legacyOrchestration
        XCTAssertFalse(policy.workers)
        policy.routing.defaultModel = .from(model)
        XCTAssertFalse(policy.workers)
        XCTAssertTrue(policy.routing.available(in: [model]))
        XCTAssertNotNil(policy.routing.parameters(for: model))
        let other = ProviderConnection(name: "Other", provider: .openAICompatible, modelID: local.modelID)
        XCTAssertNil(policy.routing.parameters(for: ChatModelOption(connection: other)))
        policy.routing.defaultModel = nil
        XCTAssertFalse(policy.routing.available(in: [model]))
    }

    func testLocalRoutingPersistsIndependentlyOfDecisionToolAndRequiresExplicitWorkers() throws {
        let connection = ProviderConnection(name: "Chat", provider: .openAI, modelID: "gpt-6.2-sol")
        let chat = ChatModelOption(connection: connection)
        let target = WorkerRouting.Target(connectionId: connection.id, model: connection.modelID)
        var routing = WorkerRouting(defaultModel: target, enabled: true, decisionModel: "automatic", reasoning: target)
        XCTAssertFalse(routing.available(in: [chat]))
        routing.localOnlySources = ["folder"]
        routing.decisionModel = "local:missing"
        XCTAssertFalse(routing.available(in: [chat]))
        routing.decisionModel = "local:pplx-decider-flash-v1.2-q8_0"
        XCTAssertTrue(routing.available(in: [chat]))
        let database = AppDatabase(directory: try directory())
        try database.set(routing, for: "workerRouting")
        let restored = AppSettings(database: database)
        XCTAssertFalse(restored.legacyOrchestration.workers)
        XCTAssertFalse(restored.decisionToolEnabled)
        XCTAssertEqual(restored.decisionModel, AppSettings.automaticDecisionModel)
        var saved = restored.legacyOrchestration.routing
        let params = try XCTUnwrap(saved.parameters(for: chat))
        XCTAssertEqual(params["decisionModel"] as? String, routing.decisionModel)
        XCTAssertEqual(params["localOnlySources"] as? [String], ["folder"])
        saved.enabled = false
        XCTAssertEqual(saved.parameters(for: chat)?["localOnlySources"] as? [String], ["folder"])
        saved.enabled = true
        saved.reasoning = nil
        XCTAssertFalse(saved.available(in: [chat]))
    }

    func testNestedGuidanceTracksSuccessfulReadsAndRechecksOpenDestination() async throws {
        let root = try directory()
        let folder = root.appending(path: "project", directoryHint: .isDirectory)
        let notes = folder.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        let file = notes.appending(path: "AGENTS.md")
        try Data("Current on disk".utf8).write(to: file)
        let script = #"""
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            def emit(**event):
                print(json.dumps(dict(event, id=request["id"])), flush=True)
            for index, (name, path, text) in enumerate([
                ("read_file", "notes/AGENTS.md", "First read"),
                ("worker_read", "other/AGENTS.md", "Read completed."),
                ("read_file", "notes/AGENTS.md", "Latest excerpt"),
                ("read_file", "missing/AGENTS.md", None),
            ]):
                emit(type="tool_start", toolCallId=str(index), name=name, details="{}")
                emit(type="tool_end", toolCallId=str(index), name=name, success=text is not None,
                     folderInstructionPath=path, details=json.dumps(dict(text=text)))
            emit(type="delta", text="Done")
            emit(type="result", result={})
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root)
        try await workspace.openTestProject()
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.contextFolder = folder
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Fixture",
            provider: .openAICompatible, modelID: "fixture")))
        chat.draft = "Review the notes"
        let completed = expectation(description: "Chat completes")
        chat.onIdle = { completed.fulfill() }
        chat.send()
        await fulfillment(of: [completed], timeout: 5)
        XCTAssertEqual(chat.nestedInstructions.map(\.path), ["notes/AGENTS.md", "other/AGENTS.md"])
        let read = try XCTUnwrap(chat.nestedInstructions.first)
        let excerpt = try await read.excerpt(in: chat.repository)
        XCTAssertEqual(excerpt, "Latest excerpt")
        XCTAssertEqual(chat.nestedInstructions.last?.worker, true)
        XCTAssertEqual(try FolderInstructionFile.url(read.path, in: folder).path, file.resolvingSymlinksInPath().path)

        let outside = root.appending(path: "AGENTS.md")
        try Data("Outside".utf8).write(to: outside)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertThrowsError(try FolderInstructionFile.url(read.path, in: folder))
        chat.contextFolder = root
        XCTAssertTrue(chat.nestedInstructions.isEmpty)
    }

    func testContextPreferencesApplyToPreviewAndSendAfterReopeningWorkspace() async throws {
        let root = try directory()
        let settings = AppSettings(database: AppDatabase(directory: root))
        settings.includeMemories = false
        XCTAssertFalse(settings.decisionToolEnabled)
        let worker = ProviderConnection(name: "Worker", provider: .openAICompatible, modelID: "general")
        let fast = ProviderConnection(name: "Fast", provider: .openAICompatible, modelID: "quick")
        let choices = [ChatModelOption(connection: worker), ChatModelOption(connection: fast)]
        let routing = WorkerRouting(defaultModel: .init(connectionId: worker.id, model: worker.modelID),
                                               enabled: true, decisionModel: "remote:fixture",
                                               fast: .init(connectionId: fast.id, model: fast.modelID))
        settings.disabledToolGroups = [.web, .history, .integrations]
        settings.decisionModel = "local:laya-en"
        settings.decisionToolEnabled = false
        try settings.setDefaultInstructions("Use metric units.")
        try settings.setCompactionInstructions("Keep measurements.")
        try settings.setPromptSection("desktop", text: "Ask for units.")
        try settings.setPromptSection("ask_user", text: "Choose units.", tool: true)
        XCTAssertThrowsError(try settings.setPromptSection("desktop", text: String(repeating: "é", count: 8193)))
        let script = #"""
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            params = request["params"]
            if request["method"] not in ("chat", "chat.preview"):
                raise AssertionError(request["method"])
            assert params["workerAgents"] is True
            routing = params["workerRouting"]
            assert routing["defaultModel"]["model"] == "general"
            assert routing["decisionModel"] == "remote:fixture" and routing["fast"]["model"] == "quick"
            assert "enabled" not in routing and not routing["includeLocalChats"]
            assert params["desktopTools"] == ["ask_user"] and "decisionToolModel" not in params
            assert not params["includePersonalMemory"]
            assert params["instructions"] == "Use metric units."
            assert params["compactionInstructions"] == "Keep measurements."
            assert params["folderAccess"] == "readOnly"
            assert params["folderInstructions"] == "Check measurements."
            assert params["promptSections"] == {"desktop": "Ask for units."}
            assert params["toolDescriptions"] == {"ask_user": "Choose units."}
            assert [m["content"] for m in params["messages"][:-1]] == ["Edited question", "Edited answer"]
            assert len(params["messages"][1]["tools"]) == 1
            tool = params["messages"][1]["tools"][0]
            assert tool["id"] == "call_example" and tool["name"] == "read_file"
            assert json.loads(tool["arguments"]) == {"path": "edited"} and json.loads(tool["result"]) == 2
            if request["method"] == "chat.preview":
                assert params["messages"][-1]["content"] == ""
                events = [dict(type="result", result=dict(system=params["instructions"], tools=[], memories=[],
                    defaultCompactionInstructions="Default", defaultPromptSections={}, defaultToolDescriptions={},
                    estimatedTokens=5, historyTokens=0, systemTokens=5, toolTokens=0))]
            else:
                assert params["messages"][-1]["content"] == "Convert ten miles"
                events = [dict(type="context_compacted", prefixMessages=2, summary="Edited summary"),
                          dict(type="delta", text="16.1 km"), dict(type="result", result={})]
            for event in events:
                print(json.dumps(dict(event, id=request["id"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: root)
        workspace.appSettings.workerModels = { choices }
        await workspace.restoreConversation()
        var project = FritzProject(name: "Planning")
        project.configuration.orchestration = OrchestrationSetup(workers: true, routing: routing)
        try await workspace.saveProject(project, creatingFolder: false)
        let chat = try XCTUnwrap(workspace.selectedChat)
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Fixture",
                                                                   provider: .openAICompatible, modelID: "fixture")))
        let model = try XCTUnwrap(chat.selectedModel)
        let turn = UUID()
        let previous = try await chat.repository.beginTurn(thread: chat.threadID, turn: turn, prompt: "Original question",
                                                           preferences: .init(), model: model)
        let exchange = ChatToolActivity(id: "example", name: "read_file", summary: "Read file",
                                        arguments: "{}", result: "1", success: true)
        let activityOnlyTools = ["route_workers", "run_workers", "worker_read", "search_this_chat", "search_past_chats"]
        for name in activityOnlyTools {
            let activity = ChatToolActivity(id: name, name: name, summary: name, arguments: "{}", result: "{}", success: true)
            try await chat.repository.checkpoint(turn: turn, text: "", tool: activity)
        }
        try await chat.repository.checkpoint(turn: turn, text: "Original answer", tool: exchange,
            terminal: TurnMetadata(complete: true, provider: model.provider, modelID: model.modelID))
        try chat.historyEdits.set("Edited question", for: .message(previous.sequence, "Original question"))
        try chat.historyEdits.set("Edited answer", for: .message(previous.sequence + 1, "Original answer"))
        let arguments = ContextHistoryEdits.Field.arguments("call_example", "{}")
        XCTAssertThrowsError(try chat.historyEdits.set("[]", for: arguments))
        try chat.historyEdits.set(#"{"path":"edited"}"#, for: arguments)
        try chat.historyEdits.set("2", for: .result("call_example", "1"))
        chat.contextFolder = root
        chat.folderInstructions = "Check measurements."
        chat.draft = "Convert ten miles"
        let database = workspace.database
        XCTAssertFalse(workspace.appSettings.decisionToolEnabled)
        let (_, _, draft) = try await chat.previewContext(tabs: BrowserTabs(database: database),
            calendar: CalendarAccess(database: database), integrations: DesktopIntegrations(database: database, agent: agent))
        XCTAssertEqual(draft, chat.draft)
        let completed = expectation(description: "Chat completes")
        chat.onIdle = { completed.fulfill() }
        chat.send()
        await fulfillment(of: [completed], timeout: 3)
        XCTAssertEqual(chat.messages.last?.content, "16.1 km")
        let activities = try await chat.repository.tools(turn)
        XCTAssertEqual(activities.map(\.name), activityOnlyTools + [exchange.name])
        let local = ChatModelOption(connection: ProviderConnection(name: "Local", provider: .fritz, modelID: "local"))
        XCTAssertNil(chat.contextOptions.workerRouting.parameters(for: local))
        project.configuration.orchestration.routing.includeLocalChats = true
        try await workspace.saveProject(project, creatingFolder: false)
        XCTAssertNotNil(chat.contextOptions.workerRouting.parameters(for: local))
        workspace.appSettings.workerModels = { [choices[0]] }
        XCTAssertFalse(chat.contextOptions.workerAgentsEnabled)
        project.configuration.orchestration.routing.enabled = false
        try await workspace.saveProject(project, creatingFolder: false)
        let fixed = try XCTUnwrap(chat.contextOptions.workerRouting.parameters(for: model))
        XCTAssertNil(fixed["decisionModel"])
        XCTAssertNil(fixed["fast"])
        project.configuration.orchestration.workers = false
        try await workspace.saveProject(project, creatingFolder: false)
        workspace.appSettings.decisionToolEnabled = true
        XCTAssertTrue(AppSettings(database: database).decisionToolEnabled)
        let parameters = try chat.contextOptions.parameters(model: model, messages: [], browser: nil,
                                                            calendar: nil, integrations: nil)
        XCTAssertNil(parameters["workerAgents"])
        XCTAssertNil(parameters["workerRouting"])
        XCTAssertEqual(parameters["decisionToolModel"] as? String, "local:laya-en")
        XCTAssertEqual(parameters["desktopTools"] as? [String], ["ask_user"])
        let stored = try await chat.previewContext(prompt: "")
        XCTAssertEqual(stored.prefix(2).map(\.content), ["Original question", "Original answer"])
        XCTAssertEqual(try XCTUnwrap(stored.dropFirst().first).tools.first?.result, "1")
        chat.contextFolder = root.appendingPathComponent("different")
        XCTAssertNil(chat.folderInstructions)
        try workspace.appSettings.setPromptSection("desktop", text: nil)
        XCTAssertTrue(AppSettings(database: database).promptSections.isEmpty)
        await workspace.switchChat()
        XCTAssertNil(workspace.selectedChat?.contextFolder)
        XCTAssertTrue(try XCTUnwrap(workspace.selectedChat).historyEdits.isEmpty)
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
        try await workspace.openTestProject()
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

    func testCommunicationsPagesRestoreIndependently() throws {
        let database = AppDatabase(directory: try directory())
        for page in ["whatsapp", "telegram", "slack"] {
            try database.set(page, for: "settingsTab")
            XCTAssertEqual(AppSettings(database: database).selectedTab, page)
        }
    }

    func testRemovedSettingsPagesRestoreTheirCurrentDestinations() throws {
        let database = AppDatabase(directory: try directory())
        try database.set("decision", for: "settingsTab")
        let restored = AppSettings(database: database)
        XCTAssertEqual(FritzSettingsTab(rawValue: restored.selectedTab), .general)

        try database.set("calendar", for: "settingsTab")
        let calendar = AppSettings(database: database)
        XCTAssertEqual(FritzSettingsTab(rawValue: calendar.selectedTab), .integrations)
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
