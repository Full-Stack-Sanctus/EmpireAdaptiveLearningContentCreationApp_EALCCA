import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FileStorageService {
  static const _uploadUrl = String.fromEnvironment('FILE_UPLOAD_URL');
  static const _completeBaseUrl = String.fromEnvironment('FILE_UPLOAD_COMPLETE_BASE_URL');
  static const _queueKey = 'pending_gcs_file_uploads_v1';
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

  Future<bool> storeExtractedText(String importedFileId, String text) async {
    final item = {
      'action': 'extracted_text', 'imported_file_id': importedFileId,
      'extracted_text': text, 'consent_type': 'writing_history',
      'owner_subject': _currentSubject(),
    };
    try {
      if (await _storeText(item)) {
        await _removePending(importedFileId, action: 'extracted_text');
        return true;
      }
    } catch (_) {}
    // Keep a bounded local retry payload. Larger text remains recoverable from
    // the original local file and can be re-extracted by the user.
    if (utf8.encode(text).length <= 256 * 1024) {
      await _savePending(item);
      return true;
    }
    return false;
  }

  Future<bool> _storeText(Map<String, dynamic> item) async {
    if (_currentSubject() == null || item['owner_subject'] != _currentSubject()) return false;
    if (_completeBaseUrl.isEmpty) return false;
    final token = await _accessToken();
    if (token == null || token.isEmpty) return false;
    final client = HttpClient();
    try {
      final url = Uri.parse('$_completeBaseUrl/files/${item['imported_file_id']}/extracted-text');
      final request = await client.postUrl(url);
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.write(jsonEncode({'extracted_text': item['extracted_text']}));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('Extracted-text sync failed (${response.statusCode}): $body');
      }
      return true;
    } finally { client.close(force: true); }
  }

  Future<bool> uploadOriginal({
    required String importedFileId,
    required String path,
    required String fileName,
    required String extension,
    required String mimeType,
    required int sizeBytes,
    required String sourceFolder,
    String consentType = 'folder_import',
  }) async {
    if (sizeBytes > 250 * 1024 * 1024) return false;
    final item = {
      'action': 'upload', 'imported_file_id': importedFileId, 'path': path,
      'owner_subject': _currentSubject(),
      'file_name': fileName, 'extension': extension, 'mime_type': mimeType,
      'size_bytes': sizeBytes, 'source_folder': sourceFolder, 'consent_type': consentType,
    };
    try {
      final uploaded = await _upload(item);
      if (uploaded) {
        await _removePending(importedFileId, action: 'upload');
        return true;
      }
    } catch (_) {}
    await _savePending(item);
    return false;
  }

  Future<bool> _upload(Map<String, dynamic> item) async {
    if (_currentSubject() == null || item['owner_subject'] != _currentSubject()) return false;
    if (_uploadUrl.isEmpty || _completeBaseUrl.isEmpty) return false;
    final token = await _accessToken();
    if (token == null || token.isEmpty) return false;
    final file = File('${item['path']}');
    if (!await file.exists() || await file.length() != item['size_bytes']) return false;

    final client = HttpClient();
    try {
      final create = await client.postUrl(Uri.parse(_uploadUrl));
      create.headers.contentType = ContentType.json;
      create.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      create.write(jsonEncode({
        'imported_file_id': item['imported_file_id'],
        'file_name': item['file_name'], 'extension': item['extension'],
        'mime_type': item['mime_type'], 'file_size_bytes': item['size_bytes'],
        'source_folder_reference': item['source_folder'], 'consent_type': item['consent_type'] ?? 'folder_import',
      }));
      final createResponse = await create.close();
      final createBody = await createResponse.transform(utf8.decoder).join();
      if (createResponse.statusCode < 200 || createResponse.statusCode >= 300) {
        throw HttpException('Could not prepare GCS upload: $createBody');
      }
      final payload = jsonDecode(createBody) as Map<String, dynamic>;
      final signedUrl = Uri.parse('${payload['upload_url']}');
      final upload = await client.putUrl(signedUrl);
      upload.headers.set(HttpHeaders.contentTypeHeader, '${item['mime_type']}');
      upload.contentLength = item['size_bytes'] as int;
      await upload.addStream(file.openRead());
      final uploadResponse = await upload.close();
      final uploadBody = await uploadResponse.transform(utf8.decoder).join();
      if (uploadResponse.statusCode < 200 || uploadResponse.statusCode >= 300) {
        throw HttpException('GCS upload failed (${uploadResponse.statusCode}): $uploadBody');
      }

      final completeUrl = Uri.parse('$_completeBaseUrl/files/${item['imported_file_id']}/complete');
      final complete = await client.postUrl(completeUrl);
      complete.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final completeResponse = await complete.close();
      final completeBody = await completeResponse.transform(utf8.decoder).join();
      if (completeResponse.statusCode < 200 || completeResponse.statusCode >= 300) {
        throw HttpException('GCS upload verification failed: $completeBody');
      }
      return true;
    } finally { client.close(force: true); }
  }

  Future<bool> _deleteRemote(String importedFileId, {required bool missingIsSuccess}) async {
    if (_completeBaseUrl.isEmpty) return false;
    final token = await _accessToken();
    if (token == null || token.isEmpty) return false;
    final client = HttpClient();
    try {
      final request = await client.deleteUrl(
        Uri.parse('$_completeBaseUrl/files/$importedFileId'));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('File deletion failed (${response.statusCode}): $body');
      }
      final result = jsonDecode(body) as Map<String, dynamic>;
      return result['found'] == true || missingIsSuccess;
    } finally { client.close(force: true); }
  }

  Future<void> deleteRemote(String importedFileId) async {
    await cancelPendingForFile(importedFileId);
    final item = {
      'action': 'delete', 'imported_file_id': importedFileId,
      'owner_subject': _currentSubject(), 'consent_type': 'deletion',
    };
    await _savePending(item);
    // Local deletion should not wait for network availability.
    unawaited(syncPending().catchError((_) {}));
  }

  Future<void> syncPending() async {
    final subject = _currentSubject();
    if (subject == null) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_queueKey) ?? [];
    final ordered = raw.map((value) => MapEntry(value,
      Map<String, dynamic>.from(jsonDecode(value) as Map))).toList()
      ..sort((a,b) {
        int rank(Map<String, dynamic> item) => switch (item['action']) {
          'delete' => 0, 'upload' => 1, _ => 2,
        };
        return rank(a.value).compareTo(rank(b.value));
      });
    final pending = <String>[];
    for (final entry in ordered) {
      final value = entry.key;
      final item = entry.value;
      if (item['owner_subject'] != subject) {
        pending.add(value);
        continue;
      }
      try {
        final ok = switch (item['action']) {
          'delete' => await _deleteRemote('${item['imported_file_id']}', missingIsSuccess: true),
          'extracted_text' => await _storeText(item),
          _ => await _upload(item),
        };
        if (!ok) pending.add(value);
      } catch (_) { pending.add(value); }
    }
    await prefs.setStringList(_queueKey, pending);
  }

  Future<void> _savePending(Map<String, dynamic> item) async {
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_queueKey) ?? [];
    final action = item['action'] ?? 'upload';
    if (items.any((raw) {
      final existing = jsonDecode(raw) as Map<String, dynamic>;
      return existing['imported_file_id'] == item['imported_file_id'] &&
        (existing['action'] ?? 'upload') == action;
    })) return;
    items.add(jsonEncode(item));
    await prefs.setStringList(_queueKey, items);
  }

  Future<void> _removePending(String id, {String? action}) async {
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_queueKey) ?? [];
    items.removeWhere((raw) {
      final item = jsonDecode(raw) as Map<String, dynamic>;
      return item['imported_file_id'] == id && (action == null || item['action'] == action);
    });
    await prefs.setStringList(_queueKey, items);
  }

  Future<void> cancelPendingForFile(String importedFileId) async {
    final prefs = await SharedPreferences.getInstance();
    final subject = _currentSubject();
    final items = prefs.getStringList(_queueKey) ?? [];
    items.removeWhere((raw) {
      final item = jsonDecode(raw) as Map<String, dynamic>;
      return item['imported_file_id'] == importedFileId &&
        item['owner_subject'] == subject;
    });
    await prefs.setStringList(_queueKey, items);
  }

  Future<void> bindUnownedUploads(String userId, {required bool allowUnowned}) async {
    if (!allowUnowned) return;
    final prefs = await SharedPreferences.getInstance();
    final items = prefs.getStringList(_queueKey) ?? [];
    final next = items.map((raw) {
      final item = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (item['owner_subject'] == null) item['owner_subject'] = userId;
      return jsonEncode(item);
    }).toList();
    await prefs.setStringList(_queueKey, next);
  }

  Future<void> clearPending({String? consentType}) async {
    final prefs = await SharedPreferences.getInstance();
    if (consentType == null) {
      await prefs.remove(_queueKey);
      return;
    }
    final subject = _currentSubject();
    final items = prefs.getStringList(_queueKey) ?? [];
    items.removeWhere((raw) {
      final item = jsonDecode(raw) as Map<String, dynamic>;
      return item['owner_subject'] == subject && item['consent_type'] == consentType;
    });
    await prefs.setStringList(_queueKey, items);
  }
}
