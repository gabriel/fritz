import Foundation
import Observation

@MainActor @Observable
final class Workspace {
    struct Reply {
        let project: Int64
        let chat: Int64
        let turn: Int64
        let title: String
        var loading: Double?
        var text = ""
    }

    struct Download {
        let model: LocalModel
        var bytes: Int64 = 0
        var checking = false
    }

    private let db: ChatDatabase
    private let runtime: NativeRuntime
    let modelsDirectory: URL
    private(set) var history: ChatHistory
    private(set) var reply: Reply?
    private(set) var download: Download?
    private(set) var installed: Set<String> = []
    private var failures: [Int64: String] = [:]
    private var task: Task<Void, Never>?
    var storageError: String?
    var downloadError: String?

    init(database: URL, modelsDirectory: URL, runtime: NativeRuntime) throws {
        db = try ChatDatabase(url: database)
        history = try db.history()
        self.runtime = runtime
        self.modelsDirectory = modelsDirectory
        refreshModels()
    }

    var models: [LocalModel] { runtime.catalog }
    var canSend: Bool {
        task == nil && history.chat?.model != nil && !history.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var currentError: String? { history.chat.flatMap { failures[$0.id] } }

    func refreshModels() {
        installed = Set(models.compactMap { model in
            let path = modelsDirectory.appending(path: model.file).path
            return FileManager.default.isReadableFile(atPath: path) ? model.id : nil
        })
    }

    func modelName(_ id: String) -> String {
        if let model = models.first(where: { $0.id == id }) { return model.name }
        if id.hasPrefix("/") { return URL(filePath: id).deletingPathExtension().lastPathComponent }
        return "Unavailable Model"
    }

    func createProject(_ name: String) { change { try db.createProject(name) } }
    func renameProject(_ id: Int64, name: String) { change { try db.renameProject(id, name: name) } }
    func deleteProject(_ id: Int64) {
        guard reply?.project != id else { return }
        change { try db.deleteProject(id) }
    }
    func selectProject(_ id: Int64) {
        guard id != history.project?.id, history.projects.contains(where: { $0.id == id }) else { return }
        change { try db.selectProject(id) }
    }

    func newChat() {
        guard let project = history.project else { return }
        change { try db.newChat(in: project.id) }
    }

    func selectChat(_ id: Int64) {
        guard let project = history.project, history.chats.contains(where: { $0.id == id }) else { return }
        change { try db.selectChat(id, in: project.id) }
    }

    func showReply() {
        guard let reply else { return }
        change {
            try db.selectProject(reply.project)
            try db.selectChat(reply.chat, in: reply.project)
        }
    }

    func renameChat(_ id: Int64, title: String) { change { try db.renameChat(id, title: title) } }
    func deleteChat(_ id: Int64) {
        guard let project = history.project, history.chat?.id == id, reply?.chat != id else { return }
        change { try db.deleteChat(id, in: project.id) }
    }

    func editDraft(_ draft: String, chat: Int64) {
        guard history.chat?.id == chat, draft != history.draft else { return }
        do {
            try db.saveDraft(draft, chat: chat)
            history.draft = draft
        } catch {
            storageError = error.localizedDescription
        }
    }

    func selectModel(_ model: String) {
        guard let chat = history.chat, let project = history.project, chat.id != reply?.chat else { return }
        if model.hasPrefix("/") {
            guard URL(filePath: model).pathExtension.lowercased() == "gguf" else { return }
        } else {
            guard installed.contains(model) else { return }
        }
        change { try db.selectModel(model, chat: chat.id, project: project.id) }
        failures[chat.id] = nil
    }

    func install(_ model: LocalModel) {
        guard task == nil, let chat = history.chat else { return }
        downloadError = nil
        download = Download(model: model)
        let request = ModelRequest(operation: .download, directory: modelsDirectory.path, model: model.id)
        task = Task {
            defer {
                download = nil
                task = nil
            }
            do {
                try await runtime.run(request) { event in
                    download?.bytes = event.downloaded ?? 0
                    download?.checking = event.status == "checking"
                }
                refreshModels()
                guard installed.contains(model.id) else {
                    throw ChatFailure("The download ended before the model was installed. Retry the download.")
                }
                if history.chat?.id == chat.id { selectModel(model.id) }
            } catch {
                if !Task.isCancelled { downloadError = error.localizedDescription }
            }
        }
    }

    func send() {
        guard canSend, let project = history.project, let chat = history.chat, let model = chat.model else { return }
        let draft = history.draft
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let messages = history.turns.flatMap(\.messages) + [Message(role: .user, content: prompt)]
        guard change({ try db.begin(prompt, chat: chat.id) }), let turn = history.turns.last else { return }

        failures[chat.id] = nil
        reply = Reply(project: project.id, chat: chat.id, turn: turn.id, title: history.chat?.title ?? chat.title)
        let request = ModelRequest(operation: .chat, directory: modelsDirectory.path, model: model, messages: messages)
        task = Task { await generate(request, draft: draft) }
    }

    private func generate(_ request: ModelRequest, draft: String) async {
        defer {
            reply = nil
            task = nil
        }
        do {
            var outcome: Turn.Outcome?
            try await runtime.run(request) { event in
                switch event.type {
                case .loading: reply?.loading = event.fraction
                case .generating: reply?.loading = nil
                case .delta: reply?.text += event.text ?? ""
                case .complete:
                    guard let text = event.text, !text.isEmpty else { throw ChatFailure("The response was empty.") }
                    reply?.text = text
                    outcome = event.truncated == true ? .truncated : .complete
                case .progress, .error: throw ChatFailure("Unexpected event from the local model.")
                }
            }
            guard let outcome else { throw ChatFailure("The local model stopped before completing its response.") }
            finish(draft: draft, outcome: outcome)
        } catch {
            if Task.isCancelled {
                finish(draft: draft, outcome: .stopped)
            } else {
                finish(draft: draft, outcome: .failed, error: error.localizedDescription)
            }
        }
    }

    private func finish(draft: String, outcome: Turn.Outcome, error: String? = nil) {
        guard let reply else { return }
        var restored = false
        let saved = change {
            if reply.text.isEmpty {
                restored = try db.restoreDraft(draft, chat: reply.chat, turn: reply.turn)
            }
            if !restored {
                try db.finish(reply.turn, response: reply.text, outcome: outcome, error: error)
            }
        }
        if saved && restored { failures[reply.chat] = error }
    }

    func dismissError() {
        if let chat = history.chat { failures[chat.id] = nil }
    }

    func stop() { task?.cancel() }

    func shutdown() async {
        stop()
        await task?.value
        await runtime.shutdown()
    }

    @discardableResult
    private func change(_ edit: () throws -> Void) -> Bool {
        do {
            history = try db.change(edit)
            return true
        } catch {
            storageError = error.localizedDescription
            return false
        }
    }
}
