use anyhow::{Context, Result, ensure};
use fritz::config;
use fritz_state::rusqlite::{Connection, OpenFlags, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{collections::HashSet, time::Duration};
use uuid::Uuid;
use zeroclaw_memory::SqliteMemory;

const QUERY_BYTES: usize = 120;
const PASSAGE_CHARS: usize = 420;
const PASSAGE_STEP: usize = PASSAGE_CHARS - QUERY_BYTES;
const MATCH_LIMIT: usize = 5;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Search {
    thread_id: Uuid,
    query: String,
}

#[derive(Serialize)]
struct Match {
    title: String,
    excerpt: String,
    #[serde(rename = "sourceURL")]
    source_url: String,
}

pub(crate) async fn dispatch(params: Value) -> Result<Value> {
    let search: Search = serde_json::from_value(params)?;
    let matches = tokio::task::spawn_blocking(move || recall(&search)).await??;
    Ok(json!({"matches": matches}))
}

fn recall(search: &Search) -> Result<Vec<Match>> {
    let query = search.query.trim();
    ensure!(
        !query.is_empty() && query.len() <= QUERY_BYTES && !query.contains('\0'),
        "Enter a search word or phrase of up to 120 bytes."
    );
    let mut db = Connection::open_with_flags(
        config::data_dir().join("projects.sqlite"),
        OpenFlags::SQLITE_OPEN_READ_ONLY,
    )
    .context("Could not open Fritz chat history for recall.")?;
    db.busy_timeout(Duration::from_secs(5))?;
    // Supply the temporary FTS corpus expected by ZeroClaw's public search API.
    // Main stays read-only and dropping the connection drops every passage.
    db.execute_batch(
        "PRAGMA temp_store = MEMORY;
         CREATE TEMP TABLE memories (id TEXT NOT NULL UNIQUE, message_id TEXT NOT NULL,
                                     thread_id TEXT NOT NULL, title TEXT NOT NULL);
         CREATE VIRTUAL TABLE temp.memories_fts USING fts5(content);",
    )?;

    let transaction = db.transaction()?;
    let mut messages = transaction.prepare(
        "SELECT e.id, t.id, t.title,
                CASE WHEN e.body_bytes <= length(CAST(e.preview AS BLOB)) THEN e.preview
                     ELSE (SELECT group_concat(text, '') FROM
                           (SELECT text FROM main.bodies WHERE entry_id = e.id ORDER BY chunk)) END
         FROM main.threads current
         JOIN main.threads t ON t.project_id = current.project_id AND t.id <> current.id
         JOIN main.entries e ON e.thread_id = t.id
         WHERE current.id = ?1 AND current.archived = 0 AND t.archived = 0
           AND e.status = 1 AND e.body_bytes > 0",
    )?;
    let mut authorized = messages.query([search.thread_id.to_string().to_uppercase()])?;
    let mut add_source = transaction.prepare(
        "INSERT INTO temp.memories(id, message_id, thread_id, title) VALUES (?1, ?2, ?3, ?4) RETURNING rowid",
    )?;
    let mut add_passage =
        transaction.prepare("INSERT INTO temp.memories_fts(rowid, content) VALUES (?1, ?2)")?;
    while let Some(row) = authorized.next()? {
        let id: String = row.get(0)?;
        let source: String = row.get(1)?;
        let title: String = row.get(2)?;
        let body: String = row.get(3)?;
        let mut window = 0;
        let mut remaining = body.as_str();
        while !remaining.is_empty() {
            let end = remaining
                .char_indices()
                .nth(PASSAGE_CHARS)
                .map_or(remaining.len(), |(index, _)| index);
            let key = format!("{id}:{window}");
            let rowid: i64 =
                add_source.query_row(params![key, id, source, title], |row| row.get(0))?;
            add_passage.execute(params![rowid, &remaining[..end]])?;
            if end == remaining.len() {
                break;
            }
            let next = remaining
                .char_indices()
                .nth(PASSAGE_STEP)
                .expect("a full passage extends past the overlap")
                .0;
            remaining = &remaining[next..];
            window += 1;
        }
    }

    let ranked = SqliteMemory::fts5_search(&transaction, query, MATCH_LIMIT * 3)?;
    let mut lookup = transaction.prepare(
        "SELECT m.message_id, m.thread_id, m.title, f.content
         FROM temp.memories m JOIN temp.memories_fts f ON f.rowid = m.rowid
         WHERE m.id = ?1",
    )?;
    let mut seen = HashSet::new();
    let mut matches = Vec::new();
    for (id, _) in ranked {
        let (message, source, title, excerpt): (String, String, String, String) = lookup
            .query_row([id], |row| {
                Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
            })?;
        if seen.insert(message) {
            let source = Uuid::parse_str(&source).context("Invalid source chat identifier.")?;
            matches.push(Match {
                title,
                excerpt,
                source_url: format!("fritz://past-chat/{source}"),
            });
            if matches.len() == MATCH_LIMIT {
                break;
            }
        }
    }
    Ok(matches)
}
