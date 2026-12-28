import os
import json
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any
from urllib.parse import urlparse
import jwt
import psycopg
from dotenv import load_dotenv
from psycopg.rows import dict_row
from fastapi import FastAPI, Header, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field, ConfigDict
from google.cloud import storage
from google.api_core.exceptions import NotFound

load_dotenv()

DATABASE_URL = os.environ["DATABASE_URL"]
SUPABASE_URL = os.environ["SUPABASE_URL"].rstrip("/")
SUPABASE_JWT_SECRET = os.getenv("SUPABASE_JWT_SECRET")
SUPABASE_JWKS_URL = os.getenv("SUPABASE_JWKS_URL", f"{SUPABASE_URL}/auth/v1/.well-known/jwks.json")
SUPABASE_JWT_ISSUER = os.getenv("SUPABASE_JWT_ISSUER", f"{SUPABASE_URL}/auth/v1")
SUPABASE_JWT_AUDIENCE = os.getenv("SUPABASE_JWT_AUDIENCE", "authenticated")
GCS_MEDIA_BUCKET = os.getenv("GCS_MEDIA_BUCKET")
MAX_MEDIA_BYTES = int(os.getenv("MAX_MEDIA_BYTES", str(250 * 1024 * 1024)))
_jwks_client = jwt.PyJWKClient(SUPABASE_JWKS_URL)
ALLOWED_EVENTS = {
    "generation_started", "generation_completed", "generation_failed",
    "draft_saved", "draft_discarded", "draft_edited",
    "studio_content_downloaded", "studio_content_deleted",
    "suggestion_shown", "suggestion_selected", "suggestion_dismissed",
    "file_imported", "file_opened", "file_reference_used",
    "shared_reference_received", "shared_reference_opened",
    "preference_updated", "personalization_consent_updated",
    "inbox_item_opened", "inbox_item_bookmarked", "inbox_item_categorized",
    "inbox_note_added", "inbox_item_rated", "inbox_item_archived",
    "inbox_item_deleted", "inbox_item_used_for_generation",
    "generation_regenerated", "draft_created", "idea_submitted",
    "reference_file_attached", "search_submitted", "search_result_selected",
    "studio_niche_opened", "studio_content_copied", "content_published",
    "suggestion_impression", "suggestion_liked", "suggestion_used",
    "suggestion_generation_started", "suggestion_generation_completed",
    "suggestion_generation_saved", "suggestion_generation_discarded",
    "suggestion_edited", "suggestion_rendered",
}
RESERVED_PROPERTIES = {
    "abandoned_at",
    "completed_at",
    "created_at",
    "eligibility_status",
    "entity_id",
    "entity_type",
    "event_id",
    "export_batch_id",
    "export_status",
    "exported_at",
    "gcs_object",
    "generation_id",
    "generation_status",
    "impression_id",
    "ingested_at",
    "is_admin",
    "item_status",
    "last_error",
    "next_retry_at",
    "object_path",
    "object_uri",
    "owner_id",
    "owner_subject",
    "parent_event_id",
    "pipeline_metadata",
    "pipeline_status",
    "received_at",
    "retry_count",
    "review_status",
    "role",
    "schema_version",
    "selection_id",
    "selection_status",
    "service_role",
    "session_id",
    "started_at",
    "status_source",
    "storage_object_path",
    "suggestion_id",
    "sync_status",
    "synced_at",
    "training_status",
    "updated_at",
    "used_at",
    "user_id",
}
MAX_EVENT_PROPERTIES_BYTES = 16 * 1024


def contains_reserved_property(value):
    if isinstance(value, dict):
        return any(
            str(key).lower() in RESERVED_PROPERTIES or contains_reserved_property(child)
            for key, child in value.items()
        )
    if isinstance(value, list):
        return any(contains_reserved_property(item) for item in value)
    return False


app = FastAPI(title="EmpireAdaptiveAI API", version="1.0.0")
app.add_middleware(CORSMiddleware, allow_origins=os.getenv("CORS_ORIGINS", "").split(",") if os.getenv("CORS_ORIGINS") else [], allow_credentials=True, allow_methods=["POST", "GET", "PUT", "DELETE"], allow_headers=["Authorization", "Content-Type"])

class Event(BaseModel):
    model_config = ConfigDict(extra="forbid")
    event_id: uuid.UUID
    event_name: str = Field(min_length=2, max_length=100)
    occurred_at: datetime
    session_id: uuid.UUID
    entity_type: str | None = Field(default=None, max_length=80)
    entity_id: str | None = Field(default=None, max_length=128)
    suggestion_id: uuid.UUID | None = None
    impression_id: uuid.UUID | None = None
    generation_id: uuid.UUID | None = None
    selection_id: uuid.UUID | None = None
    schema_version: int = Field(default=1, ge=1, le=100)
    parent_event_id: uuid.UUID | None = None
    properties: dict[str, Any] = Field(default_factory=dict)


class ProfilePayload(BaseModel):
    model_config = ConfigDict(extra="forbid")
    display_name: str = Field(min_length=1, max_length=120)
    bio: str | None = Field(default=None, max_length=1000)
    profession: str | None = Field(default=None, max_length=120)
    primary_niche: str | None = Field(default=None, max_length=120)
    target_audience: str | None = Field(default=None, max_length=240)
    interests: list[str] = Field(default_factory=list, max_length=30)
    avatar_url: str | None = Field(default=None, max_length=2048)








class ExtractedTextPayload(BaseModel):
    model_config = ConfigDict(extra="forbid")
    extracted_text: str = Field(min_length=1, max_length=2_000_000)

class FileUploadRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    imported_file_id: uuid.UUID
    file_name: str = Field(min_length=1, max_length=255)
    extension: str = Field(default="", max_length=20)
    mime_type: str = Field(default="application/octet-stream", max_length=120)
    file_size_bytes: int = Field(ge=0)
    source_folder_reference: str | None = Field(default=None, max_length=255)
    consent_type: str = Field(default='folder_import', pattern='^(folder_import|share_import)$')


class ConsentPayload(BaseModel):
    model_config = ConfigDict(extra="forbid")
    consent_type: str = Field(pattern="^(analytics|writing_history|model_improvement|folder_import|share_import)$")
    is_granted: bool
    policy_version: str = Field(default="2026-12-28", max_length=40)


