import Foundation
import Fritz
import FritzUI

extension ModelsStore {
    public var isRefreshingCatalog: Bool { modelCatalog.isRefreshing }

    public func refreshCatalog() async -> String? {
        await modelCatalog.refresh(manual: true)
        return modelCatalog.error
    }

    public var modelIndex: RemoteModelIndex { modelCatalog.index }
    public var decisionModels: [ChatModelOption] { Self.decisionCatalog }

    public func installedDecisionModels() async throws -> Set<String> {
        try await LocalModelInventory.load("decisionModels.list", from: agent).installedIDs
    }

    public func lookupRepository(_ input: String) async throws -> HuggingFaceRepository {
        try await agent.request("localModels.huggingFaceLookup", params: ["repository": input])
    }

    public func importEvents(for file: HuggingFaceRepository.File, in repository: HuggingFaceRepository,
                             requestID: String) -> AsyncThrowingStream<Data, Error> {
        agent.stream(method: "localModels.huggingFaceImport",
                     params: ["repository": repository.repository, "revision": repository.revision,
                              "file": file.path], id: requestID)
    }

    public func isInstalledInOllama(_ modelID: String) async throws -> Bool {
        struct InstallationStatus: Decodable { let installed: Bool }
        let result: InstallationStatus = try await agent.request("ollamaModels.status", params: ["modelId": modelID])
        return result.installed
    }

    public func installInOllama(_ modelID: String, requestID: String,
                                progress: @MainActor (String?, Double?) -> Void) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            for try await data in agent.stream(method: "ollamaModels.install", params: ["modelId": modelID], id: requestID) {
                try Task.checkCancellation()
                let event = try JSONDecoder().decode(AgentEvent.self, from: data)
                if event.type == "result" { return }
                if event.type == "progress" { progress(event.message, event.progress) }
            }
            try Task.checkCancellation()
            throw AgentFailure(message: "Ollama did not confirm the installation. Try again.")
        } onCancel: { [agent] in
            Task { @MainActor in agent.cancel(requestID) }
        }
    }

    public func cancelOllamaInstallation(_ requestID: String) {
        agent.cancel(requestID, waitForCompletion: true)
    }
}
