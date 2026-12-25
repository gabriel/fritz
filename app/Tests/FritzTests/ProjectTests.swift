import Foundation
import SwiftUI
import XCTest
import Fritz
@testable import FritzApp

@MainActor final class ProjectTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testBuildsShareConfigurationWithoutTakingOverTheOtherWorkspace() async throws {
        let regular = try directory()
        let debug = try directory()
        let first = FritzState(profile: .primary, root: regular)
        try first.settings.setDefaultInstructions("Shared instructions")
        first.settings.updateChannel = "staging"
        try first.workspace.database.set(["Contacts"], for: "desktopIntegrationAccess")
        await first.workspace.restoreConversation()
        try await first.workspace.saveProject(FritzProject(name: "Private project"), creatingFolder: false)

        let second = FritzState(profile: .primary, root: debug, configurationRoot: regular)
        await second.workspace.restoreConversation()
        XCTAssertNil(second.workspace.error)
        XCTAssertTrue(second.workspace.projects.isEmpty)
        XCTAssertEqual(second.settings.defaultInstructions, "Shared instructions")
        XCTAssertEqual(second.settings.updateChannel, "release")
        XCTAssertNil(try second.workspace.database.setting("desktopIntegrationAccess", as: [String].self))
        try second.settings.setDefaultInstructions("Updated from Debug")
        XCTAssertEqual(AppSettings(database: first.workspace.database).defaultInstructions, "Updated from Debug")
        let environment = DataProfile.primary.environment(in: debug, configurationRoot: regular)
        XCTAssertEqual(environment["FRITZ_DATA_DIR"], regular.path)
        XCTAssertEqual(environment["FRITZ_WORKSPACE_DIR"], debug.path)
        await second.workspace.shutdown()
        await first.workspace.shutdown()
    }

    func testLegacyDataRemainsAccessibleWithSeparateCredentialsAndDrafts() async throws {
        let root = try directory()
        let original = try LegacyProfiles(root: root)
        XCTAssertEqual(original.current.directory(in: root), root)
        let first = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        XCTAssertTrue(first.database.isNew)
        await first.restoreConversation()
        try await first.saveProject(FritzProject(name: "Home"), creatingFolder: false)
        first.selectedChat?.draft = "Private draft"
        try first.appSettings.setDefaultInstructions("Personal instructions")
        try first.database.set(["Contacts"], for: "desktopIntegrationAccess")
        await first.shutdown()

        let legacyID = UUID()
        let index = root.appending(path: "Workspaces/index.json")
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
            {"enabled":true,"additional":[{"id":"\(legacyID)","name":"Work"}],"selected":"\(legacyID)"}
            """.utf8).write(to: index)
        let second = try LegacyProfiles(root: root)
        let profile = second.current
        XCTAssertEqual(profile.name, "Work")
        XCTAssertNotEqual(profile.keychainService, original.current.keychainService)
        XCTAssertTrue(profile.keychainService.hasPrefix("dev.fritz.provider-credentials."))
        XCTAssertLessThanOrEqual(profile.keychainService.count, 100)
        XCTAssertNotEqual(profile.preferencesSuite, original.current.preferencesSuite)
        XCTAssertNotEqual(profile.scopedService("browser"), original.current.scopedService("browser"))
        let environment = profile.environment(in: root, configurationRoot: try directory())
        let directory = profile.directory(in: root)
        XCTAssertEqual(environment["FRITZ_DATA_DIR"], directory.path)
        XCTAssertEqual(environment["FRITZ_MODELS_DIR"], directory.appending(path: "Models").path)
        XCTAssertEqual(environment["FRITZ_KEYCHAIN_SERVICE"], profile.keychainService)
        let work = WorkspaceStore(agent: AgentClient(), dataDirectory: directory)
        await work.restoreConversation()
        try await work.saveProject(FritzProject(name: "Work"), creatingFolder: false)
        XCTAssertNil(work.error)
        XCTAssertEqual(work.selectedChat?.draft, "")
        XCTAssertEqual(work.appSettings.defaultInstructions, AppSettings.builtInInstructions)
        XCTAssertNil(try work.database.setting("desktopIntegrationAccess", as: [String].self))
        work.selectedChat?.draft = "Work draft"
        await work.shutdown()
        try second.select(DataProfile.primary.id)
        let disabled = try LegacyProfiles(root: root)
        XCTAssertEqual(disabled.current, .primary)
        let personal = WorkspaceStore(agent: AgentClient(), dataDirectory: disabled.current.directory(in: root))
        XCTAssertFalse(personal.database.isNew)
        await personal.restoreConversation()
        XCTAssertEqual(personal.selectedChat?.draft, "Private draft")
        XCTAssertEqual(personal.appSettings.defaultInstructions, "Personal instructions")
        XCTAssertThrowsError(try disabled.select(UUID()))
        try disabled.select(profile.id)
        let restored = try LegacyProfiles(root: root)
        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: restored.current.directory(in: root))
        await reopened.restoreConversation()
        XCTAssertEqual(reopened.selectedChat?.draft, "Work draft")
    }

    func testUnreadableIndexCannotOpenAnotherProfile() throws {
        let root = try directory()
        let index = root.appending(path: "Workspaces/index.json")
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bad = Data("broken".utf8)
        try bad.write(to: index)
        XCTAssertThrowsError(try LegacyProfiles(root: root))
        XCTAssertEqual(try Data(contentsOf: index), bad)
    }

    func testProjectSettingsAndDraftsFollowChatSelectionAndRelaunch() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restoreConversation()
        let home = FritzProject(name: "Home")
        try await workspace.saveProject(home, creatingFolder: false)
        let personal = try XCTUnwrap(workspace.selectedChat)
        personal.draft = "private"
        try workspace.appSettings.setDefaultInstructions("General")
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture", provider: .openAICompatible, modelID: "test"))
        workspace.appSettings.workerModels = { [model] }
        var routing = WorkerRouting(defaultModel: .from(model))
        routing.localOnlySources = ["mail"]
        var trip = FritzProject(name: "Trip", folder: try directory(), instructions: "Use metric units")
        trip.configuration.orchestration = OrchestrationSetup(skill: true, workers: true, routing: routing)
        try await workspace.saveProject(trip, creatingFolder: false)
        let first = try XCTUnwrap(workspace.selectedChat)
        let snapshot = first.contextOptions
        let integrations = DesktopIntegrations(database: workspace.database, agent: AgentClient(executableURL: nil))
        await integrations.set(.mail, enabled: true)
        let scope = await integrations.scope(folder: snapshot.folder)
        let params = try snapshot.parameters(model: model, messages: [], browser: nil, calendar: nil, integrations: scope)
        let tools = try XCTUnwrap(params["desktopTools"] as? [String])
        XCTAssertTrue(tools.contains("search_mail"))
        XCTAssertTrue(tools.contains("draft_mail"))
        XCTAssertFalse(tools.contains("draft_message"))
        XCTAssertEqual(params["instructions"] as? String, "Use metric units")
        XCTAssertEqual(params["folderPath"] as? String, trip.folder?.resolvingSymlinksInPath().path)
        XCTAssertEqual(params["folderAccess"] as? String, "readWrite")
        XCTAssertEqual(params["workerAgents"] as? Bool, true)
        XCTAssertEqual((params["workerRouting"] as? [String: Any])?["localOnlySources"] as? [String], ["mail"])
        XCTAssertEqual(snapshot.skills.map(\.name), ["orchestration"])
        first.draft = "itinerary"
        first.contextFolder = try directory()
        let temporary = try first.contextOptions.parameters(model: model, messages: [], browser: nil, calendar: nil, integrations: nil)
        XCTAssertEqual(temporary["folderAccess"] as? String, "readOnly")
        first.contextFolder = nil
        let detached = try first.contextOptions.parameters(model: model, messages: [], browser: nil, calendar: nil, integrations: nil)
        XCTAssertNil(detached["folderPath"])
        XCTAssertNil(detached["folderAccess"])
        await workspace.switchChat()
        let next = try XCTUnwrap(workspace.selectedChat)
        XCTAssertNotEqual(next.threadID, first.threadID)
        XCTAssertEqual(next.contextOptions, snapshot)
        XCTAssertEqual(next.draft, "")
        var notes = FritzProject(name: "Notes")
        notes.configuration.orchestration.enabled = false
        try await workspace.saveProject(notes, creatingFolder: false)
        let other = try XCTUnwrap(workspace.selectedChat)
        XCTAssertNil(other.contextFolder)
        XCTAssertEqual(other.chatInstructions, "General")
        XCTAssertFalse(other.contextOptions.workerAgentsEnabled)
        XCTAssertTrue(other.contextOptions.skills.isEmpty)
        await workspace.switchProject(to: trip.id)
        XCTAssertEqual(workspace.selectedChat?.threadID, next.threadID)
        await workspace.switchChat(to: first.threadID)
        await workspace.switchProject(to: notes.id)
        XCTAssertEqual(workspace.selectedChat?.threadID, other.threadID)
        await workspace.shutdown()

        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        reopened.appSettings.workerModels = { [model] }
        await reopened.restoreConversation()
        XCTAssertEqual(reopened.selectedChat?.threadID, other.threadID)
        await reopened.switchProject(to: trip.id)
        let restored = try XCTUnwrap(reopened.selectedChat)
        XCTAssertEqual(restored.threadID, first.threadID)
        XCTAssertEqual(restored.draft, "itinerary")
        XCTAssertEqual(restored.contextOptions, snapshot)
        let previous = try await reopened.repository.previousSessions()
        XCTAssertEqual(previous.map(\.id), [next.threadID])
        trip.name = "Travel"
        trip.folder = nil
        trip.instructions = ""
        trip.configuration.orchestration = OrchestrationSetup()
        try await reopened.saveProject(trip, creatingFolder: false)
        XCTAssertNil(restored.contextFolder)
        XCTAssertEqual(restored.chatInstructions, "General")
        XCTAssertFalse(restored.contextOptions.workerAgentsEnabled)
        trip.configuration.orchestration.skill = true
        try await reopened.saveProject(trip, creatingFolder: false)
        XCTAssertEqual(restored.contextOptions.skills.map(\.name), ["orchestration"])
        await reopened.switchProject(to: home.id)
        XCTAssertEqual(reopened.selectedChat?.threadID, personal.threadID)
        XCTAssertEqual(reopened.selectedChat?.project?.id, home.id)
        XCTAssertEqual(reopened.selectedChat?.draft, "private")
        await reopened.switchProject(to: trip.id)
        XCTAssertEqual(reopened.selectedChat?.threadID, first.threadID)
        await reopened.switchChat(to: next.threadID)
        XCTAssertEqual(reopened.selectedChat?.threadID, next.threadID)
        XCTAssertEqual(reopened.selectedChat?.project?.name, "Travel")
        XCTAssertNil(reopened.selectedChat?.contextFolder)
    }

    func testModelChoiceIsRememberedPerProjectAcrossHistoryAndRelaunch() async throws {
        let root = try directory()
        let connection = ProviderConnection(name: "Test", provider: .openAI, modelID: "gpt-6.3-astra")
        let plan = ChatModelOption(connection: connection)
        let sol = ChatModelOption(connection: connection, model: .init(id: "gpt-6.2-sol", displayName: "Sol"))
        let models = [plan, sol]
        let first = FritzProject(name: "First Project")
        let second = FritzProject(name: "Second")
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        workspace.defaultChatModel = { plan }
        await workspace.restoreConversation()
        try await workspace.saveProject(first, creatingFolder: false)
        let original = try XCTUnwrap(workspace.selectedChat)
        original.synchronizeModel(models: models)
        XCTAssertEqual(original.selectedModel?.id, plan.id)
        original.draft = "Keep this conversation on Astra"
        await workspace.switchChat()
        let changed = try XCTUnwrap(workspace.selectedChat)
        changed.select(sol)
        changed.draft = "Keep this conversation on Sol"

        try await workspace.saveProject(second, creatingFolder: false)
        workspace.selectedChat?.synchronizeModel(models: models)
        XCTAssertEqual(workspace.selectedChat?.selectedModel?.id, plan.id)
        await workspace.switchProject(to: first.id)
        workspace.selectedChat?.synchronizeModel(models: models)
        XCTAssertEqual(workspace.selectedChat?.selectedModel?.id, sol.id)
        await workspace.switchChat(to: original.threadID)
        workspace.selectedChat?.synchronizeModel(models: models)
        XCTAssertEqual(workspace.selectedChat?.selectedModel?.id, plan.id)
        await workspace.shutdown()

        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        reopened.defaultChatModel = { plan }
        await reopened.restoreConversation()
        reopened.selectedChat?.synchronizeModel(models: models)
        XCTAssertEqual(reopened.selectedChat?.draft, original.draft)
        XCTAssertEqual(reopened.selectedChat?.selectedModel?.id, plan.id)
        await reopened.switchChat()
        reopened.selectedChat?.synchronizeModel(models: [plan], defaultModel: plan)
        XCTAssertNil(reopened.selectedChat?.selectedModel, "An unavailable saved model must not silently change providers.")
        reopened.selectedChat?.synchronizeModel(models: models)
        XCTAssertEqual(reopened.selectedChat?.selectedModel?.id, sol.id)
        XCTAssertEqual(reopened.selectedChat?.draft, "")
        await reopened.switchProject(to: second.id)
        reopened.selectedChat?.synchronizeModel(models: models)
        XCTAssertEqual(reopened.selectedChat?.selectedModel?.id, plan.id)
        await reopened.shutdown()
    }

    func testProjectSettingsUpdateOnlyTheTargetProjectsCurrentAndFutureChats() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        let connection = ProviderConnection(name: "Test", provider: .openAI, modelID: "gpt-6.3-astra")
        let astra = ChatModelOption(connection: connection)
        let sol = ChatModelOption(connection: connection, model: .init(id: "gpt-6.2-sol", displayName: "Sol"))
        let models = [astra, sol]
        var first = FritzProject(name: "First", folder: try directory())
        first.configuration.orchestration.enabled = false
        let second = FritzProject(name: "Second")
        workspace.defaultChatModel = { astra }
        await workspace.restoreConversation()
        try await workspace.saveProject(first, creatingFolder: false, model: sol)
        let earlier = try XCTUnwrap(workspace.selectedChat)
        earlier.draft = "An earlier draft"
        await workspace.switchChat()
        let current = try XCTUnwrap(workspace.selectedChat)
        current.draft = "A work in progress"
        try await workspace.saveProject(second, creatingFolder: false, model: astra)
        let other = try XCTUnwrap(workspace.selectedChat)
        other.synchronizeModel(models: models)
        other.draft = "Another project"

        let initialChoice = try await workspace.projectModel(for: first.id)
        XCTAssertEqual(initialChoice?.modelID, sol.modelID)
        var edited = first
        edited.folder = nil
        edited.configuration.orchestration = OrchestrationSetup(skill: true, workers: false, routing: WorkerRouting())
        try await workspace.saveProject(edited, creatingFolder: false, model: astra)
        XCTAssertTrue(workspace.selectedChat === other)
        XCTAssertEqual(other.draft, "Another project")
        await workspace.switchProject(to: first.id)
        let updated = try XCTUnwrap(workspace.selectedChat)
        updated.synchronizeModel(models: models)
        XCTAssertEqual(updated.threadID, current.threadID)
        XCTAssertEqual(updated.draft, "A work in progress")
        XCTAssertEqual(updated.selectedModel?.id, astra.id)
        XCTAssertNil(updated.contextFolder)
        XCTAssertEqual(updated.orchestrationSetup, edited.configuration.orchestration)

        await workspace.switchChat(to: earlier.threadID)
        let restored = try XCTUnwrap(workspace.selectedChat)
        restored.synchronizeModel(models: models)
        XCTAssertEqual(restored.selectedModel?.id, sol.id)
        let savedChoice = try await workspace.projectModel(for: first.id)
        XCTAssertEqual(savedChoice?.modelID, astra.modelID)
        let picker = try XCTUnwrap(ProjectEditorRequest(composer: restored))
        XCTAssertEqual(picker.composerPlan?.model?.id, sol.id)
        picker.draft.configuration.orchestration.routing.defaultModel = .from(astra)
        let proposal = OrchestrationControls(settings: workspace.appSettings,
            setup: .constant(picker.draft.configuration.orchestration), plan: sol,
            inventory: .init(models: []), catalog: RemoteModelCatalog()).proposal
        let changedPlan = try await picker.save(in: workspace, orchestration: proposal)
        XCTAssertNil(changedPlan)
        XCTAssertEqual(restored.orchestrationSetup?.routing.defaultModel?.id, astra.id)
        XCTAssertEqual(restored.orchestrationSetup?.workers, false)
        edited.name = "Renamed"
        try await workspace.saveProject(edited, creatingFolder: false)
        XCTAssertEqual(restored.selectedModel?.id, sol.id)
        await workspace.switchChat()
        let newChat = try XCTUnwrap(workspace.selectedChat)
        newChat.synchronizeModel(models: models)
        XCTAssertEqual(newChat.selectedModel?.id, astra.id)
        newChat.draft = "Keep me"
        edited.configuration.orchestration.enabled = false
        try await workspace.saveProject(edited, creatingFolder: false, model: sol)
        XCTAssertEqual(newChat.selectedModel?.id, sol.id)
        XCTAssertEqual(newChat.draft, "Keep me")
        XCTAssertEqual(newChat.orchestrationSetup?.enabled, false)
        await workspace.shutdown()

        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await reopened.restoreConversation()
        reopened.selectedChat?.synchronizeModel(models: models)
        XCTAssertEqual(reopened.selectedChat?.selectedModel?.id, sol.id)
        XCTAssertEqual(reopened.selectedChat?.draft, "Keep me")
        XCTAssertEqual(reopened.selectedChat?.orchestrationSetup?.enabled, false)
        let persisted = try await reopened.projectModel(for: first.id)
        XCTAssertEqual(persisted?.modelID, sol.modelID)
        await reopened.shutdown()
    }

    func testOnlyPreviouslyInheritingProjectsAdoptLegacySettingsOnce() async throws {
        let root = try directory()
        let first = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await first.restoreConversation()
        let inherited = FritzProject(name: "Inherited")
        var disabled = FritzProject(name: "Disabled")
        disabled.configuration.orchestration.enabled = false
        try await first.saveProject(disabled, creatingFolder: false)
        try await first.saveProject(inherited, creatingFolder: false)
        first.selectedChat?.draft = "Saved draft"
        await first.shutdown()

        let legacy = Process()
        legacy.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        legacy.arguments = [root.appendingPathComponent("projects.sqlite").path,
                            "UPDATE projects SET configuration = '{}' WHERE id = '\(inherited.id)'"]
        try legacy.run()
        legacy.waitUntilExit()
        XCTAssertEqual(legacy.terminationStatus, 0)
        let model = ChatModelOption(connection: ProviderConnection(name: "Worker", provider: .openAICompatible, modelID: "test"))
        var routing = WorkerRouting(defaultModel: .from(model))
        routing.localOnlySources = ["mail"]
        try first.database.set(routing, for: "workerRouting")
        try first.database.set(true, for: "workerAgentsEnabled")
        try first.database.set(true, for: "orchestrationSkillEnabled")

        let upgraded = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        upgraded.appSettings.workerModels = { [model] }
        await upgraded.restoreConversation()
        let expected = OrchestrationSetup(skill: true, workers: true, routing: routing)
        XCTAssertEqual(upgraded.selectedChat?.orchestrationSetup, expected)
        XCTAssertEqual(upgraded.selectedChat?.draft, "Saved draft")
        XCTAssertTrue(upgraded.selectedChat?.contextOptions.workerAgentsEnabled == true)
        await upgraded.switchProject(to: disabled.id)
        XCTAssertEqual(upgraded.selectedChat?.orchestrationSetup, OrchestrationSetup())
        let saved = try XCTUnwrap(upgraded.selectedChat?.project)
        XCTAssertFalse(ProjectEditorRequest(project: saved).draft.configuration.orchestration.enabled)
        try await upgraded.saveProject(FritzProject(name: "New"), creatingFolder: false)
        XCTAssertEqual(upgraded.selectedChat?.orchestrationSetup, OrchestrationSetup(skill: true))
        await upgraded.shutdown()

        try first.database.set(false, for: "workerAgentsEnabled")
        try first.database.set(false, for: "orchestrationSkillEnabled")
        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await reopened.restoreConversation()
        await reopened.switchProject(to: inherited.id)
        XCTAssertEqual(reopened.selectedChat?.orchestrationSetup, expected)
        await reopened.shutdown()
    }

    private func seedGlobalChat(in root: URL) throws -> UUID {
        let id = UUID()
        let seed = Process()
        seed.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        seed.arguments = [root.appendingPathComponent("projects.sqlite").path, """
            INSERT INTO projects(id, name, created_at) VALUES ('\(ChatRepository.standaloneID)', 'No project', 1);
            INSERT INTO threads(id, project_id, title, created_at, updated_at, session)
                VALUES ('\(id)', '\(ChatRepository.standaloneID)', 'Global', 1, 1, 1);
            UPDATE navigation SET thread_id = '\(id)';
            """]
        try seed.run()
        seed.waitUntilExit()
        XCTAssertEqual(seed.terminationStatus, 0)
        return id
    }

    func testLegacyGlobalChatStaysSeparateAndCannotReplaceProjectSelection() async throws {
        let root = try directory()
        let connection = ProviderConnection(name: "Fixture", provider: .openAICompatible, modelID: "plan")
        let plan = ChatModelOption(connection: connection)
        let single = ChatModelOption(connection: connection, model: .init(id: "single", displayName: "Single"))
        let models = [plan, single]
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        workspace.defaultChatModel = { plan }
        let settings = workspace.appSettings
        settings.workerModels = { models }
        var planning = FritzProject(name: "Planning")
        planning.configuration.orchestration = OrchestrationSetup(skill: true, workers: true,
                                                                  routing: WorkerRouting(defaultModel: .from(single)))
        settings.decisionToolEnabled = true
        var morning = ChatSkill.morningBriefing
        morning.enabled = true
        try settings.setSkills([morning])
        await workspace.restoreConversation()

        let id = try seedGlobalChat(in: root)
        let global = ChatStore(agent: AgentClient(), repository: workspace.repository, threadID: id, appSettings: settings)
        await global.restore()
        global.select(single)
        global.draft = "Global draft"
        await global.savePreferences()
        XCTAssertNil(global.orchestrationSetup)
        let options = global.contextOptions
        XCTAssertEqual(options.skills, [morning])
        XCTAssertFalse(options.workerAgentsEnabled)
        let params = try options.parameters(model: single, messages: [], browser: nil, calendar: nil, integrations: nil)
        XCTAssertEqual(params["model"] as? String, single.modelID)
        XCTAssertNil(params["workerAgents"])
        XCTAssertNil(params["workerRouting"])
        XCTAssertNil(params["decisionToolModel"])
        let tools = try XCTUnwrap(params["desktopTools"] as? [String])
        XCTAssertTrue(Set(tools).isSuperset(of: ProjectTool.allCases.map(\.rawValue)))

        try await workspace.saveProject(planning, creatingFolder: false)
        let project = try XCTUnwrap(workspace.selectedChat)
        project.synchronizeModel(models: models)
        XCTAssertEqual(project.selectedModel?.id, plan.id)
        XCTAssertTrue(project.contextOptions.workerAgentsEnabled)
        XCTAssertTrue(project.contextOptions.skills.contains { $0.name == ChatSkill.orchestrationName })
        project.draft = "Project draft"
        await workspace.switchProject(to: ChatRepository.standaloneID)
        XCTAssertTrue(workspace.selectedChat === project)
        await workspace.shutdown()

        // Simulate the last selection from a version with Global Chat.
        try await workspace.repository.selectSession(id)
        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await reopened.restoreConversation()
        XCTAssertEqual(reopened.selectedChat?.project?.id, planning.id)
        XCTAssertEqual(reopened.selectedChat?.draft, "Project draft")
        let history = try await reopened.repository.previousSessions()
        XCTAssertTrue(history.isEmpty)
        let saved = try await reopened.repository.preferences(for: id)
        XCTAssertEqual(saved?.draft, "Global draft")
        XCTAssertEqual(saved?.modelID, single.modelID)
        await reopened.shutdown()
    }

    func testComposerShowsProjectOrchestrationRoles() async throws {
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: try directory())
        await workspace.restoreConversation()
        let connection = ProviderConnection(name: "Personal OpenAI", provider: .openAI, modelID: "gpt-6.3-astra")
        let plan = ChatModelOption(connection: connection)
        let worker = ChatModelOption(connection: connection, model: .init(id: "gpt-6.2-sol", displayName: "OpenAI: GPT-6.2 Sol"))
        let fast = ChatModelOption(connection: connection, model: .init(id: "gpt-6-luna", displayName: "GPT-6 Luna"))
        let models = [plan, worker, fast]
        workspace.appSettings.workerModels = { models }
        var routing = WorkerRouting(defaultModel: .from(worker), fast: .from(fast))
        routing.enableRouting(decision: "remote:\(connection.id.uuidString.lowercased())")
        var setup = OrchestrationSetup(skill: true, workers: true, routing: routing)
        var project = FritzProject(name: "First Project")
        project.configuration.orchestration = setup
        try await workspace.saveProject(project, creatingFolder: false)
        let chat = try XCTUnwrap(workspace.selectedChat)
        let picker = try XCTUnwrap(ProjectEditorRequest(composer: chat))
        XCTAssertNotNil(picker.composerPlan)
        picker.composerPlan?.select(plan)
        picker.composerPlan?.effort = .high
        chat.draft = "Keep my draft"
        XCTAssertNil(chat.selectedModel)
        func proposal(for editor: ProjectEditorRequest) -> OrchestrationSetup {
            let inventory = DecisionModelInventory(models: [
                .init(id: "remote:\(connection.id.uuidString.lowercased())", name: connection.name, modelId: fast.modelID)
            ])
            return OrchestrationControls(settings: workspace.appSettings, setup: .constant(editor.draft.configuration.orchestration),
                                         plan: editor.composerPlan?.model, inventory: inventory, catalog: RemoteModelCatalog()).proposal
        }
        let saved = try await picker.save(in: workspace, orchestration: proposal(for: picker))
        XCTAssertEqual(saved?.id, plan.id)
        XCTAssertEqual(chat.effort, .high)
        XCTAssertEqual(chat.draft, "Keep my draft")
        func summary() -> ComposerOrchestration? {
            ComposerOrchestration(plan: chat.selectedModel, setup: chat.orchestrationSetup, models: models)
        }
        XCTAssertEqual(summary()?.title, "Astra / Sol / Luna")
        XCTAssertTrue(summary()?.roles.contains("GPT-6.3 Astra") == true)
        let changes = try XCTUnwrap(ProjectEditorRequest(composer: chat))
        changes.draft.configuration.orchestration.routing.fast = .from(worker)
        XCTAssertEqual(summary()?.title, "Astra / Sol / Luna")
        _ = try await changes.save(in: workspace, orchestration: proposal(for: changes))
        XCTAssertEqual(summary()?.title, "Astra / Sol")
        XCTAssertEqual(chat.effort, .high)
        setup.workers = false
        project.configuration.orchestration = setup
        try await workspace.saveProject(project, creatingFolder: false)
        XCTAssertEqual(summary()?.title, "Astra")
        setup.enabled = false
        project.configuration.orchestration = setup
        try await workspace.saveProject(project, creatingFolder: false)
        XCTAssertNil(summary())
        XCTAssertNil(ProjectEditorRequest(composer: chat)?.composerPlan)
        XCTAssertEqual(chat.selectedModel?.id, plan.id)
        await workspace.shutdown()
    }

    func testPreviousChatsAndArchiveStayWithinSelectedProject() async throws {
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: try directory())
        await workspace.restoreConversation()
        let repository = workspace.repository
        let home = FritzProject(name: "Home")
        try await workspace.saveProject(home, creatingFolder: false)
        let personal = try XCTUnwrap(workspace.selectedChat)
        personal.draft = "personal"
        await workspace.switchChat()
        let project = FritzProject(name: "Trip")
        try await workspace.saveProject(project, creatingFolder: false)
        let first = try XCTUnwrap(workspace.selectedChat)
        first.draft = "book flights"
        await workspace.switchChat()
        let current = try XCTUnwrap(workspace.selectedChat)
        try await repository.updateSession(first.threadID, action: .archive)
        let archived = try await repository.previousSessions()
        XCTAssertEqual(archived.map(\.id), [first.threadID])
        XCTAssertTrue(archived.first?.archived == true)

        await workspace.switchProject(to: home.id)
        let outside = try await repository.previousSessions()
        XCTAssertEqual(outside.map(\.id), [personal.threadID])
        try await repository.updateSession(first.threadID, action: .delete)
        try await repository.updateSession(current.threadID, action: .archive)
        await workspace.switchProject(to: project.id)
        XCTAssertEqual(workspace.selectedChat?.threadID, current.threadID)
        try await repository.updateSession(first.threadID, action: .restore)
        await workspace.switchChat(to: first.threadID)
        XCTAssertEqual(workspace.selectedChat?.draft, "book flights")
        let previous = try await repository.previousSessions()
        XCTAssertEqual(previous.map(\.id), [current.threadID])
    }

    func testProjectHistorySearchAndExplicitReadsStayWithinTheProject() async throws {
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: try directory())
        await workspace.restoreConversation()
        try await workspace.saveProject(FritzProject(name: "Home"), creatingFolder: false)
        let outside = try XCTUnwrap(workspace.selectedChat?.threadID)
        let project = FritzProject(name: "Trip", folder: try directory())
        try await workspace.saveProject(project, creatingFolder: false)
        let thread = try XCTUnwrap(workspace.selectedChat?.threadID)
        let repository = workspace.repository
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture", provider: .openAICompatible, modelID: "test"))
        let turn = UUID()
        _ = try await repository.beginTurn(thread: thread, turn: turn, prompt: "Travel", preferences: .init(), model: model)
        try await repository.checkpoint(turn: turn, text: "Ferry", terminal: .init(
            complete: true, provider: model.provider, modelID: model.modelID))
        let inside = try await repository.newSession(preferences: .init(), projectID: project.id)
        let read = "{\"chatId\":\"\(thread.uuidString)\"}"
        for id in [inside, outside] {
            let search = await repository.searchPastChats("{}", excluding: id)
            let chats = try XCTUnwrap(search["chats"] as? [[String: String]])
            XCTAssertEqual(chats.compactMap { $0["chatId"] }, id == inside ? [thread.uuidString] : [])
            let page = await repository.searchPastChats(read, excluding: id)
            XCTAssertEqual(page["messages"] != nil, id == inside)
        }
    }

    func testOnlyActiveGlobalChatCanInspectProjectsAndPageThroughTheirChats() async throws {
        let root = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restoreConversation()
        let globalID = try seedGlobalChat(in: root)
        let repository = workspace.repository
        let global = ChatStore(agent: AgentClient(), repository: repository, threadID: globalID, appSettings: workspace.appSettings)
        await global.restore()
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture", provider: .openAICompatible, modelID: "test"))
        let projectTools = Set(ProjectTool.allCases.map(\.rawValue))
        func tools(_ chat: ChatStore) throws -> Set<String> {
            let params = try chat.contextOptions.parameters(model: model, messages: [], browser: nil, calendar: nil, integrations: nil)
            return Set(params["desktopTools"] as? [String] ?? [])
        }

        var trip = FritzProject(name: "Trip", folder: try directory(), instructions: "Private instructions")
        trip.configuration.orchestration = OrchestrationSetup(skill: true, workers: false, routing: WorkerRouting())
        let notes = FritzProject(name: "Notes")
        func seedChat(in project: FritzProject) async throws -> UUID {
            try await workspace.saveProject(project, creatingFolder: false, model: model)
            let chat = try XCTUnwrap(workspace.selectedChat)
            XCTAssertTrue(try tools(chat).isDisjoint(with: projectTools))
            chat.synchronizeModel(models: [model])
            let turn = UUID()
            _ = try await repository.beginTurn(thread: chat.threadID, turn: turn, prompt: "Ferry for \(project.name)",
                                               preferences: .defaults(for: model), model: model)
            try await repository.checkpoint(turn: turn, text: String(repeating: "A", count: 10_000),
                terminal: .init(complete: true, provider: model.provider, modelID: model.modelID))
            chat.draft = "Private draft"
            return chat.threadID
        }
        let tripChat = try await seedChat(in: trip)
        let tripID = tripChat.uuidString
        let notesID = try await seedChat(in: notes)
        let read = #"{"chatId":"\#(tripID)"}"#
        for caller in [notesID, globalID] {
            let denied = await repository.projectTool(.chats, details: read, from: caller)
            XCTAssertNotNil(denied["error"])
        }

        try await repository.selectSession(globalID)
        XCTAssertTrue(try tools(global).isSuperset(of: projectTools))
        workspace.appSettings.disabledToolGroups.insert(.history)
        XCTAssertTrue(try tools(global).isDisjoint(with: projectTools.union(["search_past_chats"])))
        workspace.appSettings.disabledToolGroups.remove(.history)

        let list = await repository.projectTool(.list, details: #"{"query":"tri"}"#, from: globalID)
        XCTAssertEqual(list["projects"] as? [[String: String]], [["projectId": trip.id.uuidString, "name": "Trip"]])
        let filter = #"{"projectId":"\#(trip.id)"}"#
        let summary = await repository.projectTool(.inspect, details: filter, from: globalID)
        XCTAssertEqual(summary["currentChatId"] as? String, tripID)
        XCTAssertEqual(summary["currentChatModel"] as? String, model.modelID)
        XCTAssertEqual(summary["orchestrationEnabled"] as? Bool, true)
        XCTAssertEqual(summary["hasFolder"] as? Bool, true)
        XCTAssertFalse(String(describing: summary).contains("Private"))
        XCTAssertFalse(String(describing: summary).contains(try XCTUnwrap(trip.folder).path))

        let search = await repository.projectTool(.chats, details: #"{"query":"ferry"}"#, from: globalID)
        let matches = try XCTUnwrap(search["chats"] as? [[String: String]])
        XCTAssertEqual(Set(matches.compactMap { $0["projectName"] }), ["Trip", "Notes"])
        let scoped = await repository.projectTool(.chats, details: filter, from: globalID)
        let single = try XCTUnwrap(scoped["chats"] as? [[String: String]])
        XCTAssertEqual(single.compactMap { $0["chatId"] }, [tripID])
        let draft = await repository.projectTool(.chats, details: #"{"query":"Private"}"#, from: globalID)
        XCTAssertEqual(draft["chats"] as? [[String: String]], [])

        let first = await repository.projectTool(.chats, details: read, from: globalID)
        let messages = try XCTUnwrap(first["messages"] as? [ChatRepository.HistoryResult])
        XCTAssertEqual(messages.first?["text"] as? String, "Ferry for Trip")
        let cursor = try XCTUnwrap(first["nextCursor"] as? String)
        let next = #"{"chatId":"\#(tripID)","cursor":"\#(cursor)"}"#
        let second = await repository.projectTool(.chats, details: next, from: globalID)
        XCTAssertEqual(second["projectName"] as? String, "Trip")
        XCTAssertNil(second["nextCursor"])
        for invalid in [#"{"chatId":"\#(tripID)","projectId":"\#(notes.id)"}"#,
                        #"{"chatId":"\#(globalID)"}"#, #"{"projectId":"bad"}"#, #"{"draft":"true"}"#] {
            let response = await repository.projectTool(.chats, details: invalid, from: globalID)
            XCTAssertNotNil(response["error"])
        }

        await workspace.switchProject(to: trip.id)
        await workspace.switchChat()
        try await repository.updateSession(tripChat, action: .archive)
        try await repository.selectSession(globalID)
        let archived = await repository.projectTool(.chats, details: next, from: globalID)
        XCTAssertNotNil(archived["error"])
        await workspace.shutdown()
    }

    func testSuggestedFolderIsOneSafeComponentAndMissingFolderDoesNotHideChats() async throws {
        let suggested = FritzProject.defaultFolder(name: "  Spring Trip  ")
        XCTAssertEqual(suggested.lastPathComponent, "Spring-Trip")
        for name in ["../escape", "..", "/tmp/root", "a:b"] {
            let folder = FritzProject.defaultFolder(name: name)
            XCTAssertEqual(folder.standardizedFileURL.deletingLastPathComponent().path, suggested.deletingLastPathComponent().path)
        }
        let root = try directory()
        let folder = try directory()
        let workspace = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await workspace.restoreConversation()
        try await workspace.saveProject(FritzProject(name: "Trip", folder: folder), creatingFolder: false)
        workspace.selectedChat?.draft = "Keep this"
        await workspace.shutdown()
        try FileManager.default.removeItem(at: folder)
        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        await reopened.restoreConversation()
        let chat = try XCTUnwrap(reopened.selectedChat)
        XCTAssertEqual(chat.draft, "Keep this")
        XCTAssertNil(chat.contextOptions.folder)
        XCTAssertNotNil(chat.error)
    }
}
