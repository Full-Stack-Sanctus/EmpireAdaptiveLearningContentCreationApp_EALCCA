# EmpireAdaptiveAI data pipeline

## Mobile → Supabase Auth → trusted API → PostgreSQL → GCS

Supabase Auth handles Google OAuth. Flutter receives a Supabase access token and
sends it to the trusted HTTPS API. The API validates the JWT with the project's JWKS,
derives `user_id` from the signed `sub`, rejects client ownership/pipeline fields,
validates the event registry and checks linked IDs against the authenticated owner.

Flutter writes events to a durable, account-scoped SQLite outbox. Each event ID is
generated once and reused for all retries. The client sends small batches (25 events
per request); the API accepts at most 250, validates event names and payload sizes,
and returns per-event accepted/rejected IDs. Retries use exponential backoff.
`ON CONFLICT (event_id) DO NOTHING` provides idempotency, and duplicate IDs are
accepted only when the existing row belongs to the same authenticated user and
has the same event name. Multi-table projections run under per-event savepoints
inside the PostgreSQL batch transaction.

Mobile apps never connect directly to PostgreSQL. Never ship a database password,
Supabase service-role key, GCS service-account credential or other server secret in
the app. The public Supabase anon key is the only Supabase key used by Flutter.

## Storage responsibilities

- PostgreSQL stores operational rows, event metadata, consent history, file metadata,
  extracted text (only with writing-history consent), and references to GCS objects.
- GCS stores original binary media and documents. The backend issues short-lived
  signed PUT URLs; the client never receives GCS service credentials. Deleting a
  shared attachment removes its GCS object and imported-file metadata through an
  authenticated, retryable deletion operation.
- Daily Parquet exports move immutable event history from PostgreSQL to the lake.
  `export_manifests` provides export idempotency and checksum tracking.
- Backblaze B2 is an optional S3-compatible export destination. GCS uses its native
  client; it is not S3-compatible.

Suggested object keys:
- `raw/media/{user_id}/{file_id}.{extension}`
- `raw_events/event_date=YYYY-MM-DD/part-*.parquet`

## Suggestion lifecycle

A suggestion has a stable `suggestion_id`. Every actual exposure gets a new
`impression_id`; every explicit selection gets a new `selection_id`; every generation
attempt gets a new `generation_id`.

A selection starts `selected_pending`. It becomes `used` when a generation actually
starts with it linked. It becomes `not_used` only after explicit abandonment. The
state never returns to pending. Regenerating with the same selected suggestion may
link additional generation attempts to the already-used selection; a new user
selection gets a new selection ID.

A render is not an impression. Emit `suggestion_shown` only after at least 50% of
the card is visible for at least one second. `generation_suggestions` records
suggestions that contributed to actual generation, not suggestions merely displayed.

## Research Inbox

Only items deliberately shared through the OS share sheet are imported. Every item
must be categorized before it can be selected for a generation. The generation form
can optionally include categorized active references. `inbox_item_used_for_generation`
records actual downstream use when analytics consent is enabled. URLs are retained
as references; the app does not scrape private social media media.

## Consent and model improvement

Analytics consent and model-improvement consent are separate. Analytics consent
does not silently grant permission to fine-tune a model. Writing-history consent
gates prompts, revisions, notes and extracted text. Folder-import and share-import
consents govern their own data sources.

Possible training data candidates are not prediction inputs. A separate offline
pipeline must perform rights/provenance checks, PII/secrets screening, quality
filtering, deduplication, user withdrawal and dataset versioning before training.
Importing or attaching a file is not, by itself, training consent.

## Event registry

`event_definitions` is the canonical event registry. It documents event name,
description, Flutter trigger, required and optional properties, consent category
and schema version. Update it through SQL migrations; clients cannot register
arbitrary event names.

## Scale path

PostgreSQL plus the local durable outbox and a scheduled Parquet exporter is the
correct first architecture. The FastAPI backend already uses a bounded psycopg
connection pool. At sustained high event rates, partition `raw_events` by
`occurred_at` and isolate export workers. Introduce Kafka
only when measured throughput, replay needs or multiple independent consumers
justify an event broker. BigQuery can be added as the analytical warehouse after
lake exports and query needs justify it; it should not replace the operational
PostgreSQL tables.
