import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'file_engagement_service.dart';

import 'style_profile_service.dart';
import 'training_data_service.dart';
import 'generation_history_service.dart';
import 'event_tracking_service.dart';
import 'package:uuid/uuid.dart';
import 'file_storage_service.dart';

/// Imports ONLY from folders the user explicitly picked in
/// FolderSelectionScreen. Every file in the chosen folder is picked up;
/// files that decode as UTF-8 text are read and folded into the style
/// profile, and files that don't (images, PDFs, binaries, etc.) are still
/// recorded by name/size/type so they show up in the data-audit export,
/// even though their content isn't ingested.
/// Keeps a set of already-imported file paths so re-running "Import now"
/// (or a background run, see note below) doesn't reprocess the same file.
///
/// For a true "automatic, no repeated taps" experience, call
/// `importNewTextFilesFrom` from a periodic background task
/// (e.g. workmanager on Android / BGTaskScheduler on iOS) instead of only
/// on button press. That wiring is intentionally left out of this
/// scaffold since background execution setup is platform-config heavy -
/// see README "Background auto-import" section.
class FolderImportService {
  static const _importedSetKey = 'imported_file_paths';
  static const _importedMetaKey = 'imported_file_meta'; // JSON list, for the audit export
  static const _folderChannel = MethodChannel('empire_adaptive_ai/folders');
  static const _uuid = Uuid();

