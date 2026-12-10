import Fritz
import SwiftUI

public struct ChatAssistantMessage<Content: View>: View {
    private let copy: @MainActor () async -> Bool
    private let usage: ChatResponseUsageSummary?
    private let saveToInbox: (() -> Void)?
    private let content: () -> Content

    public init(copy: @escaping () -> Bool, usage: ChatResponseUsageSummary? = nil,
                saveToInbox: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(copyAsync: { copy() }, usage: usage, saveToInbox: saveToInbox, content: content)
    }

    public init(copyAsync: @escaping @MainActor () async -> Bool, usage: ChatResponseUsageSummary? = nil,
                saveToInbox: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.copy = copyAsync
        self.usage = usage
        self.content = content
        self.saveToInbox = saveToInbox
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
                if let usage { ChatResponseUsageButton(summary: usage) }
                if let saveToInbox { SaveToInboxButton(action: saveToInbox) }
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
