import SwiftUI
import Fritz

public struct ChatComposer<Models: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Binding var draft: String
    let placeholder: String
    let canSend: Bool
    let isResponding: Bool
    let isFocused: FocusState<Bool>.Binding
    private let models: () -> Models
    private let background: Color
    private let cornerRadius: CGFloat
    let send: () -> Void
    let stop: () -> Void
    private var attach: (() -> Void)?
    private var canAttach = true
    private var leadingAccessory: AnyView?
    private var mentionDraft: Binding<ChatMentionDraft>?
    private var mentionRegistry: ChatMentionRegistry?
    @State private var mentionSelection = NSRange(location: 0, length: 0)
    @State private var selectedMentionID: ChatMentionItem.ID?
    @State private var hoveredMentionID: ChatMentionItem.ID?
    @State private var dismissedQuery: NSRange?
    @State private var editorWindow = ComposerEditorWindow()

    public init(draft: Binding<String>, placeholder: String, canSend: Bool,
                isResponding: Bool, isFocused: FocusState<Bool>.Binding,
                background: Color = Color(nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(srgbRed: 69.0 / 255.0, green: 69.0 / 255.0,
                                  blue: 69.0 / 255.0, alpha: 1)
                        : .textBackgroundColor
                }), cornerRadius: CGFloat = 12,
                send: @escaping () -> Void, stop: @escaping () -> Void,
                @ViewBuilder models: @escaping () -> Models) {
        self._draft = draft
        self.placeholder = placeholder
        self.canSend = canSend
        self.isResponding = isResponding
        self.isFocused = isFocused
        self.background = background
        self.cornerRadius = cornerRadius
        self.send = send
        self.stop = stop
        self.models = models
    }

    /// The host receives stable references in `mentions` and owns their persistence and resolution.
    public init(mentions: Binding<ChatMentionDraft>, registry: ChatMentionRegistry,
                placeholder: String, canSend: Bool, isResponding: Bool,
                isFocused: FocusState<Bool>.Binding,
                background: Color? = nil, cornerRadius: CGFloat = 12,
                send: @escaping () -> Void, stop: @escaping () -> Void,
                attach: (() -> Void)? = nil, canAttach: Bool = true,
                leadingAccessory: AnyView? = nil,
                @ViewBuilder models: @escaping () -> Models) {
        self.init(draft: Binding(
            get: { mentions.wrappedValue.text },
            set: { mentions.wrappedValue.updateText($0) }
        ), placeholder: placeholder, canSend: canSend, isResponding: isResponding,
                  isFocused: isFocused,
                  background: background ?? Color(nsColor: NSColor(name: nil) { appearance in
                      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                          ? NSColor(srgbRed: 69.0 / 255.0, green: 69.0 / 255.0,
                                    blue: 69.0 / 255.0, alpha: 1)
                          : .textBackgroundColor
                  }), cornerRadius: cornerRadius, send: send, stop: stop, models: models)
        self.mentionDraft = mentions
        self.mentionRegistry = registry
        self.attach = attach
        self.canAttach = canAttach
        self.leadingAccessory = leadingAccessory
    }

    public var body: some View {
        VStack(spacing: 0) {
            TextField(
                placeholder,
                text: $draft,
                prompt: Text(placeholder)
                    .foregroundStyle(Color.secondary),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.body)
            .accessibilityLabel("Message")
            .lineLimit(1...20)
            .fixedSize(horizontal: false, vertical: true)
            .focused(isFocused)
            .background {
                ComposerWindowAnchor(reference: editorWindow, mentionDraft: mentionDraft?.wrappedValue,
                                     isFocused: isFocused.wrappedValue)
                    .padding(.horizontal, -MentionCapsuleBackground.horizontalOutset)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .onSubmit(submitMessage)
            .onKeyPress(.return, phases: .down) { key in
                if !key.modifiers.contains(.shift), chooseCurrentMention() { return .handled }
                if key.modifiers.contains(.shift) {
                    guard let editor = nativeEditor else {
                        return .ignored
                    }
                    editor.insertText("\n", replacementRange: editor.selectedRange())
                    return .handled
                }
                submitMessage()
                return .handled
            }
            .onKeyPress(.upArrow) { moveMentionSelection(-1) }
            .onKeyPress(.downArrow) { moveMentionSelection(1) }
            .onKeyPress(.tab) { chooseCurrentMention() ? .handled : .ignored }
            .onKeyPress(.escape) {
                guard let query = activeMentionQuery else { return .ignored }
                dismissedQuery = query.range
                return .handled
            }
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
                guard mentionDraft != nil, isFocused.wrappedValue,
                      let editor = note.object as? NSTextView,
                      editor === nativeEditor,
                      editor.string == draft else { return }
                updateSelection(editor)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification)) { note in
                guard mentionDraft?.wrappedValue.references.isEmpty == false,
                      let clip = note.object as? NSClipView, let editor = nativeEditor,
                      editor.superview === clip else { return }
                editorWindow.anchor?.needsDisplay = true
            }
            .onChange(of: draft) {
                if dismissedQuery != nil { dismissedQuery = nil }
                if selectedMentionID != nil { selectedMentionID = nil }
                if isFocused.wrappedValue,
                   let editor = nativeEditor,
                   editor.string == draft {
                    updateSelection(editor)
                }
            }
            .frame(minHeight: 44, alignment: .topLeading)
            .padding(.horizontal, 16)
            .padding(.top, 15)
            .padding(.bottom, 6)

            HStack(spacing: 6) {
                if let attach {
                    Button(action: attach) {
                        Image(systemName: "paperclip")
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Attach Files…")
                    .help("Attach Files…")
                    .disabled(!canAttach)
                }

                leadingAccessory
                Spacer(minLength: 6)

                models()

                Button(action: performPrimaryAction) {
                    Image(systemName: isResponding ? "stop.fill" : "arrow.up")
                        .font(isResponding ? .callout.weight(.bold) : .system(size: 15, weight: .regular))
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(FritzButtonStyle(.floatingPrimary, size: .regular, shape: .circle))
                .accessibilityLabel(isResponding ? "Stop" : "Send")
                .disabled(!isResponding && !canSend)
                .keyboardShortcut(isResponding ? .cancelAction : .defaultAction)
                .help(isResponding ? "Stop Agent" : "Send Message")
            }
            .modifier(FritzGlassControlGroup())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 10)
            .padding(.trailing, 9)
            .padding(.bottom, 9)
        }
        .background {
            Button(action: focusMessageField) {
                RoundedRectangle(
                    cornerRadius: cornerRadius,
                    style: .continuous
                )
                .fill(background)
            }
            .buttonStyle(FritzButtonStyle(.inline))
            .accessibilityHidden(true)
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.12 : 0.04),
            radius: 6,
            y: 2
        )
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .topLeading) {
            if activeMentionQuery != nil {
                mentionPicker
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: 0, alignment: .bottom)
                    .offset(y: -8)
            }
        }
    }

    private func updateSelection(_ editor: NSTextView) {
        // Moving the caret through plain text doesn't change the mention picker.
        guard let value = mentionDraft?.wrappedValue, value.text.utf8.contains(UInt8(ascii: "@")) else { return }
        let selection = editor.selectedRange()
        if mentionSelection != selection { mentionSelection = selection }
        if !value.references.isEmpty {
            editorWindow.anchor?.needsDisplay = true
        }
    }

    private var nativeEditor: NSTextView? {
        guard isFocused.wrappedValue, let window = editorWindow.anchor?.window,
              let editor = window.firstResponder as? NSTextView,
              editor.window === window else { return nil }
        return editor
    }

    private var activeMentionQuery: (range: NSRange, text: String)? {
        guard isEnabled, isFocused.wrappedValue, !isResponding,
              let query = mentionDraft?.wrappedValue.query(at: mentionSelection),
              query.range != dismissedQuery else { return nil }
        return query
    }

    private var mentionMatches: [ChatMentionItem] {
        guard let query = activeMentionQuery else { return [] }
        return mentionRegistry?.search(query.text) ?? []
    }

    private var currentMention: ChatMentionItem? {
        mentionMatches.first { $0.id == selectedMentionID } ?? mentionMatches.first
    }

    private func mentionSymbol(_ kind: ChatMentionItem.Kind) -> String {
        switch kind {
        case .plugin: "puzzlepiece.extension"
        case .artifact: "doc"
        case .entity: "at"
        case .webPage: "globe"
        }
    }

    private var mentionPicker: some View {
        let items = mentionMatches
        let activeID = currentMention?.id
        let inset: CGFloat = 4
        let pickerRadius: CGFloat = 10
        let rowHeight: CGFloat = 30
        let shape = RoundedRectangle(cornerRadius: pickerRadius, style: .continuous)
        let rowShape = RoundedRectangle(cornerRadius: pickerRadius - inset, style: .continuous)
        return Group {
            if items.isEmpty {
                Text("No references found")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                    .padding(inset)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { item in
                                Button { chooseMention(item) } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: mentionSymbol(item.kind))
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 16)
                                        Text(item.name)
                                            .font(.callout.weight(.medium))
                                            .layoutPriority(1)
                                        if !item.detail.isEmpty {
                                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 4)
                                        Text(item.id.source)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .frame(maxWidth: 90, alignment: .trailing)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .layoutPriority(1)
                                    }
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .frame(height: rowHeight)
                                    .background {
                                        rowShape
                                            .fill(Color.accentColor.opacity(activeID == item.id ? 0.16
                                                                          : hoveredMentionID == item.id ? 0.08 : 0))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .onHover { hovering in
                                    if hovering {
                                        hoveredMentionID = item.id
                                    } else if hoveredMentionID == item.id {
                                        hoveredMentionID = nil
                                    }
                                }
                                .accessibilityLabel("\(item.name), \(item.kind.rawValue), \(item.id.source), \(item.detail)")
                                .accessibilityAddTraits(activeID == item.id ? .isSelected : [])
                                .id(item.id)
                            }
                        }
                        .padding(inset)
                    }
                    .frame(height: min(CGFloat(items.count), 4.5) * rowHeight + 2 * inset)
                    .onChange(of: activeID) {
                        if let activeID { proxy.scrollTo(activeID) }
                    }
                }
            }
        }
        .frame(idealWidth: 360, maxWidth: 360, alignment: .leading)
        .background(background, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.24 : 0.12), radius: 12, y: 4)
        .onDisappear { hoveredMentionID = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("References")
    }

    private func moveMentionSelection(_ delta: Int) -> KeyPress.Result {
        let items = mentionMatches
        guard !items.isEmpty else { return .ignored }
        let index = items.firstIndex { $0.id == currentMention?.id } ?? 0
        selectedMentionID = items[(index + delta + items.count) % items.count].id
        return .handled
    }

    private func chooseCurrentMention() -> Bool {
        guard let item = currentMention else { return false }
        chooseMention(item)
        return true
    }

    private func chooseMention(_ item: ChatMentionItem) {
        guard let mentionDraft, let query = activeMentionQuery else { return }
        // Use the native edit operation so undo, selection and IME ownership remain native.
        guard let editor = nativeEditor,
              editor.string == draft else { return }
        var value = mentionDraft.wrappedValue
        editor.insertText("@" + item.name + " ", replacementRange: query.range)
        _ = value.insert(item, replacing: query.range)
        mentionDraft.wrappedValue = value
        mentionSelection = editor.selectedRange()
        selectedMentionID = nil
    }

    private func performPrimaryAction() {
        if isResponding {
            stop()
        } else {
            submitMessage()
        }
    }

    private func submitMessage() {
        if chooseCurrentMention() { return }
        guard canSend, !isResponding else { return }
        send()
    }

    private func focusMessageField() {
        isFocused.wrappedValue = true
    }
}

