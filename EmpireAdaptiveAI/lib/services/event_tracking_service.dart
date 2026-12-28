import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'file_storage_service.dart';

/// Append-only local outbox. Mobile clients send events to a trusted API,
/// never directly to PostgreSQL.
class EventTrackingService {
  static Database? _db;
  static bool _syncing = false;
  static bool _syncRequested = false;
  static Timer? _retryTimer;
  static const _uuid = Uuid();
  static final String _sessionId = _uuid.v4();
  static const _eventIngestUrl = String.fromEnvironment('EVENT_INGEST_URL');
  static const _eventDeleteBaseUrl = String.fromEnvironment('EVENT_DELETE_BASE_URL');
  static const int _maxPropertiesBytes = 16 * 1024;
  static const Set<String> _allowedEvents = {
    'generation_started','generation_completed','generation_failed',
    'draft_saved','draft_discarded','draft_edited',
    'studio_content_downloaded','studio_content_deleted',
    'suggestion_shown','suggestion_selected','suggestion_dismissed',
    'file_imported','file_opened','file_reference_used',
    'shared_reference_received','shared_reference_opened',
    'preference_updated','personalization_consent_updated',
    'inbox_item_opened','inbox_item_bookmarked','inbox_item_categorized',
    'inbox_note_added','inbox_item_rated','inbox_item_archived',
    'inbox_item_deleted','inbox_item_used_for_generation',
    // Backward-compatible event names still emitted by existing screens.
    'generation_regenerated','draft_created','idea_submitted',
    'reference_file_attached','search_submitted','search_result_selected',
    'studio_niche_opened','studio_content_copied','content_published',
    'suggestion_impression','suggestion_liked','suggestion_used',
    'suggestion_generation_started','suggestion_generation_completed',
    'suggestion_generation_saved','suggestion_generation_discarded',
    'suggestion_edited','suggestion_rendered',
  };
  static const Set<String> _reservedPropertyKeys = {
    'user_id','owner_id','received_at','ingested_at','pipeline_status',
    'export_status','training_status','is_admin','role','service_role',
    'gcs_object','storage_object_path','object_uri','object_path',
    'pipeline_metadata','export_batch_id','exported_at',
      'owner_subject',
    'event_id',
    'session_id',
    'entity_id',
    'entity_type',
    'suggestion_id',
    'impression_id',
    'selection_id',
    'generation_id',
    'parent_event_id',
    'schema_version',
    'sync_status',
    'retry_count',
    'next_retry_at',
    'last_error',
    'synced_at',
    'created_at',
    'updated_at',
    'generation_status',
    'selection_status',
    'eligibility_status',
    'review_status',
    'item_status',
    'status_source',
    'used_at',
    'abandoned_at',
    'completed_at',
    'started_at',
};
  static const _secureStorage = FlutterSecureStorage();

  String? _currentSubject() {
    try { return Supabase.instance.client.auth.currentUser?.id; } catch (_) { return null; }
  }

  Future<bool> bindUnownedEvents(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final previousSubject = prefs.getString('last_auth_subject');
    final allowUnowned = previousSubject == null || previousSubject == userId;
    if (allowUnowned) {
      final db = await _database();
      await db.update('raw_events', {'owner_subject': userId},
        where: 'owner_subject IS NULL');
    }
    await prefs.setString('last_auth_subject', userId);
    return allowUnowned;
  }

  Future<String?> _accessToken() async {
    try {
      final token = Supabase.instance.client.auth.currentSession?.accessToken;
      if (token != null && token.isNotEmpty) {
        await _secureStorage.write(key: 'empire_access_token', value: token);
        return token;
      }
    } catch (_) {}
    return _secureStorage.read(key: 'empire_access_token');
  }

