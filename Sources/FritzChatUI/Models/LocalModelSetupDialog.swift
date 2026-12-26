import FritzChatCore
import SwiftUI

public struct ModelDirectoryLabel: View {
    private let directory: URL
    public init(_ directory: URL) { self.directory = directory }
    public var body: some View {
        Label((directory.path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
            .lineLimit(1).truncationMode(.middle).help(directory.path)
    }
}

/// The same setup, progress, error and use flow for any in-process model host.
public struct LocalModelSetupDialog<Destination: View, StorageAction: View, Status: View, Feedback: View>: View {
    private let model: any LocalModelMetadata
    private let guidance: ModelGuidance
    private let state: LocalModelInstallState
    private let memoryGB: Int
    private let installedDirectory: URL?
    private let quantizedKVCache: Binding<Bool>?
    private let installedTitle: String
    private let primaryActionTitle: String
    private let canSubmit: Bool
    private let isSaving: Bool
    private let isDownloading: Bool
    private let close: () -> Void
    private let stopDownload: () -> Void
    private let submit: () -> Void
    private let destination: Destination
    private let storageAction: StorageAction
    private let status: Status
    private let feedback: Feedback

    public init(model: any LocalModelMetadata, guidance: ModelGuidance, state: LocalModelInstallState,
                memoryGB: Int = LocalModelHardware.current.memoryGB, installedDirectory: URL?,
                quantizedKVCache: Binding<Bool>? = nil, installedTitle: String = "Use Model",
                primaryActionTitle: String, canSubmit: Bool, isSaving: Bool = false, isDownloading: Bool,
                close: @escaping () -> Void, stopDownload: @escaping () -> Void, submit: @escaping () -> Void,
                @ViewBuilder destination: () -> Destination,
                @ViewBuilder storageAction: () -> StorageAction = { EmptyView() },
                @ViewBuilder status: () -> Status = { EmptyView() },
                @ViewBuilder feedback: () -> Feedback = { EmptyView() }) {
        self.model = model
        self.guidance = guidance
        self.state = state
        self.memoryGB = memoryGB
        self.installedDirectory = installedDirectory
        self.quantizedKVCache = quantizedKVCache
        self.installedTitle = installedTitle
        self.primaryActionTitle = primaryActionTitle
        self.canSubmit = canSubmit
        self.isSaving = isSaving
        self.isDownloading = isDownloading
        self.close = close
        self.stopDownload = stopDownload
        self.submit = submit
        self.destination = destination()
        self.storageAction = storageAction()
        self.status = status()
        self.feedback = feedback()
    }

    public var body: some View {
        let title = state == .installed ? installedTitle : "Download Model"
        return FritzDialog(title, separatesActions: true) {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        Text(model.name).fixedSize(horizontal: false, vertical: true)
                    }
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
                    if let verifications = model.hardwareVerifications, !verifications.isEmpty {
                        GridRow(alignment: .top) {
                            Text("Verified on").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(verifications.indices, id: \.self) { index in
                                    let result = verifications[index]
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(result.hardware)
                                        Text(result.details).font(.caption).monospacedDigit()
                                    }
                                }
                                Text("Other apps affect available memory.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if state != .installed {
                        GridRow {
                            Text("Saving to").foregroundStyle(.secondary)
                            destination
                        }
                    }
                    if state == .installed, let installedDirectory {
                        GridRow {
                            Text("Stored in").foregroundStyle(.secondary)
                            ModelDirectoryLabel(installedDirectory)
                        }
                    }
                    status
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                if let quantizedKVCache {
                    Toggle("8-bit Chat KV Cache", isOn: quantizedKVCache)
                        .disabled(state.isBusy || isSaving)
                        .help("Off lets chat choose the cache automatically. On requests 8-bit for every load of this model.")
                }
                installationFeedback
                feedback
            }
            .padding(.horizontal, 24)
        } actions: {
            if state != .installed {
                storageAction
                    .disabled(state.isBusy || isSaving)
            }
            Spacer(minLength: 0)
            FritzButton("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)
            if isSaving {
                ProgressView().controlSize(.small).accessibilityLabel("Saving model")
            } else if isDownloading {
                FritzButton("Stop Download", action: stopDownload)
            } else {
                FritzButton(isPrimary: true, action: submit) { Text(primaryActionTitle) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
        .accessibilityElement(children: .contain)
        .padding(.top, 12)
        .frame(width: 460)
        .fritzFittedSheet()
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
