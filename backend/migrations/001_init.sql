-- FieldSync initial schema (PostgreSQL 16)

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- Single monotonic sequence shared across incidents and comments so cursor pulls
-- never miss cross-entity updates.
CREATE SEQUENCE IF NOT EXISTS sync_seq START WITH 1 INCREMENT BY 1;

CREATE TABLE IF NOT EXISTS incidents (
    id UUID PRIMARY KEY,
    team_id TEXT NOT NULL,
    title TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    priority TEXT NOT NULL DEFAULT 'medium'
        CHECK (priority IN ('low', 'medium', 'high', 'critical')),
    status TEXT NOT NULL DEFAULT 'open'
        CHECK (status IN ('open', 'in_progress', 'resolved', 'closed')),
    assignee TEXT,
    is_deleted BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    -- Per-field monotonic version counters for field-level LWW / conflict detection
    title_ver INT NOT NULL DEFAULT 1,
    description_ver INT NOT NULL DEFAULT 1,
    priority_ver INT NOT NULL DEFAULT 1,
    status_ver INT NOT NULL DEFAULT 1,
    assignee_ver INT NOT NULL DEFAULT 1,
    delete_ver INT NOT NULL DEFAULT 1,
    seq BIGINT NOT NULL DEFAULT nextval('sync_seq')
);

CREATE INDEX IF NOT EXISTS idx_incidents_team_seq
    ON incidents (team_id, seq);

CREATE TABLE IF NOT EXISTS comments (
    id UUID PRIMARY KEY,
    incident_id UUID NOT NULL REFERENCES incidents(id),
    team_id TEXT NOT NULL,
    author TEXT NOT NULL,
    body TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    seq BIGINT NOT NULL DEFAULT nextval('sync_seq')
);

CREATE INDEX IF NOT EXISTS idx_comments_team_seq
    ON comments (team_id, seq);

CREATE INDEX IF NOT EXISTS idx_comments_incident_id
    ON comments (incident_id);

-- Idempotency table keyed by client-generated op_id
CREATE TABLE IF NOT EXISTS processed_ops (
    op_id UUID PRIMARY KEY,
    team_id TEXT NOT NULL,
    user_id TEXT NOT NULL,
    result JSONB NOT NULL,
    processed_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_processed_ops_team
    ON processed_ops (team_id);

CREATE TABLE IF NOT EXISTS schema_migrations (
    filename TEXT PRIMARY KEY,
    applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