// A weak view anchor follows AppKit window moves/detachment without publishing
// SwiftUI state during layout or retaining the window after its scene closes.
@MainActor private final class ComposerEditorWindow {
    weak var anchor: NSView?
}

private struct ComposerWindowAnchor: NSViewRepresentable {
    let reference: ComposerEditorWindow
    let mentionDraft: ChatMentionDraft?
    // A focus change replaces the field editor with the field's static label.
    let isFocused: Bool

    func makeNSView(context: Context) -> MentionCapsuleBackground {
        let view = MentionCapsuleBackground()
        reference.anchor = view
        return view
    }

    func updateNSView(_ nsView: MentionCapsuleBackground, context: Context) {
        reference.anchor = nsView
        guard nsView.draft != nil || mentionDraft?.references.isEmpty == false else { return }
        nsView.draft = mentionDraft?.references.isEmpty == false ? mentionDraft : nil
        nsView.needsDisplay = true
    }
}

/// Draw behind the native field so editing, selection, and plain-text copy remain AppKit's.
private final class MentionCapsuleBackground: NSView {
    static let horizontalOutset: CGFloat = 2
    var draft: ChatMentionDraft?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let draft, !draft.references.isEmpty, let content = window?.contentView,
              let field = matchingField(in: content, text: draft.text) else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.20).setFill()

        if let editor = field.currentEditor() as? NSTextView {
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
            let fieldRect = field.cell?.drawingRect(forBounds: field.bounds) ?? field.bounds
            let drawingRect = convert(fieldRect, from: field)
            let content = NSTextContentStorage()
            content.attributedString = field.attributedStringValue
            let layout = NSTextLayoutManager()
            let container = NSTextContainer(size: NSSize(width: drawingRect.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = max(0, Self.horizontalOutset - drawingRect.minX)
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

    private func matchingField(in root: NSView, text: String) -> NSTextField? {
        // The representable and the field are separate children of the hosting view.
        // Use the anchor's position so another field with matching text cannot draw here.
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        for view in root.subviews where !view.isHidden {
            if let field = view as? NSTextField {
                guard field.bounds.contains(convert(center, to: field)) else { continue }
                let value = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
                if value == text { return field }
            } else if let field = matchingField(in: view, text: text) {
                return field
            }
        }
        return nil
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
