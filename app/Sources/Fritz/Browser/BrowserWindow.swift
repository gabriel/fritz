import Bonsplit
import Fritz
import FritzUI
import SwiftUI

extension Notification.Name {
    static let closeFritzBrowser = Self("closeFritzBrowser")
}

@MainActor @Observable
final class BrowserTabs: @preconcurrency BonsplitDelegate {
    let controller = BonsplitController(configuration: .init(
        allowSplits: false,
        allowCrossPaneTabMove: false,
        autoCloseEmptyPanes: false,
        appearance: .init(tabBarBackground: .clear, showSplitButtons: false)
    ))
    private var pages: [TabID: BrowserTab] = [:]
    private let database: AppDatabase
    private var savedSession = BrowserSession(tabs: [], selectedIndex: nil)
    private var isShuttingDown = false
    private(set) var sessionError: String?

    let sidebar = BrowserSidebar()
    let mentionRegistry = ChatMentionRegistry()
    private static let mentionSource = "Browser"

    var mentionItems: [ChatMentionItem] {
        controller.allTabIds.compactMap { id in
            guard let tab = pages[id], let page = tab.page, let url = page.state.url, isBrowserURL(url),
                  url.user == nil, url.password == nil, page.state.error == nil else { return nil }
            let title = page.state.title.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return ChatMentionItem(id: .init(source: Self.mentionSource, value: tab.referenceID.uuidString),
                                   name: title.isEmpty ? url.host ?? url.absoluteString : String(title.prefix(200)),
                                   kind: .webPage, detail: url.absoluteString)
        }
    }

    func updateMentionRegistry(_ items: [ChatMentionItem]) {
        do { try mentionRegistry.register(source: Self.mentionSource, items: items) }
        catch { assertionFailure("Invalid browser mention catalog: \(error)") }
    }

    func chatScope(_ draft: ChatMentionDraft) -> BrowserToolScope {
        let text = NSMutableString(string: draft.text)
        var references: [ChatMentionItem] = []
        for reference in draft.references.reversed() {
            let item = reference.item
            guard item.kind == .webPage, item.id.source == Self.mentionSource,
                  reference.range.location <= text.length, reference.range.length <= text.length - reference.range.location,
                  text.substring(with: reference.range) == "@" + item.name else { continue }
            text.replaceCharacters(in: reference.range, with: "@\(item.name) (\(item.detail))")
            references.append(item)
        }

        var seen = Set<ChatMentionItem.ID>()
        let tabs = references.reversed().compactMap { item -> BrowserToolScope.Tab? in
            guard let url = URL(string: item.detail), isBrowserURL(url), url.user == nil, url.password == nil,
                  let tab = pages.values.first(where: { $0.referenceID.uuidString == item.id.value }),
                  tab.page?.state.url == url, seen.insert(item.id).inserted else { return nil }
            return .init(id: tab.referenceID.uuidString, title: item.name, url: url)
        }
        return BrowserToolScope(prompt: text as String, tabs: Array(tabs.prefix(4))) { [weak self] id in
            self?.pages.values.first { $0.referenceID.uuidString == id }?.page
        }
    }

    init(database: AppDatabase) {
        self.database = database
        for id in controller.allTabIds { controller.closeTab(id) }
        do {
            savedSession = try database.setting("browserSession") ?? savedSession
            let ids = savedSession.tabs.compactMap { entry -> TabID? in
                guard let id = controller.createTab(title: "New Tab", icon: "globe") else { return nil }
                pages[id] = BrowserTab(id: id, restoring: entry)
                return id
            }
            if let index = savedSession.selectedIndex, ids.indices.contains(index) {
                controller.selectTab(ids[index])
            }
            updateTitles()
        } catch {
            sessionError = "Could not restore browser tabs: \(error.localizedDescription)"
        }
        controller.delegate = self
    }

    var session: BrowserSession {
        let ids = controller.allTabIds
        return BrowserSession(tabs: ids.compactMap { pages[$0]?.sessionEntry },
                              selectedIndex: selectedTab.flatMap { ids.firstIndex(of: $0.id) })
    }

