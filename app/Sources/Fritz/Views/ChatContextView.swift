import AppKit
import FormsUI
import Fritz
import FritzUI
import SettingsUI
import SwiftUI
import UniformTypeIdentifiers

struct ChatContextView: View {
    @Bindable var chat: ChatStore
    @Bindable var settings: AppSettings
    let tabs: BrowserTabs
    let calendar: CalendarAccess
    let integrations: DesktopIntegrations
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var activeState

    private enum Pane: String {
        case overview, system, compaction, memory, skills, openUI
        case definitions, desktop, web, browser, calendar, decision, folder
        case conversation, draft
    }

    private struct PreviewID: Equatable {
        let options: ChatContextOptions
        let model: String?
        let isResponding: Bool
        let draftRevision: Int
        let attachments: [ChatAttachment]
        let tabs: [ChatMentionItem]
        let calendar: CalendarAccess.Scope?
        let memoryRevision: UUID?
        let agentRunning: Bool
        let revision: UUID
    }

    private struct Edit: Identifiable {
        let id = UUID()
        let title: String
        let text: String
        let original: String
        let scope: String
        let save: (String) throws -> Void
    }

    @State private var pane = Pane.overview
    @State private var edits: [String: String] = [:]
    @State private var edit: Edit?
    @State private var choosingFolder = false
    @State private var openFileError: String?
    @State private var managingMemories = false
    @State private var preview: ChatContextPreview?
    @State private var history: [ContextMessage] = []
    @State private var draft: String?
    @State private var error: String?
    @State private var loading = true
    @State private var revision = UUID()

    private var previewID: PreviewID {
        PreviewID(options: chat.contextOptions, model: chat.selectedModel?.id,
                  isResponding: chat.isResponding, draftRevision: chat.draftRevision,
                  attachments: chat.attachments,
                  tabs: chat.mentionDraft.references.isEmpty ? [] : tabs.mentionItems,
                  calendar: calendar.scope(),
                  memoryRevision: chat.memoryGeneration?.revision, agentRunning: chat.agent.isRunning, revision: revision)
    }

