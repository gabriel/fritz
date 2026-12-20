import SwiftUI

struct ChatHistory: View {
    let workspace: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var archived = false
    @State private var query = ""
    @State private var deleting: ChatRepository.Session?
    @State private var loading = true
    @State private var error: String?

    private var matches: [ChatRepository.Session] {
        workspace.sessions.filter {
            $0.id != workspace.selectedChat?.threadID && $0.archived == archived
                && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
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
                        Task { await workspace.switchChat(to: session.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: session.title).lineLimit(1)
                            if let project = workspace.projects.first(where: { $0.id == session.projectID }) {
                                Text(verbatim: project.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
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
                    .help(session.archived ? "Restore Chat" : "Archive Chat")
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = session }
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
        .disabled(loading || !workspace.canSwitchChat)
        .task { await refresh() }
        .alert("Delete Chat?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { session in
            Button("Delete", role: .destructive) { update(session, action: .delete) }
            Button("Cancel", role: .cancel) {}
        } message: { session in
            Text("“\(session.title)” and its saved messages, attachments and draft will be permanently deleted.")
        }
    }

    private func update(_ session: ChatRepository.Session, action: ChatRepository.HistoryAction) {
        loading = true
        Task {
            do {
                try await workspace.repository.updateSession(session.id, action: action)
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
            try await workspace.refreshSessions()
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