    func saveSession() {
        guard !isShuttingDown else { return }
        let session = session
        guard session != savedSession else { return }
        do {
            try database.set(session, for: "browserSession")
            savedSession = session
            sessionError = nil
        } catch {
            sessionError = "Could not save browser tabs: \(error.localizedDescription)"
        }
    }

    var selectedTab: BrowserTab? {
        guard let pane = controller.focusedPaneId,
              let tab = controller.selectedTab(inPane: pane) else { return nil }
        return pages[tab.id]
    }

    var titles: [String] {
        controller.allTabIds.map { title(for: $0) }
    }

    func updateTitles() {
        for id in controller.allTabIds {
            let title = title(for: id)
            if controller.tab(id)?.title != title { controller.updateTab(id, title: title) }
        }
    }

    private func title(for id: TabID) -> String {
        guard let entry = pages[id]?.sessionEntry else { return "New Tab" }
        return entry.title.isEmpty ? entry.url?.host ?? "New Tab" : entry.title
    }

    func tab(for page: BrowserPage) -> BrowserTab? {
        pages.values.first { $0.page === page }
    }

    func newTab() {
        guard !isShuttingDown, let id = controller.createTab(title: "New Tab", icon: "globe") else { return }
        let tab = BrowserTab(id: id, restoring: .init())
        tab.activate()
        pages[id] = tab
    }

    func closeTab(_ id: TabID) {
        controller.closeTab(id)
    }

    func closeOtherTabs(keeping id: TabID) {
        controller.selectTab(id)
        for other in controller.allTabIds where other != id { controller.closeTab(other) }
    }

    func closeTabsToRight(of id: TabID) {
        let ids = controller.allTabIds
        guard let index = ids.firstIndex(of: id) else { return }
        for other in ids.dropFirst(index + 1) { controller.closeTab(other) }
    }

    func hasTabsToRight(of id: TabID) -> Bool {
        guard let index = controller.allTabIds.firstIndex(of: id) else { return false }
        return index + 1 < controller.allTabIds.count
    }

    func shutDown() {
        saveSession()
        isShuttingDown = true
        for id in controller.allTabIds { controller.closeTab(id) }
    }

    func splitTabBar(_ controller: BonsplitController, didCloseTab id: TabID, fromPane pane: PaneID) {
        guard let tab = pages.removeValue(forKey: id) else { return }
        tab.page?.close()
    }
}

/// The browser borrows only the space the window actually gained. At the
/// screen edge (or in full screen) its remaining width overlays the workspace.
@MainActor @Observable
final class BrowserSidebar {
    private(set) var isPresented = false
    fileprivate(set) var reservedWidth: CGFloat = 0
    @ObservationIgnored fileprivate weak var host: BrowserWindowHost?

    var panelWidth: CGFloat { max(320, reservedWidth) }

    func toggle() {
        isPresented.toggle()
        host?.resizeWindow()
    }

    func show() {
        if !isPresented { toggle() }
    }
}

struct BrowserWorkspace<Content: View>: View {
    let tabs: BrowserTabs
    @ViewBuilder let content: () -> Content
    private var sidebar: BrowserSidebar { tabs.sidebar }

    var body: some View {
        GeometryReader { geometry in
            content()
                .frame(width: max(ChatLayout.minimumWindowWidth, geometry.size.width - sidebar.reservedWidth),
                       height: geometry.size.height)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    if sidebar.isPresented {
                        BrowserPanel(tabs: tabs)
                            .clipShape(.rect(cornerRadius: FritzWindowStyle.cornerRadius))
                            .padding([.horizontal, .bottom], 8)
                            .frame(width: sidebar.panelWidth)
                            .background(FritzWindowStyle.workspaceBackground)
                            .onChange(of: tabs.selectedTab?.id, initial: true) { tabs.selectedTab?.activate() }
                    }
                }
        }
        .frame(minWidth: ChatLayout.minimumWindowWidth, minHeight: 440)
        .background(BrowserWindowAnchor(sidebar: sidebar))
        .onChange(of: tabs.session) { tabs.saveSession() }
    }
}

