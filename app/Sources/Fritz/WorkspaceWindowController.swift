import AppKit
import FritzUI
import SwiftUI

/// The SwiftUI menus outlive the workspace. Only its key window can supply
/// targets for commands that operate on the visible panes.
@MainActor @Observable
final class WorkspaceWindowActions {
    var isOpen = false
    var isKey = false
    var browser: BrowserActions?
    @ObservationIgnored weak var split: NSSplitViewController?

    func toggleSidebar() {
        split?.toggleSidebar(nil)
    }
}

/// Owns the main window, including the extra width borrowed by the browser.
/// The hosting controller supplies the toolbar and presents the SwiftUI sheets.
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate {
    static let initialSize = NSSize(width: 960, height: 760)

    private let preferences: UserDefaults
    private let browser: BrowserSidebar
    private let actions: WorkspaceWindowActions
    private var expansion: CGFloat = 0
    var onClose: (() -> Void)?

    init<Content: View>(preferences: UserDefaults, browser: BrowserSidebar, actions: WorkspaceWindowActions,
                        @ViewBuilder content: () -> Content) {
        self.preferences = preferences
        self.browser = browser
        self.actions = actions

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.initialSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        shouldCascadeWindows = false
        window.identifier = .init("main")
        window.title = "Fritz"
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.fritzWindowStyle()
        window.titlebarAppearsTransparent = true
        window.backgroundColor = FritzWindowStyle.workspaceBackgroundNSColor

        let host = NSHostingController(rootView: content().defaultAppStorage(preferences).fritzWindowBackground())
        host.sceneBridgingOptions = .toolbars
        host.sizingOptions = []
        window.contentViewController = host
        window.contentMinSize = NSSize(width: ChatLayout.minimumWindowWidth, height: ChatLayout.minimumWindowHeight)
        if let frame = preferences.string(forKey: "workspace.windowFrame") {
            window.setFrame(from: frame)
            expansion = min(preferences.double(forKey: "workspace.browserExpansion"),
                            max(0, window.frame.width - ChatLayout.minimumWindowWidth))
        } else {
            window.setContentSize(Self.initialSize)
            window.center()
        }
        actions.isOpen = true
        window.delegate = self
        browser.windowController = self
        resizeForBrowser()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func windowDidBecomeKey(_ notification: Notification) { actions.isKey = true }
    func windowDidResignKey(_ notification: Notification) { actions.isKey = false }

    func windowWillClose(_ notification: Notification) {
        saveFrame()
        // Detach the SwiftUI roots and their tasks before the next window can
        // register commands against the same app-wide workspace.
        window?.delegate = nil
        window?.contentViewController = nil
        actions.isKey = false
        actions.isOpen = false
        actions.split = nil
        actions.browser = nil
        browser.windowController = nil
        browser.reservedWidth = 0
        onClose?()
    }

    func windowWillEnterFullScreen(_ notification: Notification) { saveFrame() }
    func windowDidEnterFullScreen(_ notification: Notification) { resizeForBrowser() }
    func windowDidExitFullScreen(_ notification: Notification) { resizeForBrowser() }

    func saveFrame() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        // Remember how much of the saved frame belongs to the browser. Reopening
        // with the panel visible must not grow the window a second time.
        preferences.set(window.frameDescriptor, forKey: "workspace.windowFrame")
        preferences.set(expansion, forKey: "workspace.browserExpansion")
    }

    func resizeForBrowser() {
        guard let window else { return }
        // AppKit restores the windowed frame on exit. Until then the panel overlays chat.
        if window.styleMask.contains(.fullScreen) {
            browser.reservedWidth = 0
            return
        }
        let frame = window.frame
        var target = frame
        if browser.isPresented {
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
        browser.reservedWidth = expansion
    }
}