    var body: some View {
        SettingsSplitView(
            selection: Binding<Pane?>(get: { pane }, set: { if let value = $0 { pane = value } }),
            sidebarWidth: (min: 196, ideal: 215, max: 270),
            sidebarBackground: FritzWindowStyle.workspaceBackground,
            detailBackground: FritzWindowStyle.settingsBackground(colorScheme)
        ) {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                if let issue = settings.error ?? error {
                    HStack {
                        Text(issue).foregroundStyle(.red).textSelection(.enabled)
                        Spacer()
                        if error != nil { Button("Retry") { revision = UUID() } }
                    }
                    .padding()
                }
                detail.id(pane)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .font(.system(size: 14))
        }
        .toolbar {
            ToolbarItemGroup {
                Group {
                    if loading {
                        ProgressView().controlSize(.small).accessibilityLabel("Loading context")
                    } else if let preview {
                        Text("≈\(preview.estimatedTokens.formatted()) tokens").monospacedDigit()
                            .help("Estimated input before compaction, excluding the draft and attachments")
                    }
                }
                .padding(.leading, 12)
                Button("Refresh Context", systemImage: "arrow.clockwise") { revision = UUID() }
            }
        }
        .task(id: previewID) { await load() }
        .onChange(of: chat.contextFolder) { _, _ in
            // The last preview may contain text from a different attached folder.
            preview = nil
        }
        .onChange(of: activeState) { _, state in
            if state == .key { revision = UUID() }
        }
        .sheet(isPresented: $managingMemories, onDismiss: { revision = UUID() }) {
            FritzMemorySettingsView(agent: chat.agent, generation: chat.memoryGeneration, request: .list)
        }
        .sheet(item: $edit) { edit in
            ChatInstructionsSheet(title: edit.title, instructions: edit.text, resetValue: edit.original,
                                  footer: edit.scope, save: edit.save)
        }
        .alert("Couldn’t Open AGENTS.md", isPresented: Binding(
            get: { openFileError != nil }, set: { if !$0 { openFileError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(openFileError ?? "")
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do { chat.contextFolder = try result.get() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func row(_ pane: Pane, _ title: LocalizedStringKey, _ icon: String) -> some View {
        SettingsSidebarRow(title, systemImage: icon, value: pane)
    }

    @ViewBuilder private var sidebar: some View {
        row(.overview, "Overview", "brain")
        Section("Prompts") {
            row(.system, "System Instructions", "text.alignleft")
            row(.compaction, "Compaction", "arrow.down.right.and.arrow.up.left")
            row(.memory, "Memories", "bookmark")
            row(.skills, "Skills", "books.vertical")
            row(.openUI, "OpenUI", "rectangle.3.group")
        }
        Section("Tools") {
            row(.definitions, "Tool Definitions", "wrench.and.screwdriver")
            row(.desktop, "Desktop Tools", "desktopcomputer")
            row(.web, "Web Search", "magnifyingglass")
            row(.browser, "Browser", "safari")
            row(.calendar, "Calendar", "calendar")
            if chat.project != nil { row(.decision, "Decision Model", "checkmark.circle") }
            row(.folder, "Filesystem", "folder")
        }
        Section("This Chat") {
            row(.conversation, "Conversation", "bubble.left.and.bubble.right")
            row(.draft, "Draft", "square.and.pencil")
        }
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .overview: overview
        case .skills: ContextSkills(settings: settings, enabled: enabled(.skills))
        case .conversation: conversation
        case .draft: draftPage
        default: SettingsForm { controls }
        }
    }

    @ViewBuilder private var controls: some View {
        switch pane {
        case .system:
            if let project = chat.project, !project.instructions.isEmpty {
                Section {
                    Text(project.instructions).textSelection(.enabled)
                } header: {
                    Text("Project Instructions")
                } footer: {
                    Text("These instructions replace the app default for this project.")
                }
            }
            editor("system", "Default System Instructions", settings.defaultInstructions,
                   AppSettings.builtInInstructions, footer: "Applies to chats without project instructions.", save: settings.setDefaultInstructions)
            template("chatHeader", "Introduction after tool instructions", height: 65)
            folderGuidance
        case .compaction:
            Section { Toggle("Automatically Compact History", isOn: $settings.harness.automaticCompaction) }
            if let original = preview?.defaultCompactionInstructions {
                editor("compaction", "Compaction Instructions", settings.compactionInstructions ?? original,
                       original, footer: "Applies to future summaries.",
                       save: settings.setCompactionInstructions)
            }
            ForEach(history.indices.filter { history[$0].sequence == nil }, id: \.self) { index in
                historyField("Compacted History", .message(nil, history[index].content))
            }
        case .memory:
            Section {
                Toggle("Memories", isOn: $settings.includeMemories)
                Button("Manage Memories…") { managingMemories = true }
            } footer: {
                if settings.automaticMemories && !settings.includeMemories {
                    Text("Automatically Save Memories is still on in Settings.")
                }
            }
            template("memory", "Memory Instructions", height: 120)
            if let memories = preview?.memories, !memories.isEmpty {
                Section("Included Memories") {
                    ForEach(memories, id: \.self) { Text($0).textSelection(.enabled) }
                }
            }
        case .openUI:
            Section { Toggle("OpenUI", isOn: $settings.isOpenUIEnabled) }
            editor("openUI", "OpenUI Prompt", settings.openUIInstructions,
                   AppSettings.builtInOpenUIInstructions, height: 340, save: settings.setOpenUIInstructions)
        case .definitions:
            Section("Chat Tools") {
                ForEach(ChatToolGroup.allCases.filter { chat.project != nil || $0 != .decision }, id: \.self) { group in
                    if group == .calendar || group == .integrations {
                        // Keep saved opt-outs until the user explicitly restores access.
                        if settings.disabledToolGroups.contains(group) {
                            Button("Enable \(group.title) in Chat") { settings.disabledToolGroups.remove(group) }
                        }
                    } else {
                        Toggle(isOn: enabled(group)) {
                            Text(group == .history && chat.project == nil ? "Search Chats and Inspect Projects" : group.title)
                            if let preview, !settings.disabledToolGroups.contains(group),
                               !preview.tools.contains(where: { $0.group == group }), let reason = group.unavailableReason {
                                Text(reason)
                            }
                        }
                    }
                }
            }
            if let preview {
                ForEach(preview.tools.sorted { $0.name < $1.name }) { tool in
                    toolDefinition(tool, original: preview.defaultToolDescriptions[tool.name] ?? tool.description)
                }
            }
        case .desktop:
            template("desktop", "Desktop Tool Instructions",
                     footer: "Applies to questions, chat search, web research and connected apps.")
        case .web:
            template("web", "Web Search Instructions", footer: datedPromptFooter)
        case .browser:
            template("browser", "Browser Instructions", footer: "Applies to live tabs mentioned in chat.")
        case .calendar:
            template("calendar", "Calendar Instructions", footer: datedPromptFooter)
        case .decision:
            template("decision", "Decision Model Instructions")
        case .folder: folder
        case .overview, .skills, .conversation, .draft: EmptyView()
        }
    }

    private var datedPromptFooter: String {
        "Applies to all chats. {date} is the local date when the message is sent."
    }

    @ViewBuilder private func template(_ key: String, _ title: String, height: CGFloat = 240, footer: String? = nil) -> some View {
        if let original = preview?.defaultPromptSections[key] {
            editor(key, title, settings.promptSections[key] ?? original, original, height: height, footer: footer) {
                try settings.setPromptSection(key, text: $0 == original ? nil : $0)
            }
        }
    }

    private func editor(_ key: String, _ title: String, _ saved: String, _ original: String,
                        height: CGFloat = 185, footer: String? = nil,
                        save: @escaping (String) throws -> Void) -> some View {
        Section {
            ContextPromptEditor(title: title, saved: saved, original: original, height: height,
                                draft: $edits[key], save: save)
        } header: {
            Text(title)
        } footer: {
            Text(footer ?? "Applies to future messages in every chat.")
        }
    }

    private func enabled(_ group: ChatToolGroup) -> Binding<Bool> {
        Binding(get: { !settings.disabledToolGroups.contains(group) }, set: { enabled in
            if enabled { settings.disabledToolGroups.remove(group) }
            else { settings.disabledToolGroups.insert(group) }
        })
    }

    private func toolDefinition(_ tool: ChatContextPreview.Tool, original: String) -> some View {
        Section {
            HStack(alignment: .top) {
                Text(tool.description).textSelection(.enabled)
                Spacer()
                Button("Edit…") {
                    edit = Edit(title: tool.name, text: tool.description, original: original,
                                scope: "Applies to this tool in every chat.") {
                        try settings.setPromptSection(tool.name, text: $0 == original ? nil : $0, tool: true)
                    }
                }
                .accessibilityLabel("Edit \(tool.name) description")
            }
            FormDisclosure("Parameters") {
                Text(tool.parameters).font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        } header: {
            Text(tool.name).monospaced().textSelection(.enabled)
        }
    }

    @ViewBuilder private var folder: some View {
        Section {
            Toggle("Filesystem", isOn: Binding(get: { chat.contextFolder != nil }, set: { enabled in
                if enabled { choosingFolder = true } else { chat.contextFolder = nil }
            }))
            if let folder = chat.contextFolder {
                HStack {
                    Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                    Spacer()
                    Button("Change…") { choosingFolder = true }
                }
            }
        } footer: {
            if chat.project?.folder != nil {
                Text("The project folder is restored when you reopen this chat. Change it permanently in Project Settings.")
            }
            if chat.isProjectFolder {
                Text("Fritz can read, create and edit project files and move them to the Trash.")
            } else if chat.contextFolder != nil {
                Text("Temporary folders are read-only.")
            }
            Text("Folder instructions and requested files can be sent to the model.")
        }
        template("folder", "Filesystem Instructions", height: 280,
                 footer: "App template. {folder}, {access} and {maxTurns} use the current path, permissions and turn limit.")
        template("folderHeader", "Folder Guidance Introduction", height: 70)
        folderGuidance
    }

    @ViewBuilder private var folderGuidance: some View {
        if let original = preview?.defaultFolderInstructions, let folder = chat.contextFolder {
            let text = chat.folderInstructions ?? original
            Section {
                if !text.isEmpty {
                    FormDisclosure("Folder Instructions") {
                        Text(text).textSelection(.enabled)
                    }
                }
                HStack {
                    Button("Edit…") {
                        edit = Edit(title: "AGENTS.md", text: text, original: original,
                                    scope: "Only for this open chat. The file stays unchanged.") { text in
                            guard chat.contextFolder == folder else { throw AgentFailure(message: "The attached folder changed.") }
                            guard text == original || text.utf8.count <= 32 * 1024 else {
                                throw AgentFailure(message: "Folder guidance must fit in 32 KiB.")
                            }
                            chat.folderInstructions = text == original ? nil : text
                        }
                    }
                    .accessibilityLabel("Edit AGENTS.md")
                    openInstruction("AGENTS.md", in: folder)
                }
            } header: {
                Text("AGENTS.md")
            } footer: {
                if text.isEmpty { Text("Omitted for this chat") }
            }
        }
        if let folder = chat.contextFolder {
            ForEach(chat.nestedInstructions) { read in
                Section {
                    if !read.worker {
                        FormDisclosure("Last Read") {
                            InstructionExcerpt(read: read, repository: chat.repository)
                                .id(read.callID)
                        }
                    }
                    openInstruction(read.path, in: folder)
                } header: {
                    Text(verbatim: read.path).textCase(nil).textSelection(.enabled)
                } footer: {
                    if read.worker { Text("Read by a worker") }
                }
            }
        }
    }

    private func openInstruction(_ path: String, in folder: URL) -> some View {
        Button("Open") {
            do {
                guard chat.contextFolder == folder else { throw AgentFailure(message: "The attached folder changed.") }
                let file = try FolderInstructionFile.url(path, in: folder)
                if !NSWorkspace.shared.open(file) {
                    openFileError = "Choose a default app for Markdown files in Finder."
                }
            } catch {
                openFileError = error.localizedDescription
            }
        }
        .accessibilityLabel("Open \(path)")
        .help("Open \(path) in the default Markdown app")
    }

    private var overview: some View {
        SettingsForm {
            if let preview {
                Section {
                    LabeledContent("System", value: preview.systemTokens.formatted())
                    LabeledContent("Tools", value: preview.toolTokens.formatted())
                    LabeledContent("History", value: preview.historyTokens.formatted())
                    LabeledContent("Estimated input", value: "≈\(preview.estimatedTokens.formatted()) tokens")
                        .fontWeight(.medium)
                } header: {
                    Text("Next Message")
                } footer: {
                    if chat.selectedModel == nil {
                        Text("Select a model to include conversation history.")
                    } else {
                        Text("Before further compaction. Excludes the draft and its attachments.")
                    }
                }
            }
            if let usage = chat.contextUsage {
                Section {
                    LabeledContent("Last context usage", value: usage.tokenDescription)
                    ProgressView(value: min(Double(usage.used) / Double(usage.total), 1)).accessibilityHidden(true)
                }
            }
            if let preview, !preview.system.isEmpty {
                Section("Full System Prompt") {
                    Text(preview.system).textSelection(.enabled)
                }
            }
        }
        .monospacedDigit()
    }

    private var draftPage: some View {
        SettingsForm {
            Section("Message") {
                TextEditor(text: $chat.draft).scrollContentBackground(.hidden)
                    .accessibilityLabel("Draft").frame(height: 180)
                    .disabled(chat.isResponding || chat.isImportingAttachments)
            }
            if !chat.attachments.isEmpty {
                Section("Attachments") {
                    ForEach(chat.attachments) { file in
                        HStack {
                            Label(file.name, systemImage: file.systemImage).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if case .text(let text) = file.payload {
                                Button("Edit…") {
                                    edit = Edit(title: file.name, text: text, original: text,
                                                scope: "Changes are saved in the draft. The file stays unchanged.") {
                                        try chat.editAttachment(file, text: $0)
                                    }
                                }
                                .accessibilityLabel("Edit \(file.name)")
                            }
                            Button("Remove", systemImage: "minus.circle") { chat.removeAttachment(file.id) }
                                .labelStyle(.iconOnly)
                                .accessibilityLabel("Remove \(file.name)")
                        }
                        .disabled(chat.hasPendingWork)
                    }
                }
            }
            if !loading, let draft, draft != chat.draft.trimmingCharacters(in: .whitespacesAndNewlines) {
                Section("Message with References and Attachments") {
                    Text(draft).textSelection(.enabled)
                }
            }
        }
    }

    private var historyScope: String {
        "Edits affect the model’s context while this chat is open. The saved transcript stays unchanged."
    }

    @ViewBuilder private var conversation: some View {
        let indices = history.indices.filter { history[$0].sequence != nil }
        if !indices.isEmpty || !chat.historyEdits.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Text(historyScope).font(.footnote).foregroundStyle(.secondary)
                    if !chat.historyEdits.isEmpty {
                        Button("Restore Original History") { chat.historyEdits = .init() }
                            .buttonStyle(FritzButtonStyle(.content))
                    }
                    ForEach(indices, id: \.self) { index in
                        let message = history[index]
                        historyField(message.contextTitle, .message(message.sequence, message.content))
                        ForEach(message.tools, id: \.id) { tool in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(tool.name).font(.headline).monospaced()
                                historyField("Arguments", .arguments(tool.id, tool.arguments))
                                historyField("Result", .result(tool.id, tool.result))
                            }
                            .padding(.leading, 16)
                        }
                        Divider()
                    }
                }
                .padding(20)
            }
        } else if !loading, error == nil {
            ContentUnavailableView(chat.selectedModel == nil ? "Choose a Model to See History" : "No Earlier Messages",
                                   systemImage: "bubble.left.and.bubble.right")
        }
    }

    private func historyField(_ title: String, _ field: ContextHistoryEdits.Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("Edit…") {
                    edit = Edit(title: title, text: chat.historyEdits[field], original: field.original,
                                scope: historyScope) { try chat.historyEdits.set($0, for: field) }
                }
                .accessibilityLabel("Edit \(title)")
                .buttonStyle(FritzButtonStyle(.content))
            }
            if case .message = field {
                Text(chat.historyEdits[field]).textSelection(.enabled)
            } else {
                Text(chat.historyEdits[field]).monospaced().textSelection(.enabled)
            }
        }
    }

