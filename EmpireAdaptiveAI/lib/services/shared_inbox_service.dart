import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import 'event_tracking_service.dart';
import 'file_storage_service.dart';

class SharedInboxService {
  static const _key = 'shared_inbox_items_v1';
  final _uuid = const Uuid();

  String? _currentSubject() {
    try { return Supabase.instance.client.auth.currentUser?.id; } catch (_) { return null; }
  }

  Future<void> bindUnownedItems(String userId, {required bool allowUnowned}) async {
    if (!allowUnowned) return;
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_key) ?? [];
    final next = items.map((raw) {
      final data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (data['owner_subject'] == null) data['owner_subject'] = userId;
      return jsonEncode(data);
    }).toList();
    await prefs.setStringList(_key, next);
  }

  Future<List<Map<String, dynamic>>> getAll() async {
    final prefs = await SharedPreferences.getInstance();
    final subject = _currentSubject();
    return (prefs.getStringList(_key) ?? [])
        .map((e) => Map<String, dynamic>.from(jsonDecode(e) as Map))
        .where((item) => item['owner_subject'] == subject)
        .toList()
      ..sort((a, b) => '${b['received_at']}'.compareTo('${a['received_at']}'));
  }

  Future<void> add({
    required String kind,
    required String source,
    required String payload,
    String? localPath,
    String? mimeType,
    String? fileName,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_key) ?? [];
    String? storedPath = localPath;
    // Copy an OS-shared file into the app's private inbox while its temporary
    // share URI is still accessible. URLs remain URLs; remote media is not scraped.
    if (localPath != null && localPath.isNotEmpty) {
      try {
        if (File(localPath).existsSync()) {
          final docs = await getApplicationDocumentsDirectory();
          final dir = Directory(p.join(docs.path, 'shared_inbox'));
          await dir.create(recursive: true);
          final ext = p.extension(localPath);
          final target = File(p.join(dir.path, '${_uuid.v4()}$ext'));
          await File(localPath).copy(target.path);
          storedPath = target.path;
        }
      } catch (_) {
        // Keep the OS-provided path as a reference if copying is unavailable.
      }
    }
    final itemId = _uuid.v4();
    items.add(jsonEncode({
      'id': itemId, 'owner_subject': _currentSubject(),
      'kind': kind, 'source': source, 'payload': payload,
      'local_path': storedPath, 'mime_type': mimeType, 'file_name': fileName,
      'received_at': DateTime.now().toIso8601String(),
      'status': 'new', 'opened_in_app': false, 'engagement_events': [],
      'category': null, 'topic': null, 'note': null, 'rating': null,
      'bookmarked': false, 'archived': false,
      'imported_file_id': kind == 'media_file' && storedPath != null && File(storedPath).existsSync() ? itemId : null,
    }));
    await prefs.setStringList(_key, items);
    await EventTrackingService().record('shared_reference_received',
      entityType: 'shared_reference', entityId: itemId,
      properties: {'reference_kind': kind, 'requires_category': true});
    if (kind == 'media_file' && storedPath != null &&
        (prefs.getBool('consent_share_import') ?? false)) {
      try {
        final file = File(storedPath);
        if (await file.exists()) {
          final sizeBytes = await file.length();
          final extension = p.extension(fileName ?? storedPath).replaceFirst('.', '').toLowerCase();
          await EventTrackingService().record('file_imported',
            entityType: 'imported_file', entityId: itemId,
            properties: {
              'file_name': fileName ?? p.basename(storedPath),
              'extension': extension, 'mime_type': mimeType ?? 'application/octet-stream',
              'file_size_bytes': sizeBytes, 'source_folder_reference': 'OS share sheet',
              'extraction_status': 'metadata_only', 'consent_type': 'share_import',
            });
          await FileStorageService().uploadOriginal(
            importedFileId: itemId, path: storedPath,
            fileName: fileName ?? p.basename(storedPath), extension: extension,
            mimeType: mimeType ?? 'application/octet-stream',
            sizeBytes: sizeBytes, sourceFolder: 'OS share sheet',
            consentType: 'share_import',
          );
        }
      } catch (_) {}
    }
  }

  Future<void> recordEngagement(String id, String action, {String? generationId, Map<String, dynamic> properties = const {}}) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_key) ?? [];
    final next = <String>[];
    String? category;
    bool? bookmarkedState;
    Map<String, dynamic>? referenceFields;
    for (final item in raw) {
      final data = Map<String, dynamic>.from(jsonDecode(item) as Map);
      if (data['id'] == id && data['owner_subject'] == _currentSubject()) {
        category = data['category'] as String?;
        bookmarkedState = data['bookmarked'] == true;
        final kind = '${data['kind'] ?? 'other'}';
        final payload = '${data['payload'] ?? ''}';
        referenceFields = {
          'reference_kind': kind == 'media_file' ? 'file' : kind,
          if (kind == 'link') 'reference_url': payload,
          if (data['file_name'] != null) 'file_name': data['file_name'],
          if (data['mime_type'] != null) 'mime_type': data['mime_type'],
          if (data['imported_file_id'] != null) 'imported_file_id': data['imported_file_id'],
          if (kind == 'text' && utf8.encode(payload).length <= 8 * 1024) 'reference_text': payload,
          'client_received_at': data['received_at'],
        };
        final events = List<Map<String, dynamic>>.from(
          (data['engagement_events'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)));
        events.add({'action': action, 'timestamp': DateTime.now().toIso8601String()});
        data['engagement_events'] = events;
        data['opened_in_app'] = true;
        if (action == 'bookmarked') data['bookmarked'] = true;
        if (action == 'unbookmarked') data['bookmarked'] = false;
        if (action == 'archived') data['archived'] = true;
      }
      next.add(jsonEncode(data));
    }
    await prefs.setStringList(_key, next);
    final eventName = switch (action) {
      'opened' || 'reviewed_in_inbox' => 'inbox_item_opened',
      'bookmarked' || 'unbookmarked' => 'inbox_item_bookmarked',
      'categorized' => 'inbox_item_categorized',
      'note_added' => 'inbox_note_added',
      'rated' => 'inbox_item_rated',
      'archived' => 'inbox_item_archived',
      'deleted' => 'inbox_item_deleted',
      'used_for_generation' => 'inbox_item_used_for_generation',
      _ => 'inbox_item_opened',
    };
    await EventTrackingService().record(eventName,
      entityType: 'shared_reference', entityId: id,
      generationId: generationId,
      properties: {'category': category, 'action': action,
        if (bookmarkedState != null) 'bookmarked': bookmarkedState,
        ...?referenceFields,
        ...properties});
    if (action == 'opened') {
      await EventTrackingService().record('shared_reference_opened',
        entityType: 'shared_reference', entityId: id,
        properties: {'category': category});
    }
  }

  Future<void> updateItem(String id, Map<String, dynamic> changes,
      {required String eventAction}) async {
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_key) ?? [];
    final next = <String>[];
    for (final raw in items) {
      final data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (data['id'] == id && data['owner_subject'] == _currentSubject()) data.addAll(changes);
      next.add(jsonEncode(data));
    }
    await prefs.setStringList(_key, next);
    await recordEngagement(id, eventAction, properties: changes);
  }

  Future<List<Map<String, dynamic>>> categorizedForGeneration() async =>
      (await getAll()).where((item) =>
        (item['category'] as String?)?.trim().isNotEmpty == true &&
        item['archived'] != true).toList();

  Future<void> delete(String id) async {
    await recordEngagement(id, 'deleted');
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_key) ?? [];
    final kept = <String>[];
    for (final item in raw) {
      final data = Map<String, dynamic>.from(jsonDecode(item) as Map);
      if (data['id'] == id && data['owner_subject'] == _currentSubject()) {
        final importedFileId = data['imported_file_id'] as String?;
        if (importedFileId != null) {
          await FileStorageService().deleteRemote(importedFileId);
        }
        final path = data['local_path'] as String?;
        if (path != null) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
      } else {
        kept.add(item);
      }
    }
    await prefs.setStringList(_key, kept);
  }

  Future<void> wipe() async {
    final items = await getAll();
    for (final item in items) {
      final path = item['local_path'] as String?;
      if (path != null) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
    }
    final prefs = await SharedPreferences.getInstance();
    final subject = _currentSubject();
    final raw = prefs.getStringList(_key) ?? [];
    final kept = raw.where((entry) =>
      (jsonDecode(entry) as Map<String, dynamic>)['owner_subject'] != subject).toList();
    await prefs.setStringList(_key, kept);
  }
}
