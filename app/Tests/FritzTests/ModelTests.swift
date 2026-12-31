import XCTest
import Fritz
import FritzUpdates
@testable import FritzApp

final class ModelTests: XCTestCase {
    @MainActor func testNewProjectRecommendsCatalogChatModelsWithToolSupport() throws {
        let catalog = RemoteModelCatalog()
        let models = catalog.chatModels
        for preset in Set(models.map(\.displayProvider)) {
            let recommended = try XCTUnwrap(ProjectModelRecommendations.chat(for: preset, in: models), preset.name)
            XCTAssertEqual(recommended.displayProvider, preset)
            if preset != .amazonBedrockRuntime {
                let metadata = catalog.metadata(provider: preset.provider, modelID: recommended.modelID)
                XCTAssertEqual(metadata?["tool_call"], .bool(true), recommended.displayName)
            }
        }
        let bedrock = try XCTUnwrap(models.first { $0.displayProvider == .amazonBedrockRuntime })
        XCTAssertEqual(ProjectModelRecommendations.chat(for: .adapter(.openAI), in: models)?.modelID, "gpt-6.3-astra")
        XCTAssertNil(ProjectModelRecommendations.chat(for: .adapter(.openAICompatible), in: [bedrock]))
        XCTAssertNil(ProjectModelRecommendations.chat(for: .adapter(.openAI), in: []))
    }

    @MainActor func testProjectRolePreviewsUseAvailableModelsFromTheSelectedProvider() throws {
        let catalog = RemoteModelCatalog()
        let models = catalog.chatModels
        let previews: [(AIProviderKind, String)] = [
            (.openAI, "Astra / Sol / Luna"),
            (.anthropic, "Opus / Sonnet"),
            (.openRouter, "Opus / Sonnet"),
            (.gemini, "Carbon / Helium / Flash"),
        ]
        for (provider, title) in previews {
            let plan = try XCTUnwrap(OrchestrationPresets.providerPlan(for: .adapter(provider), current: nil, in: models))
            let roles = ProjectModelRecommendations.workers(for: plan, in: models, catalog: catalog)
            let team = [plan, roles.worker, try XCTUnwrap(roles.fast)]
            XCTAssertEqual(ChatModelOption.orchestrationTitle(team), title, provider.name)
            for model in team {
                XCTAssertEqual(model.provider, provider)
                XCTAssertEqual(catalog.metadata(provider: provider, modelID: model.modelID)?["tool_call"], .bool(true))
            }
        }
    }

    @MainActor func testAnthropicRolesUseTheNewestModelsTheConnectionOffers() throws {
        let connection = ProviderConnection(name: "Work", provider: .anthropic, modelID: "claude-haiku-5-5")
        func roles(_ ids: [String]) throws -> [String?] {
            let models = ids.map { ChatModelOption(connection: connection, model: .init(id: $0, displayName: $0)) }
            let plan = try XCTUnwrap(OrchestrationPresets.providerPlan(for: .adapter(.anthropic), current: nil, in: models))
            let workers = ProjectModelRecommendations.workers(for: plan, in: models, catalog: RemoteModelCatalog())
            return [plan.modelID, workers.worker.modelID, workers.fast?.modelID]
        }
        let older = ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5"]
        XCTAssertEqual(try roles(older), ["claude-opus-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"])
        XCTAssertEqual(try roles(older + ["claude-sonnet-5-6", "claude-opus-5-6"]),
                       ["claude-opus-5-6", "claude-sonnet-5-6", "claude-sonnet-5-6"])
    }

