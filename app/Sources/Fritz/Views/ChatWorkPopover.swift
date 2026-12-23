import SwiftUI

struct ChatWorkPopover: View {
    let store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var work: ChatWork?
    @State private var cursors: [Int64] = []
    @State private var error: String?
    @State private var retry = 0

    private struct Request: Equatable {
        let before: Int64?
        let revision: Int
        let retry: Int
    }

    var body: some View {
        let request = Request(before: cursors.last, revision: store.workRevision, retry: retry)
        VStack(alignment: .leading, spacing: 12) {
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button("Retry") { retry += 1 }
            } else if let work {
                if work.tasks.isEmpty && work.artifacts.isEmpty {
                    Text("No tasks or artifacts in this chat")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                if !work.tasks.isEmpty { section("Tasks", items: work.tasks) }
                if !work.artifacts.isEmpty {
                    Divider()
                    section("Artifacts", items: work.artifacts)
                }
                if !cursors.isEmpty || work.before != nil {
                    Divider()
                    HStack {
                        Button("Newer") { _ = cursors.popLast() }
                        .disabled(cursors.isEmpty)
                        Spacer()
                        Button("Older") {
                            if let before = work.before, cursors.last != before { cursors.append(before) }
                        }
                        .disabled(work.before == nil)
                    }
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 56)
            }
        }
        .padding()
        .frame(width: 360)
        .onChange(of: store.workRevision) { _, _ in
            if store.messages.isEmpty { cursors = [] }
        }
        .task(id: request) {
            error = nil
            do {
                let page = try await store.repository.work(store.threadID, before: request.before, active: store.activeEntryID)
                guard !Task.isCancelled else { return }
                work = page
            } catch {
                guard !Task.isCancelled else { return }
                self.error = "Could not load tasks and artifacts. \(error.localizedDescription)"
            }
        }
    }

    private func section(_ title: LocalizedStringKey, items: [ChatWork.Item]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title).font(.headline)
                Text(items.count, format: .number).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        Button {
                            dismiss()
                            store.workSource = item.source
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: item.symbol)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: item.title)
                                    Text(verbatim: item.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                .truncationMode(.tail)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .frame(height: 42)
                            .padding(.trailing, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(item.title)
                        .accessibilityHint("Show in chat")
                        .disabled(store.isPaging)
                    }
                }
            }
            .frame(height: CGFloat(min(items.count, 4)) * 42)
            .scrollBounceBehavior(.basedOnSize)
            .id(cursors.last)
        }
    }
}