private struct BrowserWindowAnchor: NSViewRepresentable {
    let sidebar: BrowserSidebar

    func makeNSView(context: Context) -> BrowserWindowHost { BrowserWindowHost() }

    func updateNSView(_ view: BrowserWindowHost, context: Context) {
        view.sidebar = sidebar
    }

    static func dismantleNSView(_ view: BrowserWindowHost, coordinator: ()) {
        view.sidebar = nil
    }
}

/// Window expansion belongs to the attached window, even when the same tabs
/// outlive a closed workspace or Show Browser runs before the window opens.
private final class BrowserWindowHost: NSView {
    private weak var attachedWindow: NSWindow?
    private var expansion: CGFloat = 0
    weak var sidebar: BrowserSidebar? {
        didSet {
            guard oldValue !== sidebar else { return }
            if oldValue?.host === self { oldValue?.host = nil }
            attach()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attach()
    }

    private func attach() {
        NotificationCenter.default.removeObserver(self)
        guard let sidebar, let window else {
            if sidebar?.host === self { sidebar?.host = nil }
            return
        }
        if attachedWindow !== window {
            expansion = 0
            attachedWindow = window
        }
        sidebar.host = self
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(fullScreenChanged),
                                                   name: name, object: window)
        }
        // Wait for the scene to finish installing its initial frame.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, self.window === window else { return }
            self.resizeWindow()
        }
    }

    @objc private func fullScreenChanged(_ notification: Notification) {
        resizeWindow()
    }

    func resizeWindow() {
        guard let sidebar, sidebar.host === self, let window else { return }
        // Preserve the windowed expansion until AppKit restores its frame on exit.
        if window.styleMask.contains(.fullScreen) {
            sidebar.reservedWidth = 0
            return
        }
        let frame = window.frame
        var target = frame
        if sidebar.isPresented {
            if expansion == 0, let screen = window.screen ?? NSScreen.main {
                target.size.width += min(520, max(0, screen.visibleFrame.maxX - frame.maxX))
                if target != frame { window.setFrame(target, display: false) }
                expansion = max(0, window.frame.width - frame.width)
            }
        } else if expansion > 0 {
            target.size.width = max(ChatLayout.minimumWindowWidth, frame.width - expansion)
            if target != frame { window.setFrame(target, display: false) }
            expansion = 0
        }
        sidebar.reservedWidth = expansion
    }
}

struct BrowserPanel: View {
    let tabs: BrowserTabs
    @State private var dataActions = BrowserDataActions()
    @State private var importing = false
    @State private var filling = false
    @State private var fillPage: BrowserPage?
    @FocusState private var addressFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedTab: BrowserTab? {
        tabs.selectedTab
    }

    var body: some View {
        VStack(spacing: 0) {
            if let error = tabs.sessionError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            if let tab = selectedTab {
                tabBar
                if let page = tab.page {
                    pageContent(tab, page: page)
                }
            } else {
                Button("New Tab", action: newTab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: BonsplitTabStyle.selectedBackground))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusedSceneValue(\.browserActions, BrowserActions(
            newTab: newTab, closeTab: closeSelectedTab, focusAddress: { addressFocused = true },
            reload: { selectedTab?.page?.reload() },
            previousTab: tabs.controller.selectPreviousTab,
            nextTab: tabs.controller.selectNextTab,
            importData: {
                guard !importing, !filling, !dataActions.busy else { return }
                dataActions.discover()
                importing = true
            },
            fillPassword: {
                guard !importing, !filling, !dataActions.busy else { return }
                if let page = selectedTab?.page {
                    fillPage = page
                    dataActions.loadAccounts(page: page)
                    filling = true
                }
            }
        ))
        .sheet(isPresented: $importing) { BrowserImportSheet(actions: dataActions) }
        .sheet(isPresented: $filling) {
            if let fillPage { BrowserPasswordSheet(actions: dataActions, page: fillPage) }
        }
        .onChange(of: tabs.titles, initial: true) { tabs.updateTitles() }
        .onChange(of: selectedTab?.id) {
            addressFocused = selectedTab?.sessionEntry.url == nil
        }
        .onDisappear { dataActions.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: .closeFritzBrowser)) { _ in
            dataActions.cancel()
        }
    }

