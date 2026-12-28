-- EmpireAdaptiveAI operational schema, PostgreSQL/Supabase-compatible.
-- Apply after 001_raw_events.sql. Keep raw_events as the immutable event ledger.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE IF NOT EXISTS user_profiles (
  user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  display_name TEXT, avatar_url TEXT, bio TEXT, profession TEXT,
  primary_niche TEXT, interests TEXT[] NOT NULL DEFAULT '{}',
  target_audience TEXT, preferred_platforms TEXT[] NOT NULL DEFAULT '{}',
  timezone TEXT NOT NULL DEFAULT 'Africa/Lagos',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS user_consents (
  consent_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  consent_type TEXT NOT NULL CHECK (consent_type IN
    ('analytics','writing_history','model_improvement','folder_import','share_import')),
  is_granted BOOLEAN NOT NULL, policy_version TEXT NOT NULL,
  recorded_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS user_consents_user_type_time
  ON user_consents(user_id, consent_type, recorded_at DESC);

CREATE TABLE IF NOT EXISTS app_sessions (
  session_id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  started_at TIMESTAMPTZ NOT NULL, ended_at TIMESTAMPTZ,
  client_platform TEXT, app_version TEXT,
  CHECK (ended_at IS NULL OR ended_at >= started_at)
);
CREATE INDEX IF NOT EXISTS app_sessions_user_time ON app_sessions(user_id, started_at DESC);

CREATE TABLE IF NOT EXISTS suggestion_catalog (
  suggestion_id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  suggestion_code TEXT NOT NULL, title TEXT NOT NULL, niche TEXT, content_type TEXT,
  suggestion_text TEXT, metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS suggestion_catalog_user_code ON suggestion_catalog(user_id, suggestion_code);

CREATE TABLE IF NOT EXISTS suggestion_impressions (
  impression_id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  session_id UUID REFERENCES app_sessions(session_id), suggestion_id UUID NOT NULL REFERENCES suggestion_catalog(suggestion_id),
  displayed_at TIMESTAMPTZ NOT NULL, display_position INTEGER, screen_name TEXT,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  UNIQUE(impression_id, user_id),
  CHECK (display_position IS NULL OR display_position >= 0)
);
CREATE INDEX IF NOT EXISTS suggestion_impressions_user_time ON suggestion_impressions(user_id, displayed_at DESC);

CREATE TABLE IF NOT EXISTS suggestion_selections (
  selection_id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  impression_id UUID NOT NULL REFERENCES suggestion_impressions(impression_id),
  selected_at TIMESTAMPTZ NOT NULL, selection_status TEXT NOT NULL DEFAULT 'selected_pending'
    CHECK (selection_status IN ('selected_pending','used','not_used')),
  status_source TEXT NOT NULL DEFAULT 'event'
    CHECK (status_source IN ('event','explicit_user_action','inferred_timeout','migration')),
  used_at TIMESTAMPTZ, abandoned_at TIMESTAMPTZ, abandonment_reason TEXT,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  CHECK ((selection_status <> 'used') OR used_at IS NOT NULL),
  CHECK ((selection_status <> 'not_used') OR abandoned_at IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS suggestion_selections_user_time ON suggestion_selections(user_id, selected_at DESC);
CREATE INDEX IF NOT EXISTS suggestion_selections_status_time ON suggestion_selections(selection_status, selected_at);

CREATE TABLE IF NOT EXISTS content_generations (
  generation_id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  session_id UUID REFERENCES app_sessions(session_id), source TEXT NOT NULL DEFAULT 'user_idea'
    CHECK (source IN ('user_idea','suggestion','regeneration','research_inbox','other')),
  generation_status TEXT NOT NULL DEFAULT 'started'
    CHECK (generation_status IN ('started','completed','failed','cancelled')),
  prompt TEXT, content_type TEXT, tone TEXT, niche TEXT, topic TEXT, target_audience TEXT,
  platform TEXT, content_objective TEXT, content_length TEXT, content_structure TEXT,
  generated_content TEXT, generated_character_count INTEGER, generation_duration_ms BIGINT,
  content_lineage_id UUID, is_demo_output BOOLEAN NOT NULL DEFAULT FALSE,
  started_at TIMESTAMPTZ NOT NULL, completed_at TIMESTAMPTZ,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  CHECK (generated_character_count IS NULL OR generated_character_count >= 0)
);
ALTER TABLE content_generations DROP CONSTRAINT IF EXISTS content_generations_source_check;
ALTER TABLE content_generations ADD CONSTRAINT content_generations_source_check
  CHECK (source IN ('user_idea','suggestion','regeneration','research_inbox','other'));
CREATE INDEX IF NOT EXISTS content_generations_user_time ON content_generations(user_id, started_at DESC);
CREATE INDEX IF NOT EXISTS content_generations_niche ON content_generations(niche);

CREATE TABLE IF NOT EXISTS generation_suggestions (
  generation_id UUID NOT NULL REFERENCES content_generations(generation_id) ON DELETE CASCADE,
  suggestion_id UUID NOT NULL REFERENCES suggestion_catalog(suggestion_id),
  impression_id UUID REFERENCES suggestion_impressions(impression_id),
  selection_id UUID REFERENCES suggestion_selections(selection_id),
  usage_role TEXT NOT NULL DEFAULT 'primary' CHECK (usage_role IN ('primary','secondary','inspiration')),
  linked_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY(generation_id, suggestion_id)
);

CREATE TABLE IF NOT EXISTS content_studio_items (
  studio_item_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  generation_id UUID NOT NULL REFERENCES content_generations(generation_id),
  niche TEXT, content_type TEXT, title TEXT, content_snapshot TEXT,
  item_status TEXT NOT NULL DEFAULT 'saved' CHECK (item_status IN ('saved','deleted')),
  saved_at TIMESTAMPTZ NOT NULL DEFAULT now(), downloaded_at TIMESTAMPTZ, deleted_at TIMESTAMPTZ,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS studio_user_status_time ON content_studio_items(user_id,item_status,saved_at DESC);

CREATE TABLE IF NOT EXISTS imported_files (
  imported_file_id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  file_name TEXT NOT NULL, extension TEXT, mime_type TEXT, file_size_bytes BIGINT,
  file_hash TEXT, source_folder_reference TEXT, storage_object_path TEXT,
  extraction_status TEXT NOT NULL DEFAULT 'metadata_only'
    CHECK (extraction_status IN ('metadata_only','text_extracted','transcribed','failed')),
  extracted_text TEXT, transcript TEXT, video_analysis JSONB,
  imported_at TIMESTAMPTZ NOT NULL DEFAULT now(), source_modified_at TIMESTAMPTZ,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  CHECK (file_size_bytes IS NULL OR file_size_bytes >= 0)
);
CREATE INDEX IF NOT EXISTS imported_files_user_time ON imported_files(user_id,imported_at DESC);
CREATE INDEX IF NOT EXISTS imported_files_hash ON imported_files(user_id,file_hash);

CREATE TABLE IF NOT EXISTS shared_references (
  shared_reference_id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  reference_kind TEXT NOT NULL CHECK (reference_kind IN ('link','file','text','other')),
  reference_url TEXT, mime_type TEXT, file_name TEXT, local_storage_path TEXT,
  reference_text TEXT, storage_object_path TEXT,
  imported_file_id UUID REFERENCES imported_files(imported_file_id) ON DELETE SET NULL,
  category TEXT NOT NULL, topic TEXT, note TEXT, rating SMALLINT,
  inbox_status TEXT NOT NULL DEFAULT 'active' CHECK (inbox_status IN ('active','archived','deleted')),
  received_at TIMESTAMPTZ NOT NULL,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  CHECK (rating IS NULL OR rating BETWEEN 1 AND 5),
  CHECK (length(trim(category)) > 0)
);
ALTER TABLE shared_references ADD COLUMN IF NOT EXISTS reference_text TEXT;
ALTER TABLE shared_references ADD COLUMN IF NOT EXISTS storage_object_path TEXT;
ALTER TABLE shared_references ADD COLUMN IF NOT EXISTS imported_file_id UUID
  REFERENCES imported_files(imported_file_id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS shared_references_user_time ON shared_references(user_id,received_at DESC);
CREATE INDEX IF NOT EXISTS shared_references_user_category ON shared_references(user_id,category,inbox_status);

CREATE TABLE IF NOT EXISTS generation_research_references (
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  generation_id UUID NOT NULL REFERENCES content_generations(generation_id) ON DELETE CASCADE,
  shared_reference_id UUID NOT NULL REFERENCES shared_references(shared_reference_id),
  linked_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY(generation_id,shared_reference_id)
);
CREATE INDEX IF NOT EXISTS generation_research_user_time
  ON generation_research_references(user_id,linked_at DESC);

CREATE TABLE IF NOT EXISTS generation_imported_files (
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  generation_id UUID NOT NULL REFERENCES content_generations(generation_id) ON DELETE CASCADE,
  imported_file_id UUID NOT NULL REFERENCES imported_files(imported_file_id),
  linked_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY(generation_id,imported_file_id)
);
CREATE INDEX IF NOT EXISTS generation_files_user_time
  ON generation_imported_files(user_id,linked_at DESC);

CREATE TABLE IF NOT EXISTS possible_training_data_candidates (
  candidate_id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  generation_id UUID REFERENCES content_generations(generation_id),
  shared_reference_id UUID REFERENCES shared_references(shared_reference_id),
  source TEXT NOT NULL, label TEXT NOT NULL,
  input_metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  candidate_content TEXT, created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  eligibility_status TEXT NOT NULL DEFAULT 'pending_pipeline'
    CHECK (eligibility_status IN ('pending_pipeline','eligible','excluded','withdrawn')),
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS possible_training_data_candidates_user_time ON possible_training_data_candidates(user_id,created_at DESC);

CREATE TABLE IF NOT EXISTS event_definitions (
  event_name TEXT PRIMARY KEY, description TEXT NOT NULL, trigger_description TEXT NOT NULL,
  required_properties JSONB NOT NULL DEFAULT '[]'::jsonb,
  optional_properties JSONB NOT NULL DEFAULT '[]'::jsonb,
  consent_category TEXT NOT NULL CHECK (consent_category IN ('analytics','writing_history','model_improvement','folder_import','share_import','source_consent','none')),
  schema_version SMALLINT NOT NULL DEFAULT 1,
  is_active BOOLEAN NOT NULL DEFAULT TRUE, updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE event_definitions
  DROP CONSTRAINT IF EXISTS event_definitions_consent_category_check;
ALTER TABLE event_definitions
  ADD CONSTRAINT event_definitions_consent_category_check
  CHECK (consent_category IN ('analytics','writing_history','model_improvement',
    'folder_import','share_import','source_consent','none'));

ALTER TABLE raw_events ADD COLUMN IF NOT EXISTS selection_id UUID;
ALTER TABLE raw_events ADD COLUMN IF NOT EXISTS schema_version SMALLINT NOT NULL DEFAULT 1;
ALTER TABLE raw_events ADD COLUMN IF NOT EXISTS entity_type TEXT;
ALTER TABLE raw_events ADD COLUMN IF NOT EXISTS entity_id TEXT;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
    WHERE table_name='raw_events' AND column_name='ingested_at')
    AND NOT EXISTS (SELECT 1 FROM information_schema.columns
    WHERE table_name='raw_events' AND column_name='received_at') THEN
    ALTER TABLE raw_events RENAME COLUMN ingested_at TO received_at;
  END IF;
END $$;
ALTER TABLE raw_events ADD COLUMN IF NOT EXISTS received_at TIMESTAMPTZ NOT NULL DEFAULT now();
CREATE INDEX IF NOT EXISTS raw_events_selection ON raw_events(selection_id);
CREATE INDEX IF NOT EXISTS raw_events_session_time ON raw_events(session_id, occurred_at);
CREATE INDEX IF NOT EXISTS raw_events_properties_gin ON raw_events USING GIN(properties);
CREATE UNIQUE INDEX IF NOT EXISTS content_studio_user_generation_unique
  ON content_studio_items(user_id,generation_id);

-- Seed the canonical taxonomy. Extend through migrations, never by client self-registration.
INSERT INTO event_definitions(event_name,description,trigger_description,required_properties,optional_properties,consent_category,schema_version)
VALUES
('generation_started','A content generation attempt began','After validation and immediately before inference','["generation_id"]','["source","content_type","niche","platform"]','analytics',1),
('generation_completed','A generation attempt completed successfully','After output has been persisted','["generation_id"]','["duration_ms","output_characters"]','analytics',1),
('generation_failed','A generation attempt failed','When inference or processing fails','["generation_id"]','["error_code","retryable"]','analytics',1),
('draft_saved','User saved generated content','After save action succeeds','["generation_id"]','["content_type"]','analytics',1),
('draft_discarded','User discarded a draft','After explicit discard action','["generation_id"]','[]','analytics',1),
('draft_edited','User edited a generated draft','After debounced edit is committed','["generation_id"]','["edit_sequence","character_delta"]','analytics',1),
('studio_content_downloaded','User downloaded a Studio item','After native save operation succeeds','[]','["studio_item_id","file_type"]','analytics',1),
('studio_content_deleted','User deleted a Studio item','After deletion succeeds','["generation_id"]','["studio_item_id"]','analytics',1),
('suggestion_shown','Suggestion met impression visibility threshold','After at least 50% visible for at least one second','["impression_id","suggestion_id"]','["display_position","screen_name"]','analytics',1),
('suggestion_selected','User selected a displayed suggestion','On explicit selection','["impression_id","selection_id","suggestion_id"]','[]','analytics',1),
('suggestion_dismissed','User explicitly dismissed a suggestion','On explicit dismiss action','["impression_id","selection_id","suggestion_id"]','["reason"]','analytics',1),
('file_imported','User imported an opted-in file','After file metadata is committed','["imported_file_id","file_name","file_size_bytes","consent_type"]','["file_type","size_bytes"]','source_consent',1),
('file_opened','User opened an imported file in this app','After open succeeds','["imported_file_id"]','[]','analytics',1),
('file_reference_used','User attached an imported file to a brief','When generation brief is submitted','["imported_file_id","generation_id"]','[]','analytics',1),
('shared_reference_received','User shared a reference into the inbox','Immediately after OS share receipt','["shared_reference_id","reference_kind"]','["category"]','share_import',1),
('shared_reference_opened','User opened an inbox reference','After open succeeds','["shared_reference_id"]','[]','analytics',1),
('preference_updated','User changed a profile or preference field','After explicit save','["preference_key"]','["preference_value"]','analytics',1),
('personalization_consent_updated','User changed personalization consent','After consent choice is persisted','["consent_type","is_granted"]','["policy_version"]','analytics',1),
('inbox_item_opened','User opened a research inbox item','After opening reference','["shared_reference_id"]','[]','analytics',1),
('inbox_item_bookmarked','User bookmarked an inbox item','After bookmark toggle','["shared_reference_id"]','[]','share_import',1),
('inbox_item_categorized','User assigned a category','After category is selected','["shared_reference_id","category"]','["topic"]','share_import',1),
('inbox_note_added','User added context to an inbox item','After note save','["shared_reference_id"]','["note_length"]','share_import',1),
('inbox_item_rated','User rated relevance','After rating save','["shared_reference_id","rating"]','[]','share_import',1),
('inbox_item_archived','User archived an inbox item','After archive succeeds','["shared_reference_id"]','[]','share_import',1),
('inbox_item_deleted','User deleted an inbox item','After delete succeeds','["shared_reference_id"]','[]','none',1),
('inbox_item_used_for_generation','Inbox item was attached to generation','When generation starts with the item selected','["shared_reference_id","generation_id"]','[]','analytics',1),
('generation_regenerated','A new attempt was created from an earlier brief','When the user regenerates content','["generation_id"]','["generation_attempt"]','analytics',1),
('draft_created','Generated output was produced','After generation result is ready','["generation_id"]','["character_count"]','analytics',1),
('idea_submitted','User submitted a self-authored brief','When a user-authored brief is sent','["generation_id"]','["niche","content_type"]','analytics',1),
('reference_file_attached','User attached an included-folder file','When a file is attached to a brief','["imported_file_id"]','["file_type"]','analytics',1),
('search_submitted','User searched saved content','When Studio search is submitted','[]','["query_length"]','analytics',1),
('search_result_selected','User selected a Studio search result','When result is opened','[]','["result_type"]','analytics',1),
('studio_niche_opened','User opened a Studio niche group','When niche group is opened','[]','["niche"]','analytics',1),
('studio_content_copied','User copied a saved item','After clipboard action','[]','["content_type"]','analytics',1),
('content_published','User marked content as published','After user confirms publication','[]','["platform"]','analytics',1),
('suggestion_liked','User liked a suggestion','On explicit like','["suggestion_id"]','[]','analytics',1),
('suggestion_used','Suggestion was linked to a generation','At generation start','["suggestion_id","generation_id"]','["usage_role"]','analytics',1),
('suggestion_generation_started','Suggestion-derived generation began','When generation starts','["suggestion_id","generation_id"]','[]','analytics',1),
('suggestion_generation_completed','Suggestion-derived generation completed','When generation completes','["suggestion_id","generation_id"]','[]','analytics',1),
('suggestion_generation_saved','Suggestion-derived content was saved','When draft is saved','["suggestion_id","generation_id"]','[]','analytics',1),
('suggestion_generation_discarded','Suggestion-derived content was discarded','When draft is discarded','["suggestion_id","generation_id"]','[]','analytics',1),
('suggestion_edited','User edited a suggestion before generation','When a selected suggestion is modified','["suggestion_id"]','["topic_changed","niche_changed"]','analytics',1),
('suggestion_rendered','Legacy UI render event','Legacy render signal; do not use as an impression','["suggestion_id"]','[]','analytics',1),
('suggestion_impression','Legacy suggestion impression event','Legacy event retained for queued mobile records','["suggestion_id","impression_id"]','[]','analytics',1)
ON CONFLICT(event_name) DO UPDATE SET description=EXCLUDED.description,
 trigger_description=EXCLUDED.trigger_description, required_properties=EXCLUDED.required_properties,
 optional_properties=EXCLUDED.optional_properties, consent_category=EXCLUDED.consent_category,
 schema_version=EXCLUDED.schema_version, updated_at=now();


CREATE TABLE IF NOT EXISTS lineage_deletion_requests (
  request_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  lineage_id UUID NOT NULL, deleted_generation_ids UUID[] NOT NULL DEFAULT '{}',
  requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at TIMESTAMPTZ, status TEXT NOT NULL DEFAULT 'pending'
    CHECK(status IN ('pending','completed','failed')),
  UNIQUE(user_id,lineage_id)
);

-- Raw events are an immutable ledger. User-facing deletion is represented by
-- lineage_deletion_requests and applied to payload/derived tables and exports.
CREATE OR REPLACE FUNCTION prevent_raw_event_mutation() RETURNS trigger AS $$
BEGIN
  -- Permit auth.users ON DELETE CASCADE during an account-erasure workflow.
  -- Direct application/API UPDATE or DELETE remains forbidden.
  IF TG_OP = 'DELETE' AND pg_trigger_depth() > 1 THEN
    RETURN OLD;
  END IF;
  RAISE EXCEPTION 'raw_events is append-only; use the controlled erasure workflow';
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS raw_events_no_update_delete ON raw_events;
CREATE TRIGGER raw_events_no_update_delete
BEFORE UPDATE OR DELETE ON raw_events
FOR EACH ROW EXECUTE FUNCTION prevent_raw_event_mutation();


-- Supabase client access is owner-scoped. All writes are routed through the
-- authenticated API, which validates cross-table ownership and transactions.
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'user_profiles','user_consents','app_sessions','suggestion_catalog',
    'suggestion_impressions','suggestion_selections','content_generations',
    'content_studio_items','imported_files','shared_references','generation_research_references','generation_imported_files',
    'possible_training_data_candidates','raw_events',
    'lineage_deletion_requests'
  ] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS owner_read ON %I', t);
    EXECUTE format('CREATE POLICY owner_read ON %I FOR SELECT USING (auth.uid() = user_id)', t);
  END LOOP;
END $$;

ALTER TABLE event_definitions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS event_definitions_read ON event_definitions;
CREATE POLICY event_definitions_read ON event_definitions FOR SELECT USING (is_active = true);
