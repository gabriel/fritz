import FritzChatUI
import SwiftUI
import Textual

struct ConversationView: View {
    let workspace: Workspace
    let chat: Chat
    let showModels: () -> Void
    @FocusState private var focused: Bool
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var scroll = ChatScrollState()
    @State private var scrolling = false

    private var isResponding: Bool { workspace.reply?.chat == chat.id }

    var body: some View {
        VStack(spacing: 0) {
            transcript
            if let reply = workspace.reply, !isResponding {
                FritzButton(action: workspace.showReply) {
                    Label("Responding in \(reply.title)", systemImage: "bubble.left")
                        .lineLimit(1)
                }
                .padding(.top, 6)
            }
            ChatComposer(
                draft: Binding(get: { workspace.history.draft },
                               set: { workspace.editDraft($0, chat: chat.id) }),
                placeholder: "Message Fitz Roy", canSend: workspace.canSend,
                isResponding: isResponding, isFocused: $focused,
                background: FritzWindowStyle.chatInputBackground, cornerRadius: FritzWindowStyle.cornerRadius,
                send: workspace.send, stop: workspace.stop
            ) {
                FritzButton(action: showModels) {
                    HStack(spacing: 5) {
                        Text(chat.model.map(workspace.modelName) ?? "Choose Model")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                }
                .frame(maxWidth: 224, alignment: .trailing)
                .disabled(isResponding)
                .help(chat.model.map(workspace.modelName) ?? "Choose Model")
            }
            .padding(12)
        }
        .defaultFocus($focused, true)
        .task {
            await Task.yield()
            if !Task.isCancelled { focused = true }
        }
        .onExitCommand { if isResponding { workspace.stop() } }
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(workspace.history.turns) { turn in
                    ExchangeView(turn: turn, reply: workspace.reply?.turn == turn.id ? workspace.reply : nil)
                }
                if let error = workspace.currentError {
                    ChatErrorMessage(content: error, onDismiss: workspace.dismissError)
                }
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .padding(24)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(scroll.followsLatest ? .bottom : nil, for: .sizeChanges)
        .scrollPosition($position)
        .onScrollPhaseChange { _, phase in
            scrolling = phase == .interacting || phase == .decelerating
        }
        .onScrollGeometryChange(for: ChatScrollState.Geometry.self) { geometry in
            .init(contentHeight: geometry.contentSize.height, viewportHeight: geometry.containerSize.height,
                  visibleBottom: geometry.visibleRect.maxY)
        } action: { old, new in
            scroll.update(to: new, isUserScrolling: scrolling)
            if scroll.followsLatest && !scrolling &&
                (old.contentHeight != new.contentHeight || old.viewportHeight != new.viewportHeight) {
                position.scrollTo(edge: .bottom)
            }
        }
        .onChange(of: isResponding) { _, active in
            if active { jumpToLatest() }
        }
        .overlay(alignment: .bottom) {
            if !scroll.followsLatest {
                FritzIconButton("Jump to Latest", systemImage: "arrow.down", action: jumpToLatest)
                    .padding(.bottom, 4)
            }
        }
    }

    private func jumpToLatest() {
        scroll = ChatScrollState()
        position.scrollTo(edge: .bottom)
    }
}

private struct ExchangeView: View {
    let turn: Turn
    let reply: Workspace.Reply?

    var body: some View {
        ChatUserMessage(content: turn.prompt)
        if let reply {
            if reply.text.isEmpty {
                HStack {
                    ProgressView().controlSize(.small)
                    if let fraction = reply.loading {
                        Text("Loading model · \(fraction.formatted(.percent.precision(.fractionLength(0))))")
                    } else {
                        Text("Thinking…")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                Text(verbatim: reply.text).chatTextSelection()
            }
        } else {
            if !turn.response.isEmpty {
                ChatReply(copy: {
                    NSPasteboard.general.clearContents()
                    return NSPasteboard.general.setString(turn.response, forType: .string)
                }) {
                    StructuredText(markdown: turn.response)
                        .textual.structuredTextStyle(.gitHub)
                        .textual.textSelection(.enabled)
                        .textual.imageAttachmentLoader(NoAttachments())
                        .textual.emojiAttachmentLoader(NoAttachments())
                        .environment(\.openURL, OpenURLAction { url in
                            ["http", "https"].contains(url.scheme?.lowercased()) ? .systemAction : .discarded
                        })
                }
            }
            switch turn.outcome {
            case .complete: EmptyView()
            case .failed: ChatErrorMessage(content: turn.error ?? "The response failed.")
            case .interrupted: ChatStatusMessage(content: "Response interrupted")
            case .stopped: ChatStatusMessage(content: "Response stopped")
            case .truncated: ChatStatusMessage(content: "Response reached the token limit")
            }
        }
    }
}

// Keep replies offline. Markup cannot load remote images or local files.
private struct NoAttachments: AttachmentLoader {
    func attachment(for url: URL, text: String, environment: ColorEnvironmentValues) async throws -> AnyAttachment {
        throw URLError(.unsupportedURL)
    }
}