class TrainingCandidatePayload(BaseModel):
    model_config = ConfigDict(extra="forbid")
    candidate_id: uuid.UUID
    source: str = Field(min_length=2, max_length=100)
    label: str = Field(min_length=1, max_length=80)
    candidate_content: str = Field(min_length=1, max_length=200000)
    generation_id: uuid.UUID | None = None
    shared_reference_id: uuid.UUID | None = None
    input_metadata: dict[str, Any] = Field(default_factory=dict)

class Batch(BaseModel):
    model_config = ConfigDict(extra="forbid")
    events: list[Event] = Field(min_length=1, max_length=250)

def db():
    return psycopg.connect(DATABASE_URL, row_factory=dict_row)

def authenticated_user(authorization: str | None):
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Supabase access token required")
    token = authorization[7:]
    try:
        header = jwt.get_unverified_header(token)
        algorithm = header.get("alg")
        if algorithm == "HS256" and SUPABASE_JWT_SECRET:
            key = SUPABASE_JWT_SECRET
            allowed = ["HS256"]
        else:
            signing_key = _jwks_client.get_signing_key_from_jwt(token)
            key = signing_key.key
            allowed = [algorithm]
        claims = jwt.decode(
            token, key, algorithms=allowed,
            audience=SUPABASE_JWT_AUDIENCE,
            issuer=SUPABASE_JWT_ISSUER,
            options={"require": ["sub", "exp", "iat", "iss", "aud"]},
        )
        return uuid.UUID(claims["sub"])
    except Exception:
        raise HTTPException(status_code=401, detail="Invalid or expired Supabase access token")

@app.get("/health")
def health():
    return {"status": "ok"}

