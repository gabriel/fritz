import AppKit
import FritzChatCore
import SwiftUI

/// The picker can request an edit, but only this field's active editor can apply it.
@MainActor final class MentionEditor: NSObject, NSTextFieldDelegate {
    weak var field: MentionTextField?

    func insert(_ item: ChatMentionItem, into draft: Binding<ChatMentionDraft>, replacing range: NSRange) -> Bool {
        var value = draft.wrappedValue
        guard let editor = field?.currentEditor() as? NSTextView, !editor.hasMarkedText(),
              editor.string == value.text, value.query(at: editor.selectedRange())?.range == range,
              value.insert(item, replacing: range) != nil else { return false }
        editor.insertText("@" + item.name + " ", replacementRange: range)
        guard editor.string == value.text else { return false }
        draft.wrappedValue = value
        return true
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        trackEditor()
    }

    // AppKit lends the editor to other controls as focus moves. Limit both
    // observations to the current editing session.
    func trackEditor() {
        stopTrackingEditor()
        guard let editor = field?.currentEditor() as? NSTextView else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                               name: NSTextView.didChangeSelectionNotification, object: editor)
        if let clip = editor.superview as? NSClipView {
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }
        field?.needsDisplay = true
    }

    func stopTrackingEditor() {
        NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        stopTrackingEditor()
        field?.needsDisplay = true
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let editor = field?.currentEditor() as? NSTextView, let input = field?.input else { return }
        input.draft.updateText(editor.string)
        field?.invalidateIntrinsicContentSize()
        updateSelection(editor)
    }

    func insertNewline() -> Bool {
        guard let editor = field?.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return false }
        editor.insertNewlineIgnoringFieldEditor(nil)
        return true
    }

    @objc private func selectionChanged(_ note: Notification) {
        guard let editor = note.object as? NSTextView, editor === field?.currentEditor(),
              editor.string == field?.input?.draft.text else { return }
        updateSelection(editor)
    }

    private func updateSelection(_ editor: NSTextView) {
        guard let input = field?.input, editor.string.utf8.contains(UInt8(ascii: "@")) else { return }
        if input.selection != editor.selectedRange() { input.selection = editor.selectedRange() }
        if field?.highlightedDraft != nil { field?.needsDisplay = true }
    }

    @objc private func scrolled(_ note: Notification) {
        if field?.highlightedDraft != nil { field?.needsDisplay = true }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard let input = field?.input, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            input.submit()
            return true
        case #selector(NSResponder.moveUp(_:)): return input.move(-1)
        case #selector(NSResponder.moveDown(_:)): return input.move(1)
        case #selector(NSResponder.insertTab(_:)): return input.choose()
        case #selector(NSResponder.cancelOperation(_:)): return input.dismiss()
        default: return false
        }
    }
}

struct MentionField: NSViewRepresentable {
    @Binding var draft: ChatMentionDraft
    let placeholder: String
    let editor: MentionEditor
    @Binding var selection: NSRange
    let submit: () -> Void
    let move: (Int) -> Bool
    let choose: () -> Bool
    let dismiss: () -> Bool

    func makeNSView(context: Context) -> MentionTextField {
        let field = MentionTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .preferredFont(forTextStyle: .body)
        field.lineBreakMode = .byWordWrapping
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.maximumNumberOfLines = 20
        field.setAccessibilityLabel("Message")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: MentionTextField, context: Context) {
        if editor.field !== field {
            editor.field = field
            field.delegate = editor
        }
        field.input = self
        field.isEnabled = context.environment.isEnabled
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        let current = field.currentEditor() as? NSTextView
        if (current?.string ?? field.stringValue) != draft.text {
            field.stringValue = draft.text
            field.invalidateIntrinsicContentSize()
        }
        field.highlightedDraft = draft.references.isEmpty ? nil : draft
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: MentionTextField, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let size = field.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    static func dismantleNSView(_ field: MentionTextField, coordinator: ()) {
        if let editor = field.input?.editor, editor.field === field {
            editor.stopTrackingEditor()
            editor.field = nil
        }
        field.delegate = nil
        field.input = nil
    }
}

final class MentionTextField: NSTextField {
    private static let horizontalOutset: CGFloat = 2
    var input: MentionField?
    var highlightedDraft: ChatMentionDraft? {
        didSet { if highlightedDraft != oldValue { needsDisplay = true } }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        input?.editor.trackEditor()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        if let draft = highlightedDraft {
            NSGraphicsContext.saveGraphicsState()
            drawHighlights(draft)
            NSGraphicsContext.restoreGraphicsState()
        }
        super.draw(dirtyRect)
    }

    private func drawHighlights(_ draft: ChatMentionDraft) {
        NSColor.controlAccentColor.withAlphaComponent(0.20).setFill()

        if let editor = currentEditor() as? NSTextView {
            guard editor.string == draft.text else { return }
            let origin = editor.textContainerOrigin
            NSBezierPath(rect: convert(editor.visibleRect, from: editor).intersection(bounds)).addClip()
            if let layout = editor.textLayoutManager {
                drawCapsules(draft, layout: layout, source: editor, origin: origin)
            } else if let layout = editor.layoutManager, let container = editor.textContainer {
                drawCapsules(draft, layout: layout, container: container, source: editor, origin: origin)
            }
        } else {
            // When unfocused, NSTextField removes its editor and draws the attributed value itself.
            let drawingRect = cell?.drawingRect(forBounds: bounds) ?? bounds
            let content = NSTextContentStorage()
            content.attributedString = attributedStringValue
            let layout = NSTextLayoutManager()
            let container = NSTextContainer(size: NSSize(width: drawingRect.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = max(0, -drawingRect.minX)
            layout.textContainer = container
            content.addTextLayoutManager(layout)
            layout.ensureLayout(for: content.documentRange)
            withExtendedLifetime(content) {
                drawCapsules(draft, layout: layout, source: self, origin: drawingRect.origin)
            }
        }
    }

    private func drawCapsules(_ draft: ChatMentionDraft, layout: NSTextLayoutManager, source: NSView, origin: NSPoint) {
        guard let content = layout.textContentManager else { return }
        for reference in draft.references {
            let range = reference.range
            guard Range(range, in: draft.text) != nil,
                  let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let textRange = NSTextRange(location: start, end: end) else { continue }
            layout.enumerateTextSegments(in: textRange, type: .standard, options: [.rangeNotRequired]) {
                _, rect, _, _ in
                self.fillCapsule(self.convert(rect.offsetBy(dx: origin.x, dy: origin.y), from: source))
                return true
            }
        }
    }

    private func drawCapsules(_ draft: ChatMentionDraft, layout: NSLayoutManager, container: NSTextContainer,
                              source: NSView, origin: NSPoint) {
        layout.ensureLayout(for: container)
        for reference in draft.references where Range(reference.range, in: draft.text) != nil {
            let glyphs = layout.glyphRange(forCharacterRange: reference.range, actualCharacterRange: nil)
            layout.enumerateEnclosingRects(forGlyphRange: glyphs,
                                           withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                           in: container) { rect, _ in
                self.fillCapsule(self.convert(rect.offsetBy(dx: origin.x, dy: origin.y), from: source))
            }
        }
    }

    private func fillCapsule(_ rect: NSRect) {
        let capsule = rect.insetBy(dx: -Self.horizontalOutset, dy: 0)
        guard !capsule.isEmpty, capsule.intersects(bounds) else { return }
        let radius = min(capsule.height, capsule.width) / 2
        NSBezierPath(roundedRect: capsule, xRadius: radius, yRadius: radius).fill()
    }
}
