//! On-device SQLite storage and FTS5 search adapted from ZeroClaw 0.9.0.
//! See docs/fritzclaw.md for source provenance and license.

use anyhow::{Result, ensure};
use chrono::Local;
use fritz_state::rusqlite::{self, Connection, params};
use std::{fs, path::Path, time::Duration};
use uuid::Uuid;

pub struct PersonalMemory(Connection);

impl PersonalMemory {
    pub fn open(root: &Path) -> Result<Self> {
        let directory = root.join("memory");
        fs::create_dir_all(&directory)?;
        let mut conn = Connection::open(directory.join("brain.db"))?;
        conn.busy_timeout(Duration::from_secs(5))?;
        conn.execute_batch(
            "PRAGMA foreign_keys = ON;
             PRAGMA journal_mode = WAL;
             PRAGMA synchronous = NORMAL;",
        )?;
        // Profiles written with ZeroClaw 0.9.0 use this table shape and the
        // default agent row. Leave existing entries and ancillary tables intact.
        let tx = conn.transaction()?;
        tx.execute_batch(include_str!("personal_memory.sql"))?;
        tx.execute(
            "INSERT INTO agents (id, alias, created_at) VALUES (?1, 'default', ?2)
             ON CONFLICT(alias) DO NOTHING",
            params![Uuid::new_v4().to_string(), Local::now().to_rfc3339()],
        )?;
        tx.commit()?;
        Ok(Self(conn))
    }

    pub fn entries(&self) -> Result<Vec<(String, String)>> {
        Ok(self
            .entries_with_origin()?
            .into_iter()
            .map(|(key, text, _)| (key, text))
            .collect())
    }

    pub fn entries_with_origin(&self) -> Result<Vec<(String, String, bool)>> {
        let mut stmt = self.0.prepare(
            "SELECT key, content, category = 'fritz_auto' FROM memories
             WHERE superseded_by IS NULL AND principal_id IS NULL AND category IN ('core', 'fritz_auto')
             ORDER BY updated_at DESC LIMIT 1000",
        )?;
        let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?;
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
    }

    pub fn save(&self, key: Uuid, content: &str) -> Result<()> {
        self.write(key, content, "core")
    }

    pub fn add_automatic(&self, content: &str) -> Result<()> {
        self.write(Uuid::new_v4(), content, "fritz_auto")
    }

    fn write(&self, key: Uuid, content: &str, category: &str) -> Result<()> {
        let now = Local::now().to_rfc3339();
        let changed = self.0.execute(
            "INSERT INTO memories (id, key, content, category, created_at, updated_at, agent_id)
             VALUES (?1, ?2, ?3, ?5, ?4, ?4, (SELECT id FROM agents WHERE alias = 'default'))
             ON CONFLICT(agent_id, key) DO UPDATE SET
                content = excluded.content,
                category = excluded.category,
                updated_at = excluded.updated_at
             WHERE memories.principal_id IS NULL",
            params![
                Uuid::new_v4().to_string(),
                key.to_string(),
                content,
                now,
                category
            ],
        )?;
        ensure!(changed > 0, "The memory identifier is reserved.");
        Ok(())
    }

    pub fn delete(&self, key: Uuid) -> Result<()> {
        self.0.execute(
            "DELETE FROM memories WHERE key = ?1 AND principal_id IS NULL",
            params![key.to_string()],
        )?;
        Ok(())
    }
}

/// Rank a caller-scoped `memories` and `memories_fts` pair by BM25.
/// The caller supplies the SQLite connection holding the searchable rows.
pub fn fts5_search(conn: &Connection, query: &str, limit: usize) -> Result<Vec<(String, f32)>> {
    let fts_query = query
        .split_whitespace()
        .map(fts5_term_query)
        .collect::<Vec<_>>()
        .join(" OR ");

    if fts_query.is_empty() {
        return Ok(Vec::new());
    }

    let mut stmt = conn.prepare(
        "SELECT m.id, bm25(memories_fts) AS score
         FROM memories_fts f
         JOIN memories m ON m.rowid = f.rowid
         WHERE memories_fts MATCH ?1
         ORDER BY score LIMIT ?2",
    )?;
    let rows = stmt.query_map(params![fts_query, i64::try_from(limit)?], |row| {
        let id: String = row.get(0)?;
        let score: f64 = row.get(1)?;
        // BM25 returns negative scores (lower = better), negate for ranking.
        Ok((id, (-score) as f32))
    })?;
    Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
}

fn fts5_term_query(term: &str) -> String {
    if let Some(prefix) = term.strip_suffix('*')
        && !prefix.is_empty()
    {
        let escaped = prefix.replace('"', "\"\"");
        format!("\"{escaped}\"*")
    } else {
        let escaped = term.replace('"', "\"\"");
        format!("\"{escaped}\"")
    }
}
