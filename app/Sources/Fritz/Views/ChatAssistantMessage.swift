import Fritz
import FritzUI
import SwiftUI
import Textual

struct ChatAssistantMessage: View {
    let content: String
    let usage: ChatResponseUsageSummary?
    let isStreaming: Bool
    let hasMoreBody: Bool
    let allowsActions: Bool
    let addFollowUp: (String) -> Void
    @Environment(\.chatIsVisualEffectCopy) private var isVisualEffectCopy

    var body: some View {
        let sections = OpenUIResponse.sections(in: content, isStreaming: isStreaming || hasMoreBody)
        FritzUI.ChatAssistantMessage(copy: { ChatResponseClipboard.copy(content) }, usage: usage) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(sections.indices, id: \.self) { index in
                    switch sections[index] {
                    case .markdown(let text):
                        markdown(text)
                    case .interface(let source, let program, let isPending):
                        if let root = program.root(), let component = OpenUIComponent(root) {
                            OpenUIComponentView(component: component, allowsActions: allowsActions && !isPending,
                                                addFollowUp: addFollowUp)
                        } else if isPending && isStreaming {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel("Preparing interactive response")
                        } else {
                            markdown(source)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func markdown(_ text: Substring) -> some View {
        let view = StructuredText(markdown: String(text)).textual.structuredTextStyle(.gitHub)
        if isVisualEffectCopy {
            view.textual.textSelection(.disabled)
        } else {
            view.textual.textSelection(.enabled)
        }
    }
}
