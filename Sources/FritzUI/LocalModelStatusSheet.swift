import AppKit
import Fritz
import SwiftUI

public struct LocalModelStatusSheet: View {
    let store: ModelsStore
    let runtime: ModelsLocalRuntime
    let modelID: String
    let name: String
    let activeStatus: () -> String?
    let canStopChats: () -> Bool
    let stopChats: () -> Void
    @Environment(\.dismiss) private var dismiss

    public init(store: ModelsStore, runtime: ModelsLocalRuntime, modelID: String, name: String,
                activeStatus: @escaping () -> String?,
                canStopChats: @escaping () -> Bool, stopChats: @escaping () -> Void) {
        self.store = store
        self.runtime = runtime
        self.modelID = modelID
        self.name = name
        self.activeStatus = activeStatus
        self.canStopChats = canStopChats
        self.stopChats = stopChats
    }

    private var session: ModelsRuntimeSession { runtime.sessions[modelID] ?? .init() }
    private var model: NativeModelDescriptor? { store.nativeModelCatalog.first { $0.id == modelID } }
    private var transfer: ModelTransfer? { store.modelDownloads[modelID] }
    private var isDecision: Bool { NativeModelDescriptor.decisionCatalog.contains { $0.id == modelID } }
    private var canStopModel: Bool { session.status == .running || session.status == .starting }

    public var body: some View {
        let status = activeStatus()
        let canStop = canStopModel || canStopChats()
        FritzDialog("Model Status", separatesActions: true) {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        Text(name).fixedSize(horizontal: false, vertical: true)
                    }
                    if let source = model?.downloadSource {
                        GridRow {
                            Text("Download source").foregroundStyle(.secondary)
                            Text(source)
                        }
                    }
                    GridRow {
                        Text("Status").foregroundStyle(.secondary)
                        Text(status ?? session.displayTitle)
                    }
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
                    if let url = transfer?.installedURL {
                        GridRow {
                            Text("Installed at").foregroundStyle(.secondary)
                            Text((url.path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle).help(url.path).textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let error = session.error ?? (isDecision ? nil : runtime.error) {
                    Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 24)
        } actions: {
            if let url = transfer?.installedURL {
                Button("Open in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            if status != nil || canStop || session.status == .stopping {
                Button("Stop") {
                    if canStopModel { runtime.stop(modelID) }
                    stopChats()
                }
                .disabled(!canStop)
            } else {
                Button("Start") { runtime.start(modelID) }
                    .disabled(isDecision ? transfer?.installedURL == nil : runtime.isLoading || !runtime.installedIDs.contains(modelID))
            }
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.top, 12)
        .frame(width: 460)
        .fritzFittedSheet()
        .task {
            if let model {
                store.modelDownloads.transfer(for: model, store: store).refresh()
            }
            await runtime.refresh()
        }
    }
}
