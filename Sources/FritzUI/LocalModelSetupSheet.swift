import Fritz
import SwiftUI

/// A single-model task uses a content-sized native sheet rather than a configuration page.
struct LocalModelSetupSheet<Feedback: View>: View {
    var inline = false
    let model: NativeModelDescriptor
    let state: LocalModelInstallState
    let memoryGB: Int
    let storage: ModelStorage
    let installedDirectory: URL?
    let quantizedKVCache: Binding<Bool>?
    var decisionSession: ModelsRuntimeSession? = nil
    let primaryActionTitle: String
    let canSubmit: Bool
    let isSaving: Bool
    let isDownloading: Bool
    let close: () -> Void
    let stopDownload: () -> Void
    let submit: () -> Void
    @ViewBuilder let feedback: Feedback

    var body: some View {
        let guidance = ModelGuidance.lookup(.adapter(model.category == .llm ? .fritz : .ollaya), modelID: model.id)
        LocalModelSetupDialog(
            model: model, guidance: guidance, state: state, memoryGB: memoryGB, installedDirectory: installedDirectory, inline: inline,
            quantizedKVCache: quantizedKVCache, installedTitle: decisionSession == nil ? "Use Model" : "Decision Model",
            primaryActionTitle: primaryActionTitle, canSubmit: canSubmit, isSaving: isSaving, isDownloading: isDownloading,
            close: close, stopDownload: stopDownload, submit: submit
        ) {
            ModelStorageDestinationLabel(storage: storage)
        } storageAction: {
            ModelStorageSettingsButton(storage: storage)
        } status: {
            if let decisionSession {
                GridRow {
                    Text("Status").foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        if decisionSession.status == .starting {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                        }
                        Text(decisionSession.status.title)
                            .foregroundStyle(decisionSession.status == .running ? .green : .secondary)
                    }
                }
                if let pid = decisionSession.processID {
                    GridRow {
                        Text("Process ID").foregroundStyle(.secondary)
                        Text(String(pid)).monospacedDigit()
                    }
                }
            }
        } feedback: {
            if let error = decisionSession?.error {
                Text(error).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            feedback
        }
    }
}
