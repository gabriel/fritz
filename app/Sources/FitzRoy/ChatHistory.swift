import Foundation
import FritzState

struct Project: Identifiable, Equatable {
    let id: Int64
    let name: String
    let currentChat: Int64?
}

struct Chat: Identifiable, Equatable {
    let id: Int64
    let title: String
    let model: String?
}

struct Turn: Identifiable, Equatable {
    enum Outcome: String { case complete, truncated, stopped, interrupted, failed }

    let id: Int64
    let prompt: String
    let response: String
    let outcome: Outcome
    let error: String?

    var messages: [Message] {
        guard outcome == .complete || outcome == .truncated else { return [] }
        return [Message(role: .user, content: prompt), Message(role: .assistant, content: response)]
    }
}

struct ChatHistory {
    let projects: [Project]
    let project: Project?
    let chats: [Chat]
    let chat: Chat?
    var draft: String
    let turns: [Turn]
}

/// Only the selected project's chat list and current transcript are materialized.
/// An unfinished turn is recoverable even if the process exits during inference.
struct ChatDatabase {
    private let db: StateDatabase

    init(url: URL) throws {
        db = try StateDatabase(url: url, migrations: ["""
            CREATE TABLE projects (
                id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE COLLATE NOCASE,
                selected INTEGER NOT NULL DEFAULT 0, current_chat INTEGER, model TEXT
            );
            CREATE TABLE chats (
                id INTEGER PRIMARY KEY AUTOINCREMENT, project INTEGER NOT NULL REFERENCES projects ON DELETE CASCADE,
                title TEXT, draft TEXT NOT NULL DEFAULT '', model TEXT
            );
            CREATE INDEX project_chats ON chats(project, id);
            CREATE TABLE turns (
                id INTEGER PRIMARY KEY AUTOINCREMENT, chat INTEGER NOT NULL REFERENCES chats ON DELETE CASCADE,
                prompt TEXT NOT NULL, response TEXT NOT NULL DEFAULT '', outcome TEXT NOT NULL DEFAULT 'interrupted',
                error TEXT
            );
            CREATE INDEX chat_turns ON turns(chat, id);
            INSERT INTO projects(name, selected, current_chat) VALUES ('First Project', 1, 1);
            INSERT INTO chats(project) VALUES (1);
            """], schema: [
                "projects": ["id", "name", "selected", "current_chat", "model"],
                "chats": ["id", "project", "title", "draft", "model"],
                "turns": ["id", "chat", "prompt", "response", "outcome", "error"],
            ])
    }

    func history() throws -> ChatHistory {
        let rows = try db.query("SELECT id, name, selected, current_chat FROM projects ORDER BY id")
        let projects = try rows.map { row in
            Project(id: try row.id(), name: try row.text("name"), currentChat: row["current_chat"]?.integer)
        }
        let selected = rows.firstIndex { $0["selected"]?.integer == 1 }
        let project = selected.map { projects[$0] } ?? projects.first
        guard let project else {
            return ChatHistory(projects: [], project: nil, chats: [], chat: nil, draft: "", turns: [])
        }
        let chats = try db.query("""
            SELECT id, title, substr(draft, 1, 70) AS preview, model
            FROM chats WHERE project = ? ORDER BY id DESC
            """, [.integer(project.id)]).map { row in
            let preview = try row.text("preview").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return Chat(id: try row.id(), title: row["title"]?.string ?? (preview.isEmpty ? "New Chat" : preview),
                        model: row["model"]?.string)
        }
        guard let chat = chats.first(where: { $0.id == project.currentChat }) ?? chats.first else {
            throw StateDatabaseError("This project has no chat.")
        }
        let draft = try db.query("SELECT draft FROM chats WHERE id = ?", [.integer(chat.id)]).first?.text("draft") ?? ""
        let turns = try db.query("SELECT * FROM turns WHERE chat = ? ORDER BY id", [.integer(chat.id)]).map { row in
            guard let outcome = Turn.Outcome(rawValue: try row.text("outcome")) else {
                throw StateDatabaseError("This chat contains an unsupported response.")
            }
            return Turn(id: try row.id(), prompt: try row.text("prompt"), response: try row.text("response"),
                        outcome: outcome, error: row["error"]?.string)
        }
        return ChatHistory(projects: projects, project: project, chats: chats, chat: chat, draft: draft, turns: turns)
    }

