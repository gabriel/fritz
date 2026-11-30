-- Adapted from ZeroClaw 0.9.0 SQLite memory schema. See docs/fritzclaw.md.
CREATE TABLE IF NOT EXISTS agents (
    id          TEXT PRIMARY KEY,
    alias       TEXT NOT NULL UNIQUE,
    created_at  TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS memories (
    id            TEXT PRIMARY KEY,
    key           TEXT NOT NULL,
    content       TEXT NOT NULL,
    category      TEXT NOT NULL DEFAULT 'core',
    created_at    TEXT NOT NULL,
    updated_at    TEXT NOT NULL,
    superseded_by TEXT,
    agent_id      TEXT NOT NULL REFERENCES agents(id),
    principal_id  TEXT,
    UNIQUE (agent_id, key)
);