    @MainActor func testNewProjectMatchesDecisionSetupToProviderAndHardware() throws {
        let inventory = DecisionModelInventory(models: [])
        func suggestion(_ provider: AIProviderKind, memory: Int, metal: Bool = true) throws -> ChatModelOption {
            let id = ProjectModelRecommendations.decision(for: provider, hardware: .init(
                memoryGB: memory, appleSilicon: true, metalAvailable: metal))
            let item = try XCTUnwrap(inventory.pickerItems.first { $0.modelID == id })
            guard case .setup(let model) = item.value else {
                throw AgentFailure(message: "Expected setup for an unconfigured decision model.")
            }
            return model
        }
        let luna = try suggestion(.openAI, memory: 32)
        XCTAssertEqual(luna.provider, .openAIDecisions)
        XCTAssertEqual(luna.modelID, "gpt-6-luna")
        XCTAssertEqual(try suggestion(.anthropic, memory: 32).provider, .ollaya)
        XCTAssertEqual(try suggestion(.anthropic, memory: 8).provider, .jev)
        XCTAssertEqual(try suggestion(.gemini, memory: 32, metal: false).provider, .jev)
    }

    @MainActor func testDecisionPickerOffersSetupAlongsideInstalledModelsAndDistinctConnections() throws {
        let inventory = try JSONDecoder().decode(DecisionModelInventory.self, from: Data(#"""
        {"models":[
            {"id":"local:laya-en","name":"Laya English","modelId":"laya-en"},
            {"id":"remote:first","name":"Personal","modelId":"gpt-6-luna"},
            {"id":"remote:second","name":"Work","modelId":"gpt-6-luna"}
        ],"installGuidance":"Set up a model"}
        """#.utf8))
        let choices = inventory.pickerItems
        XCTAssertEqual(Set(inventory.routingItems.map(\.id)), ["local:laya-en", "remote:first", "remote:second"])
        let installed = choices.filter(\.isInstalled)
        XCTAssertEqual(installed.map(\.value), [.select("local:laya-en")])
        let luna = choices.filter { $0.modelID == "gpt-6-luna" }
        XCTAssertEqual(luna.map(\.value), [.select("remote:first"), .select("remote:second")])
        XCTAssertTrue(luna.allSatisfy { $0.displayProvider.id == AIProviderKind.openAI.rawValue })
        XCTAssertEqual(luna.map(\.displayName), ["GPT-6 Luna · Personal", "GPT-6 Luna · Work"])

        let shared = DecisionModelInventory(models: [
            .init(id: "remote:shared", name: "GPT-6.2 Sol", modelId: "gpt-6-luna"),
        ])
        let selection = try XCTUnwrap(shared.routingItems.first)
        XCTAssertEqual(selection.displayName, "GPT-6 Luna")
        XCTAssertEqual(selection.value, .select("remote:shared"))

        for (id, provider) in [("kev-4b", AIProviderKind.ollaya), ("jev-latest", .jev)] {
            let item = try XCTUnwrap(choices.first { $0.modelID == id })
            guard case .setup(let model) = item.value else { return XCTFail("Expected setup for \(id)") }
            XCTAssertEqual(model.provider, provider)
            XCTAssertEqual(model.modelID, id)
            XCTAssertEqual(item.isLocal, provider.isNative)
            XCTAssertNotNil(item.badge)
        }
        let empty = DecisionModelInventory(models: []).pickerItems
        XCTAssertEqual(Set(empty.map(\.modelID)), Set(choices.map(\.modelID)))
        XCTAssertTrue(empty.allSatisfy {
            guard case .setup(let option) = $0.value else { return false }
            return option.category == .decision
        })
    }

    func testOnlyStandardOpenAIConnectionsShareDecisions() {
        var chat = ProviderConnection(name: "OpenAI", provider: .openAI, modelID: "gpt-6.2-sol")
        XCTAssertTrue(chat.sharesOpenAIDecisions)
        chat.baseURL = "https://api.openai.com/v1/"
        XCTAssertTrue(chat.sharesOpenAIDecisions)
        chat.baseURL = "https://example.com/v1"
        XCTAssertFalse(chat.sharesOpenAIDecisions)
        chat.provider = .openAICompatible
        chat.baseURL = AIProviderKind.openAI.endpoint
        XCTAssertFalse(chat.sharesOpenAIDecisions)
    }

    @MainActor func testUnconfiguredCatalogChoicesRemainSeparateFromReadyModels() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let providers = ProviderStore(agent: AgentClient(), database: AppDatabase(directory: directory))
        let local = try XCTUnwrap(providers.pickerModels.first { $0.provider == .fritz })
        let remote = try XCTUnwrap(providers.pickerModels.first { $0.provider == .anthropic })
        for model in [local, remote] {
            XCTAssertNil(model.connectionID)
            XCTAssertEqual(model.source, .builtIn)
            XCTAssertNil(providers.setupConnection(for: model))
        }
        XCTAssertTrue(providers.connections.isEmpty)
        XCTAssertTrue(providers.models.isEmpty)
        XCTAssertTrue(providers.availableModels.contains { $0.category == .decision })
        XCTAssertTrue(providers.pickerModels.allSatisfy { $0.category == .llm })
    }

    @MainActor func testNativeCatalogUsesOneRowPerInstalledModelAndItsOwnConnection() async throws {
        let script = #"""
        import json, sys
        a = {'id':'00000000-0000-0000-0000-000000000001','name':'A','provider':'fritz','modelId':'qwen3-0.6b-q4_k_m'}
        b = {'id':'00000000-0000-0000-0000-000000000002','name':'B','provider':'fritz','modelId':'qwen3-1.7b-q4_k_m'}
        for line in sys.stdin:
            r = json.loads(line)
            if r['method']=='providers.list':
                result = {'version':1,'connections':[a,b]}
            elif r['method']=='localModels.list':
                result = {'models':[{'id':a['modelId'],'installed':True},{'id':b['modelId'],'installed':True}]}
            else:
                result = {'models':[{'id':a['modelId'],'displayName':'A'},{'id':b['modelId'],'displayName':'B'}]}
            print(json.dumps({'id':r['id'],'type':'result','result':result}),flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH":"/usr/bin:/bin"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { agent.stop(); try? FileManager.default.removeItem(at: directory) }
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [OfflineCatalogProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.invalidateAndCancel() }
        let store = ProviderStore(agent: agent, database: AppDatabase(directory: directory),
                                  modelCatalog: RemoteModelCatalog(session: session))
        agent.start()
        await store.refresh()
        let ready = store.pickerModels.filter { $0.provider == .fritz && $0.connectionID != nil }
        XCTAssertTrue(store.nativeModelCatalog.contains { $0.id == "qwen3-1.7b-q4_k_m" && $0.isArchived })
        XCTAssertFalse(store.pickerModels.contains { $0.modelID == "qwen2.5-1.5b-instruct-q4_k_m" })
        XCTAssertEqual(ready.count, 2)
        XCTAssertEqual(Set(ready.map(\.modelID)), ["qwen3-0.6b-q4_k_m", "qwen3-1.7b-q4_k_m"])
        for model in ready {
            let connection = try XCTUnwrap(store.setupConnection(for: model))
            XCTAssertEqual(connection.id, model.connectionID)
            XCTAssertEqual(connection.modelID, model.modelID)
        }
        XCTAssertEqual(store.recentModels.map(\.modelID), ["qwen3-1.7b-q4_k_m", "qwen3-0.6b-q4_k_m"])
    }

    @MainActor func testPickerPrioritizesInstalledLocalChatModelsOnFirstRefresh() async throws {
        let installedID = "qwen3-8b-abliterated-v2-q4_k_m"
        let script = #"""
        import json,sys
        for line in sys.stdin:
            request = json.loads(line)
            method = request['method']
            if method == 'providers.list':
                result = {'version':1,'connections':[]}
            elif method == 'localModels.list':
                result = {'models': [
                    {'id':'qwen3-0.6b-q4_k_m','installed':False},
                    {'id':sys.argv[1],'installed':True}
                ]}
            else:
                print(json.dumps({'id':request['id'],'type':'error','message':'Unexpected request'}),flush=True)
                continue
            print(json.dumps({'id':request['id'],'type':'result','result':result}),flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script, installedID], environment: ["PATH":"/usr/bin:/bin"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineCatalogProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { agent.stop(); session.invalidateAndCancel(); try? FileManager.default.removeItem(at: directory) }
        let store = ProviderStore(agent: agent, database: AppDatabase(directory: directory),
                                  modelCatalog: RemoteModelCatalog(session: session))
        agent.start()
        await store.refresh()

        XCTAssertEqual(store.pickerModels.first?.modelID, installedID)
        XCTAssertNil(store.pickerModels.first?.connectionID)
        XCTAssertTrue(store.pickerModels.contains { $0.modelID == "qwen3-0.6b-q4_k_m" })
        XCTAssertTrue(store.connections.isEmpty)
    }

    @MainActor func testLocalSelectionRegistersOnlyAfterInstallationAndReturnsTheChosenConnection() async throws {
        let script = #"""
        import json,sys
        connections=[]
        inventories=0
        for line in sys.stdin:
            r=json.loads(line)
            if r['method']=='localModels.list':
                inventories+=1
                result={'models':[{'id':'qwen3-0.6b-q4_k_m','installed':inventories>1}]}
            elif r['method']=='providers.save':
                connections=[r['params']['connection']]
                result={'version':1,'connections':connections}
            elif r['method']=='providers.list': result={'version':1,'connections':connections}
            else: result={'models':[{'id':'qwen3-0.6b-q4_k_m','displayName':'Local model'}]}
            print(json.dumps({'id':r['id'],'type':'result','result':result}),flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u","-c",script], environment: ["PATH":"/usr/bin:/bin"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineCatalogProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { agent.stop(); session.invalidateAndCancel(); try? FileManager.default.removeItem(at: directory) }
        let store = ProviderStore(agent: agent, database: AppDatabase(directory: directory), modelCatalog: RemoteModelCatalog(session: session))
        let chosen = try XCTUnwrap(store.pickerModels.first { $0.modelID == "qwen3-0.6b-q4_k_m" && $0.provider == .fritz })
        agent.start()
        let missing = try await store.prepareLocalModel(chosen)
        XCTAssertNil(missing)
        XCTAssertTrue(store.connections.isEmpty)
        XCTAssertTrue(store.recentModels.isEmpty)
        let prepared = try await store.prepareLocalModel(chosen)
        let ready = try XCTUnwrap(prepared)
        XCTAssertEqual(ready.modelID, chosen.modelID)
        let saved = try XCTUnwrap(store.connections.first)
        XCTAssertEqual(saved.modelID, chosen.modelID)
        XCTAssertEqual(ready.connectionID, saved.id)
        XCTAssertEqual(store.connections.count, 1)
        XCTAssertEqual(store.recentModels.map(\.id), [ready.id])
        let restored = ProviderStore(agent: agent, database: AppDatabase(directory: directory),
                                     modelCatalog: RemoteModelCatalog(session: session))
        XCTAssertEqual(restored.recentIDs, [ready.id])
    }

    @MainActor func testHanchoPickerFollowsTheRunningModelWithoutSwitchingChat() async throws {
        let script = #"""
        import json, sys
        running = 'imported-alpha'
        for line in sys.stdin:
            r = json.loads(line)
            method, params = r['method'], r['params']
            if method == 'providers.list':
                result = {'version':1, 'connections':[]}
            elif method == 'hancho.model':
                assert not params
                result = {'model':{'connectionId':'45b70386-9691-40f7-b88f-397b01ae34d1',
                                   'id':running, 'supportsTools':running == 'imported-beta',
                                   'context':{'source':'provider','effectiveWindowTokens':4096}} if running else None}
                running = 'imported-beta' if running == 'imported-alpha' else None
            else:
                result = {'models':[]}
            print(json.dumps({'id':r['id'],'type':'result','result':result}), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineCatalogProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { agent.stop(); session.invalidateAndCancel(); try? FileManager.default.removeItem(at: directory) }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: directory)
        let store = ProviderStore(agent: agent, database: workspace.database, modelCatalog: RemoteModelCatalog(session: session))
        workspace.appSettings.hanchoModel = { store.hanchoModel.map { ($0.id, store.hanchoSupportsTools) } }
        agent.start()
        await workspace.restoreConversation()
        try await workspace.saveProject(FritzProject(name: "Test", folder: directory), creatingFolder: false)
        let chat = try XCTUnwrap(workspace.selectedChat)
        await store.refreshConnections()
        XCTAssertTrue(store.connections.isEmpty)
        let first = try XCTUnwrap(store.hanchoModel)
        let connectionID = try XCTUnwrap(first.connectionID)
        XCTAssertTrue(store.pickerModels.contains(first))
        XCTAssertEqual(first.provider, .openAICompatible)
        XCTAssertEqual(first.modelID, "imported-alpha")
        XCTAssertEqual(first.context?.effectiveWindowTokens, 4096)
        chat.select(first)
        store.record(first)
        func parameters() throws -> [String: Any] {
            try chat.contextOptions.parameters(model: chat.selectedModel, messages: [], browser: nil,
                                               calendar: nil, integrations: nil)
        }
        let textOnly = try parameters()
        XCTAssertNil(textOnly["desktopTools"])
        XCTAssertNil(textOnly["folderPath"])
        chat.draft = "Keep this draft"

        await store.refreshHancho()
        chat.synchronizeModel(models: store.models)
        XCTAssertNil(chat.selectedModel)
        XCTAssertEqual(chat.draft, "Keep this draft")
        XCTAssertTrue(store.recentModels.isEmpty)
        let choices = store.pickerModels.filter { $0.connectionID == connectionID }
        XCTAssertEqual(choices.map(\.modelID), ["imported-beta"])
        chat.select(try XCTUnwrap(choices.first))
        let tools = try parameters()
        XCTAssertNotNil(tools["desktopTools"])
        XCTAssertNotNil(tools["folderPath"])

        await store.refreshConnections()
        XCTAssertFalse(store.pickerModels.contains { $0.connectionID == connectionID })
        XCTAssertNil(store.hanchoModel)
        await workspace.shutdown()
    }

    @MainActor func testChangingModelsKeepsOnlySupportedReasoningAndSpeedSettings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(agent: AgentClient(), repository: ChatRepository(directory: root), threadID: UUID())
        store.select(ChatModelOption(connection: ProviderConnection(name: "OpenAI", provider: .openAI, modelID: "gpt-6-luna")))
        XCTAssertEqual(store.effort, .medium)
        XCTAssertEqual(store.speed, .standard)
        store.effort = .none
        store.speed = .priority
        store.select(ChatModelOption(connection: ProviderConnection(name: "OpenAI", provider: .openAI, modelID: "gpt-6.1-sol")))
        XCTAssertEqual(store.effort, .medium)
        XCTAssertEqual(store.speed, .priority)
        store.effort = .max
        store.select(ChatModelOption(connection: ProviderConnection(name: "OpenAI", provider: .openAI, modelID: "gpt-5")))
        XCTAssertEqual(store.effort, .medium)
        let base = ChatModelOption(connection: ProviderConnection(name: "Qwen", provider: .fritz, modelID: "qwen4-35b-a3b-iq3_xxs"))
        store.select(base)
        XCTAssertEqual(base.capabilities.reasoningEfforts, [.none, .low, .high, .xhigh])
        XCTAssertEqual(store.effort, .high)
        store.effort = .low
        store.synchronizeModel(models: [base])
        XCTAssertEqual(store.effort, .low)
        let swift = ChatModelOption(connection: ProviderConnection(name: "Swift", provider: .fritz, modelID: "gguf-19692bebd415ee84"))
        store.select(swift)
        XCTAssertEqual(swift.capabilities.reasoningEfforts, [.xhigh])
        XCTAssertEqual(store.effort, .xhigh)
        // Extra High is legal on both, but is not the base model's default.
        store.select(base)
        XCTAssertEqual(store.effort, .high)
        store.select(ChatModelOption(connection: ProviderConnection(name: "Gateway", provider: .openAICompatible, modelID: "gpt-6.1-sol")))
        XCTAssertEqual(store.speed, .standard)
    }

    @MainActor func testNewProjectUsesChosenModelWithoutChangingProviderOrOtherChats() async throws {
        let script = #"""
        import json, sys
        connection = {'id':'00000000-0000-0000-0000-000000000001', 'name':'Test',
                      'provider':'openai', 'modelId':'gpt-6.3-astra'}
        for line in sys.stdin:
            r = json.loads(line)
            if r['method'] == 'providers.list':
                result = {'version':1, 'connections':[connection], 'defaultConnectionId':connection['id']}
            elif r['method'] == 'models.list':
                result = {'models':[{'id':m, 'displayName':m} for m in ['gpt-6.3-astra', 'gpt-6.2-sol']]}
            else:
                result = {'models':[]}
            print(json.dumps({'id':r['id'], 'type':'result', 'result':result}), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineCatalogProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { agent.stop(); session.invalidateAndCancel(); try? FileManager.default.removeItem(at: directory) }
        let workspace = WorkspaceStore(agent: agent, dataDirectory: directory)
        let store = ProviderStore(agent: agent, database: workspace.database, modelCatalog: RemoteModelCatalog(session: session))
        workspace.defaultChatModel = { store.defaultChatModel }
        agent.start()
        await workspace.restoreConversation()
        await store.refresh()
        let initial = FritzProject(name: "Personal")
        try await workspace.saveProject(initial, creatingFolder: false)
        let original = try XCTUnwrap(workspace.selectedChat)
        let astra = try XCTUnwrap(store.models.first { $0.modelID == "gpt-6.3-astra" })
        let sol = try XCTUnwrap(store.models.first { $0.modelID == "gpt-6.2-sol" })
        XCTAssertEqual(store.defaultChatModel?.id, astra.id)
        original.select(astra)
        original.draft = "Keep this draft"
        let trip = FritzProject(name: "Trip")
        try await workspace.saveProject(trip, creatingFolder: false, model: sol)
        let project = try XCTUnwrap(workspace.selectedChat)
        project.synchronizeModel(models: store.models)
        XCTAssertEqual(project.selectedModel?.id, sol.id)
        XCTAssertEqual(store.defaultChatModel?.id, astra.id)
        project.draft = "Keep the project model"
        await workspace.switchChat()
        workspace.selectedChat?.synchronizeModel(models: store.models)
        XCTAssertEqual(workspace.selectedChat?.selectedModel?.id, sol.id)
        try await workspace.saveProject(FritzProject(name: "Notes"), creatingFolder: false, model: astra)
        workspace.selectedChat?.synchronizeModel(models: store.models)
        XCTAssertEqual(workspace.selectedChat?.selectedModel?.id, astra.id)
        await workspace.switchProject(to: trip.id)
        workspace.selectedChat?.synchronizeModel(models: store.models)
        XCTAssertEqual(workspace.selectedChat?.selectedModel?.id, sol.id)
        await workspace.switchProject(to: initial.id)
        XCTAssertEqual(workspace.selectedChat?.threadID, original.threadID)
        let restored = try XCTUnwrap(workspace.selectedChat)
        restored.synchronizeModel(models: store.models)
        XCTAssertEqual(restored.selectedModel?.id, astra.id)
        XCTAssertEqual(restored.draft, "Keep this draft")
        await workspace.shutdown()
    }

    @MainActor func testDiscoveredChatCatalogRanksCurrentModelsWithoutTruncating() async throws {
        let script = #"""
        import json, sys
        connection = {'id': '00000000-0000-0000-0000-000000000001', 'name': 'Test',
                      'provider': 'openai', 'modelId': 'gpt-4.1'}
        ids = ['gpt-3.5-turbo', 'gpt-4.1', 'gpt-5', 'gpt-5-mini', 'gpt-5-nano',
               'gpt-5.1', 'gpt-5.2', 'gpt-6', 'gpt-6-mini', 'gpt-6-pro', 'o3', 'o4-mini']
        for line in sys.stdin:
            r = json.loads(line)
            result = {'version': 1, 'connections': [connection]} if r['method'] == 'providers.list' else {
                'models': [{'id': id, 'displayName': id} for id in sorted(ids)]}
            print(json.dumps({'id': r['id'], 'type': 'result', 'result': result}), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { agent.stop(); try? FileManager.default.removeItem(at: directory) }
        let store = ProviderStore(agent: agent, database: AppDatabase(directory: directory))
        agent.start()
        await store.refresh()
        XCTAssertTrue(store.discoveryErrors.isEmpty)
        XCTAssertEqual(store.models.count, 11)
        XCTAssertFalse(store.models.contains { $0.modelID == "o4-mini" })
        XCTAssertEqual(Array(store.models.prefix(3).map(\.modelID)), ["gpt-6-pro", "gpt-6", "gpt-6-mini"])
        XCTAssertTrue(store.models.contains { $0.modelID == "gpt-3.5-turbo" })
    }

    func testRecentModelsExcludeRemovedConnections() {
        let first = ChatModelOption(id: "one", displayName: "One", provider: .openAI, modelID: "gpt-5")
        let removed = ChatModelOption(id: "old", displayName: "Old", provider: .anthropic, modelID: "claude")
        let sections = ChatModelPickerSection.unfiltered(from: [first], recentModels: [removed, first], providerOrder: [.openAI])
        XCTAssertEqual(sections.first?.id, .recent)
        XCTAssertEqual(sections.first?.models.map(\.id), ["one"])
    }

    func testCompatibleEndpointDoesNotInheritOpenAIControls() {
        let capabilities = ChatModelOption.Capabilities.inferred(provider: .openAICompatible, modelID: "gpt-5")
        XCTAssertFalse(capabilities.supportsReasoningEffort)
        XCTAssertFalse(capabilities.supportsSpeed)
        XCTAssertFalse(ChatModelOption.Capabilities.inferred(provider: .openAI, modelID: "text-embedding-3").isRecommendedInChatPicker)
    }

    func testConnectionWireFormatMatchesRust() throws {
        let connection = ProviderConnection(name: "Local", provider: .openAICompatible, baseURL: "http://localhost:9000/v1", modelID: "local")
        let object = try connection.jsonObject()
        XCTAssertEqual(object["baseUrl"] as? String, connection.baseURL)
        XCTAssertEqual(object["modelId"] as? String, "local")
        XCTAssertEqual(object["provider"] as? String, "openai-compatible")
        let decoded = try JSONDecoder().decode(ProviderConnection.self, from: JSONEncoder().encode(connection))
        XCTAssertEqual(connection, decoded)
    }

    func testDecisionProvidersStayOutOfChat() throws {
        for kind in [AIProviderKind.jev, .ollaya] {
            let decision = ProviderConnection(name: kind.name, provider: kind,
                modelID: kind == .jev ? "jev-latest" : NativeModelDescriptor.decisionCatalog[0].id)
            let decoded = try JSONDecoder().decode(ProviderConnection.self, from: JSONEncoder().encode(decision))
            XCTAssertEqual(decoded, decision)
            let option = ChatModelOption(connection: decoded)
            XCTAssertTrue(ChatModelPickerSection.unfiltered(from: [option], recentModels: [option], providerOrder: [kind]).isEmpty)
        }
    }


}

private final class OfflineCatalogProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