    func change(_ edit: () throws -> Void) throws -> ChatHistory {
        try db.transaction {
            try edit()
            return try history()
        }
    }

    func createProject(_ name: String) throws {
        let row = try db.query("INSERT INTO projects(name) VALUES (?) RETURNING id", [.text(name)])
        guard let id = try row.first?.id() else { throw StateDatabaseError("Could not create this project.") }
        try selectProject(id)
        try newChat(in: id)
    }

    func selectProject(_ id: Int64) throws {
        try db.execute("UPDATE projects SET selected = (id = ?)", [.integer(id)])
    }

    func renameProject(_ id: Int64, name: String) throws {
        try db.execute("UPDATE projects SET name = ? WHERE id = ?", [.text(name), .integer(id)])
    }

    func deleteProject(_ id: Int64) throws {
        try db.execute("DELETE FROM projects WHERE id = ?", [.integer(id)])
    }

    func newChat(in project: Int64) throws {
        let rows = try db.query("INSERT INTO chats(project, model) SELECT id, model FROM projects WHERE id = ? RETURNING id",
                                [.integer(project)])
        guard let id = try rows.first?.id() else { throw StateDatabaseError("Could not create this chat.") }
        try selectChat(id, in: project)
    }

    func selectChat(_ id: Int64, in project: Int64) throws {
        try db.execute("UPDATE projects SET current_chat = ? WHERE id = ? AND EXISTS (SELECT 1 FROM chats WHERE id = ? AND project = ?)",
                       [.integer(id), .integer(project), .integer(id), .integer(project)])
    }

    func renameChat(_ id: Int64, title: String) throws {
        try db.execute("UPDATE chats SET title = ? WHERE id = ?", [.text(title), .integer(id)])
    }

    func deleteChat(_ id: Int64, in project: Int64) throws {
        try db.execute("DELETE FROM chats WHERE id = ? AND project = ?", [.integer(id), .integer(project)])
        if let next = try db.query("SELECT id FROM chats WHERE project = ? ORDER BY id DESC LIMIT 1",
                                   [.integer(project)]).first?.id() {
            try selectChat(next, in: project)
        } else {
            try newChat(in: project)
        }
    }

    func selectModel(_ model: String, chat: Int64, project: Int64) throws {
        try db.execute("UPDATE chats SET model = ? WHERE id = ?", [.text(model), .integer(chat)])
        try db.execute("UPDATE projects SET model = ? WHERE id = ?", [.text(model), .integer(project)])
    }

    func saveDraft(_ text: String, chat: Int64) throws {
        try db.execute("UPDATE chats SET draft = ? WHERE id = ?", [.text(text), .integer(chat)])
    }

    func begin(_ prompt: String, chat: Int64) throws {
        let title = String(prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(70))
        try db.execute("UPDATE chats SET draft = '', title = COALESCE(title, ?) WHERE id = ?", [.text(title), .integer(chat)])
        try db.execute("INSERT INTO turns(chat, prompt) VALUES (?, ?)", [.integer(chat), .text(prompt)])
    }

    /// Preserve a draft typed during generation. If there is no new draft,
    /// restore the unsent prompt instead of leaving an empty exchange.
    func restoreDraft(_ draft: String, chat: Int64, turn: Int64) throws -> Bool {
        guard try db.query("UPDATE chats SET draft = ? WHERE id = ? AND draft = '' RETURNING id",
                           [.text(draft), .integer(chat)]).first != nil else { return false }
        try db.execute("DELETE FROM turns WHERE id = ? AND chat = ?", [.integer(turn), .integer(chat)])
        return true
    }

    func finish(_ id: Int64, response: String, outcome: Turn.Outcome, error: String?) throws {
        try db.execute("UPDATE turns SET response = ?, outcome = ?, error = ? WHERE id = ?",
                       [.text(response), .text(outcome.rawValue), error.map(SQLValue.text) ?? .null, .integer(id)])
    }
}

private extension Dictionary where Key == String, Value == SQLValue {
    func id() throws -> Int64 {
        guard let id = self["id"]?.integer else { throw StateDatabaseError("Missing record ID.") }
        return id
    }

    func text(_ column: String) throws -> String {
        guard let value = self[column]?.string else { throw StateDatabaseError("Missing \(column) in chat history.") }
        return value
    }
}
