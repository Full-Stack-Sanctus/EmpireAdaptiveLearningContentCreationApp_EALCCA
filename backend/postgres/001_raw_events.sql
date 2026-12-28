-- Apply on trusted backend only. Mobile apps never connect directly.
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE TABLE IF NOT EXISTS raw_events (
 event_id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE, event_name TEXT NOT NULL,
 occurred_at TIMESTAMPTZ NOT NULL, ingested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
 session_id TEXT NOT NULL, entity_type TEXT, entity_id TEXT, suggestion_id TEXT,
 impression_id TEXT, generation_id TEXT, parent_event_id UUID,
 properties JSONB NOT NULL DEFAULT '{}'::jsonb, schema_version SMALLINT NOT NULL DEFAULT 1,
 source TEXT NOT NULL DEFAULT 'mobile'
);
CREATE INDEX IF NOT EXISTS raw_events_user_time ON raw_events(user_id, occurred_at);
CREATE INDEX IF NOT EXISTS raw_events_name_time ON raw_events(event_name, occurred_at);
CREATE INDEX IF NOT EXISTS raw_events_suggestion ON raw_events(suggestion_id, occurred_at);
CREATE INDEX IF NOT EXISTS raw_events_generation ON raw_events(generation_id, occurred_at);

CREATE TABLE IF NOT EXISTS export_manifests (
 export_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
 destination TEXT NOT NULL,
 object_key TEXT NOT NULL UNIQUE,
 event_date DATE NOT NULL,
 row_count BIGINT NOT NULL,
 sha256 TEXT NOT NULL,
 exported_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
