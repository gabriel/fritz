import AppKit
import SwiftUI

extension View {
    /// Previews details on hover and keeps them open while pinned.
    /// Turn off `allowsPreview` while related details are pinned elsewhere.
    public func fritzPreviewPopover<Details: View>(
        isPresented: Binding<Bool>, isPinned: Binding<Bool>, allowsPreview: Bool = true, delay: Duration = .zero,
        @ViewBuilder details: @escaping () -> Details
    ) -> some View {
        modifier(FritzPreviewPopover(isPresented: isPresented, isPinned: isPinned, allowsPreview: allowsPreview,
                                     delay: delay, details: details))
    }
}

private struct FritzPreviewPopover<Details: View>: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var isPinned: Bool
    let allowsPreview: Bool
    let delay: Duration
    @ViewBuilder let details: () -> Details
    @State private var isHoveringSource = false
    @State private var isHoveringPopover = false
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .onHover { isHoveringSource = $0 }
            .background {
                if isPresented { PreviewEscapeHandler(isPresented: $isPresented) }
            }
            .popover(isPresented: $isPresented) {
                details()
                    .background { PreviewEscapeHandler(isPresented: $isPresented) }
                    .onHover { isHoveringPopover = $0 }
                    .focusable(isPinned)
                    .focusEffectDisabled()
                    .focused($isFocused)
                    .task(id: isPinned) {
                        guard isPinned else { return }
                        await Task.yield()
                        if !Task.isCancelled { isFocused = true }
                    }
            }
            .onChange(of: isPinned) { _, pinned in isPresented = pinned }
            .onChange(of: isPresented) { _, presented in
                if !presented {
                    isPinned = false
                    isHoveringPopover = false
                }
            }
            .task(id: isHoveringSource) {
                guard isHoveringSource, allowsPreview, !isPresented else { return }
                if delay > .zero { try? await Task.sleep(for: delay) }
                if !Task.isCancelled { isPresented = true }
            }
            .task(id: shouldDismiss) {
                guard shouldDismiss else { return }
                // Give the pointer time to cross from the source to the popover.
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, shouldDismiss else { return }
                isPresented = false
            }
    }

    private var shouldDismiss: Bool { isPresented && !isPinned && !isHoveringSource && !isHoveringPopover }
}

/// Hover leaves focus in the source window, while a pinned preview can take
/// focus in the popover. Intercept Escape only in those two windows, before
/// the chat's cancel shortcut can stop a reply.
private struct PreviewEscapeHandler: NSViewRepresentable {
    @Binding var isPresented: Bool

    func makeNSView(context: Context) -> Handler { Handler() }

    func updateNSView(_ view: Handler, context: Context) {
        view.presentation = $isPresented
    }

    static func dismantleNSView(_ view: Handler, coordinator: ()) {
        view.stop()
    }

    final class Handler: NSView {
        var presentation: Binding<Bool>?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                      let self, let window, event.window === window,
                      let presentation, presentation.wrappedValue else { return event }
                presentation.wrappedValue = false
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
