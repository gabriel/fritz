import FormsUI
import FritzChatUI
import SwiftUI
import UniformTypeIdentifiers

struct ModelPicker: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var openingFile = false

    private var matching: [LocalModel] {
        workspace.models.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                FormSearchField("Search models", text: $query)
                List {
                    let installed = matching.filter { workspace.installed.contains($0.id) }
                    if !installed.isEmpty {
                        Section("Installed") {
                            ForEach(installed) { model in
                                Button {
                                    select(model.id)
                                } label: {
                                    HStack {
                                        Text(model.name)
                                        Spacer()
                                        if model.id == workspace.history.chat?.model {
                                            Image(systemName: "checkmark").foregroundStyle(.tint)
                                                .accessibilityLabel("Selected")
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    let available = matching.filter { !workspace.installed.contains($0.id) }
                    if !available.isEmpty {
                        Section("Download from Hugging Face") {
                            ForEach(available) { model in
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(model.name)
                                        Text("\(size(model.size)) · \(model.memoryGB) GB memory recommended")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    FritzIconButton("Download", systemImage: "arrow.down.circle") {
                                        workspace.install(model)
                                    }
                                    .accessibilityLabel("Download \(model.name)")
                                    .disabled(workspace.reply != nil)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .overlay {
                    if matching.isEmpty { ContentUnavailableView.search(text: query) }
                }
                .disabled(workspace.download != nil)
                if let download = workspace.download {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(download.model.name).lineLimit(1)
                            ProgressView(value: Double(download.bytes), total: Double(download.model.size))
                            Text(download.checking ? "Checking…" : "\(size(download.bytes)) of \(size(download.model.size))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        FritzButton("Cancel", role: .cancel, action: workspace.stop)
                    }
                } else if let error = workspace.downloadError {
                    ChatErrorMessage(content: error) { workspace.downloadError = nil }
                }
                HStack {
                    FritzButton("Open GGUF…") { openingFile = true }
                        .disabled(workspace.download != nil)
                    Spacer()
                    Text(workspace.modelsDirectory.path(percentEncoded: false))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(workspace.modelsDirectory.path)
                }
            }
            .padding(16)
            .navigationTitle("Models")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(workspace.download != nil)
                }
            }
        }
        .frame(width: 490, height: 520)
        .onAppear {
            workspace.refreshModels()
            workspace.downloadError = nil
        }
        .onChange(of: workspace.download?.model.id) { previous, current in
            if let previous, current == nil, workspace.installed.contains(previous),
               workspace.history.chat?.model == previous { dismiss() }
        }
        .onDisappear { if workspace.download != nil { workspace.stop() } }
        .fileImporter(isPresented: $openingFile, allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data]) { result in
            do {
                let url = try result.get()
                guard url.isFileURL, url.pathExtension.lowercased() == "gguf" else {
                    throw ChatFailure("Choose a GGUF chat model.")
                }
                select(url.path)
            } catch CocoaError.userCancelled {
                return
            } catch { workspace.downloadError = error.localizedDescription }
        }
    }

    private func select(_ model: String) {
        workspace.selectModel(model)
        if workspace.history.chat?.model == model { dismiss() }
    }

    private func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }
}
