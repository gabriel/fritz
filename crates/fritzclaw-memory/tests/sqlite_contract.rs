use fritz_state::rusqlite::{Connection, params};
use fritzclaw_memory::{PersonalMemory, fts5_search};
use uuid::Uuid;

// Adapted from ZeroClaw's recall_with_quotes_in_query and
// recall_with_asterisk_in_query. Exercise the actual project index shape.
#[test]
fn ranked_search_escapes_quotes_and_supports_prefixes() {
    let db = Connection::open_in_memory().unwrap();
    db.execute_batch(
        "CREATE TEMP TABLE memories(id TEXT NOT NULL);
         CREATE VIRTUAL TABLE temp.memories_fts USING fts5(content);
         INSERT INTO memories(rowid, id) VALUES (1, 'relevant'), (2, 'unrelated');
         INSERT INTO memories_fts(rowid, content)
         VALUES (1, 'He said hello, followed by wildcard content'),
                (2, 'unrelated recent content');",
    )
    .unwrap();
    for query in ["\"hello\"", "wild*"] {
        let matches = fts5_search(&db, query, 1).unwrap();
        assert_eq!(matches.len(), 1);
        assert_eq!(matches[0].0, "relevant");
        assert!(matches[0].1 > 0.0);
    }
    assert!(fts5_search(&db, "  ", 5).unwrap().is_empty());
}

#[test]
fn reads_and_edits_entries_from_a_zero_claw_database() {
    let root = tempfile::tempdir().unwrap();
    let directory = root.path().join("memory");
    std::fs::create_dir(&directory).unwrap();
    let file = directory.join("brain.db");
    let db = Connection::open(file).unwrap();
    db.execute_batch(
        "CREATE TABLE agents (
            id TEXT PRIMARY KEY, alias TEXT NOT NULL UNIQUE, created_at TEXT NOT NULL
         );
         CREATE TABLE memories (
            id TEXT PRIMARY KEY, key TEXT NOT NULL, content TEXT NOT NULL,
            category TEXT NOT NULL DEFAULT 'core', embedding BLOB, created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL, session_id TEXT, namespace TEXT DEFAULT 'default',
            importance REAL DEFAULT 0.5, superseded_by TEXT, agent_id TEXT NOT NULL REFERENCES agents(id),
            kind TEXT, pinned INTEGER NOT NULL DEFAULT 0, tenant_id TEXT, principal_id TEXT,
            UNIQUE (agent_id, key)
         );
         INSERT INTO agents VALUES ('existing-agent', 'default', '2025-01-01T00:00:00Z');",
    )
    .unwrap();
    let key = Uuid::new_v4();
    db.execute(
        "INSERT INTO memories(id, key, content, created_at, updated_at, agent_id)
         VALUES ('existing-row', ?1, 'Saved before FritzClaw', '2025-01-01T00:00:00Z',
                 '2025-01-01T00:00:00Z', 'existing-agent')",
        params![key.to_string()],
    )
    .unwrap();
    db.execute(
        "INSERT INTO memories(id, key, content, created_at, updated_at, agent_id, principal_id)
         VALUES ('private-row', ?1, 'Private record', '2025-01-01T00:00:00Z',
                 '2025-01-01T00:00:00Z', 'existing-agent', 'private-principal')",
        params![Uuid::new_v4().to_string()],
    )
    .unwrap();

    let store = PersonalMemory::open(root.path()).unwrap();
    assert_eq!(
        store.entries().unwrap(),
        [(key.to_string(), "Saved before FritzClaw".to_owned())]
    );
    store.save(key, "Edited in FritzClaw").unwrap();
    assert_eq!(
        db.query_row(
            "SELECT id, content FROM memories WHERE key = ?1",
            params![key.to_string()],
            |row| { Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)) }
        )
        .unwrap(),
        ("existing-row".to_owned(), "Edited in FritzClaw".to_owned())
    );
    store.delete(key).unwrap();
    assert!(store.entries().unwrap().is_empty());
    assert_eq!(
        db.query_row("SELECT content FROM memories", [], |row| row
            .get::<_, String>(0))
            .unwrap(),
        "Private record"
    );
}
