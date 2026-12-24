import SwiftUI

/// The host can restore a particular row after loading an older page.
@Observable @MainActor
public final class ChatTranscript {
    public var position: ScrollPosition
    public var scroll = ChatScrollState()
    public fileprivate(set) var viewportHeight: CGFloat = 0
    fileprivate var isScrolling = false

    public init<ID: Hashable & Sendable>(idType: ID.Type) {
        position = ScrollPosition(idType: idType, edge: .bottom)
    }

    public func followLatest() {
        guard scroll.followsLatest, !isScrolling else { return }
        position.scrollTo(edge: .bottom)
    }
}

/// Shared reading position, transcript layout, jump control and floating composer.
/// Hosts supply their message rows and, when applicable, page in more history.
public struct ChatConversation<Rows: View, Composer: View>: View {
    @Bindable private var transcript: ChatTranscript
    @State private var composerHeight: CGFloat = 0
    private let ready: Bool
    private let isResponding: Bool
    private let hasNewer: Bool
    private let loadOlder: (() -> Void)?
    private let loadLatest: @MainActor () async -> Void
    private let rows: () -> Rows
    private let composer: () -> Composer

    public init(transcript: ChatTranscript, ready: Bool = true, isResponding: Bool,
                hasNewer: Bool = false, loadOlder: (() -> Void)? = nil,
                loadLatest: @escaping @MainActor () async -> Void = {},
                @ViewBuilder rows: @escaping () -> Rows,
                @ViewBuilder composer: @escaping () -> Composer) {
        self.transcript = transcript
        self.ready = ready
        self.isResponding = isResponding
        self.hasNewer = hasNewer
        self.loadOlder = loadOlder
        self.loadLatest = loadLatest
        self.rows = rows
        self.composer = composer
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            // Restore the rows before mounting the scroll view so the initial
            // bottom anchor positions the Markdown and selection views together.
            if ready { scroller }
            VStack(alignment: .trailing, spacing: 8, content: composer)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
                .padding(.horizontal, 6)
                .padding(.top, 12)
                .padding(.bottom, 6)
        }
        .background(Color(nsColor: FritzWindowStyle.workspaceBackgroundNSColor))
    }

    private var scroller: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ChatLayout.transcriptSpacing) {
                rows()
                Color.clear.frame(height: max(1, composerHeight + 8))
            }
            .scrollTargetLayout()
            .frame(maxWidth: ChatLayout.contentMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, ChatLayout.horizontalPadding)
            .padding(.top, 28)
        }
        // AppKit draws the scrollbar thumb 3 points inside its trailing edge.
        .contentMargins(.trailing, -3, for: .scrollIndicators)
        .contentMargins(.bottom, FritzWindowStyle.cornerRadius, for: .scrollIndicators)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(transcript.scroll.followsLatest ? .bottom : nil, for: .sizeChanges)
        .scrollPosition($transcript.position)
        .onChange(of: composerHeight) { _, _ in followLatest() }
        .onChange(of: isResponding) { _, responding in
            if responding { transcript.scroll = ChatScrollState() }
            followLatest()
        }
        .onScrollPhaseChange { _, phase in
            transcript.isScrolling = phase == .interacting || phase == .decelerating
        }
        .onScrollGeometryChange(for: ChatScrollState.Geometry.self) { geometry in
            .init(contentHeight: geometry.contentSize.height, viewportHeight: geometry.containerSize.height,
                  visibleBottom: geometry.visibleRect.maxY)
        } action: { old, new in
            transcript.viewportHeight = new.viewportHeight
            if !hasNewer { transcript.scroll.update(to: new, isUserScrolling: transcript.isScrolling) }
            if transcript.isScrolling && new.visibleBottom < new.viewportHeight + 96 { loadOlder?() }
            if old.contentHeight != new.contentHeight || old.viewportHeight != new.viewportHeight { followLatest() }
        }
        .overlay(alignment: .bottom) {
            if !transcript.scroll.followsLatest {
                FritzButton {
                    Task {
                        await loadLatest()
                        transcript.scroll = ChatScrollState()
                        transcript.position.scrollTo(edge: .bottom)
                    }
                } label: {
                    Label("Jump", systemImage: "arrow.down")
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(.primary)
                        .contentShape(Capsule())
                }
                .padding(.bottom, composerHeight + 24)
            }
        }
    }

    private func followLatest() {
        if !hasNewer { transcript.followLatest() }
    }
}
