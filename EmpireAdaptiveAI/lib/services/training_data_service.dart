import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Curated local training candidates. This is a dataset-building layer, not
/// model training. Only explicit, consented samples are written here.
class TrainingDataService {
  static const _key = 'training_samples_v1';
  static const _deletionsKey = 'training_candidate_deletions_v1';
  final _uuid = const Uuid();
  static const _candidateUrl = String.fromEnvironment('TRAINING_CANDIDATE_URL');
  static const _secureStorage = FlutterSecureStorage();

  String? _currentSubject() {
    try { return Supabase.instance.client.auth.currentUser?.id; } catch (_) { return null; }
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

  Future<void> addSample({
    required String content,
    required String source,
    Map<String, dynamic>? metadata,
    String label = 'candidate',
  }) async {
    if (content.trim().isEmpty) return;
    if (utf8.encode(content).length > 180 * 1024) {
      throw ArgumentError('Candidate content exceeds the 180 KB upload limit.');
    }
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_key) ?? [];
    final candidateId = _uuid.v4();
    final candidateMetadata = Map<String, dynamic>.from(metadata ?? {});
    final generationId = candidateMetadata.remove('generation_id');
    final sharedReferenceId = candidateMetadata.remove('shared_reference_id') ??
      candidateMetadata.remove('inbox_item_id');
    final sourceSuggestionId = candidateMetadata.remove('suggestion_id');
    candidateMetadata.remove('selection_id');
    candidateMetadata.remove('impression_id');
    final record = {
      'id': candidateId, 'content': content, 'source': source,
      'metadata': candidateMetadata, 'generation_id': generationId,
      'shared_reference_id': sharedReferenceId,
      'source_suggestion_id': sourceSuggestionId,
      'owner_subject': _currentSubject(),
      'label': label,
      'created_at': DateTime.now().toIso8601String(),
      'cloud_sync_status': 'pending',
    };
    items.add(jsonEncode(record));
    await prefs.setStringList(_key, items);
    await syncPending();
  }

  Future<void> syncPending() async {
    if (_candidateUrl.isEmpty) return;
    final token = await _accessToken();
    final subject = _currentSubject();
    if (token == null || token.isEmpty || subject == null) return;
    final prefs = await SharedPreferences.getInstance();
    final deletionItems = prefs.getStringList(_deletionsKey) ?? [];
    final pendingDeletions = <String>[];
    for (final raw in deletionItems) {
      final deletion = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (deletion['owner_subject'] != subject) {
        pendingDeletions.add(raw);
        continue;
      }
      try {
        final client = HttpClient();
        try {
          final base = Uri.parse(_candidateUrl);
          final url = base.replace(path: '${base.path}/${deletion['candidate_id']}');
          final request = await client.deleteUrl(url);
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
          final response = await request.close();
          final body = await response.transform(const Utf8Decoder()).join();
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw HttpException('Candidate deletion failed (${response.statusCode}): $body');
          }
        } finally { client.close(force: true); }
      } catch (_) { pendingDeletions.add(raw); }
    }
    await prefs.setStringList(_deletionsKey, pendingDeletions);