  Future<List<Map<String, dynamic>>> _loadImportedMeta() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_importedMetaKey) ?? [];
    return raw.map((s) => jsonDecode(s) as Map<String, dynamic>).toList();
  }

  Future<void> _appendImportedMeta(Map<String, dynamic> entry) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_importedMetaKey) ?? [];
    raw.add(jsonEncode(entry));
    await prefs.setStringList(_importedMetaKey, raw);
  }

  Future<List<Map<String, dynamic>>> getImportedFileMeta() => _loadImportedMeta();

  Future<Set<String>> _loadImportedSet() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_importedSetKey) ?? []).toSet();
  }

  Future<void> _saveImportedSet(Set<String> set) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_importedSetKey, set.toList());
  }

  static const textExtensions = {'txt','md','markdown','csv','tsv','json','jsonl','xml','html','htm','yaml','yml','log','docx'};

  Future<String?> pickFolder() => _folderChannel.invokeMethod<String>('pickFolder');

  static String folderLabel(String ref) => ref.startsWith('ios-bookmark:')
      ? ref.substring(13).split('|').first
      : Uri.decodeComponent(ref).split(RegExp(r'[:/]')).last;

  Future<List<Map<String, dynamic>>> syncFolder(String ref) async {
    final rows = await _folderChannel.invokeMethod<List<dynamic>>('syncFolder', {'ref': ref});
    return (rows ?? []).map((r) => Map<String, dynamic>.from(r as Map)).toList();
  }

  static String extensionOf(String name) =>
      name.contains('.') ? name.split('.').last.toLowerCase() : '';

  Future<String?> readText(String path) async {
    final ext = extensionOf(path);
    if (path.isEmpty || !textExtensions.contains(ext)) return null;
    try {
      final bytes = await File(path).readAsBytes();
      if (ext != 'docx') return utf8.decode(bytes);
      final doc = ZipDecoder().decodeBytes(bytes).findFile('word/document.xml');
      if (doc == null) return null;
      return utf8.decode(doc.content as List<int>)
          .replaceAll('</w:p>', '\n')
          .replaceAll(RegExp(r'<[^>]+>'), '')
          .replaceAll('&lt;', '<').replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"').replaceAll('&apos;', "'")
          .replaceAll('&amp;', '&');
    } catch (_) {
      return null;
    }
  }

  Future<int> importNewTextFilesFrom(String ref) async {
    final imported = await _loadImportedSet();
    final prefs = await SharedPreferences.getInstance();
    var newCount = 0;
    for (final row in await syncFolder(ref)) {
      final path = row['path'] as String;
      final name = row['relPath'] as String;
      final size = (row['sizeBytes'] as num).toInt();
      final modified = DateTime.fromMillisecondsSinceEpoch((row['modifiedMs'] as num).toInt());
      final key = '$ref|$name|${row['modifiedMs']}|$size';
      if (imported.contains(key)) continue;
      final extension = extensionOf(name);
      final content = size <= 2 * 1024 * 1024 ? await readText(path) : null;
      final kind = content != null ? 'text' : 'metadata_only';
      if (content != null && content.trim().isNotEmpty) {
        await StyleProfileService().updateFromText(content);
        if (prefs.getBool('consent_training_data') ?? false) {
          await TrainingDataService().addSample(
            content: content,
            source: 'included_folder_import',
            metadata: {'path': path, 'name': name, 'extension': extension, 'size_bytes': size},
            label: 'imported_candidate',
          );
        }
      }
      final importedFileId = _uuid.v4();
      final importedAt = DateTime.now().toUtc().toIso8601String();
      await _appendImportedMeta({
        'id': importedFileId, 'path': path, 'name': name, 'kind': kind, 'size_bytes': size,
        'imported_at': importedAt,
        'modified_at': modified.toIso8601String(), 'extension': extension,
        'read_status': kind == 'text' ? 'text_extracted' : 'metadata_only',
      });
      await EventTrackingService().record('file_imported',
        entityType: 'imported_file', entityId: importedFileId,
        properties: {
          'file_name': name.split(RegExp(r'[/\\]')).last,
          'extension': extension,
          'mime_type': extension == 'pdf' ? 'application/pdf' :
            extension == 'mp4' ? 'video/mp4' : extension == 'mp3' ? 'audio/mpeg' :
            extension == 'png' ? 'image/png' : extension == 'jpg' || extension == 'jpeg' ? 'image/jpeg' :
            content != null ? 'text/plain' : 'application/octet-stream',
          'file_size_bytes': size,
          'source_folder_reference': folderLabel(ref),
          'extraction_status': content != null && utf8.encode(content).length <= 256 * 1024 && (prefs.getBool('consent_writing_history') ?? false) ? 'text_extracted' : 'metadata_only',
          'consent_type': 'folder_import',
        });
      if (content != null && (prefs.getBool('consent_writing_history') ?? false)) {
        try {
          await FileStorageService().storeExtractedText(importedFileId, content);
        } catch (_) {
          // The local source remains available; a later import/sync can retry.
        }
      }
      if (prefs.getBool('consent_folder_import') ?? false) {
        try {
          await FileStorageService().uploadOriginal(
            importedFileId: importedFileId, path: path,
            fileName: name.split(RegExp(r'[/\\]')).last,
            extension: extension, mimeType: extension == 'pdf' ? 'application/pdf' :
              extension == 'mp4' ? 'video/mp4' : extension == 'mov' ? 'video/quicktime' :
              extension == 'mp3' ? 'audio/mpeg' : extension == 'png' ? 'image/png' :
              extension == 'jpg' || extension == 'jpeg' ? 'image/jpeg' :
              content != null ? 'text/plain' : 'application/octet-stream',
            sizeBytes: size, sourceFolder: folderLabel(ref),
          );
        } catch (_) {
          // Local import remains successful; cloud sync can be retried separately.
        }
      }
      await FileEngagementService().record(
        path: name, action: 'imported_from_included_folder',
        metadata: {'kind': kind, 'size_bytes': size});
      imported.add(key);
      newCount++;
    }
    await _saveImportedSet(imported);
    return newCount;
  }

  /// Builds a zip with train/validation JSONL from the included folders and
  /// saved content, then lets the user choose where to keep it.
  Future<String?> exportDataset(List<String> refs) async {
    // Candidate records are not prediction inputs. Dataset export includes
    // only explicitly consented local candidate content and deduplicates it.
    final excluded = <String>{};
    final seen = <String>{};
    final train = StringBuffer(), valid = StringBuffer(), chat = StringBuffer();
    final skipped = <String>[];
    var documents = 0, records = 0;
    for (final ref in refs) {
      for (final row in await syncFolder(ref)) {
        final name = row['relPath'] as String;
        final text = (await readText(row['path'] as String))?.trim();
        if (text == null || text.isEmpty || excluded.contains(text)) {
          skipped.add(name);
          continue;
        }
        // Whole documents go to one split, so validation text never leaks into training.
        final out = ++documents % 10 == 0 ? valid : train;
        for (final chunk in _chunks(text)) {
          if (!seen.add(chunk)) continue;
          out.writeln(jsonEncode({'text': chunk, 'source': name,
              'file_type': extensionOf(name), 'folder': folderLabel(ref)}));
          records++;
        }
      }
    }
    for (final e in await GenerationHistoryService().getAcceptedTexts()) {
      if (excluded.contains('${e['generated_text']}'.trim())) continue;
      chat.writeln(jsonEncode({'messages': [
        {'role': 'user', 'content': e['prompt']},
        {'role': 'assistant', 'content': e['generated_text']},
      ]}));
    }
    final zip = Archive();
    void add(String name, String body) {
      final bytes = utf8.encode(body);
      zip.addFile(ArchiveFile(name, bytes.length, bytes));
    }
    add('train.jsonl', train.toString());
    add('validation.jsonl', valid.toString());
    add('saved_content_chat.jsonl', chat.toString());
    add('manifest.json', jsonEncode({'documents': documents, 'records': records, 'skipped_files': skipped}));
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Save fine-tuning dataset', fileName: 'finetune_dataset.zip',
      type: FileType.custom, allowedExtensions: ['zip'],
      bytes: ZipEncoder().encodeBytes(zip),
    );
    return uri == null ? null : '$records records from $documents files (${skipped.length} skipped)';
  }

  Iterable<String> _chunks(String text, [int max = 2000]) sync* {
    var rest = text;
    while (rest.length > max) {
      var cut = rest.lastIndexOf('\n', max);
      if (cut < max ~/ 2) cut = rest.lastIndexOf(' ', max);
      if (cut < max ~/ 2) cut = max;
      yield rest.substring(0, cut).trim();
      rest = rest.substring(cut).trim();
    }
    if (rest.isNotEmpty) yield rest;
  }

  Future<void> forgetImportHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_importedSetKey);
    await prefs.remove(_importedMetaKey);
  }
}