    private func pageContent(_ tab: BrowserTab, page: BrowserPage) -> some View {
        VStack(spacing: 0) {
            navigationBar(tab, page: page)
            if let error = page.state.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            BrowserSurface(page: page).id(tab.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if page.state.url == nil {
                        Color(nsColor: BonsplitTabStyle.selectedBackground)
                            .allowsHitTesting(false)
                    }
                }
        }
        .background(Color(nsColor: BonsplitTabStyle.selectedBackground))
        .clipShape(.rect(bottomLeadingRadius: FritzWindowStyle.cornerRadius,
                         bottomTrailingRadius: FritzWindowStyle.cornerRadius))
    }

    private var tabBar: some View {
        BonsplitTabBar(controller: tabs.controller, createTab: newTab) { tab, _ in
            Button("Close Tab") { tabs.closeTab(tab.id) }
            Button("Close Other Tabs") { tabs.closeOtherTabs(keeping: tab.id) }
                .disabled(tabs.controller.allTabIds.count < 2)
            Button("Close Tabs to the Right") { tabs.closeTabsToRight(of: tab.id) }
                .disabled(!tabs.hasTabsToRight(of: tab.id))
        }
    }

    private func navigationBar(_ tab: BrowserTab, page: BrowserPage) -> some View {
        @Bindable var tab = tab
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    navigationButton("Back", "chevron.left", action: page.goBack)
                        .disabled(!page.state.canGoBack)
                    navigationButton("Forward", "chevron.right", action: page.goForward)
                        .disabled(!page.state.canGoForward)
                }
                .frame(height: 30)
                .modifier(BrowserControlSurface())