    private func load() async {
        loading = true
        error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            if preview != nil { try await Task.sleep(for: .milliseconds(200)) }
            let result = try await chat.previewContext(tabs: tabs, calendar: calendar, integrations: integrations)
            try Task.checkCancellation()
            (preview, history, draft) = result
        } catch {
            guard !Task.isCancelled else { return }
            preview = nil
            history = []
            draft = nil
            self.error = error.localizedDescription
        }
    }
}

private struct InstructionExcerpt: View {
    let read: NestedInstructionRead
    let repository: ChatRepository
    @State private var text: String?
    @State private var error: String?

    var body: some View {
        Group {
            if let error {
                Text(error).foregroundStyle(.secondary)
            } else if let text {
                if text.isEmpty {
                    Text("No text returned").foregroundStyle(.secondary)
                } else {
                    Text(verbatim: text).textSelection(.enabled)
                }
            } else {
                ProgressView().controlSize(.small).accessibilityLabel("Loading file excerpt")
            }
        }
        .task {
            do {
                let excerpt = try await read.excerpt(in: repository)
                try Task.checkCancellation()
                text = excerpt
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct ContextSkills: View {
    let settings: AppSettings
    @Binding var enabled: Bool
    @State private var choosing = false
    @State private var selection: URL?
    @State private var removal: ChatSkill?
    @State private var error: String?

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Skills", isOn: $enabled)
                HStack {
                    Button("Import Skills…") { choosing = true }
                        .disabled(selection != nil)
                    if selection != nil {
                        ProgressView().controlSize(.small).accessibilityLabel("Importing skills")
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Choose a SKILL.md file or a folder of skills. Review each copy before enabling it. The selected model receives enabled names and descriptions, then instructions on request.")
                    if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                }
            }
            ForEach(settings.skills) { skill in
                Section {
                    Toggle(skill.name, isOn: Binding(get: { skill.enabled }, set: { value in
                        save(settings.skills.map { item in
                            var copy = item
                            if copy.id == skill.id { copy.enabled = value }
                            return copy
                        })
                    }))
                    .disabled(!enabled)
                    FormDisclosure("Instructions") {
                        Text(verbatim: skill.instructions)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    Button("Remove…", role: .destructive) { removal = skill }
                        .accessibilityLabel("Remove \(skill.name)")
                } footer: {
                    Text(verbatim: skill.description).textSelection(.enabled)
                }
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.text, .folder]) { result in
            do { selection = try result.get() }
            catch { self.error = error.localizedDescription }
        }
        .task(id: selection) {
            guard let selection else { return }
            error = nil
            defer { self.selection = nil }
            do {
                let additions = try await ChatSkill.discover(in: selection)
                try Task.checkCancellation()
                save(settings.skills + additions)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .confirmationDialog("Remove \(removal?.name ?? "") from Fritz?",
                            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            titleVisibility: .visible, presenting: removal) { skill in
            Button("Remove", role: .destructive) { save(settings.skills.filter { $0.id != skill.id }) }
        }
    }

    private func save(_ skills: [ChatSkill]) {
        do {
            try settings.setSkills(skills)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct ContextPromptEditor: View {
    let title: String
    let saved: String
    let original: String
    let height: CGFloat
    @Binding var draft: String?
    @FocusState private var focused: Bool
    let save: (String) throws -> Void
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextEditor(text: Binding(get: { draft ?? saved }, set: { draft = $0 }))
                .scrollContentBackground(.hidden)
                .accessibilityLabel(title)
                .focused($focused)
                .frame(height: height)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Restore Default") { draft = original }
                    .disabled((draft ?? saved) == original)
                Spacer()
                if draft != nil {
                    Button("Cancel") { draft = nil; error = nil }
                }
                Button("Save") {
                    do {
                        try save(draft ?? saved)
                        draft = nil
                        error = nil
                    } catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(focused ? KeyboardShortcut("s") : nil)
                .buttonStyle(FritzButtonStyle(.primary))
                .disabled(draft == nil || draft == saved)
            }
        }
    }
}
