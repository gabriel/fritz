import FritzChatCore
import SwiftUI

public struct ChatHistoryPopover<ID: Hashable & Sendable>: View {
    private let canSwitch: Bool
    private let canEdit: (ID) -> Bool
    private let load: @MainActor () async throws -> [ChatHistoryItem<ID>]
    private let select: @MainActor (ID) async -> Void
    private let updateSession: @MainActor (ID, ChatHistoryAction) async throws -> Void

    public init(canSwitch: Bool, canEdit: @escaping (ID) -> Bool = { _ in true },
                load: @escaping @MainActor () async throws -> [ChatHistoryItem<ID>],
                select: @escaping @MainActor (ID) async -> Void,
                update: @escaping @MainActor (ID, ChatHistoryAction) async throws -> Void) {
        self.canSwitch = canSwitch
        self.canEdit = canEdit
        self.load = load
        self.select = select
        self.updateSession = update
    }

    @Environment(\.dismiss) private var dismiss
    @State private var sessions: [ChatHistoryItem<ID>] = []
    @State private var archived = false
    @State private var query = ""
    @State private var deleting: ChatHistoryItem<ID>?
    @State private var loading = true
    @State private var error: String?

    private var matches: [ChatHistoryItem<ID>] {
        sessions.filter { $0.archived == archived && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
    }

    public var body: some View {
        VStack(spacing: 10) {
            Picker("Chat History", selection: $archived) {
                Text("Previous Chats").tag(false)
                Text("Archived").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            TextField("Search titles", text: $query)
                .textFieldStyle(.roundedBorder)
            if let error {
                Text(error).foregroundStyle(.red)
                Button("Retry") { Task { await refresh() } }
            }
            List(matches) { session in
                HStack {
                    Button {
                        dismiss()
                        Task { await select(session.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: session.title).lineLimit(1)
                            Text(session.updated, format: .dateTime.month().day().year().hour().minute())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(session.archived)
                    Button(session.archived ? "Restore" : "Archive",
                           systemImage: session.archived ? "arrow.uturn.backward" : "archivebox") {
                        update(session, action: session.archived ? .restore : .archive)
                    }
                    .disabled(!canEdit(session.id))
                    .help(session.archived ? "Restore Chat" : "Archive Chat")
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = session }
                        .disabled(!canEdit(session.id))
                        .help("Delete Chat")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding(.vertical, 3)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if loading {
                    ProgressView().controlSize(.small)
                } else if matches.isEmpty && error == nil {
                    Text(query.isEmpty ? (archived ? "No archived chats" : "No previous chats") : "No matches")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(width: 360, height: 360)
        .disabled(loading || !canSwitch)
        .task { await refresh() }
        .alert("Delete Chat?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { session in
            Button("Delete", role: .destructive) { update(session, action: .delete) }
            Button("Cancel", role: .cancel) {}
        } message: { session in
            Text("“\(session.title)” and its chat history and draft will be permanently deleted.")
        }
    }

    private func update(_ session: ChatHistoryItem<ID>, action: ChatHistoryAction) {
        loading = true
        Task {
            do {
                try await updateSession(session.id, action)
                await refresh()
            } catch {
                self.error = error.localizedDescription
                loading = false
            }
        }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            sessions = try await load()
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