@app.get("/profile")
def get_profile(authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    with db() as conn:
        row = conn.execute("SELECT * FROM user_profiles WHERE user_id=%s", (user_id,)).fetchone()
    return dict(row) if row else {"user_id": str(user_id), "display_name": ""}


@app.get("/profile")
def get_profile(authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    with db() as conn:
        row = conn.execute("""
          SELECT display_name,avatar_url,profession,primary_niche,target_audience,
            bio,interests,timezone,updated_at
          FROM user_profiles WHERE user_id=%s
        """, (user_id,)).fetchone()
    if not row:
        return {}
    result = dict(row)
    if result.get("updated_at"):
        result["updated_at"] = result["updated_at"].isoformat()
    return result


@app.put("/profile")
def put_profile(body: ProfilePayload, authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    interests = [v.strip() for v in body.interests if v.strip()]
    if body.avatar_url:
        parsed_avatar = urlparse(body.avatar_url)
        if parsed_avatar.scheme != "https" or not parsed_avatar.netloc:
            raise HTTPException(status_code=422, detail="Avatar URL must be HTTPS")
    if any(len(v) > 80 for v in interests):
        raise HTTPException(status_code=422, detail="Interest values must be 80 characters or fewer")
    with db() as conn:
        row = conn.execute("""
          INSERT INTO user_profiles(user_id, display_name, avatar_url, bio, profession,
            primary_niche, interests, target_audience, updated_at)
          VALUES (%s,%s,%s,%s,%s,%s,%s,%s,now())
          ON CONFLICT(user_id) DO UPDATE SET
            display_name=EXCLUDED.display_name, avatar_url=EXCLUDED.avatar_url,
            bio=EXCLUDED.bio, profession=EXCLUDED.profession,
            primary_niche=EXCLUDED.primary_niche, interests=EXCLUDED.interests,
            target_audience=EXCLUDED.target_audience, updated_at=now()
          RETURNING *
        """, (user_id, body.display_name, body.avatar_url, body.bio, body.profession,
              body.primary_niche, interests, body.target_audience)).fetchone()
    return dict(row)



def _uuid_or_none(value: str | None, field: str):
    if value is None:
        return None
    try:
        return uuid.UUID(str(value))
    except (ValueError, TypeError):
        raise HTTPException(status_code=422, detail=f"{field} must be a UUID")


def _client_timestamp(value: str | None, fallback: datetime) -> datetime:
    if value is None:
        return fallback
    try:
        parsed = datetime.fromisoformat(value.replace("Z","+00:00"))
        if parsed.tzinfo is None:
            raise ValueError("timezone required")
        return parsed
    except (ValueError, AttributeError):
        raise HTTPException(status_code=422, detail="client_received_at must be a timezone-aware timestamp")


def _owned_file_with_active_consent(conn, user_id, file_id):
    row = conn.execute("""
      SELECT metadata->>'consent_type' AS consent_type
      FROM imported_files WHERE imported_file_id=%s AND user_id=%s
    """, (file_id,user_id)).fetchone()
    if not row:
        return False
    source_consent = row["consent_type"]
    if source_consent in ("folder_import","share_import"):
        active = conn.execute("""
          SELECT is_granted FROM user_consents
          WHERE user_id=%s AND consent_type=%s
          ORDER BY recorded_at DESC,consent_id DESC LIMIT 1
        """, (user_id,source_consent)).fetchone()
        return bool(active and active["is_granted"])
    return True


def project_event(conn, user_id, event: Event):
    """Materialize high-value operational records transactionally with raw event ingestion."""
    props = event.properties
    session_id = _uuid_or_none(event.session_id, "session_id")
    conn.execute("""
      INSERT INTO app_sessions(session_id,user_id,started_at,client_platform)
      VALUES (%s,%s,%s,%s) ON CONFLICT(session_id) DO NOTHING
    """, (session_id, user_id, event.occurred_at, props.get("client_platform")))
    session_owner = conn.execute(
      "SELECT 1 FROM app_sessions WHERE session_id=%s AND user_id=%s",
      (session_id,user_id)).fetchone()
    if not session_owner:
        raise HTTPException(status_code=422, detail="Session does not belong to this user")

    suggestion_id = _uuid_or_none(event.suggestion_id, "suggestion_id")
    impression_id = _uuid_or_none(event.impression_id, "impression_id")
    selection_id = _uuid_or_none(event.selection_id, "selection_id")
    generation_id = _uuid_or_none(event.generation_id, "generation_id")

    if event.event_name.startswith("inbox_item_") and event.event_name != "inbox_item_categorized":
        reference_id = _uuid_or_none(event.entity_id,"shared_reference_id")
        owned_reference = reference_id and conn.execute(
            "SELECT 1 FROM shared_references WHERE shared_reference_id=%s AND user_id=%s",
            (reference_id,user_id)).fetchone()
        if not owned_reference and event.event_name == "inbox_item_deleted" and reference_id:
            owned_reference = conn.execute("""
              SELECT 1 FROM raw_events WHERE user_id=%s AND event_name='shared_reference_received'
                AND entity_id=%s
            """, (user_id,str(reference_id))).fetchone()
        if not reference_id or not owned_reference:
            raise HTTPException(status_code=422, detail="Research reference does not belong to this user")
    if event.event_name == "shared_reference_opened":
        reference_id = _uuid_or_none(event.entity_id,"shared_reference_id")
        if not reference_id or not conn.execute(
            "SELECT 1 FROM shared_references WHERE shared_reference_id=%s AND user_id=%s",
            (reference_id,user_id)).fetchone():
            raise HTTPException(status_code=422, detail="Research reference does not belong to this user")

    # Validate supplied links against this authenticated owner. These checks are
    # deliberately server-side; row-level security alone does not prove link ownership.
    if suggestion_id and event.event_name != "suggestion_shown":
        if not conn.execute("SELECT 1 FROM suggestion_catalog WHERE suggestion_id=%s AND user_id=%s",
                            (suggestion_id,user_id)).fetchone():
            raise HTTPException(status_code=422, detail="Suggestion ID does not belong to this user")
    if impression_id and event.event_name != "suggestion_shown":
        if not conn.execute("SELECT 1 FROM suggestion_impressions WHERE impression_id=%s AND user_id=%s",
                            (impression_id,user_id)).fetchone():
            raise HTTPException(status_code=422, detail="Impression ID does not belong to this user")
    if selection_id and event.event_name not in ("suggestion_selected",):
        if not conn.execute("SELECT 1 FROM suggestion_selections WHERE selection_id=%s AND user_id=%s",
                            (selection_id,user_id)).fetchone():
            raise HTTPException(status_code=422, detail="Selection ID does not belong to this user")
    if generation_id and event.event_name not in ("generation_started",):
        if not conn.execute("SELECT 1 FROM content_generations WHERE generation_id=%s AND user_id=%s",
                            (generation_id,user_id)).fetchone():
            raise HTTPException(status_code=422, detail="Generation ID does not belong to this user")

    if event.event_name == "suggestion_shown":
        if not suggestion_id or not impression_id:
            raise HTTPException(status_code=422, detail="suggestion_shown requires suggestion_id and impression_id")
        conn.execute("""
          INSERT INTO suggestion_catalog(suggestion_id,user_id,suggestion_code,title,niche,content_type)
          VALUES (%s,%s,%s,%s,%s,%s)
          ON CONFLICT(suggestion_id) DO UPDATE SET title=EXCLUDED.title
          WHERE suggestion_catalog.user_id=EXCLUDED.user_id
        """, (suggestion_id,user_id,props.get("suggestion_code","unknown"),
              props.get("title","Suggestion"),props.get("niche"),props.get("content_type")))
        catalog_owner = conn.execute(
          "SELECT 1 FROM suggestion_catalog WHERE suggestion_id=%s AND user_id=%s",
          (suggestion_id,user_id)).fetchone()
        if not catalog_owner:
            raise HTTPException(status_code=422, detail="Suggestion does not belong to this user")
        conn.execute("""
          INSERT INTO suggestion_impressions(impression_id,user_id,session_id,suggestion_id,
            displayed_at,display_position,screen_name)
          VALUES (%s,%s,%s,%s,%s,%s,%s) ON CONFLICT(impression_id) DO NOTHING
        """, (impression_id,user_id,session_id,suggestion_id,event.occurred_at,
              props.get("display_position"),props.get("screen_name")))
        impression_owner = conn.execute("""
          SELECT 1 FROM suggestion_impressions
          WHERE impression_id=%s AND user_id=%s AND suggestion_id=%s
        """, (impression_id,user_id,suggestion_id)).fetchone()
        if not impression_owner:
            raise HTTPException(status_code=422, detail="Impression ID is already owned by another record")
    elif event.event_name == "suggestion_selected":
        if not (suggestion_id and impression_id and selection_id):
            raise HTTPException(status_code=422, detail="suggestion_selected requires suggestion, impression and selection IDs")
        owned = conn.execute("""
          SELECT 1 FROM suggestion_impressions
          WHERE impression_id=%s AND suggestion_id=%s AND user_id=%s
        """, (impression_id,suggestion_id,user_id)).fetchone()
        if not owned:
            raise HTTPException(status_code=422, detail="Impression does not belong to this user and suggestion")
        conn.execute("""
          INSERT INTO suggestion_selections(selection_id,user_id,impression_id,selected_at)
          VALUES (%s,%s,%s,%s) ON CONFLICT(selection_id) DO NOTHING
        """, (selection_id,user_id,impression_id,event.occurred_at))
        selection_owner = conn.execute("""
          SELECT 1 FROM suggestion_selections
          WHERE selection_id=%s AND user_id=%s AND impression_id=%s
        """, (selection_id,user_id,impression_id)).fetchone()
        if not selection_owner:
            raise HTTPException(status_code=422, detail="Selection ID is already owned by another record")
    elif event.event_name == "suggestion_dismissed" and selection_id:
        conn.execute("""
          UPDATE suggestion_selections SET selection_status='not_used',
            status_source='explicit_user_action', abandoned_at=%s,
            abandonment_reason=%s
          WHERE selection_id=%s AND user_id=%s AND selection_status='selected_pending'
        """, (event.occurred_at,props.get("abandonment_reason","explicit_dismissal"),selection_id,user_id))
    elif event.event_name == "generation_started":
        if not generation_id:
            raise HTTPException(status_code=422, detail="generation_started requires generation_id")
        generation_source = props.get("source","user_idea")
        if generation_source not in ("user_idea","suggestion","regeneration","research_inbox","other"):
            raise HTTPException(status_code=422, detail="Unsupported generation source")
        if generation_source == "suggestion" and not (suggestion_id and selection_id):
            raise HTTPException(status_code=422, detail="Suggestion generations require suggestion_id and selection_id")
        if selection_id and not suggestion_id:
            raise HTTPException(status_code=422, detail="selection_id cannot be used without suggestion_id")
        conn.execute("""
          INSERT INTO content_generations(generation_id,user_id,session_id,source,
            generation_status,prompt,content_type,tone,niche,topic,target_audience,
            platform,content_objective,content_length,content_structure,content_lineage_id,
            started_at,metadata)
          VALUES (%s,%s,%s,%s,'started',%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s::jsonb)
          ON CONFLICT(generation_id) DO NOTHING
        """, (generation_id,user_id,session_id,props.get("source","user_idea"),
              props.get("prompt"),props.get("content_type"),props.get("tone"),
              props.get("niche"),props.get("topic"),props.get("target_audience"),
              props.get("platform"),props.get("content_objective"),props.get("content_length"),
              props.get("content_structure"),_uuid_or_none(props.get("content_lineage_id"),"content_lineage_id")
                if props.get("content_lineage_id") else None,
              event.occurred_at,json.dumps({k:v for k,v in props.items() if k not in ("prompt",)})))
        generation_owner = conn.execute("""
          SELECT 1 FROM content_generations WHERE generation_id=%s AND user_id=%s
        """, (generation_id,user_id)).fetchone()
        if not generation_owner:
            raise HTTPException(status_code=422, detail="Generation ID is already owned by another user")
        if selection_id:
            selection = conn.execute("""
              SELECT ss.impression_id,ss.selection_status
              FROM suggestion_selections ss
              JOIN suggestion_impressions si ON si.impression_id=ss.impression_id
              WHERE ss.selection_id=%s AND ss.user_id=%s
                AND si.user_id=%s AND si.suggestion_id=%s
            """, (selection_id,user_id,user_id,suggestion_id)).fetchone()
            if not selection or selection["selection_status"] == "not_used":
                raise HTTPException(status_code=422, detail="Selection does not belong to this user/suggestion or was abandoned")
            if selection["selection_status"] == "selected_pending":
                conn.execute("""
                  UPDATE suggestion_selections SET selection_status='used',
                    status_source='event',used_at=%s
                  WHERE selection_id=%s AND user_id=%s AND selection_status='selected_pending'
                """, (event.occurred_at,selection_id,user_id))
            conn.execute("""
              INSERT INTO generation_suggestions(generation_id,suggestion_id,impression_id,selection_id)
              SELECT %s,%s,%s,%s
              WHERE EXISTS (SELECT 1 FROM content_generations WHERE generation_id=%s AND user_id=%s)
              ON CONFLICT DO NOTHING
            """, (generation_id,suggestion_id,selection["impression_id"],selection_id,generation_id,user_id))
    elif event.event_name in ("generation_completed","generation_failed"):
        if not generation_id:
            raise HTTPException(status_code=422, detail="Generation result requires generation_id")
        status = "completed" if event.event_name == "generation_completed" else "failed"
        duration = props.get("duration_ms")
        output_chars = props.get("output_characters")
        demo_flag = props.get("is_demo_output",False)
        if type(demo_flag) is not bool:
            raise HTTPException(status_code=422, detail="is_demo_output must be a boolean")
        if duration is not None and (type(duration) is not int or duration < 0):
            raise HTTPException(status_code=422, detail="duration_ms must be a non-negative integer")
        if output_chars is not None and (type(output_chars) is not int or output_chars < 0):
            raise HTTPException(status_code=422, detail="output_characters must be a non-negative integer")
        updated = conn.execute("""
          UPDATE content_generations SET generation_status=%s,completed_at=%s,
            generation_duration_ms=%s,generated_character_count=%s,
            is_demo_output=%s
          WHERE generation_id=%s AND user_id=%s
        """, (status,event.occurred_at,duration,
              output_chars,demo_flag,
              generation_id,user_id))
        if updated.rowcount == 0:
            raise HTTPException(status_code=422, detail="Generation does not belong to this user")
    elif event.event_name == "draft_edited":
        if generation_id:
            char_count = props.get("current_character_count")
            if char_count is not None and (type(char_count) is not int or char_count < 0):
                raise HTTPException(status_code=422, detail="current_character_count must be non-negative")
            conn.execute("""
              UPDATE content_generations SET generated_content=COALESCE(%s,generated_content),
                generated_character_count=COALESCE(%s,generated_character_count)
              WHERE generation_id=%s AND user_id=%s
            """, (props.get("revision_text"),char_count,generation_id,user_id))
    elif event.event_name == "draft_saved":
        if not generation_id:
            raise HTTPException(status_code=422, detail="draft_saved requires generation_id")
        char_count = props.get("character_count")
        if char_count is not None and (type(char_count) is not int or char_count < 0):
            raise HTTPException(status_code=422, detail="character_count must be non-negative")
        conn.execute("""
          UPDATE content_generations SET generated_content=COALESCE(%s,generated_content),
            generated_character_count=COALESCE(%s,generated_character_count)
          WHERE generation_id=%s AND user_id=%s
        """, (props.get("content_snapshot"),char_count,generation_id,user_id))
        conn.execute("""
          INSERT INTO content_studio_items(user_id,generation_id,niche,content_type,title,
            content_snapshot,metadata)
          SELECT %s,generation_id,niche,content_type,%s,%s,%s::jsonb
          FROM content_generations WHERE generation_id=%s AND user_id=%s
          ON CONFLICT DO NOTHING
        """, (user_id,props.get("title"),props.get("content_snapshot"),
              json.dumps(props),generation_id,user_id))
    elif event.event_name == "studio_content_downloaded":
        lineage = _uuid_or_none(props.get("content_lineage_id"),"content_lineage_id") if props.get("content_lineage_id") else None
        if lineage:
            conn.execute("""
              UPDATE content_studio_items SET downloaded_at=%s
              WHERE user_id=%s AND generation_id IN
                (SELECT generation_id FROM content_generations WHERE user_id=%s AND content_lineage_id=%s)
            """, (event.occurred_at,user_id,user_id,lineage))
    elif event.event_name == "studio_content_deleted":
        if generation_id:
            conn.execute("""
              UPDATE content_studio_items SET item_status='deleted',deleted_at=%s
              WHERE user_id=%s AND generation_id=%s
            """, (event.occurred_at,user_id,generation_id))
    elif event.event_name == "file_imported":
        file_id = _uuid_or_none(event.entity_id,"imported_file_id")
        file_name = props.get("file_name")
        size_bytes = props.get("file_size_bytes")
        if not file_id or not isinstance(file_name,str) or not file_name.strip() or len(file_name) > 255:
            raise HTTPException(status_code=422, detail="file_imported requires a valid file ID and file name")
        if type(size_bytes) is not int or size_bytes < 0:
            raise HTTPException(status_code=422, detail="file_size_bytes must be a non-negative integer")
        extension = props.get("extension")
        mime_type = props.get("mime_type")
        extraction_status = props.get("extraction_status","metadata_only")
        if extension is not None and (not isinstance(extension,str) or len(extension) > 20):
            raise HTTPException(status_code=422, detail="File extension is invalid")
        if mime_type is not None and (not isinstance(mime_type,str) or len(mime_type) > 120):
            raise HTTPException(status_code=422, detail="MIME type is invalid")
        if extraction_status not in ("metadata_only","text_extracted","transcribed","failed"):
            raise HTTPException(status_code=422, detail="Unsupported extraction status")
        conn.execute("""
          INSERT INTO imported_files(imported_file_id,user_id,file_name,extension,mime_type,
            file_size_bytes,source_folder_reference,storage_object_path,extraction_status,
            extracted_text,imported_at,metadata)
          VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s::jsonb)
          ON CONFLICT(imported_file_id) DO NOTHING
        """, (file_id,user_id,file_name,extension,
              mime_type,size_bytes,props.get("source_folder_reference"),
              None,extraction_status,
              props.get("extracted_text"),event.occurred_at,json.dumps(props)))
        file_owner = conn.execute("""
          SELECT 1 FROM imported_files WHERE imported_file_id=%s AND user_id=%s
        """, (file_id,user_id)).fetchone()
        if not file_owner:
            raise HTTPException(status_code=422, detail="Imported file ID is already owned by another user")
    elif event.event_name == "file_opened":
        file_id = _uuid_or_none(event.entity_id,"imported_file_id")
        if not file_id:
            raise HTTPException(status_code=422, detail="file_opened requires an imported file ID")
        if not _owned_file_with_active_consent(conn,user_id,file_id):
            raise HTTPException(status_code=422, detail="Imported file does not belong to this user or its source consent is inactive")
        conn.execute("""
          UPDATE imported_files SET metadata=metadata || %s::jsonb
          WHERE imported_file_id=%s AND user_id=%s
        """, (json.dumps({"last_opened_at":event.occurred_at.isoformat()}),file_id,user_id))
    elif event.event_name == "file_reference_used":
        file_id = _uuid_or_none(event.entity_id,"imported_file_id")
        if not file_id or not generation_id:
            raise HTTPException(status_code=422, detail="file_reference_used requires file and generation IDs")
        if not _owned_file_with_active_consent(conn,user_id,file_id):
            raise HTTPException(status_code=422, detail="Imported file does not belong to this user or its source consent is inactive")
        conn.execute("""
          INSERT INTO generation_imported_files(user_id,generation_id,imported_file_id)
          VALUES (%s,%s,%s) ON CONFLICT DO NOTHING
        """, (user_id,generation_id,file_id))
    elif event.event_name == "inbox_item_categorized":
        if props.get("reference_kind","other") not in ("link","file","text","other"):
            raise HTTPException(status_code=422, detail="Unsupported shared reference kind")
        reference_id = _uuid_or_none(event.entity_id,"shared_reference_id")
        category = props.get("category")
        reference_url = props.get("reference_url")
        if reference_url:
            parsed_url = urlparse(reference_url) if isinstance(reference_url,str) else None
            if not parsed_url or parsed_url.scheme not in ("http","https") or not parsed_url.netloc:
                raise HTTPException(status_code=422, detail="Research URLs must use HTTP or HTTPS")
        reference_text = props.get("reference_text")
        if reference_text is not None and (
            not isinstance(reference_text,str) or len(reference_text.encode("utf-8")) > 8 * 1024
        ):
            raise HTTPException(status_code=422, detail="Shared text exceeds the 8 KB event limit")
        if not reference_id or not category:
            raise HTTPException(status_code=422, detail="Categorization requires a reference ID and category")
        imported_file_id = _uuid_or_none(props.get("imported_file_id"),"imported_file_id") if props.get("imported_file_id") else None
        if imported_file_id and not conn.execute(
            "SELECT 1 FROM imported_files WHERE imported_file_id=%s AND user_id=%s",
            (imported_file_id,user_id)).fetchone():
            raise HTTPException(status_code=422, detail="Shared attachment does not belong to this user")
        conn.execute("""
          INSERT INTO shared_references(shared_reference_id,user_id,reference_kind,
            reference_url,mime_type,file_name,reference_text,imported_file_id,category,topic,received_at,metadata)
          VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s::jsonb)
          ON CONFLICT(shared_reference_id) DO UPDATE SET
            category=EXCLUDED.category,topic=EXCLUDED.topic,
            reference_url=EXCLUDED.reference_url,reference_text=EXCLUDED.reference_text
          WHERE shared_references.user_id=EXCLUDED.user_id
        """, (reference_id,user_id,props.get("reference_kind","other"),
              props.get("reference_url"),props.get("mime_type"),props.get("file_name"),
              props.get("reference_text"),imported_file_id,category,props.get("topic"),
              _client_timestamp(props.get("client_received_at"),event.occurred_at),
              json.dumps({k:v for k,v in props.items() if k not in ("reference_text","note")})))
        reference_owner = conn.execute("""
          SELECT 1 FROM shared_references WHERE shared_reference_id=%s AND user_id=%s
        """, (reference_id,user_id)).fetchone()
        if not reference_owner:
            raise HTTPException(status_code=422, detail="Research reference ID is already owned by another user")
    elif event.event_name in ("inbox_item_opened","inbox_item_bookmarked",
                              "inbox_note_added","inbox_item_rated","inbox_item_archived",
                              "inbox_item_deleted","inbox_item_used_for_generation"):
        reference_id = _uuid_or_none(event.entity_id,"shared_reference_id")
        if reference_id:
            if event.event_name == "inbox_item_archived":
                conn.execute("UPDATE shared_references SET inbox_status='archived' WHERE shared_reference_id=%s AND user_id=%s",
                             (reference_id,user_id))
            elif event.event_name == "inbox_item_deleted":
                conn.execute("UPDATE shared_references SET inbox_status='deleted' WHERE shared_reference_id=%s AND user_id=%s",
                             (reference_id,user_id))
            elif event.event_name == "inbox_note_added":
                note = props.get("note")
                if note is not None and (not isinstance(note,str) or len(note) > 1000):
                    raise HTTPException(status_code=422, detail="Research note must be 1000 characters or fewer")
                conn.execute("UPDATE shared_references SET note=%s WHERE shared_reference_id=%s AND user_id=%s",
                             (note,reference_id,user_id))
            elif event.event_name == "inbox_item_rated":
                rating = props.get("rating")
                if type(rating) is not int or rating < 1 or rating > 5:
                    raise HTTPException(status_code=422, detail="Relevance rating must be an integer from 1 to 5")
                conn.execute("UPDATE shared_references SET rating=%s WHERE shared_reference_id=%s AND user_id=%s",
                             (rating,reference_id,user_id))
            elif event.event_name == "inbox_item_bookmarked":
                conn.execute("UPDATE shared_references SET metadata=metadata || %s::jsonb WHERE shared_reference_id=%s AND user_id=%s",
                             (json.dumps({"bookmarked":bool(props.get("bookmarked",True))}),reference_id,user_id))
            elif event.event_name == "inbox_item_used_for_generation":
                if not generation_id:
                    raise HTTPException(status_code=422, detail="Research use requires generation_id")
                exists = conn.execute("SELECT 1 FROM shared_references WHERE shared_reference_id=%s AND user_id=%s AND inbox_status='active' AND category IS NOT NULL",
                                      (reference_id,user_id)).fetchone()
                generation_owner = conn.execute("SELECT 1 FROM content_generations WHERE generation_id=%s AND user_id=%s",
                                                 (generation_id,user_id)).fetchone()
                if not exists or not generation_owner:
                    raise HTTPException(status_code=422, detail="Research item or generation does not belong to this user, or item is not categorized")
                conn.execute("""
                  INSERT INTO generation_research_references(user_id,generation_id,shared_reference_id)
                  VALUES (%s,%s,%s) ON CONFLICT DO NOTHING
                """, (user_id,generation_id,reference_id))

@app.post("/consents")
def record_consent(body: ConsentPayload, authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    with db() as conn:
        conn.execute("""
          INSERT INTO user_consents(user_id,consent_type,is_granted,policy_version,recorded_at,revoked_at)
          VALUES (%s,%s,%s,%s,now(),CASE WHEN %s THEN NULL ELSE now() END)
        """, (user_id,body.consent_type,body.is_granted,body.policy_version,body.is_granted))
        if body.consent_type == "model_improvement" and not body.is_granted:
            conn.execute("""
              DELETE FROM possible_training_data_candidates
              WHERE user_id=%s
            """, (user_id,))
        if body.consent_type == "writing_history" and not body.is_granted:
            conn.execute("UPDATE content_generations SET prompt=NULL,generated_content=NULL WHERE user_id=%s", (user_id,))
            conn.execute("UPDATE content_studio_items SET content_snapshot=NULL WHERE user_id=%s", (user_id,))
            conn.execute("UPDATE imported_files SET extracted_text=NULL WHERE user_id=%s", (user_id,))
            conn.execute("UPDATE shared_references SET note=NULL WHERE user_id=%s", (user_id,))
    return {"recorded": True, "consent_type": body.consent_type, "is_granted": body.is_granted}


@app.post("/files/upload-url")
def create_file_upload_url(body: FileUploadRequest,
                           authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    if not GCS_MEDIA_BUCKET:
        raise HTTPException(status_code=503, detail="GCS_MEDIA_BUCKET is not configured")
    if body.file_size_bytes > MAX_MEDIA_BYTES:
        raise HTTPException(status_code=413, detail=f"File exceeds configured {MAX_MEDIA_BYTES}-byte upload limit")
    with db() as conn:
        consent = conn.execute("""
          SELECT is_granted FROM user_consents
          WHERE user_id=%s AND consent_type=%s
          ORDER BY recorded_at DESC LIMIT 1
        """, (user_id,body.consent_type)).fetchone()
        if not consent or not consent["is_granted"]:
            raise HTTPException(status_code=403, detail=f"{body.consent_type} consent is not active")
        safe_extension = "".join(c for c in body.extension.lower() if c.isalnum())[:12]
        suffix = f".{safe_extension}" if safe_extension else ""
        object_path = f"raw/media/{user_id}/{body.imported_file_id}{suffix}"
        conn.execute("""
          INSERT INTO imported_files(imported_file_id,user_id,file_name,extension,mime_type,
            file_size_bytes,source_folder_reference,storage_object_path,extraction_status,metadata)
          VALUES (%s,%s,%s,%s,%s,%s,%s,%s,'metadata_only',jsonb_build_object('consent_type',%s))
          ON CONFLICT(imported_file_id) DO UPDATE SET
            storage_object_path=EXCLUDED.storage_object_path,
            file_size_bytes=EXCLUDED.file_size_bytes,
            metadata=imported_files.metadata || EXCLUDED.metadata
          WHERE imported_files.user_id=EXCLUDED.user_id
        """, (body.imported_file_id,user_id,body.file_name,safe_extension,body.mime_type,
              body.file_size_bytes,body.source_folder_reference,object_path,body.consent_type))
        owner_row = conn.execute("""
          SELECT storage_object_path FROM imported_files
          WHERE imported_file_id=%s AND user_id=%s
        """, (body.imported_file_id,user_id)).fetchone()
        if not owner_row or owner_row["storage_object_path"] != object_path:
            raise HTTPException(status_code=409, detail="Imported file ID conflicts with another record")
    try:
        blob = storage.Client().bucket(GCS_MEDIA_BUCKET).blob(object_path)
        signed_url = blob.generate_signed_url(
            version="v4", expiration=timedelta(minutes=15),
            method="PUT", content_type=body.mime_type,
        )
    except Exception:
        raise HTTPException(status_code=503, detail="Could not create a signed GCS upload URL")
    return {"imported_file_id": str(body.imported_file_id),
            "upload_url": signed_url, "storage_object_path": object_path}


@app.post("/files/{imported_file_id}/extracted-text")
def store_extracted_text(imported_file_id: uuid.UUID, body: ExtractedTextPayload,
                         authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    with db() as conn:
        consent = conn.execute("""
          SELECT is_granted FROM user_consents
          WHERE user_id=%s AND consent_type='writing_history'
          ORDER BY recorded_at DESC LIMIT 1
        """, (user_id,)).fetchone()
        if not consent or not consent["is_granted"]:
            raise HTTPException(status_code=403, detail="Writing-history consent is not active")
        result = conn.execute("""
          UPDATE imported_files SET extracted_text=%s,extraction_status='text_extracted'
          WHERE imported_file_id=%s AND user_id=%s
        """, (body.extracted_text,imported_file_id,user_id))
        if result.rowcount != 1:
            raise HTTPException(status_code=404, detail="Imported file does not belong to this user")
    return {"stored": True, "imported_file_id": str(imported_file_id)}


@app.delete("/files/{imported_file_id}")
def delete_imported_file(imported_file_id: uuid.UUID, authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    with db() as conn:
        row = conn.execute("""
          SELECT storage_object_path FROM imported_files
          WHERE imported_file_id=%s AND user_id=%s
        """, (imported_file_id,user_id)).fetchone()
        if not row:
            return {"deleted": False, "found": False}
        object_path = row["storage_object_path"]
        if object_path and GCS_MEDIA_BUCKET:
            try:
                storage.Client().bucket(GCS_MEDIA_BUCKET).blob(object_path).delete()
            except NotFound:
                pass
            except Exception:
                # Retain metadata if object deletion failed so the operation can be retried.
                raise HTTPException(status_code=502, detail="GCS object deletion failed; retry later")
        conn.execute("""
          DELETE FROM generation_imported_files
          WHERE imported_file_id=%s AND user_id=%s
        """, (imported_file_id,user_id))
        conn.execute("""
          DELETE FROM imported_files WHERE imported_file_id=%s AND user_id=%s
        """, (imported_file_id,user_id))
    return {"deleted": True, "found": True}


@app.post("/files/{imported_file_id}/complete")
def complete_file_upload(imported_file_id: uuid.UUID,
                         authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    with db() as conn:
        row = conn.execute("""
          SELECT storage_object_path,file_size_bytes FROM imported_files
          WHERE imported_file_id=%s AND user_id=%s
        """, (imported_file_id,user_id)).fetchone()
        if not row or not row["storage_object_path"]:
            raise HTTPException(status_code=404, detail="File metadata not found")
        try:
            blob = storage.Client().bucket(GCS_MEDIA_BUCKET).get_blob(row["storage_object_path"])
        except Exception:
            blob = None
        if blob is None:
            raise HTTPException(status_code=409, detail="GCS object upload is not complete")
        if row["file_size_bytes"] is not None and blob.size != row["file_size_bytes"]:
            raise HTTPException(status_code=409, detail="Uploaded object size does not match declared file size")
        conn.execute("""
          UPDATE imported_files SET metadata=metadata || %s::jsonb
          WHERE imported_file_id=%s AND user_id=%s
        """, (json.dumps({"gcs_verified":True,"gcs_generation":blob.generation}),imported_file_id,user_id))
    return {"uploaded": True, "imported_file_id": str(imported_file_id),
            "storage_object_path": row["storage_object_path"]}


@app.post("/training-candidates")
def create_training_candidate(body: TrainingCandidatePayload,
                              authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    if len(body.candidate_content.encode("utf-8")) > 200 * 1024:
        raise HTTPException(status_code=413, detail="Candidate content exceeds 200 KB")
    if len(json.dumps(body.input_metadata,ensure_ascii=False).encode("utf-8")) > 12 * 1024:
        raise HTTPException(status_code=413, detail="Candidate metadata exceeds 12 KB")
    if contains_reserved_property(body.input_metadata):
        raise HTTPException(status_code=422, detail="Candidate metadata contains reserved ownership or pipeline fields")
    with db() as conn:
        consent = conn.execute("""
          SELECT is_granted FROM user_consents
          WHERE user_id=%s AND consent_type='model_improvement'
          ORDER BY recorded_at DESC LIMIT 1
        """, (user_id,)).fetchone()
        if not consent or not consent["is_granted"]:
            raise HTTPException(status_code=403, detail="Model-improvement consent is not active")
        if body.generation_id:
            owned = conn.execute("SELECT 1 FROM content_generations WHERE generation_id=%s AND user_id=%s",
                                 (body.generation_id,user_id)).fetchone()
            if not owned:
                raise HTTPException(status_code=422, detail="Generation does not belong to this user")
        if body.shared_reference_id:
            owned = conn.execute("SELECT 1 FROM shared_references WHERE shared_reference_id=%s AND user_id=%s AND category IS NOT NULL",
                                 (body.shared_reference_id,user_id)).fetchone()
            if not owned:
                raise HTTPException(status_code=422, detail="Research reference is not categorized or does not belong to this user")
        conn.execute("""
          INSERT INTO possible_training_data_candidates(candidate_id,user_id,generation_id,
            shared_reference_id,source,label,input_metadata,candidate_content)
          VALUES (%s,%s,%s,%s,%s,%s,%s::jsonb,%s)
          ON CONFLICT(candidate_id) DO NOTHING
        """, (body.candidate_id,user_id,body.generation_id,body.shared_reference_id,
              body.source,body.label,json.dumps(body.input_metadata),body.candidate_content))
    return {"candidate_id": str(body.candidate_id), "stored": True}


@app.delete("/training-candidates/{candidate_id}")
def delete_training_candidate(candidate_id: uuid.UUID,
                              authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    with db() as conn:
        result = conn.execute("""
          DELETE FROM possible_training_data_candidates
          WHERE candidate_id=%s AND user_id=%s
        """, (candidate_id,user_id))
    return {"deleted": result.rowcount == 1}


@app.post("/events/batch")
def ingest(batch: Batch, authorization: str | None = Header(default=None)):
    user_id = authenticated_user(authorization)
    prepared: list[tuple[Event, tuple]] = []
    rejected: list[dict[str, str]] = []
    with db() as registry_conn:
        definitions = {
            row["event_name"]: row
            for row in registry_conn.execute("""
              SELECT event_name,schema_version,is_active,required_properties,consent_category
              FROM event_definitions
            """).fetchall()
        }
        consent_rows = registry_conn.execute("""
          SELECT DISTINCT ON (consent_type) consent_type,is_granted
          FROM user_consents WHERE user_id=%s
          ORDER BY consent_type,recorded_at DESC,consent_id DESC
        """, (user_id,)).fetchall()
        consent_state = {row["consent_type"]: row["is_granted"] for row in consent_rows}

    for event in batch.events:
        try:
            if event.event_name not in ALLOWED_EVENTS:
                raise ValueError(f"Unsupported event name: {event.event_name}")
            definition = definitions.get(event.event_name)
            if not definition or not definition["is_active"]:
                raise ValueError(f"Event is not registered: {event.event_name}")
            if event.schema_version > definition["schema_version"]:
                raise ValueError("Unsupported event schema version")
            consent_category = definition["consent_category"]
            if event.event_name.startswith(("inbox_item_","shared_reference_")) and event.event_name != "inbox_item_deleted" and not consent_state.get("share_import",False):
                raise ValueError("Share-import consent is not active")
            if consent_category == "source_consent":
                source_consent = event.properties.get("consent_type")
                if source_consent not in ("folder_import","share_import") or not consent_state.get(source_consent,False):
                    raise ValueError("The matching file-import consent is not active")
            elif consent_category != "none" and not consent_state.get(consent_category,False):
                raise ValueError(f"{consent_category} consent is not active")
            writing_fields = {"prompt","revision_text","query_text","topic","target_audience",
                              "attached_files","included_files","note","published_url","content_snapshot","extracted_text"}
            if writing_fields.intersection(event.properties) and not consent_state.get("writing_history",False):
                raise ValueError("Writing-history consent is required for content-bearing properties")
            if event.occurred_at.tzinfo is None:
                raise ValueError("occurred_at must include a timezone")
            now_utc = datetime.now(timezone.utc)
            if event.occurred_at > now_utc + timedelta(hours=24):
                raise ValueError("occurred_at is too far in the future")
            if event.occurred_at < now_utc - timedelta(days=365):
                raise ValueError("occurred_at is outside the accepted offline event window")
            if contains_reserved_property(event.properties):
                raise ValueError("Client properties contain reserved pipeline fields")

            if len(json.dumps(event.properties, ensure_ascii=False, separators=(",", ":")).encode("utf-8")) > MAX_EVENT_PROPERTIES_BYTES:
                raise ValueError("Event properties exceed 16 KB")
            raw_properties = dict(event.properties)
            for content_key in ("prompt","revision_text","query_text","topic","target_audience",
                                "attached_files","included_files","note","published_url",
                                "content_snapshot","extracted_text","reference_text"):
                raw_properties.pop(content_key, None)
            properties = json.dumps(raw_properties, ensure_ascii=False, separators=(",", ":"))

            available = set(event.properties.keys())
            if event.entity_id:
                if event.event_name.startswith("inbox_item_") or event.event_name.startswith("shared_reference_"):
                    available.add("shared_reference_id")
                if event.event_name.startswith("file_") or event.event_name == "reference_file_attached":
                    available.add("imported_file_id")
            if event.suggestion_id: available.add("suggestion_id")
            if event.impression_id: available.add("impression_id")
            if event.selection_id: available.add("selection_id")
            if event.generation_id: available.add("generation_id")
            missing = set(definition["required_properties"] or []) - available
            if missing:
                raise ValueError(f"Missing required properties: {sorted(missing)}")

            if event.event_name == "inbox_item_categorized":
                category = event.properties.get("category")
                if not isinstance(category, str) or not category.strip() or len(category) > 80:
                    raise ValueError("A valid research category is required")

            row = (event.event_id, user_id, event.event_name,
                   event.occurred_at, str(event.session_id), event.entity_type,
                   event.entity_id, str(event.suggestion_id) if event.suggestion_id else None,
                   str(event.impression_id) if event.impression_id else None,
                   event.selection_id, str(event.generation_id) if event.generation_id else None,
                   event.parent_event_id, event.schema_version, properties)
            prepared.append((event, row))
        except Exception as exc:
            rejected.append({"event_id": str(event.event_id), "reason": str(exc)})

    accepted_ids: list[str] = []
    with db() as conn:
        for index, (event, row) in enumerate(prepared):
            savepoint = f"event_sp_{index}"
            conn.execute(f"SAVEPOINT {savepoint}")
            try:
                inserted = conn.execute("""
                  INSERT INTO raw_events(event_id, user_id, event_name, occurred_at,
                    session_id, entity_type, entity_id, suggestion_id, impression_id,
                    selection_id, generation_id, parent_event_id, schema_version, properties)
                  VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s::jsonb)
                  ON CONFLICT (event_id) DO NOTHING
                  RETURNING event_id
                """, row).fetchone()
                if inserted:
                    project_event(conn, user_id, event)
                else:
                    existing = conn.execute("""
                      SELECT user_id,event_name FROM raw_events WHERE event_id=%s
                    """, (event.event_id,)).fetchone()
                    if not existing or existing["user_id"] != user_id or existing["event_name"] != event.event_name:
                        raise HTTPException(status_code=409, detail="Event ID conflicts with another owner's event")
                # Duplicate event IDs from this same owner are safe to acknowledge.
                conn.execute(f"RELEASE SAVEPOINT {savepoint}")
                accepted_ids.append(str(event.event_id))
            except (HTTPException, psycopg.IntegrityError) as exc:
                conn.execute(f"ROLLBACK TO SAVEPOINT {savepoint}")
                conn.execute(f"RELEASE SAVEPOINT {savepoint}")
                reason = str(exc.detail) if isinstance(exc, HTTPException) else "Record failed a database constraint"
                rejected.append({
                    "event_id": str(event.event_id),
                    "reason": reason,
                })

    return {
        "accepted": len(accepted_ids),
        "rejected": len(rejected),
        "accepted_event_ids": accepted_ids,
        "rejected_events": rejected,
    }


@app.delete("/events/lineage/{lineage_id}")
def delete_content_lineage(lineage_id: uuid.UUID, authorization: str | None = Header(default=None)):
    """Request erasure of content-linked operational data without mutating raw_events."""
    user_id = authenticated_user(authorization)
    with db() as conn:
        generation_rows = conn.execute("""
          SELECT generation_id FROM content_generations
          WHERE user_id=%s AND content_lineage_id=%s
        """, (user_id,lineage_id)).fetchall()
        generation_ids = [row["generation_id"] for row in generation_rows]
        conn.execute("""
          INSERT INTO lineage_deletion_requests(user_id,lineage_id,deleted_generation_ids,requested_at,status)
          VALUES (%s,%s,%s,now(),'pending')
          ON CONFLICT(user_id,lineage_id) DO UPDATE SET
            deleted_generation_ids=EXCLUDED.deleted_generation_ids,
            requested_at=now(),status='pending'
        """, (user_id,lineage_id,generation_ids))
        conn.execute("DELETE FROM possible_training_data_candidates WHERE user_id=%s AND generation_id = ANY(%s)",
                     (user_id,generation_ids))
        conn.execute("DELETE FROM content_studio_items WHERE user_id=%s AND generation_id IN (SELECT generation_id FROM content_generations WHERE user_id=%s AND content_lineage_id=%s)",
                     (user_id,user_id,lineage_id))
        conn.execute("DELETE FROM content_generations WHERE user_id=%s AND content_lineage_id=%s",
                     (user_id,lineage_id))
        conn.execute("UPDATE lineage_deletion_requests SET status='completed',completed_at=now() WHERE user_id=%s AND lineage_id=%s",
                     (user_id,lineage_id))
    return {"deleted_content_lineage": str(lineage_id),
            "raw_event_ledger": "retained_append_only",
            "pipeline_exclusion": "deletion request recorded"}
