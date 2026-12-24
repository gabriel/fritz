import SwiftUI
import Textual

/// Both hosts render the same selectable Markdown. An offline host can deny
/// attachment loads, including local file URLs, without changing the layout.
public struct ChatMarkdown: View {
    private let text: String
    private let selectable: Bool
    private let allowsAttachments: Bool

    public init(_ text: String, selectable: Bool = true, allowsAttachments: Bool = true) {
        self.text = text
        self.selectable = selectable
        self.allowsAttachments = allowsAttachments
    }

    public var body: some View {
        if allowsAttachments {
            markdown
        } else {
            markdown
                .textual.imageAttachmentLoader(NoAttachments())
                .textual.emojiAttachmentLoader(NoAttachments())
                .environment(\.openURL, OpenURLAction { url in
                    ["http", "https"].contains(url.scheme?.lowercased()) ? .systemAction : .discarded
                })
        }
    }

    @ViewBuilder private var markdown: some View {
        let view = StructuredText(markdown: text).textual.structuredTextStyle(.gitHub)
        if selectable { view.textual.textSelection(.enabled) }
        else { view.textual.textSelection(.disabled) }
    }
}

private struct NoAttachments: AttachmentLoader {
    func attachment(for url: URL, text: String, environment: ColorEnvironmentValues) async throws -> AnyAttachment {
        throw URLError(.unsupportedURL)
    }
}