    final items = prefs.getStringList(_key) ?? [];
    final next = <String>[];
    for (final raw in items) {
      final record = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (record['owner_subject'] == subject && record['cloud_sync_status'] != 'synced') {
        try {
          final client = HttpClient();
          try {
            final request = await client.postUrl(Uri.parse(_candidateUrl));
            request.headers.contentType = ContentType.json;
            request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
            final metadata = Map<String, dynamic>.from(record['metadata'] as Map? ?? {})
              ..remove('path') ..remove('local_path') ..remove('device_path');
            if (utf8.encode(jsonEncode(metadata)).length > 12 * 1024) {
              throw ArgumentError('Candidate metadata exceeds 12 KB.');
            }
            request.write(jsonEncode({
              'candidate_id': record['id'], 'source': record['source'],
              'label': record['label'], 'candidate_content': record['content'],
              'input_metadata': {
                ...metadata,
                if (record['source_suggestion_id'] != null)
                  'source_suggestion_id': record['source_suggestion_id'],
              },
              'generation_id': record['generation_id'],
              'shared_reference_id': record['shared_reference_id'],
            }));
            final response = await request.close();
            final body = await response.transform(const Utf8Decoder()).join();
            if (response.statusCode < 200 || response.statusCode >= 300) {
              throw HttpException('Candidate sync failed (${response.statusCode}): $body');
            }
            record['cloud_sync_status'] = 'synced';
          } finally { client.close(force: true); }
        } catch (_) {
          record['cloud_sync_status'] = 'pending';
        }
      }
      next.add(jsonEncode(record));
    }
    await prefs.setStringList(_key, next);
  }

  Future<void> bindUnownedCandidates(String userId, {required bool allowUnowned}) async {
    if (!allowUnowned) return;
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_key) ?? [];
    final next = items.map((raw) {
      final record = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (record['owner_subject'] == null) record['owner_subject'] = userId;
      return jsonEncode(record);
    }).toList();
    await prefs.setStringList(_key, next);
    final deletions = prefs.getStringList(_deletionsKey) ?? [];
    final boundDeletions = deletions.map((raw) {
      final record = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (record['owner_subject'] == null) record['owner_subject'] = userId;
      return jsonEncode(record);
    }).toList();
    await prefs.setStringList(_deletionsKey, boundDeletions);
  }

  Future<List<Map<String, dynamic>>> getAll() async {
    final prefs = await SharedPreferences.getInstance();
    final subject = _currentSubject();
    return (prefs.getStringList(_key) ?? [])
        .map((e) => Map<String, dynamic>.from(jsonDecode(e) as Map))
        .where((record) => record['owner_subject'] == subject)
        .toList();
  }

  Future<void> delete(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final subject = _currentSubject();
    final items = prefs.getStringList(_key) ?? [];
    Map<String, dynamic>? candidate;
    for (final raw in items) {
      final record = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (record['id'] == id && record['owner_subject'] == subject) {
        candidate = record;
        break;
      }
    }
    if (candidate == null) return;

    var remoteDeleted = false;
    final token = await _accessToken();
    if (_candidateUrl.isNotEmpty && token != null && token.isNotEmpty && subject != null) {
      final client = HttpClient();
      try {
        final base = Uri.parse(_candidateUrl);
        final url = base.replace(path: '${base.path}/$id');
        final request = await client.deleteUrl(url);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        final response = await request.close();
        final body = await response.transform(const Utf8Decoder()).join();
        if (response.statusCode >= 200 && response.statusCode < 300) {
          remoteDeleted = true;
        } else {
          throw HttpException('Candidate deletion failed (${response.statusCode}): $body');
        }
      } catch (_) {
        remoteDeleted = false;
      } finally { client.close(force: true); }
    }

    if (!remoteDeleted && _candidateUrl.isNotEmpty && subject != null &&
        candidate!['cloud_sync_status'] == 'synced') {
      final deletions = prefs.getStringList(_deletionsKey) ?? [];
      if (!deletions.any((raw) =>
          (jsonDecode(raw) as Map<String, dynamic>)['candidate_id'] == id)) {
        deletions.add(jsonEncode({'candidate_id': id, 'owner_subject': subject}));
        await prefs.setStringList(_deletionsKey, deletions);
      }
    }
    final kept = items.where((raw) {
      final record = jsonDecode(raw) as Map<String, dynamic>;
      return record['id'] != id || record['owner_subject'] != subject;
    }).toList();
    await prefs.setStringList(_key, kept);
  }

  Future<void> wipe() async {
    final prefs = await SharedPreferences.getInstance();
    final subject = _currentSubject();
    final items = prefs.getStringList(_key) ?? [];
    final kept = items.where((raw) =>
      (jsonDecode(raw) as Map<String, dynamic>)['owner_subject'] != subject).toList();
    await prefs.setStringList(_key, kept);
    final deletions = prefs.getStringList(_deletionsKey) ?? [];
    await prefs.setStringList(_deletionsKey, deletions.where((raw) =>
      (jsonDecode(raw) as Map<String, dynamic>)['owner_subject'] != subject).toList());
  }
}