  Future<Database> _database() async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    _db = await openDatabase(join(dir.path, 'empire_event_outbox.db'), version: 4,
      onCreate: (db, version) => _createEvents(db),
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute("ALTER TABLE raw_events ADD COLUMN schema_version INTEGER NOT NULL DEFAULT 1");
          await db.execute("ALTER TABLE raw_events ADD COLUMN retry_count INTEGER NOT NULL DEFAULT 0");
          await db.execute("ALTER TABLE raw_events ADD COLUMN next_retry_at TEXT");
          await db.execute("ALTER TABLE raw_events ADD COLUMN last_error TEXT");
          await db.execute("ALTER TABLE raw_events ADD COLUMN synced_at TEXT");
        }
        if (oldVersion < 3) {
          await db.execute("ALTER TABLE raw_events ADD COLUMN selection_id TEXT");
        }
        if (oldVersion < 4) {
          await db.execute("ALTER TABLE raw_events ADD COLUMN owner_subject TEXT");
        }
      });
    return _db!;
  }

  Future<void> _createEvents(Database db) async {
    await db.execute("""CREATE TABLE IF NOT EXISTS raw_events (
      event_id TEXT PRIMARY KEY, event_name TEXT NOT NULL,
      occurred_at TEXT NOT NULL, session_id TEXT NOT NULL, user_id TEXT,
      entity_type TEXT, entity_id TEXT, suggestion_id TEXT, impression_id TEXT,
      generation_id TEXT, selection_id TEXT, owner_subject TEXT, parent_event_id TEXT, properties TEXT NOT NULL,
      sync_status TEXT NOT NULL DEFAULT 'pending', created_at TEXT NOT NULL,
      schema_version INTEGER NOT NULL DEFAULT 1,
      retry_count INTEGER NOT NULL DEFAULT 0, next_retry_at TEXT,
      last_error TEXT, synced_at TEXT
    )""");
    await db.execute('CREATE INDEX IF NOT EXISTS idx_raw_events_sync ON raw_events(sync_status, occurred_at)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_raw_events_entity ON raw_events(entity_type, entity_id)');
  }

  Future<String> record(String name, {
    String? entityType, String? entityId,
    String? suggestionId, String? impressionId, String? selectionId, String? generationId,
    String? parentEventId, String? sessionId,
    Map<String, dynamic> properties = const {},
  }) async {
    if (!_allowedEvents.contains(name)) {
      throw ArgumentError.value(name, 'eventName', 'Event is not in the registered taxonomy.');
    }
    final prefs = await SharedPreferences.getInstance();
    final analyticsAllowed = prefs.getBool('consent_analytics') ?? false;
    final folderConsent = prefs.getBool('consent_folder_import') ?? false;
    final shareConsent = prefs.getBool('consent_share_import') ?? false;
    final shareEvent = name.startsWith('inbox_item_') || name.startsWith('shared_reference_');
    final analyticsShareEvents = {
      'shared_reference_opened','inbox_item_opened','inbox_item_used_for_generation',
    };
    if (name == 'file_imported') {
      if (!folderConsent && !shareConsent) return '';
    } else if (shareEvent) {
      if (name != 'inbox_item_deleted' && !shareConsent) return '';
      if (analyticsShareEvents.contains(name) && !analyticsAllowed) return '';
    } else if (!analyticsAllowed) {
      return '';
    }
    final keepWritingContent = prefs.getBool('consent_writing_history') ?? false;
    final safeProperties = Map<String, dynamic>.from(properties);
    if (!keepWritingContent) {
      for (final key in ['prompt', 'revision_text', 'query_text', 'topic',
        'target_audience', 'attached_files', 'included_files', 'extracted_text', 'note',
        'published_url', 'content_snapshot']) {
        safeProperties.remove(key);
      }
    }
    for (final key in _reservedPropertyKeys) {
      if (safeProperties.containsKey(key)) {
        throw ArgumentError('Client event properties cannot set reserved field: $key');
      }
    }
    final encodedProperties = jsonEncode(safeProperties);
    if (utf8.encode(encodedProperties).length > _maxPropertiesBytes) {
      throw ArgumentError('Event properties exceed 16 KB.');
    }
    final db = await _database();
    final now = DateTime.now().toUtc().toIso8601String();
    final id = _uuid.v4();
    await db.insert('raw_events', {
      'event_id': id, 'event_name': name, 'occurred_at': now,
      'session_id': sessionId ?? _sessionId,
      'owner_subject': _currentSubject(),
      'entity_type': entityType,
      'entity_id': !keepWritingContent && entityType == 'reference_file' ? null : entityId,
      'suggestion_id': suggestionId, 'impression_id': impressionId, 'selection_id': selectionId,
      'generation_id': generationId, 'parent_event_id': parentEventId,
      'properties': encodedProperties, 'sync_status': 'pending', 'created_at': now,
      'schema_version': 1, 'retry_count': 0, 'next_retry_at': null,
      'last_error': null, 'synced_at': null,
    });
    syncIfConfigured().catchError((_) {});
    return id;
  }

  Future<List<Map<String, Object?>>> getAll() async {
    final db = await _database();
    final subject = _currentSubject();
    if (subject == null) return db.query('raw_events', where: 'owner_subject IS NULL', orderBy: 'occurred_at DESC');
    return db.query('raw_events', where: 'owner_subject = ?', whereArgs: [subject], orderBy: 'occurred_at DESC');
  }

  Future<List<Map<String, Object?>>> pending({int limit = 250, required String ownerSubject}) async {
    final db = await _database();
    return db.query('raw_events',
      where: "owner_subject = ? AND sync_status IN ('pending','retry') AND (next_retry_at IS NULL OR next_retry_at <= ?)",
      whereArgs: [ownerSubject,DateTime.now().toUtc().toIso8601String()],
      orderBy: 'occurred_at ASC', limit: limit);
  }

  Future<void> markSynced(List<String> ids) async {
    if (ids.isEmpty) return;
    final db = await _database();
    final batch = db.batch();
    for (final id in ids) {
      batch.update('raw_events', {'sync_status': 'synced',
        'synced_at': DateTime.now().toUtc().toIso8601String(),
        'last_error': null, 'next_retry_at': null},
        where: 'event_id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  Future<void> sync({required Uri endpoint, required String idToken}) async {
    final ownerSubject = _currentSubject();
    if (ownerSubject == null) return;
    final client = HttpClient();
    try {
      while (true) {
        final rows = await pending(limit: 25, ownerSubject: ownerSubject);
        if (rows.isEmpty) break;
        try {
          final request = await client.postUrl(endpoint);
          request.headers.contentType = ContentType.json;
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $idToken');
          request.write(jsonEncode({'events': rows.map((r) {
            final m = Map<String, dynamic>.from(r);
            m['properties'] = jsonDecode('${m['properties']}');
            return {
              'event_id': m['event_id'], 'event_name': m['event_name'],
              'occurred_at': m['occurred_at'], 'session_id': m['session_id'],
              'entity_type': m['entity_type'], 'entity_id': m['entity_id'],
              'suggestion_id': m['suggestion_id'], 'impression_id': m['impression_id'],
              'selection_id': m['selection_id'], 'generation_id': m['generation_id'],
              'parent_event_id': m['parent_event_id'],
              'schema_version': m['schema_version'] ?? 1,
              'properties': m['properties'],
            };
          }).toList()}));
          final response = await request.close();
          final body = await response.transform(utf8.decoder).join();
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw HttpException('Event sync rejected (${response.statusCode}): $body');
          }
          final result = jsonDecode(body) as Map<String, dynamic>;
          final acceptedIds = (result['accepted_event_ids'] as List? ?? [])
              .map((id) => '$id').toList();
          if (acceptedIds.isEmpty && (result['rejected_events'] as List? ?? []).isEmpty) {
            // Backward-compatible response from an older API deployment.
            await markSynced(rows.map((r) => '${r['event_id']}').toList());
          } else {
            await markSynced(acceptedIds);
            final rejected = (result['rejected_events'] as List? ?? [])
                .map((item) => Map<String, dynamic>.from(item as Map)).toList();
            await markDeadLetter(rejected);
          }
        } catch (error) {
          await _scheduleRetry(rows, error.toString());
          rethrow;
        }
      }
    } finally { client.close(force: true); }
  }

  Future<void> markDeadLetter(List<Map<String, dynamic>> rejected) async {
    if (rejected.isEmpty) return;
    final db = await _database();
    final batch = db.batch();
    for (final item in rejected) {
      final reason = '${item['reason'] ?? 'Rejected by ingestion API'}';
      batch.update('raw_events', {
        'sync_status': 'dead_letter',
        'last_error': reason.length > 1000 ? reason.substring(0, 1000) : reason,
        'next_retry_at': null,
      }, where: 'event_id = ?', whereArgs: ['${item['event_id']}']);
    }
    await batch.commit(noResult: true);
  }

  Future<void> _scheduleRetry(List<Map<String, Object?>> rows, String error) async {
    final db = await _database();
    final batch = db.batch();
    var minimumDelay = 3600;
    for (final row in rows) {
      final attempts = ((row['retry_count'] as int?) ?? 0) + 1;
      final exponent = attempts.clamp(1, 10).toInt() - 1;
      final delaySeconds = (1 << exponent).clamp(2, 3600).toInt();
      if (delaySeconds < minimumDelay) minimumDelay = delaySeconds;
      batch.update('raw_events', {
        'sync_status': 'retry', 'retry_count': attempts,
        'last_error': error.length > 1000 ? error.substring(0, 1000) : error,
        'next_retry_at': DateTime.now().toUtc().add(Duration(seconds: delaySeconds)).toIso8601String(),
      }, where: 'event_id = ?', whereArgs: [row['event_id']]);
    }
    await batch.commit(noResult: true);
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: minimumDelay), () {
      syncIfConfigured().catchError((_) {});
    });
  }

  Future<void> syncIfConfigured() async {
    if (_eventIngestUrl.isEmpty) return;
    if (_syncing) {
      _syncRequested = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncRequested = false;
        final prefs = await SharedPreferences.getInstance();
        final ownerSubject = _currentSubject();
        if (ownerSubject == null) return;
        if (prefs.getBool('consent_sync_pending') ?? false) return;
        final analyticsAllowed = prefs.getBool('consent_analytics') ?? false;
        if (!analyticsAllowed) {
          final operational = await pending(limit: 250, ownerSubject: ownerSubject);
          final hasOperational = operational.any((row) {
            final name = '${row['event_name']}';
            return {
              'file_imported','shared_reference_received','inbox_item_bookmarked',
              'inbox_item_categorized','inbox_note_added','inbox_item_rated',
              'inbox_item_archived','inbox_item_deleted'
            }.contains(name);
          });
          if (!hasOperational) return;
        }
        final token = await _accessToken();
        if (token == null || token.isEmpty) return;
        await sync(endpoint: Uri.parse(_eventIngestUrl), idToken: token);
        try { await FileStorageService().syncPending(); } catch (_) {}
      } while (_syncRequested);
    } finally {
      _syncing = false;
      if (_syncRequested) {
        _syncRequested = false;
        syncIfConfigured().catchError((_) {});
      }
    }
  }

  Future<void> deleteLineage(String lineageId) async {
    // Delete the server copy first. If this fails, retain the local copy so
    // the user is not left with a false impression that cloud deletion worked.
    final subject = _currentSubject();
    final token = subject == null ? null : await _accessToken();
    if (token != null && token.isNotEmpty && _eventIngestUrl.isNotEmpty &&
        _eventDeleteBaseUrl.isEmpty) {
      throw StateError('Configure EVENT_DELETE_BASE_URL before deleting synced content.');
    }
    if (_eventDeleteBaseUrl.isNotEmpty && token != null && token.isNotEmpty) {
          final client = HttpClient();
          try {
            final url = Uri.parse('$_eventDeleteBaseUrl/events/lineage/$lineageId');
            final request = await client.deleteUrl(url);
            request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
            final response = await request.close();
            final body = await response.transform(utf8.decoder).join();
            if (response.statusCode < 200 || response.statusCode >= 300) {
              throw HttpException('Cloud event deletion failed (${response.statusCode}): $body');
            }
          } finally { client.close(force: true); }
    }

    final db = await _database();
    final rows = await db.query('raw_events',
      where: 'owner_subject = ?', whereArgs: [subject]);
    final generationIds = <String>{};
    final eventIds = <String>[];
    for (final row in rows) {
      try {
        final properties = jsonDecode('${row['properties']}') as Map;
        if ('${properties['content_lineage_id'] ?? ''}' == lineageId) {
          final generationId = '${row['generation_id'] ?? ''}';
          if (generationId.isNotEmpty) generationIds.add(generationId);
          eventIds.add('${row['event_id']}');
        }
      } catch (_) {}
    }
    for (final row in rows) {
      if (generationIds.contains('${row['generation_id'] ?? ''}')) {
        eventIds.add('${row['event_id']}');
      }
    }
    if (eventIds.isNotEmpty) {
      final uniqueIds = eventIds.toSet().toList();
      final placeholders = List.filled(uniqueIds.length, '?').join(',');
      await db.delete('raw_events', where: 'event_id IN ($placeholders)', whereArgs: uniqueIds);
    }
  }

  Future<void> stripWritingContentFromPending() async {
    final db = await _database();
    final rows = await db.query('raw_events',
      columns: ['event_id','properties'],
      where: "owner_subject = ? AND sync_status IN ('pending','retry')",
      whereArgs: [_currentSubject()]);
    const sensitiveKeys = [
      'prompt','revision_text','query_text','topic','target_audience',
      'attached_files','included_files','note','published_url',
      'content_snapshot','extracted_text',
    ];
    final batch = db.batch();
    for (final row in rows) {
      final properties = Map<String, dynamic>.from(
        jsonDecode('${row['properties']}') as Map);
      for (final key in sensitiveKeys) {
        properties.remove(key);
      }
      batch.update('raw_events', {'properties': jsonEncode(properties)},
        where: 'event_id = ?', whereArgs: [row['event_id']]);
    }
    await batch.commit(noResult: true);
  }

  Future<void> purgeSourceConsentEvents(String consentType) async {
    final db = await _database();
    if (consentType == 'share_import') {
      await db.delete('raw_events',
        where: "owner_subject = ? AND event_name IN ('shared_reference_received','shared_reference_opened','inbox_item_opened','inbox_item_bookmarked','inbox_item_categorized','inbox_note_added','inbox_item_rated','inbox_item_archived','inbox_item_used_for_generation')",
        whereArgs: [_currentSubject()]);
      await db.delete('raw_events',
        where: r"owner_subject = ? AND event_name='file_imported' AND json_extract(properties,'$.consent_type')='share_import'",
        whereArgs: [_currentSubject()]);
    } else if (consentType == 'folder_import') {
      await db.delete('raw_events',
        where: r"owner_subject = ? AND event_name='file_imported' AND json_extract(properties,'$.consent_type')='folder_import'",
        whereArgs: [_currentSubject()]);
    }
  }

  Future<void> wipeAnalyticsEvents() async {
    final db = await _database();
    await db.delete('raw_events', where: "owner_subject = ? AND event_name NOT IN ('file_imported','shared_reference_received','inbox_item_bookmarked','inbox_item_categorized','inbox_note_added','inbox_item_rated','inbox_item_archived','inbox_item_deleted')",
      whereArgs: [_currentSubject()]);
  }

  Future<void> wipe() async {
    _retryTimer?.cancel();
    _retryTimer = null;
    _syncRequested = false;
    final db = await _database();
    await db.delete('raw_events');
  }
}
