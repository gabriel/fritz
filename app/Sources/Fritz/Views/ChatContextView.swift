import Fritz
import FritzUI
import SwiftUI
import UniformTypeIdentifiers

struct ChatContextView: View {
    let chat: ChatStore
    @Bindable var settings: AppSettings
    let tabs: BrowserTabs
    let calendar: CalendarAccess
    let integrations: DesktopIntegrations
    @Environment(\.dismiss) private var dismiss

    private struct PreviewID: Equatable {
        let options: ChatContextOptions
        let model: String?
        let isResponding: Bool
        let isImportingAttachments: Bool
        let memoryRevision: UUID?
        let agentRunning: Bool
        let revision: UUID
    }

    private enum Editor: String, Identifiable {
        case system = "System Instructions"
        case compaction = "Compaction Instructions"
        case openUI = "OpenUI Prompt"
        var id: String { rawValue }
    }

    @State private var editor: Editor?
    @State private var choosingFolder = false
    @State private var managingMemories = false
    @State private var preview: ChatContextPreview?
    @State private var history: [ContextMessage] = []
    @State private var draft: String?
    @State private var error: String?
    @State private var loading = true
    @State private var revision = UUID()

    private var previewID: PreviewID? {
        guard !managingMemories else { return nil }
        return PreviewID(options: chat.contextOptions, model: chat.selectedModel?.id,
                         isResponding: chat.isResponding, isImportingAttachments: chat.isImportingAttachments,
                         memoryRevision: chat.memoryGeneration?.revision,
                         agentRunning: chat.agent.isRunning, revision: revision)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Changes apply to future messages across this workspace. Folder access is specific to this chat.")
                            .font(.callout).foregroundStyle(.secondary)
                        instructions
                        Divider()
                        memorySection
                        Divider()
                        tools
                        Divider()
                        extras
                        if history.contains(where: { $0.sequence != nil }) {
                            Divider()
                            heading("Conversation")
                            conversation.textSelection(.enabled)
                        }
                        if let draft {
                            Divider()
                            heading("Draft")
                            Text(draft).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
                Divider()
                summary
            }
            .navigationTitle("Chat Context")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(isPresented: $managingMemories) {
                FritzMemorySettingsView(agent: chat.agent, generation: chat.memoryGeneration)
                    .navigationTitle("Memories")
            }
        }
        .frame(minWidth: 500, idealWidth: 590, minHeight: 360, idealHeight: 580)
        .task(id: previewID) {
            if !managingMemories { await load() }
        }
        .sheet(item: $editor) { editor in
            switch editor {
            case .system:
                ChatInstructionsSheet(title: editor.rawValue, instructions: settings.defaultInstructions,
                                      resetValue: AppSettings.builtInInstructions,
                                      footer: "Applies to the next message in every chat in this workspace.",
                                      save: settings.setDefaultInstructions)
            case .compaction:
                if let original = preview?.defaultCompactionInstructions {
                    ChatInstructionsSheet(title: editor.rawValue, instructions: settings.compactionInstructions ?? original,
                                          resetValue: original, footer: "Applies to future summaries in this workspace.",
                                          save: settings.setCompactionInstructions)
                }
            case .openUI:
                ChatInstructionsSheet(title: editor.rawValue, instructions: settings.openUIInstructions,
                                      resetValue: AppSettings.builtInOpenUIInstructions, footer: nil,
                                      save: settings.setOpenUIInstructions)
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do { chat.contextFolder = try result.get() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func edit(_ target: Editor) -> some View {
        Button("Edit…") { editor = target }
            .buttonStyle(FritzButtonStyle(.inline))
            .accessibilityLabel("Edit \(target.rawValue)")
    }

    @ViewBuilder private var instructions: some View {
        HStack {
            heading("System Instructions")
            Spacer()
            edit(.system)
        }
        if let text = chat.chatInstructions, !text.isEmpty {
            Text(text).textSelection(.enabled)
        }
        if let preview, preview.system != chat.chatInstructions, !preview.system.isEmpty {
            DisclosureGroup("Full system prompt") {
                Text(preview.system).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        Divider()
        HStack {
            heading("Compaction Instructions")
            Spacer()
            edit(.compaction).disabled(preview == nil || !settings.harness.automaticCompaction)
        }
        Toggle("Automatically Compact History", isOn: $settings.harness.automaticCompaction)
            .toggleStyle(.switch)
        if settings.harness.automaticCompaction {
            if let text = settings.compactionInstructions ?? preview?.defaultCompactionInstructions, !text.isEmpty {
                Text(text).textSelection(.enabled)
            }
            Text("Used only when the model summarizes older messages.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(history.indices.filter { history[$0].sequence == nil }, id: \.self) { index in
            heading("Compacted History")
            Text(history[index].content).textSelection(.enabled)
        }
    }

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Memories", isOn: $settings.includeMemories).toggleStyle(.switch).font(.headline)
                Spacer()
                Button("Manage…") { managingMemories = true }
                    .buttonStyle(FritzButtonStyle(.inline))
                    .accessibilityLabel("Manage Memories")
            }
            if settings.automaticMemories && !settings.includeMemories {
                Text("Automatically Save Memories is still on in Settings.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if settings.includeMemories {
                ForEach(preview?.memories ?? [], id: \.self) { text in
                    Text("• \(text)").textSelection(.enabled)
                }
            }
        }
    }

    private func enabled(_ group: ChatToolGroup) -> Binding<Bool> {
        Binding(get: { !settings.disabledToolGroups.contains(group) }, set: { enabled in
            if enabled { settings.disabledToolGroups.remove(group) }
            else { settings.disabledToolGroups.insert(group) }
        })
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Tool Definitions")
            ForEach(ChatToolGroup.allCases, id: \.self) { group in
                HStack {
                    Toggle(group.title, isOn: enabled(group)).toggleStyle(.switch)
                    if let preview, !settings.disabledToolGroups.contains(group),
                       !preview.tools.contains(where: { $0.group == group }), let reason = group.unavailableReason {
                        Spacer()
                        Text(reason).foregroundStyle(.secondary).font(.callout)
                    }
                }
                definitions(for: group)
            }
            HStack {
                Toggle("Filesystem", isOn: Binding(get: { chat.contextFolder != nil }, set: { enabled in
                    if enabled { choosingFolder = true } else { chat.contextFolder = nil }
                })).toggleStyle(.switch)
                if let folder = chat.contextFolder {
                    Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                        .foregroundStyle(.secondary)
                    Button("Change…") { choosingFolder = true }.buttonStyle(FritzButtonStyle(.inline))
                }
            }
            Text("Folder access is read-only while this chat is open. Folder instructions and requested files can be sent to the model.")
                .font(.footnote).foregroundStyle(.secondary)
            definitions(for: nil)
        }
    }

    private func definitions(for group: ChatToolGroup?) -> some View {
        let tools = preview?.tools.filter { $0.group == group }.sorted { $0.name < $1.name } ?? []
        return ForEach(tools) { tool in
            DisclosureGroup {
                Text(tool.parameters).font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.name).monospaced().textSelection(.enabled)
                    Text(tool.description).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .padding(.leading, 12)
        }
    }

    @ViewBuilder private var extras: some View {
        HStack {
            Toggle("OpenUI", isOn: $settings.isOpenUIEnabled).toggleStyle(.switch).font(.headline)
            Spacer()
            if settings.isOpenUIEnabled { edit(.openUI) }
        }
        if settings.isOpenUIEnabled, !settings.openUIInstructions.isEmpty {
            Text(settings.openUIInstructions).textSelection(.enabled)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let error = settings.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            if let error {
                HStack {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button("Retry") { revision = UUID() }.buttonStyle(FritzButtonStyle(.inline))
                }
            } else if loading {
                ProgressView("Loading context").controlSize(.small)
            } else if let preview {
                HStack {
                    heading("Input excluding your message")
                    Spacer()
                    Text("≈\(preview.estimatedTokens.formatted()) tokens").monospacedDigit()
                }
                Text("System \(preview.systemTokens.formatted()) · Tools \(preview.toolTokens.formatted()) · History \(preview.historyTokens.formatted())")
                    .monospacedDigit().foregroundStyle(.secondary)
                if chat.selectedModel == nil {
                    Text("Select a model to include conversation history.")
                } else {
                    Text("Before further compaction. Excludes the draft and its attachments.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let usage = chat.contextUsage {
                LabeledContent("Last context usage", value: usage.tokenDescription).monospacedDigit()
                ProgressView(value: min(Double(usage.used) / Double(usage.total), 1))
                    .accessibilityHidden(true)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private var conversation: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            ForEach(history.indices.filter { history[$0].sequence != nil }, id: \.self) { index in
                let message = history[index]
                VStack(alignment: .leading, spacing: 4) {
                    Text(message.contextTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    if !message.content.isEmpty { Text(message.content) }
                    ForEach(message.tools, id: \.id) { tool in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tool.name).font(.subheadline.weight(.semibold))
                            if !tool.arguments.isEmpty {
                                Text("Arguments").font(.caption).foregroundStyle(.secondary)
                                Text(tool.arguments).monospaced()
                            }
                            if !tool.result.isEmpty {
                                Text("Result").font(.caption).foregroundStyle(.secondary)
                                Text(tool.result).monospaced()
                            }
                        }
                        .padding(.leading, 12)
                        .padding(.top, 4)
                    }
                }
            }
        }
    }

    private func load() async {
        loading = true
        error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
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
