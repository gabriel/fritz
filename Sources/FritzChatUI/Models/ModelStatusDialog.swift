import SwiftUI

public struct ModelStatusDialog<Details: View>: View {
    @Environment(\.dismiss) private var dismiss
    private let name: String
    private let source: String?
    private let status: String
    private let installedURL: URL?
    private let error: String?
    private let isActive: Bool
    private let canToggle: Bool
    private let toggle: () -> Void
    private let details: Details

    public init(name: String, source: String?, status: String, installedURL: URL?, error: String? = nil,
                isActive: Bool, canToggle: Bool, toggle: @escaping () -> Void,
                @ViewBuilder details: () -> Details = { EmptyView() }) {
        self.name = name
        self.source = source
        self.status = status
        self.installedURL = installedURL
        self.error = error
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

public extension View {
    /// Retain the host's specific retry target alongside the warning.
    func localModelMemoryWarning<Warning>(
        _ warning: Binding<Warning?>, message: KeyPath<Warning, String>, canUse8BitKVCache: KeyPath<Warning, Bool>,
        retry: @escaping (Warning, Bool) -> Void
    ) -> some View {
        alert("Low Memory for Local Model", isPresented: Binding(
            get: { warning.wrappedValue != nil },
            set: { if !$0 { warning.wrappedValue = nil } }
        ), presenting: warning.wrappedValue) { item in
            if item[keyPath: canUse8BitKVCache] {
                Button("Use 8-bit KV Cache") { retry(item, true) }
            }
            Button("Load Anyway") { retry(item, false) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item[keyPath: message])
        }
    }
}
