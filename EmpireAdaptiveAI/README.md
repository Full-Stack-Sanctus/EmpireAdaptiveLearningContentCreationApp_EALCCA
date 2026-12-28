# EmpireAdaptiveAI

EmpireAdaptiveAI is a Flutter content-generation workspace with a consent-first
interaction-data pipeline. The client stores events and pending media operations
locally when offline, then synchronizes them to a FastAPI backend. PostgreSQL is
the operational source of truth; private Google Cloud Storage (GCS) holds original
media and exported analytical files.

## What is implemented

- Google OAuth through Supabase Auth, with a profile page and Google account avatar
  when the provider supplies one.
- Creator profile fields (display name, profession, primary niche, target audience,
  bio and interests). The generation screen can include this profile context.
- Content creation briefs with optional categorized Research Inbox references.
- A separate Research Inbox for shared links, text and files. Newly shared items
  must be categorized before they can be selected for generation; users can
  categorize or delete the item.
- Suggestion lifecycle tracking with separate suggestion, impression, selection
  and generation IDs. A selection remains pending until generation starts or the
  user explicitly abandons it.
- A modern **Possible training data candidates** screen. Users can delete a
  candidate; there is no user-facing approve/reject review status. This candidate
  pool is not used by the live prediction path.
- Durable SQLite event outbox with stable event IDs, retry/backoff and account
  scoping. Failed requests are retried with the same `event_id`.
- Server-side event registry validation, property-size limits, reserved-field
  rejection, consent checks, idempotent ingestion and cross-user relationship
  validation.
- PostgreSQL projection into operational tables and daily Parquet export to GCS.
- Original included-folder and shared attachment uploads to a private GCS bucket
  using short-lived signed URLs, when configured.
- Research Inbox file deletion removes the corresponding GCS object and imported
  file metadata through an authenticated backend endpoint.

## What is deliberately not collected

- No other applications' foreground time, app-usage duration or screen-time data.
- No cross-app keystroke or content capture.
- No broad filesystem scanning. Files are read only from folders/files explicitly
  selected by the user.
- No silent downloading or scraping of social-platform videos from shared URLs.

## Consent boundaries

Consent categories are independent and are enforced by the backend:

| Consent | Purpose |
|---|---|
| Analytics | Interaction events used for product analytics |
| Writing history | Prompts, revisions, saved content snapshots, notes and extracted text |
| Model improvement | Optional candidate data for a future training-quality pipeline |
| Folder import | Metadata and processing of user-selected folder files |
| Share import | Metadata and processing of items deliberately shared into the app |

**Analytics consent does not automatically grant model-improvement consent.**
Keep these as separate, explicit choices. The app displays this distinction to
users. Revoking model-improvement consent removes that user's candidate records;
revoking writing-history consent clears retained writing content from the
normalized operational tables and strips pending local event payloads.

## Data architecture

```text
Flutter app
  ├─ SQLite event outbox (stable event_id, retries, account scope)
  ├─ Local media upload/delete queue
  └─ Supabase Auth (Google OAuth)
          │ Supabase access token
          ▼
FastAPI backend
  ├─ Verify Supabase JWT and derive user_id server-side
  ├─ Validate event registry, consent, payload size and linked-record ownership
  ├─ Batch insert into PostgreSQL raw_events (append-only)
  ├─ Project events into operational tables in the same transaction
  ├─ Issue short-lived GCS signed upload URLs
  └─ Enforce profile, consent, candidate and file operations
          │
          ├──────────────► Supabase PostgreSQL
          │                 operational records + immutable event ledger
          │
          └──────────────► Private GCS bucket
                            original media + daily Parquet exports
```

PostgreSQL is the transactional operational store, not the long-term binary
media store. GCS is the object/data-lake layer. The daily exporter writes
partitioned Parquet files that can later be queried by BigQuery or another
warehouse. Kafka is not required for the current workload; introduce a broker
only when measured throughput, fan-out or consumer-lag requirements justify it.

### Main PostgreSQL tables

| Table | Purpose |
|---|---|
| `user_profiles` | Creator profile fields |
| `user_consents` | Append-only history of consent choices |
| `app_sessions` | Group events into app sessions |
| `event_definitions` | Canonical event names, triggers, properties, consent and schema versions |
| `raw_events` | Append-only event ledger; application clients cannot update/delete |
| `suggestion_catalog` | Stable suggestion definitions |
| `suggestion_impressions` | One row per actual display impression |
| `suggestion_selections` | Selection lifecycle: `selected_pending`, `used`, `not_used` |
| `content_generations` | One row per generation attempt |
| `generation_suggestions` | Links suggestions actually used by a generation |
| `content_studio_items` | Saved Content Studio snapshots and state |
| `imported_files` | File metadata, extracted text and GCS object references |
| `shared_references` | Categorized Research Inbox items |
| `generation_research_references` | Research references attached to a generation |
| `generation_imported_files` | Included files attached to a generation |
| `possible_training_data_candidates` | Consent-gated candidates for a future training pipeline |
| `lineage_deletion_requests` | Tracks deletion of normalized content lineage |
| `export_manifests` | Idempotency and checksums for GCS exports |

