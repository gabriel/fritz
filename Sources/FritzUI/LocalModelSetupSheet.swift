import Fritz
import SwiftUI

/// A single-model task uses a content-sized native sheet rather than a configuration page.
struct LocalModelSetupSheet<Feedback: View>: View {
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
        FritzDialog(title, separatesActions: true) {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        Text(model.name).fixedSize(horizontal: false, vertical: true)
                    }
                    let guidance = ModelGuidance.lookup(.adapter(model.category == .llm ? .fritz : .ollaya), modelID: model.id)
                    if let description = guidance.description {
                        GridRow(alignment: .top) {
                            Text("About").foregroundStyle(.secondary)
                            Text(description).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let summary = guidance.reasoningSummary {
                        GridRow {
                            Text(summary).gridCellColumns(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let source = model.downloadSource {
                        GridRow {
                            Text("Download source").foregroundStyle(.secondary)
                            Text(source)
                        }
                    }
                    if state != .installed {
                        GridRow {
                            Text("Download").foregroundStyle(.secondary)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: model.size), countStyle: .file))
                        }
                    }
                    GridRow {
                        Text("Memory").foregroundStyle(.secondary)
                        Text("\(model.memoryGB) GB recommended")
                            .foregroundStyle(memoryGB < model.memoryGB ? .orange : .secondary)
                    }
                    if state != .installed {
                        GridRow {
                            Text("Saving to").foregroundStyle(.secondary).accessibilityHidden(true)
                            ModelStorageDestination(storage: storage)
                                .labelsHidden()
                                .accessibilityElement(children: .contain)
                                .disabled(state.isBusy || isSaving)
                        }
                    }
                    if state == .installed, let installedDirectory {
                        GridRow {
                            Text("Stored in").foregroundStyle(.secondary)
                            Label(NSString(string: installedDirectory.path).abbreviatingWithTildeInPath, systemImage: "folder")
                                .lineLimit(1).truncationMode(.middle).help(installedDirectory.path)
                        }
                    }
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
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                if let quantizedKVCache {
                    Toggle("8-bit Chat KV Cache", isOn: quantizedKVCache)
                        .disabled(state.isBusy || isSaving)
                        .help("Uses an 8-bit cache the next time this model starts in chat.")
                }
                installationFeedback
                if let error = decisionSession?.error {
                    Text(error).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                feedback
                if isSaving {
                    ProgressView().controlSize(.small).accessibilityLabel("Saving model")
                } else if isDownloading {
                    Button("Stop Download", action: stopDownload)
                        .buttonStyle(FritzButtonStyle())
                } else {
                    Button(primaryActionTitle, action: submit)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(FritzButtonStyle(.primary))
                        .disabled(!canSubmit)
                }
            }
            .padding(.horizontal, 24)
        } actions: {
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)
        }
        .accessibilityElement(children: .contain)
        .padding(.top, 12)
        .frame(width: 460)
        .fritzFittedSheet()
    }

    private var title: String {
        if state != .installed { return "Download Model" }
        return decisionSession == nil ? "Use Model" : "Decision Model"
    }

    @ViewBuilder private var installationFeedback: some View {
        switch state {
        case .available, .installed: EmptyView()
        case .checking:
            ProgressView(isDownloading ? "Preparing download…" : "Checking model…").progressViewStyle(.linear)
        case let .downloading(downloaded, total, bytesPerSecond):
            ModelDownloadProgress(downloaded: downloaded, total: total, bytesPerSecond: bytesPerSecond, showsTitle: true)
        case .failed(let message):
            Text(message).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}
