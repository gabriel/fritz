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
    @State private var escapeMonitor: Any?

    func body(content: Content) -> some View {
        content
            .onHover { isHoveringSource = $0 }
            .popover(isPresented: $isPresented) {
                details()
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
                if presented {
                    installEscapeMonitor()
                } else {
                    removeEscapeMonitor()
                    isPinned = false
                    isHoveringPopover = false
                }
            }
            .onDisappear { removeEscapeMonitor() }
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

    /// Escape closes the preview before the main window sees it, so it does not also stop a reply.
    private func installEscapeMonitor() {
        removeEscapeMonitor()
        let presented = $isPresented
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else {
                return event
            }
            presented.wrappedValue = false
            return nil
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }
}
