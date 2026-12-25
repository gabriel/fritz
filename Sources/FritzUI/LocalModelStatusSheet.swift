import AppKit
import Fritz
import SwiftUI

public struct LocalModelStatusSheet: View {
    let store: ModelsStore
    let runtime: ModelsLocalRuntime
    let modelID: String
    let name: String
    let activeModel: () -> LocalModelStatus?
    let canStopChats: () -> Bool
    let stopChats: () -> Void

    public init(store: ModelsStore, runtime: ModelsLocalRuntime, modelID: String, name: String,
                activeModel: @escaping () -> LocalModelStatus?,
                canStopChats: @escaping () -> Bool, stopChats: @escaping () -> Void) {
        self.store = store
        self.runtime = runtime
        self.modelID = modelID
        self.name = name
        self.activeModel = activeModel
        self.canStopChats = canStopChats
        self.stopChats = stopChats
    }

    private var session: ModelsRuntimeSession { runtime.sessions[modelID] ?? .init() }
    private var model: NativeModelDescriptor? { store.nativeModelCatalog.first { $0.id == modelID } }
    private var transfer: ModelTransfer? { store.modelDownloads[modelID] }
    private var isDecision: Bool { NativeModelDescriptor.decisionCatalog.contains { $0.id == modelID } }
    private var canStopModel: Bool { session.status == .running || session.status == .starting }

    public var body: some View {
        let chat = activeModel()
        let status = chat?.title
        let canStop = canStopModel || canStopChats()
        let active = status != nil || canStop || session.status == .stopping
        let canStart = isDecision ? transfer?.installedURL != nil : !runtime.isLoading && runtime.installedIDs.contains(modelID)
        ModelStatusDialog(name: name, source: model?.downloadSource, status: status ?? session.displayTitle,
                          installedURL: transfer?.installedURL, error: session.error ?? (isDecision ? nil : runtime.error),
                          chatModel: chat, isActive: active, canToggle: active ? canStop : canStart, toggle: {
            if active {
                if canStopModel { runtime.stop(modelID) }
                stopChats()
            } else {
                runtime.start(modelID)
            }
        }) {
            if let processID = session.processID {
                GridRow {
                    Text(isDecision ? "Process ID" : "Local API PID").foregroundStyle(.secondary)
                    Text(String(processID)).monospacedDigit()
                }
            }
            if !isDecision, canStopModel, let address = runtime.service.address {
                GridRow {
                    Text("Local API Address").foregroundStyle(.secondary)
                    Text(address).textSelection(.enabled)
                }
            }
        }
        .task {
            if let model {
                store.modelDownloads.transfer(for: model, store: store).refresh()
            }
            await runtime.refresh()
        }
    }
}
