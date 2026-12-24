import Fritz
import SwiftUI

public struct ChatAssistantMessage<Content: View>: View {
    private let copy: @MainActor () async -> Bool
    private let usage: ChatResponseUsageSummary?
    private let content: () -> Content

    public init(copy: @escaping () -> Bool, usage: ChatResponseUsageSummary? = nil,
                @ViewBuilder content: @escaping () -> Content) {
        self.init(copyAsync: { copy() }, usage: usage, content: content)
    }

    public init(copyAsync: @escaping @MainActor () async -> Bool, usage: ChatResponseUsageSummary? = nil,
                @ViewBuilder content: @escaping () -> Content) {
        self.copy = copyAsync
        self.usage = usage
        self.content = content
    }

    public var body: some View {
        ChatReply(copy: copy, content: content) {
            if let usage { ChatResponseUsageButton(summary: usage) }
        }
    }
}
