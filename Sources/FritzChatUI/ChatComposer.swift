import SwiftUI
import FritzChatCore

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
    private let inputFont: Font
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
    @State private var mentionEditor = MentionEditor()

    public init(draft: Binding<String>, placeholder: String, canSend: Bool,
                isResponding: Bool, isFocused: FocusState<Bool>.Binding,
                background: Color = Color(nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(srgbRed: 69.0 / 255.0, green: 69.0 / 255.0,
                                  blue: 69.0 / 255.0, alpha: 1)
                        : .textBackgroundColor
                }), cornerRadius: CGFloat = 12, inputFont: Font = .body,
                send: @escaping () -> Void, stop: @escaping () -> Void,
                @ViewBuilder models: @escaping () -> Models) {
        self._draft = draft
        self.placeholder = placeholder
        self.canSend = canSend
        self.isResponding = isResponding
        self.isFocused = isFocused
        self.background = background
        self.cornerRadius = cornerRadius
        self.inputFont = inputFont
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
            messageField
                .focused(isFocused)
                .frame(minHeight: 44, alignment: .topLeading)
                .padding(.horizontal, 16)
                .padding(.top, 15)
                .padding(.bottom, 6)

            HStack(spacing: 6) {
                if let attach {
                    FritzIconButton("Attach Files…", systemImage: "paperclip", action: attach)
                        .disabled(!canAttach)
                }

                leadingAccessory
                Spacer(minLength: 6)

                models()

                FritzIconButton(isResponding ? "Stop" : "Send",
                                help: isResponding ? "Stop Response" : "Send Message",
                                isPrimary: true, action: performPrimaryAction) {
                    Image(systemName: isResponding ? "stop.fill" : "arrow.up")
                        .font(isResponding ? .callout.weight(.bold) : .system(size: 15, weight: .regular))
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .controlSize(.regular)
                .disabled(!isResponding && !canSend)
                .keyboardShortcut(isResponding ? .cancelAction : .defaultAction)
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

    @ViewBuilder private var messageField: some View {
        if let mentionDraft {
            MentionField(draft: mentionDraft, placeholder: placeholder, editor: mentionEditor,
                         selection: $mentionSelection, submit: submitMessage,
                         move: moveMentionSelection, choose: chooseCurrentMention,
                         dismiss: {
                guard let query = activeMentionQuery else { return false }
                dismissedQuery = query.range
                return true
            })
            .fixedSize(horizontal: false, vertical: true)
            .onKeyPress(.return, phases: .down) { key in
                guard key.modifiers.contains(.shift) else { return .ignored }
                return mentionEditor.insertNewline() ? .handled : .ignored
            }
            .onChange(of: draft) {
                dismissedQuery = nil
                selectedMentionID = nil
            }
        } else {
            TextField(placeholder, text: $draft, prompt: Text(placeholder).foregroundStyle(.secondary), axis: .vertical)
                .textFieldStyle(.plain)
                .font(inputFont)
                .accessibilityLabel("Message")
                .lineLimit(1...20)
                .fixedSize(horizontal: false, vertical: true)
                .onSubmit(submitMessage)
        }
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

    private func moveMentionSelection(_ delta: Int) -> Bool {
        let items = mentionMatches
        guard !items.isEmpty else { return false }
        let index = items.firstIndex { $0.id == currentMention?.id } ?? 0
        selectedMentionID = items[(index + delta + items.count) % items.count].id
        return true
    }

    private func chooseCurrentMention() -> Bool {
        guard let item = currentMention else { return false }
        chooseMention(item)
        return true
    }

    private func chooseMention(_ item: ChatMentionItem) {
        guard let mentionDraft, let query = activeMentionQuery else { return }
        guard mentionEditor.insert(item, into: mentionDraft, replacing: query.range) else { return }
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
