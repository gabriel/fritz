import SwiftUI

/// A selectable reply with the shared copy action and optional host controls.
public struct ChatReply<Content: View, Actions: View>: View {
    private let copy: @MainActor () async -> Bool
    private let content: () -> Content
    private let actions: () -> Actions

    public init(copy: @escaping @MainActor () async -> Bool,
                @ViewBuilder content: @escaping () -> Content,
                @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.copy = copy
        self.content = content
        self.actions = actions
    }

    @State private var isCopied = false
    @State private var copyTask: Task<Void, Never>?

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Button(
                    isCopied ? "Copied" : "Copy response",
                    systemImage: isCopied ? "checkmark" : "doc.on.doc",
                    action: copyResponse
                )
                .modifier(FritzPanelIconControl(isEmphasized: isCopied))
                .help(isCopied ? "Copied" : "Copy response")
                .accessibilityInputLabels(["Copy response"])
                actions()
            }
        }
        .onDisappear(perform: cancelCopyTask)
    }

    private func copyResponse() {
        cancelCopyTask()
        copyTask = Task { @MainActor in
            defer { if !Task.isCancelled { copyTask = nil } }
            guard !Task.isCancelled, await copy(), !Task.isCancelled else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            isCopied = false
        }
    }

    private func cancelCopyTask() {
        copyTask?.cancel()
        copyTask = nil
        isCopied = false
    }
}