                Button {
                    if page.state.isLoading { page.stop() }
                    else { page.reload() }
                } label: {
                    Image(systemName: page.state.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .modifier(BrowserControlSurface())
                .disabled(!page.state.isLoading && page.state.url == nil)
                .accessibilityLabel(page.state.isLoading ? "Stop Loading" : "Reload Page")
                .help(page.state.isLoading ? "Stop Loading" : "Reload Page")
            }
            .foregroundStyle(.primary)
            .modifier(FritzGlassControlGroup())
            TextField("Website", text: $tab.address)
                .textFieldStyle(.plain)
                .font(.callout)
                .lineLimit(1)
                .autocorrectionDisabled()
                .accessibilityLabel("Address")
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
                .background(Color(nsColor: .textBackgroundColor), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(addressFocused ? Color.accentColor : Color.primary.opacity(0.14),
                                      lineWidth: addressFocused ? 2 : 0.5)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .bottom) {
                    if page.state.isLoading && page.state.error == nil {
                        Group {
                            if reduceMotion {
                                Capsule().fill(Color.accentColor.opacity(0.5))
                            } else {
                                ProgressView()
                                    .progressViewStyle(.linear)
                                    .controlSize(.mini)
                                    .frame(maxHeight: .infinity)
                            }
                        }
                        .frame(height: 2)
                        .clipped()
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .focused($addressFocused)
                .onSubmit {
                    if tab.openAddress() { addressFocused = false }
                }
        }
        .padding(6)
        .onChange(of: page.state.url, initial: true) {
            if !addressFocused, let url = page.state.url { tab.address = url.absoluteString }
        }
        .onChange(of: addressFocused) {
            if !addressFocused, let url = page.state.url { tab.address = url.absoluteString }
        }
        .onChange(of: tab.id) {
            if !addressFocused, let url = page.state.url { tab.address = url.absoluteString }
        }
    }

    private func navigationButton(_ title: String, _ icon: String,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.callout.weight(.medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    private func newTab() {
        tabs.newTab()
        addressFocused = true
    }

    private func closeSelectedTab() {
        if let tab = selectedTab { tabs.closeTab(tab.id) }
    }

}

private struct BrowserSurface: NSViewRepresentable {
    let page: BrowserPage

    func makeNSView(context: Context) -> NSView {
        #if FRITZ_CHROMIUM
        page.view
        #else
        WebKitTabSurface(page: page)
        #endif
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct BrowserControlSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content
                .background {
                    if reduceTransparency {
                        Capsule().fill(Color(nsColor: .controlBackgroundColor))
                    } else {
                        Capsule().fill(.thinMaterial)
                    }
                }
                .overlay {
                    Capsule().stroke(Color.primary.opacity(0.14), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
        }
    }
}

struct BrowserActions {
    let newTab: () -> Void
    let closeTab: () -> Void
    let focusAddress: () -> Void
    let reload: () -> Void
    let previousTab: () -> Void
    let nextTab: () -> Void
    let importData: () -> Void
    let fillPassword: () -> Void
}

extension FocusedValues {
    @Entry var browserActions: BrowserActions?
}

struct BrowserCommands: Commands {
    let sidebar: BrowserSidebar
    let showBrowser: () -> Void
    @FocusedValue(\.browserActions) private var browser

    var body: some Commands {
        CommandMenu("Browser") {
            Button(browser == nil ? "Show Browser" : "Hide Browser") {
                if browser == nil { showBrowser() } else { sidebar.toggle() }
            }
            .keyboardShortcut("2")
            Divider()
            Button("New Tab") { browser?.newTab() }
                .keyboardShortcut("t")
                .disabled(browser == nil)
            Button("Close Tab") { browser?.closeTab() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(browser == nil)
            Divider()
            Button("Previous Tab") { browser?.previousTab() }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(browser == nil)
            Button("Next Tab") { browser?.nextTab() }
                .keyboardShortcut(.tab, modifiers: [.control])
                .disabled(browser == nil)
            Divider()
            Button("Import Cookies and Passwords…") { browser?.importData() }
                .disabled(browser == nil)
            Button("Fill Password…") { browser?.fillPassword() }
                .disabled(browser == nil)
            Divider()
            Button("Focus Address") { browser?.focusAddress() }
                .keyboardShortcut("l")
                .disabled(browser == nil)
            Button("Reload Page") { browser?.reload() }
                .keyboardShortcut("r")
                .disabled(browser == nil)
        }
    }
}


/// Capabilities for one sent message. Resolve the tab on every call so closing it
/// revokes access even while another conversation or tab is selected.
@MainActor
struct BrowserToolScope {
    struct Tab: Codable {
        let id: String
        let title: String
        let url: URL
    }

    let prompt: String
    let tabs: [Tab]
    var observationOnly = false
    let page: (String) -> BrowserPage?
    private let session = UUID().uuidString

    var descriptors: [[String: Any]] {
        tabs.map { ["id": $0.id, "title": $0.title, "url": $0.url.absoluteString, "nativeObservation": true, "observationOnly": observationOnly] }
    }

    func execute(_ event: AgentEvent, onUse: (BrowserPage) -> Void = { _ in }) async -> [String: Any] {
        guard let action = event.name.flatMap(BrowserPageAction.init(rawValue:)),
              !observationOnly || action == .read,
              let details = event.details,
              let arguments = (try? JSONSerialization.jsonObject(with: Data(details.utf8))) as? [String: Any],
              let id = arguments["tab"] as? String,
              let tab = tabs.first(where: { $0.id == id }), let browser = page(id) else {
            return ["error": "The referenced browser tab is unavailable. Mention an open tab in a new message."]
        }
        let element = arguments["element"] as? String ?? ""
        let value = arguments["value"] as? String
        guard action == .read || action == .inspect || (!element.isEmpty && element.utf8.count <= 80),
              action != .fill || (value?.utf16.count ?? Int.max) <= 4_000 else {
            return ["error": "Use an element ID from the latest inspection and a text value of up to 4,000 characters."]
        }
        onUse(browser)
        let result = await browser.runTool(action, origin: tab.url, session: session, element: element, value: value ?? "")
        guard page(id) === browser else { return ["error": "The referenced tab was closed."] }
        return result
    }
}
