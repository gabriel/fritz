import AppKit
import SnapshotTesting
import SwiftUI
import XCTest

/// Snapshots the content of a real SwiftUI sheet at its attached window size.
@MainActor
enum DialogSnapshot {
    static let appearances: [ColorScheme] = [.light, .dark]

    static func requireEnabled() throws {
        guard ["compare", "record"].contains(ProcessInfo.processInfo.environment["FRITZ_SNAPSHOT_MODE"]) else {
            throw XCTSkip("Run make check-ui-snapshots to compare visual references.")
        }
    }

    static func withSheet<Dialog: View>(
        _ dialog: Dialog, appearance: ColorScheme,
        perform: (NSWindow) async throws -> Void
    ) async throws {
        try requireEnabled()
        let app = NSApplication.shared
        let priorAppearance = app.appearance
        let priorKeyWindow = app.keyWindow
        let nativeAppearance = try XCTUnwrap(NSAppearance(named: appearance == .dark ? .darkAqua : .aqua))
        app.appearance = nativeAppearance
        defer { app.appearance = priorAppearance }

        let parent = FixtureWindow(contentRect: .init(x: -10_000, y: -10_000, width: 900, height: 680),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.animationBehavior = .none
        parent.appearance = nativeAppearance
        parent.colorSpace = .sRGB
        let presentation = SheetPresentation()
        parent.contentView = NSHostingView(rootView:
            SheetPresenter(presentation: presentation) {
                dialog
                    .background { Color(nsColor: .windowBackgroundColor) }
                    .environment(\.colorScheme, appearance)
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .environment(\.controlActiveState, .key)
                    .scrollIndicators(.never)
                    .tint(.blue)
            }
            .transaction { $0.disablesAnimations = true }
        )
        defer {
            if let sheet = parent.attachedSheet { parent.endSheet(sheet) }
            parent.contentView = nil
            parent.close()
            if let priorKeyWindow, priorKeyWindow.isVisible {
                priorKeyWindow.makeKeyAndOrderFront(nil)
            }
        }
        parent.makeKeyAndOrderFront(nil)
        let appearanceDeadline = ProcessInfo.processInfo.systemUptime + 3
        while !presentation.isReady, ProcessInfo.processInfo.systemUptime < appearanceDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard presentation.isReady else { throw CaptureError.parentDidNotAppear }
        presentation.isPresented = true
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while parent.attachedSheet == nil, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let sheet = try XCTUnwrap(parent.attachedSheet, "SwiftUI did not attach the dialog to its test window.")
        sheet.appearance = nativeAppearance
        sheet.colorSpace = .sRGB
        try await perform(sheet)
    }

    @discardableResult
    static func check(
        _ sheet: NSWindow, name: String, appearance: ColorScheme,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CGSize {
        let environment = ProcessInfo.processInfo.environment
        let prefix = environment["FRITZ_SNAPSHOT_RECORD_PREFIX"]
        let record = environment["FRITZ_SNAPSHOT_MODE"] == "record" && (prefix.map { name.hasPrefix($0) } ?? true)
        let scheme = appearance == .dark ? "dark" : "light"
        let directory = URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__/DialogSnapshots")
        let reference = directory.appendingPathComponent("\(name).\(scheme).png")
        let image = try await capture(sheet)
        guard record || FileManager.default.fileExists(atPath: reference.path) else {
            XCTFail("Missing reviewed reference: \(reference.path)", file: file, line: line)
            return image.size
        }
        withSnapshotTesting(record: record ? .all : .never) {
            let result = verifySnapshot(of: image, as: .image, named: scheme,
                                        snapshotDirectory: directory.path, testName: name)
            if let result { XCTFail(result, file: file, line: line) }
        }
        return image.size
    }

    private static func capture(_ sheet: NSWindow) async throws -> NSImage {
        let view = try XCTUnwrap(sheet.contentView)
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        var previous: NSBitmapImageRep?
        var normalizedScrollers = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for: .milliseconds(35))
            sheet.layoutIfNeeded()
            view.layoutSubtreeIfNeeded()
            let size = view.bounds.size
            guard size.width > 0, size.height > 0 else { continue }
            let width = Int((size.width * 2).rounded())
            let height = Int((size.height * 2).rounded())
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .calibratedRGB, bytesPerRow: width * 4, bitsPerPixel: 32))
            bitmap.size = size
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let previousBitmap = previous,
               previousBitmap.pixelsWide == width, previousBitmap.pixelsHigh == height,
               let previousBytes = previousBitmap.bitmapData,
               let bytes = bitmap.bitmapData,
               memcmp(previousBytes, bytes, bitmap.bytesPerRow * height) == 0 {
                if !normalizedScrollers {
                    normalizeScrollers(in: view)
                    view.layoutSubtreeIfNeeded()
                    normalizedScrollers = true
                    previous = nil
                    continue
                }
                let image = NSImage(size: size)
                image.addRepresentation(bitmap)
                return image
            }
            previous = bitmap
        }
        throw CaptureError.unsettled
    }

    private static func normalizeScrollers(in view: NSView) {
        if let scrollView = view as? NSScrollView {
            // Hidden indicators can still reserve a legacy gutter. Pin the
            // native scroll view to overlay style before capturing the sheet.
            scrollView.scrollerStyle = .legacy
            scrollView.scrollerStyle = .overlay
            scrollView.tile()
        }
        view.subviews.forEach { normalizeScrollers(in: $0) }
    }

    private enum CaptureError: Error { case parentDidNotAppear, unsettled }

    private final class FixtureWindow: NSWindow {
        override var backingScaleFactor: CGFloat { 2 }
        override var canBecomeMain: Bool { false }
    }
}

@MainActor private final class SheetPresentation: ObservableObject {
    @Published var isReady = false
    @Published var isPresented = false
}

@MainActor private struct SheetPresenter<Content: View>: View {
    @ObservedObject var presentation: SheetPresentation
    let content: Content

    init(presentation: SheetPresentation, @ViewBuilder content: () -> Content) {
        self.presentation = presentation
        self.content = content()
    }

    var body: some View {
        Color.clear
            .sheet(isPresented: $presentation.isPresented) { content }
            .onAppear { presentation.isReady = true }
    }
}