`audit_imports`, `audit_import_errors`, `export_batches`, `export_batch_events`
and `user_style_profiles` are not part of this live-stream architecture. The
TXT audit-file import path is not used. The current style-profile service remains
a local heuristic; a server-side derived style-profile table can be added only
if a concrete product requirement appears.

See [`backend/DATA_MODEL.md`](backend/DATA_MODEL.md) for table details and
[`backend/PIPELINE.md`](backend/PIPELINE.md) for ingestion/export operations.

## Backend setup

### 1. Supabase Google OAuth

1. In Supabase, enable Google under **Authentication → Providers → Google**.
2. Configure the Google OAuth authorized redirect URI as the Supabase callback:
   `https://<project-ref>.supabase.co/auth/v1/callback`.
3. Add the app deep link to **Authentication → URL Configuration → Redirect URLs**:
   `com.empireadaptiveai.app://login-callback/`.
4. Configure the Android/iOS app identifiers and deep-link schemes to match.
5. The Google client ID and client secret belong in Supabase's provider settings.
   Do not put the Google client secret in Flutter.

### 2. Apply database migrations

Run these SQL files in order against the Supabase PostgreSQL database:

1. `backend/postgres/001_raw_events.sql`
2. `backend/postgres/002_operational_schema.sql`

The second migration creates the operational tables, event registry, ownership
policies, append-only protection, projection bridges and export manifest.

### 3. Configure and run the API

Copy `backend/.env.example` to the backend's environment file and configure:

- `DATABASE_URL`: Supabase PostgreSQL connection string (prefer the appropriate
  pooled connection mode for the deployment).
- `SUPABASE_URL` and `SUPABASE_JWKS_URL`: token verification.
- `GCS_MEDIA_BUCKET`: private bucket for original media.
- `GOOGLE_APPLICATION_CREDENTIALS` or workload identity: backend GCS access.
- `MAX_MEDIA_BYTES`: upload limit (250 MiB by default).
- `DB_POOL_MIN_SIZE` and `DB_POOL_MAX_SIZE`: backend connection-pool limits.
- Export destination and bucket/credentials for daily Parquet output.

Install dependencies and run from `backend/`:

```bash
pip install -r requirements.txt
uvicorn app:app --host 0.0.0.0 --port 8000
```

### 4. Build the Flutter app

Pass the following Dart defines at build time:

```bash
flutter run \
  --dart-define=SUPABASE_URL=https://<project-ref>.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<public-anon-key> \
  --dart-define=SUPABASE_REDIRECT_URL=com.empireadaptiveai.app://login-callback/ \
  --dart-define=EVENT_INGEST_URL=https://<api-host>/events/batch \
  --dart-define=EVENT_DELETE_BASE_URL=https://<api-host> \
  --dart-define=PROFILE_URL=https://<api-host>/profile \
  --dart-define=CONSENT_URL=https://<api-host>/consents \
  --dart-define=TRAINING_CANDIDATE_URL=https://<api-host>/training-candidates \
  --dart-define=FILE_UPLOAD_URL=https://<api-host>/files/upload-url \
  --dart-define=FILE_UPLOAD_COMPLETE_BASE_URL=https://<api-host>
```

The public Supabase anon key is the only Supabase key that belongs in the
mobile app. Never put the service-role key, database password, JWT signing
secret, GCS service-account key or other server credentials in Flutter.

### 5. Schedule the export job

Schedule `python export_daily.py` from `backend/` once per day. Configure
`EXPORT_DESTINATION=gcs` and the export bucket/credentials. The exporter writes
Parquet partitions and records checksums/manifests so reruns are idempotent.

## Important implementation boundaries

- The current content generator still uses a demo response. It builds creator,
  writing-style and selected Research Inbox context, but no production LLM
  inference service is connected in this build.
- Video transcription and video analysis columns are prepared in the schema but
  no transcription/analysis worker is connected.
- Possible training data candidates are not trained model weights and do not
  feed live predictions. A later training pipeline must independently check
  rights, provenance, privacy, quality, deduplication and consent.
- The current suggestion system uses local niche/feedback heuristics; it is not
  a live trend-research service. Video-script suggestions are scripts, not
  rendered video assets.
- The iOS Share Extension still requires a separate Xcode target and App Group
  configuration; see `ios_share_extension_stub/README.md`.
