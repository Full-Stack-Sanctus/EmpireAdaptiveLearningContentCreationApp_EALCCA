import hashlib
import os
import tempfile
from datetime import date, datetime, timedelta, timezone
import boto3
import pyarrow as pa
import pyarrow.parquet as pq
import psycopg
from google.cloud import storage
from dotenv import load_dotenv

load_dotenv()

DATABASE_URL = os.environ["DATABASE_URL"]
DESTINATION = os.getenv("EXPORT_DESTINATION", "b2").lower()
BUCKET = os.environ["EXPORT_BUCKET"]
PREFIX = os.getenv("EXPORT_PREFIX", "raw_events").strip("/")
REGION = os.getenv("B2_REGION", "us-west-004")

def upload(local_path: str, object_key: str):
    if DESTINATION == "gcs":
        client = storage.Client()
        bucket = client.bucket(BUCKET)
        blob = bucket.blob(object_key)
        blob.upload_from_filename(local_path)
        return f"gs://{BUCKET}/{object_key}"
    if DESTINATION == "b2":
        client = boto3.client(
            "s3",
            endpoint_url=f"https://s3.{REGION}.backblazeb2.com",
            region_name=REGION,
            aws_access_key_id=os.environ["B2_KEY_ID"],
            aws_secret_access_key=os.environ["B2_APPLICATION_KEY"],
        )
        client.upload_file(local_path, BUCKET, object_key)
        return f"s3://{BUCKET}/{object_key}"
    raise ValueError("EXPORT_DESTINATION must be gcs or b2")

def export_day(day: date):
    with psycopg.connect(DATABASE_URL) as conn:
        if conn.execute(
            "SELECT 1 FROM export_manifests WHERE destination=%s AND event_date=%s",
            (DESTINATION, day),
        ).fetchone():
            print(f"{day}: already exported")
            return
        rows = conn.execute("""
          SELECT event_id::text AS event_id, user_id::text AS user_id,
                 event_name, occurred_at, received_at, session_id, entity_type,
                 entity_id, suggestion_id, impression_id, generation_id,
                 selection_id, parent_event_id::text AS parent_event_id,
                 properties::text AS properties, schema_version, source
          FROM raw_events
          WHERE occurred_at >= %s AND occurred_at < %s
            AND NOT EXISTS (
              SELECT 1 FROM lineage_deletion_requests d
              WHERE d.user_id=raw_events.user_id AND d.status='completed'
                AND (
                  raw_events.properties->>'content_lineage_id'=d.lineage_id::text
                  OR raw_events.generation_id = ANY(
                    SELECT unnest(d.deleted_generation_ids)::text
                  )
                )
            )
          ORDER BY occurred_at, event_id
        """, (datetime.combine(day, datetime.min.time(), timezone.utc),
              datetime.combine(day + timedelta(days=1), datetime.min.time(), timezone.utc))).fetchall()
        if not rows:
            print(f"{day}: no events")
            return
        columns = [
            "event_id", "user_id", "event_name", "occurred_at", "received_at",
            "session_id", "entity_type", "entity_id", "suggestion_id",
            "impression_id", "generation_id", "selection_id", "parent_event_id",
            "properties", "schema_version", "source",
        ]
        table = pa.Table.from_pylist([dict(zip(columns, row)) for row in rows])
        object_key = f"{PREFIX}/event_date={day.isoformat()}/part-00000.parquet"
        with tempfile.NamedTemporaryFile(suffix=".parquet") as tmp:
            pq.write_table(table, tmp.name, compression="zstd")
            digest = hashlib.sha256(open(tmp.name, "rb").read()).hexdigest()
            uri = upload(tmp.name, object_key)
        conn.execute("""
          INSERT INTO export_manifests(destination, object_key, event_date, row_count, sha256)
          VALUES (%s,%s,%s,%s,%s)
          ON CONFLICT (object_key) DO NOTHING
        """, (DESTINATION, object_key, day, len(rows), digest))
        print(f"{day}: exported {len(rows)} rows to {uri}; sha256={digest}")

if __name__ == "__main__":
    target = date.fromisoformat(os.getenv("EXPORT_DATE", (datetime.now(timezone.utc).date() - timedelta(days=1)).isoformat()))
    export_day(target)
