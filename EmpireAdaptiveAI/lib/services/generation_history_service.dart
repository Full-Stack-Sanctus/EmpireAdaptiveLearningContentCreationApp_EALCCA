import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

/// Local-only log of what happened inside the Generate screen:
/// prompts, generated drafts, and whether the user kept or discarded them.
/// This never leaves the device and is fully visible/exportable/erasable
/// by the user from Settings.
class GenerationHistoryService {
  static Database? _db;
  static final revision = ValueNotifier<int>(0);
  final _uuid = const Uuid();

  Future<Database> _getDb() async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    final path = join(dir.path, 'empire_adaptive_ai.db');
    _db = await openDatabase(
      path,
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE generation_events (
            id TEXT PRIMARY KEY,
            prompt TEXT,
            generated_text TEXT,
            action TEXT,
            created_at TEXT,
            metadata TEXT,
            downloaded INTEGER NOT NULL DEFAULT 0,
            downloaded_path TEXT
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE generation_events ADD COLUMN metadata TEXT');
          await db.execute('ALTER TABLE generation_events ADD COLUMN downloaded INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE generation_events ADD COLUMN downloaded_path TEXT');
        }
      },
    );
    return _db!;
  }

  Future<void> logEvent({
    required String prompt,
    required String generatedText,
    required String action, // generated | accepted | rejected
    Map<String, dynamic>? metadata,
  }) async {
    final db = await _getDb();
    await db.insert('generation_events', {
      'id': _uuid.v4(),
      'prompt': prompt,
      'generated_text': generatedText,
      'action': action,
      'created_at': DateTime.now().toIso8601String(),
      'metadata': metadata == null ? null : jsonEncode(metadata),
      'downloaded': 0,
    });
    revision.value++;
  }


  Future<void> markDownloaded(String id, String path) async {
    final db = await _getDb();
    await db.update('generation_events',
      {'downloaded': 1, 'downloaded_path': path},
      where: 'id = ?', whereArgs: [id]);
    revision.value++;
  }

  Future<List<Map<String, dynamic>>> getAllEvents() async {
    final db = await _getDb();
    return db.query('generation_events', orderBy: 'created_at DESC');
  }

  Future<List<Map<String, dynamic>>> getAcceptedTexts() async {
    final db = await _getDb();
    return db.query(
      'generation_events',
      where: 'action = ?',
      whereArgs: ['accepted'],
      orderBy: 'created_at DESC',
    );
  }

  Future<void> deleteContent(String text, {bool draftsOnly = false}) async {
    final db = await _getDb();
    await db.delete('generation_events',
        where: draftsOnly ? "generated_text = ? AND action = 'generated'" : 'generated_text = ?',
        whereArgs: [text]);
    revision.value++;
  }

  Future<List<String>> deleteLineage(String lineageId) async {
    final db = await _getDb();
    final rows = await db.query('generation_events');
    final ids = <String>[];
    final texts = <String>[];
    for (final row in rows) {
      try {
        final metadata = jsonDecode('${row['metadata']}') as Map;
        if ('${metadata['content_lineage_id'] ?? ''}' == lineageId) {
          ids.add('${row['id']}');
          texts.add('${row['generated_text'] ?? ''}');
        }
      } catch (_) {}
    }
    if (ids.isNotEmpty) {
      final placeholders = List.filled(ids.length, '?').join(',');
      await db.delete('generation_events',
        where: 'id IN ($placeholders)', whereArgs: ids);
      revision.value++;
    }
    return texts;
  }

  Future<void> wipeAll() async {
    final db = await _getDb();
    await db.delete('generation_events');
    revision.value++;
  }
}
