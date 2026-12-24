import SwiftUI

public struct HuggingFaceRepository: Decodable, Sendable {
    public struct File: Decodable, Identifiable, Sendable {
        public let path: String
        public let size: UInt64
        public let id: String

        var sizeLabel: String {
            ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)
        }
    }

    public let repository: String
    public let url: URL
    public let revision: String
    public let files: [File]
}

@MainActor @Observable public final class HuggingFaceImport {
    public init() {}

    public var query = "" {
        didSet {
            guard query != oldValue else { return }
            repository = nil
            selectedPath = ""
            error = nil
        }
    }
    public var selectedPath = ""
    public private(set) var repository: HuggingFaceRepository?
    public private(set) var isLookingUp = false
    public private(set) var error: String?

    public var selectedFile: HuggingFaceRepository.File? {
        repository?.files.first { $0.path == selectedPath }
    }

    func lookup(using lookup: (String) async throws -> HuggingFaceRepository) async {
        guard !isLookingUp else { return }
        isLookingUp = true
        error = nil
        defer { isLookingUp = false }
        let input = query
        do {
            let result = try await lookup(input)
            try Task.checkCancellation()
            guard input == query else { return }
            repository = result
            selectedPath = result.files.first?.path ?? ""
        } catch is CancellationError {
            return
        } catch {
            guard input == query else { return }
            self.error = error.localizedDescription
        }
    }

}

public struct HuggingFaceImportDialog<Destination: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable private var importer: HuggingFaceImport
    private let state: LocalModelInstallState
    private let isDownloading: Bool
    private let canDownload: Bool
    private let lookup: (String) async throws -> HuggingFaceRepository
    private let install: (HuggingFaceRepository, HuggingFaceRepository.File) -> Void
    private let stop: () -> Void
    private let destination: Destination
    @State private var search: Task<Void, Never>?

    public init(importer: HuggingFaceImport, state: LocalModelInstallState,
                isDownloading: Bool, canDownload: Bool,
                lookup: @escaping (String) async throws -> HuggingFaceRepository,
                install: @escaping (HuggingFaceRepository, HuggingFaceRepository.File) -> Void,
                stop: @escaping () -> Void, @ViewBuilder destination: () -> Destination) {
        self.importer = importer
        self.state = state
        self.isDownloading = isDownloading
        self.canDownload = canDownload
        self.lookup = lookup
        self.install = install
        self.stop = stop
        self.destination = destination()
    }

    public var body: some View {
        FritzDialog("Import from Hugging Face", separatesActions: true) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    TextField("Repository", text: $importer.query, prompt: Text("owner/model or repository URL"))
                        .textFieldStyle(.roundedBorder)
                        .disabled(isDownloading || importer.isLookingUp)
                        .onSubmit { lookUp() }
                    Button("Find GGUF Files", action: lookUp)
                        .disabled(isDownloading || importer.isLookingUp || importer.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if importer.isLookingUp {
                    ProgressView("Looking up repository…").controlSize(.small)
                }
                if let error = importer.error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                }
                if let repository = importer.repository {
                    Picker("GGUF file", selection: $importer.selectedPath) {
                        ForEach(repository.files, id: \.path) { file in
                            Text("\(file.path) · \(file.sizeLabel)").tag(file.path)
                        }
                    }
                    .disabled(isDownloading)
                    destination.disabled(isDownloading)
                    switch state {
                    case .installed:
                        Label("Imported", systemImage: "checkmark.circle")
                    case .checking:
                        ProgressView("Preparing download…").progressViewStyle(.linear)
                    case let .downloading(downloaded, total, bytesPerSecond):
                        ModelDownloadProgress(downloaded: downloaded, total: total,
                                              bytesPerSecond: bytesPerSecond, showsTitle: true)
                    case .failed(let message):
                        Text(message).foregroundStyle(.red).textSelection(.enabled)
                    default:
                        EmptyView()
                    }
                    if isDownloading {
                        Button("Stop Download", action: stop)
                    } else if state != .installed {
                        Button("Download and Import") {
                            if let file = importer.selectedFile { install(repository, file) }
                        }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!canDownload || importer.selectedFile == nil)
                    }
                }
            }
            .padding(.horizontal, 24)
        } actions: {
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.top, 12)
        .frame(width: 560)
        .fritzFittedSheet()
        .onDisappear { search?.cancel() }
    }

    private func lookUp() {
        guard !importer.isLookingUp else { return }
        search = Task { await importer.lookup(using: lookup) }
    }
}
