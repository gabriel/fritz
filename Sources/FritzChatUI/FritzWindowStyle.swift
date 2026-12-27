import BonsplitPalette
import SwiftUI

/// Shared palette and inset surfaces for every Fritz window.
public enum FritzWindowStyle {
    public static let cornerRadius: CGFloat = 20
    public static let workspaceBackgroundNSColor = NSColor(name: nil) { appearance in
        var color = NSColor.textBackgroundColor
        // Resolve nested colors for native window chrome as well as SwiftUI.
        appearance.performAsCurrentDrawingAppearance {
            let background = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? BonsplitColors.stripBackground
                : .textBackgroundColor
            color = background.usingColorSpace(.sRGB) ?? background
        }
        return color
    }
    public static let chatInputBackground = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 69.0 / 255.0, green: 69.0 / 255.0,
                      blue: 69.0 / 255.0, alpha: 1)
            : BonsplitColors.stripBackground
    })
    public static let contentBackgroundNSColor = BonsplitColors.selectedBackground
    public static let workspaceBackground = Color(nsColor: workspaceBackgroundNSColor)
    public static let contentBackground = Color(nsColor: contentBackgroundNSColor)
}

/// Match the native fullscreen toolbar while retaining Fritz's windowed palette.
/// AppKit owns the window mode; this background redraws without publishing view state.
private struct FritzWorkspaceBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> BackgroundView { BackgroundView() }
    func updateNSView(_ nsView: BackgroundView, context: Context) {}

    static func dismantleNSView(_ nsView: BackgroundView, coordinator: ()) {
        NotificationCenter.default.removeObserver(nsView)
    }

    final class BackgroundView: NSView {
        override var isOpaque: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(redraw),
                                                           name: name, object: window)
                }
            }
            needsDisplay = true
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        @objc private func redraw(_ notification: Notification) {
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let color = window?.styleMask.contains(.fullScreen) == true
                ? NSColor.windowBackgroundColor
                : FritzWindowStyle.workspaceBackgroundNSColor
            color.setFill()
            bounds.fill()
        }
    }
}

// Keep scene chrome and root backgrounds paired on every app-owned window.
public extension Scene {
    func fritzWindowStyle() -> some Scene {
        windowToolbarStyle(.unified(showsTitle: false))
    }
}

public extension NSWindow {
    func fritzWindowStyle() {
        if toolbarStyle != .unified { toolbarStyle = .unified }
        if titleVisibility != .hidden { titleVisibility = .hidden }
        if titlebarSeparatorStyle != .none { titlebarSeparatorStyle = .none }
    }
}

public extension View {
    func fritzWindowBackground(resizable: Bool = false) -> some View {
        background { FritzWorkspaceBackground().ignoresSafeArea() }
            .background(FritzWindowChrome(resizable: resizable))
            .toolbarBackground(FritzWindowStyle.workspaceBackground, for: .windowToolbar)
            // Preserve the sidebar’s rounded outline through the titlebar.
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            // Keep the workspace palette behind the native fullscreen toolbar.
            .containerBackground(FritzWindowStyle.workspaceBackground, for: .window)
    }
}

/// Settings can retain its preferences toolbar style despite the scene modifier.
/// Configure only the window hosting this root, without searching global windows.
private struct FritzWindowChrome: NSViewRepresentable {
    let resizable: Bool

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.resizable = resizable
        return view
    }

    func updateNSView(_ nsView: WindowView, context: Context) {
        nsView.resizable = resizable
        nsView.applyStyle()
    }

    final class WindowView: NSView {
        var resizable = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyStyle()
        }

        func applyStyle() {
            guard let window else { return }
            window.fritzWindowStyle()
            if resizable {
                // The Settings scene finalizes its window style after attaching the root view.
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.window === window,
                          !window.styleMask.contains(.resizable) else { return }
                    window.styleMask.insert(.resizable)
                }
            }
        }
    }
}
