# EmpireAdaptiveAI operational data model

## Core architecture

Flutter writes events to a durable local SQLite outbox. Each event receives one UUID
when first recorded. The same `event_id` is sent on every retry. The trusted API
verifies the Supabase access token, derives `user_id` from its signed `sub`, validates
the event registry and linked-record ownership, and inserts into PostgreSQL using
`ON CONFLICT (event_id) DO NOTHING`.

The mobile app never connects to PostgreSQL with a database password or Supabase
service-role key. PostgreSQL is the operational source of truth. GCS stores original
binary files. The daily Parquet exporter moves append-only event data from PostgreSQL
to the analytical lake.

## Table responsibilities

| Table | Keep? | Responsibility |
|---|---:|---|
| `user_profiles` | Yes | User-authored creator profile and personalization context. |
| `user_consents` | Yes | Append-only history of consent grants and revocations. |
| `app_sessions` | Yes | Groups events from one app session. |
| `event_definitions` | Yes | Canonical event registry, trigger, required/optional fields, consent category and schema version. |
| `raw_events` | Yes | Append-only interaction ledger; user-facing clients cannot update or delete rows. |
| `suggestion_catalog` | Yes | Stable suggestion definition/instance. |
| `suggestion_impressions` | Yes | One row per actual exposure; every display gets a new `impression_id`. |
| `suggestion_selections` | Yes | One row per selection, with monotonic `selected_pending` → `used` or `not_used` state. |
| `content_generations` | Yes | One row per generation attempt, not one row per content lineage. |
| `generation_suggestions` | Yes | Links suggestions that actually contributed to a generation. |
| `generation_research_references` | Yes | Links categorized Research Inbox items actually used by a generation. |
| `generation_imported_files` | Yes | Links included-folder files actually referenced by a generation. |
| `content_studio_items` | Yes | Saved Studio content, download and soft-delete state. |
| `imported_files` | Yes | File metadata, extraction status and GCS object path. |
| `shared_references` | Yes | Research Inbox URL/text/file metadata, category, notes, rating and archive state. |
| `possible_training_data_candidates` | Yes, if model improvement is enabled | Consent-gated candidate content, separate from live prediction data. |
| `export_manifests` | Yes | Idempotency/checksum ledger for daily Parquet exports. |
| `lineage_deletion_requests` | Yes | Records user erasure requests and excludes the lineage from future lake exports. |

### Tables deliberately removed or not required

- `audit_imports` and `audit_import_errors`: do not create these. The app streams records
  directly; it is not importing the historical audit TXT file.
- `training_candidates`: use `possible_training_data_candidates`. There is no
  user-facing `review_status`; deletion is an explicit remove action.
- `export_batches` / `export_batch_events`: redundant with the existing exporter's
  `export_manifests` table. Keep one export ledger, not two.
- `user_style_profiles` is not created yet; add it only when a server-side style-profile pipeline is implemented.\n- A separate `file_engagement` table is not required for the current scope. File-open
  and file-reference-use events belong in `raw_events`; promote to an aggregate table
  only if query volume justifies it.

## Suggestion identity and state

- `suggestion_id`: stable ID for the suggestion definition/instance.
- `impression_id`: a new UUID for every actual display exposure.
- `selection_id`: a new UUID for every explicit user selection.
- `generation_id`: a new UUID for every generation attempt.

A selection starts as `selected_pending`. It becomes `used` only when the generation
starts with that selection linked. It becomes `not_used` only after explicit
abandonment/dismissal. The update predicates only allow transitions from
`selected_pending`; a terminal state never becomes pending again. No timeout is
inferred in this implementation.

`generation_suggestions` is the evidence that a suggestion contributed to a
generation. Merely displaying or selecting a suggestion does not create that link.

## PostgreSQL versus GCS

| Data | PostgreSQL | GCS |
|---|---|---|
| File name, extension, MIME type, size, import timestamp | Yes | Object metadata |
| Original video/image/audio/document bytes | Object path only | Yes, actual binary |
| Extracted text | Yes, only with writing-history consent | Optional; not duplicated by default |
| Video transcript | Yes when a transcription provider is connected | Optional retained transcript artifact |
| Video analysis | JSONB when an analysis provider is connected | Optional retained analysis artifact |

The Flutter folder importer and OS share-sheet importer upload original included-folder
and shared attachment files to a private GCS bucket through short-lived signed PUT URLs
when configured. Research Inbox deletion removes its shared attachment binary from GCS
and deletes the corresponding imported-file metadata. The app stores consented extracted
text separately in PostgreSQL. Transcription and video analysis
are not yet implemented; the columns are preparation, not a claim that analysis
already happens.

## Consent boundaries

Analytics consent is not the same as model-improvement consent. Keeping them separate is good practice.
Analytics events may be used for product measurement. A separate explicit
`model_improvement` consent gates candidate upload. Candidates never feed live
recommendations or prediction at ingestion time. A later training pipeline must still
apply rights checks, PII/secrets screening, quality checks, deduplication, provenance,
retention and withdrawal handling.

Folder-import consent permits processing files in the user-selected folders.
Share-import consent permits items deliberately sent through the OS share sheet.
Writing-history consent gates storage of prompts, revisions, notes and extracted text.
Revocation is recorded in `user_consents`; pending local analytics events are purged
when analytics is withdrawn, while operational file/share records remain governed by
their own consent.

## Event ingestion rules

- Event names must exist in `event_definitions`.
- Payloads are JSON objects and limited to 16 KB.
- Client-provided `user_id`, `received_at`, pipeline/export/training status and role
  fields are rejected.
- The API validates that suggestion, impression, selection, generation, session,
  imported-file and research-reference IDs belong to the authenticated user.
- Multi-table suggestion-to-generation changes are performed in the same PostgreSQL
  transaction as the raw event insert.
- `raw_events` is append-only. Content erasure is handled through a controlled
  lineage-deletion workflow and lake-export exclusion, not client-side event mutation.

## Scale notes

The mobile client sends bounded batches (25 events per request; API maximum 250).
The server inserts idempotently and projects operational events into their owning
tables in one transaction. PostgreSQL indexes are focused on user/time, event/time,
generation, suggestion, selection and JSONB access. For sustained millions of
events per day, partition `raw_events` by `occurred_at` (monthly or daily depending
on measured volume), tune the existing bounded connection pool, and move export
work to a separate worker. Do not add Kafka before measured throughput or multiple independent
consumers require it; PostgreSQL plus a batch exporter is the simpler first stage.
