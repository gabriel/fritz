import SwiftUI

public struct ModelStatusDialog<Details: View>: View {
    @Environment(\.dismiss) private var dismiss
    private let name: String
    private let source: String?
    private let status: String
    private let installedURL: URL?
    private let error: String?
    private let chatModel: LocalModelStatus?
    private let isActive: Bool
    private let canToggle: Bool
    private let toggle: () -> Void
    private let details: Details

    public init(name: String, source: String?, status: String, installedURL: URL?, error: String? = nil,
                chatModel: LocalModelStatus? = nil, isActive: Bool, canToggle: Bool, toggle: @escaping () -> Void,
                @ViewBuilder details: () -> Details = { EmptyView() }) {
        self.name = name
        self.source = source
        self.status = status
        self.installedURL = installedURL
        self.error = error
        self.chatModel = chatModel
        self.isActive = isActive
        self.canToggle = canToggle
        self.toggle = toggle
        self.details = details()
    }

    public var body: some View {
        FritzDialog("Model Status", separatesActions: true) {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        Text(name).fixedSize(horizontal: false, vertical: true)
                    }
                    if let source {
                        GridRow {
                            Text("Download source").foregroundStyle(.secondary)
                            Text(source)
                        }
                    }
                    GridRow {
                        Text("Status").foregroundStyle(.secondary)
                        Text(status)
                    }
                    if let memory = chatModel?.memory {
                        GridRow {
                            Text("KV cache").foregroundStyle(.secondary)
                            Text(memory.quantized ? "8-bit" : "Standard")
                        }
                    }
                    if let timing = chatModel?.lastTiming, let usage = chatModel?.lastUsage, timing.elapsed > 0 {
                        if let first = timing.firstText {
                            GridRow {
                                Text("First text").foregroundStyle(.secondary)
                                Text("\(first, format: .number.precision(.fractionLength(2))) s")
                                    .help("Time to the first visible text, including prompt processing and reasoning.")
                            }
                        }
                        GridRow {
                            Text("Last reply").foregroundStyle(.secondary)
                            let rate = Double(usage.outputTokens) / timing.elapsed
                            Text("\(rate, format: .number.precision(.fractionLength(1))) tokens/s")
                                .help("Output tokens per second including prompt processing and reasoning. Excludes model loading.")
                        }
                    }
                    details
                    if let url = installedURL {
                        GridRow {
                            Text("Installed at").foregroundStyle(.secondary)
                            Text((url.path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle).help(url.path).textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let error {
                    Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 24)
        } actions: {
            if let url = installedURL {
                Button("Open in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button(isActive ? "Stop" : "Start", action: toggle)
                .disabled(!canToggle)
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.top, 12)
        .frame(width: 460)
        .fritzFittedSheet()
    }
}
