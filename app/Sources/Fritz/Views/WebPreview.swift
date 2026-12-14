import SwiftUI
import WebKit

/// The turn owns the web view. Closing this window only detaches its presentation.
struct ResearchWindow: View {
    let workspace: WorkspaceStore
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if let research = workspace.selectedChat?.research {
                ResearchSurface(browser: research.browser)
                    .id(ObjectIdentifier(research))
                    .allowsHitTesting(false)
            }
        }
        .clipShape(.rect(cornerRadius: FritzWindowStyle.cornerRadius))
        .padding(8)
        .frame(minWidth: 480, minHeight: 360)
        .onChange(of: workspace.selectedChat?.research == nil, initial: true) {
            if workspace.selectedChat?.research == nil { dismissWindow(id: "research") }
        }
    }
}

private struct ResearchSurface: NSViewRepresentable {
    let browser: WKWebView
    func makeNSView(context: Context) -> WKWebView { browser }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

struct WebPreview: View {
    let chat: ChatStore
    let tabs: BrowserTabs
    @Environment(\.openWindow) private var openWindow
    @State private var thumbnail: NSImage?
    @State private var hiddenPage: ObjectIdentifier?

    private var previewTab: BrowserTab? {
        chat.referencedPage.flatMap(tabs.tab(for:)) ?? tabs.selectedTab
    }

    var body: some View {
        if let research = chat.research {
            preview(research.browser, title: "Web Research", window: "research")
                .id(ObjectIdentifier(research))
        } else if let tab = previewTab, let page = tab.page, let url = page.state.url,
                  hiddenPage != ObjectIdentifier(page) {
            preview(page.view, title: url.host ?? "Browser", window: "browser", tab: tab)
                .overlay(alignment: .topTrailing) {
                    Button("Hide Preview", systemImage: "xmark.circle.fill") {
                        hiddenPage = ObjectIdentifier(page)
                    }
                    .labelStyle(.iconOnly)
                    .padding(6)
                }
        }
    }

    private func preview(_ view: NSView, title: String, window: String, tab: BrowserTab? = nil) -> some View {
        Button {
            if let tab { tabs.controller.selectTab(tab.id) }
            openWindow(id: window)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Color(nsColor: .windowBackgroundColor)
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFill()
                    } else {
                        Image(systemName: "globe").font(.title)
                    }
                }
                .frame(width: 176, height: 99, alignment: .top)
                .clipped()
                Label(title, systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.caption).lineLimit(1).padding(7)
            }
            .frame(width: 176, alignment: .leading)
            .background(.regularMaterial)
            .clipShape(.rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(.separator) }
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(title)")
        .task(id: ObjectIdentifier(view)) {
            thumbnail = nil
            while !Task.isCancelled {
                if let web = view as? WKWebView {
                    let config = WKSnapshotConfiguration()
                    config.snapshotWidth = 352
                    let image = try? await web.takeSnapshot(configuration: config)
                    guard !Task.isCancelled else { return }
                    thumbnail = image
                } else if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let image = NSImage(size: view.bounds.size)
                    image.addRepresentation(bitmap)
                    thumbnail = image
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
}
