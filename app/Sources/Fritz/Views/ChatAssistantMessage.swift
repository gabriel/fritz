import Fritz
import FritzUI
import OpenUI
import SwiftUI
import Textual

struct ChatAssistantMessage: View {
    let content: String
    let usage: ChatResponseUsageSummary?
    let isStreaming: Bool
    let hasMoreBody: Bool
    let isOpenUIEnabled: Bool
    let allowsActions: Bool
    let copy: @MainActor () async -> Bool
    let saveToInbox: (() -> Void)?
    let addFollowUp: (String) -> Void
    @Environment(\.chatIsVisualEffectCopy) private var isVisualEffectCopy
    @Environment(\.openURL) private var openURL

    var body: some View {
        FritzUI.ChatAssistantMessage(copyAsync: copy, usage: usage, saveToInbox: saveToInbox) {
            if isOpenUIEnabled {
                OpenUIResponseView(
                    content, isStreaming: isStreaming, isTruncated: hasMoreBody,
                    allowsActions: allowsActions, isDecorative: isVisualEffectCopy,
                    onAction: handleOpenUIAction, fallback: markdown
                )
            } else {
                markdown(content)
            }
        }
    }

    private func handleOpenUIAction(_ action: OpenUIAction) {
        switch action {
        case .followUp(let message, let fields):
            let values = fields.map { field in
                let separator = field.label.hasSuffix(":") ? " " : ": "
                return field.label + separator + field.value
            }
            let draft = values.isEmpty ? message : ([message, ""] + values).joined(separator: "\n")
            addFollowUp(draft)
        case .openURL(let url):
            openURL(url)
        }
    }

    @ViewBuilder
    private func markdown(_ text: String) -> some View {
        let view = StructuredText(markdown: text).textual.structuredTextStyle(.gitHub)
        if isVisualEffectCopy {
            view.textual.textSelection(.disabled)
        } else {
            view.textual.textSelection(.enabled)
        }
    }
}
