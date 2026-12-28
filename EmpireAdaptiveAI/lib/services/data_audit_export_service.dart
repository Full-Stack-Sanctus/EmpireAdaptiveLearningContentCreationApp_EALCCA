import 'dart:convert';
import 'dart:io';


import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'generation_history_service.dart';
import 'suggestion_service.dart';
import 'style_profile_service.dart';
import 'folder_import_service.dart';
import 'shared_inbox_service.dart';
import 'training_data_service.dart';
import 'file_engagement_service.dart';
import 'content_engagement_service.dart';
import 'event_tracking_service.dart';

/// Writes one plain-text file listing every category of data this app
/// holds, so the user can open it and see exactly what's been collected.
///
/// Platform note: Android and iOS sandbox apps differently, so "visible in
/// phone storage" means a different folder on each platform. Both are
/// handled below; the caller doesn't need to branch on platform.
///  - Android: a folder under app-specific external storage
///    (.../Android/data/<package>/files/EmpireDataAudit), browsable from
///    most file-manager apps and over USB.
///  - iOS: this app's own Documents folder, which - thanks to
///    UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace in
///    Info.plist - appears as its own entry under "On My iPhone" in the
///    Files app, and can be shared from there.
class DataAuditExportService {
  Future<Directory> _exportDir() async {
    if (Platform.isIOS) {
      final docs = await getApplicationDocumentsDirectory();
      return docs; // already user-visible via Files app on iOS
    }
    final base = await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'EmpireDataAudit'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<String> exportAudit() async {
    final dir = await _exportDir();
    final prefs = await SharedPreferences.getInstance();

    final events = await GenerationHistoryService().getAllEvents();
    final profile = await StyleProfileService().getProfile();
    final importedMeta = await FolderImportService().getImportedFileMeta();
    final sharedItems = await SharedInboxService().getAll();
    final trainingSamples = await TrainingDataService().getAll();
    final fileEngagement = await FileEngagementService().getAll();
    final contentEngagement = await ContentEngagementService().getAll();
    final rawEvents = await EventTrackingService().getAll();

    final b = StringBuffer()
      ..writeln('EMPIRE ADAPTIVE AI - DATA AUDIT')
      ..writeln('Generated: ${DateTime.now().toIso8601String()}')
      ..writeln('Platform: ${Platform.operatingSystem}')
      ..writeln();

    b.writeln('== CONSENT TOGGLES (Settings) ==');
    for (final k in prefs.getKeys().where((k) => k.startsWith('consent_'))) {
      b.writeln('$k: ${prefs.get(k)}');
    }
    b.writeln();

    b.writeln('== LOCAL PREFERENCE / COLLECTION STATE ==');
    for (final key in prefs.getKeys().toList()..sort()) {
      if (key.startsWith('consent_') || key.contains('folder') || key.contains('reminder') ||
          key.contains('imported_') ||
          key.contains('notification_') || key.contains('reminder_')) {
        b.writeln('$key: ${prefs.get(key)}');
      }
    }
    b.writeln();

    b.writeln('== STYLE PROFILE (built from text you accepted or imported) ==');
    b.writeln(const JsonEncoder.withIndent('  ').convert(profile));
    b.writeln();

    final folders = prefs.getStringList('imported_folder_paths') ?? [];
    b.writeln('== FOLDERS YOU CHOSE TO AUTO-IMPORT FROM ==');
    for (final f in folders) {
      b.writeln(f);
    }
    b.writeln();

    b.writeln('== FILES IMPORTED FROM THOSE FOLDERS (${importedMeta.length}) ==');
    b.writeln('kind=text means the content was read and folded into the '
        'style profile above. kind=binary means only this metadata was '
        'recorded - the file\'s content was never read into the app.');
    for (final m in importedMeta) {
      b.writeln('[${m['imported_at']}] ${m['kind']} '
          '(${m['size_bytes']} bytes) ${m['path']}');
      b.writeln('  EXTENSION: ${m['extension']}');
      b.writeln('  READ STATUS: ${m['read_status']}');
      b.writeln('  MODIFIED: ${m['modified_at']}');
    }
    b.writeln();

    b.writeln('== GENERATION HISTORY (${events.length} events) ==');
    b.writeln('Includes in-app drafts, accepts, rejects, prompt metadata and download state. OS-shared references are listed separately in the Research Inbox section.');
    for (final e in events) {
      b.writeln('[${e['created_at']}] ${e['action']}');
      b.writeln('  PROMPT: ${e['prompt']}');
      b.writeln('  TEXT:   ${e['generated_text']}');
      if (e['metadata'] != null) b.writeln('  METADATA: ${e['metadata']}');
      b.writeln('  DOWNLOADED: ${e['downloaded'] == 1}');
      if (e['downloaded_path'] != null) b.writeln('  DOWNLOAD PATH: ${e['downloaded_path']}');
    }
    b.writeln();

    b.writeln('== SHARED RESEARCH INBOX (${sharedItems.length} items) ==');
    b.writeln('Items deliberately shared to EmpireAdaptiveAI. A URL is retained as a reference; this app does not scrape private platform media or bypass access controls.');
    for (final item in sharedItems) {
      b.writeln('ITEM: ${item['id']}');
      b.writeln('  KIND: ${item['kind']}');
      b.writeln('  RECEIVED: ${item['received_at']}');
      b.writeln('  SOURCE: ${item['source']}');
      b.writeln('  MIME: ${item['mime_type']}');
      b.writeln('  FILE: ${item['file_name']}');
      b.writeln('  LOCAL COPY: ${item['local_path']}');
      final localPath = item['local_path'] as String?;
      if (localPath != null && File(localPath).existsSync()) {
        b.writeln('  LOCAL FILE SIZE: ${File(localPath).lengthSync()} bytes');
      }
      b.writeln('  PAYLOAD / REFERENCE: ${item['payload']}');
      final engagementJson = const JsonEncoder.withIndent('    ').convert(item['engagement_events'] ?? []);
      b.writeln('  ENGAGEMENT: $engagementJson');
    }
    b.writeln();

    b.writeln('== IN-APP INCLUDED-FILE ENGAGEMENT (${fileEngagement.length} events) ==');
    b.writeln('This records actions performed inside EmpireAdaptiveAI. The OS does not expose a reliable way to identify which specific file a user opened or engaged with inside another app.');
    for (final event in fileEngagement) {
      b.writeln('[${event['timestamp']}] ${event['action']} :: ${event['file_name']} (${event['file_path']})');
      b.writeln('  APP CONTEXT: ${event['app_context']}');
      b.writeln('  METADATA: ${event['metadata']}');
    }
    b.writeln();

    b.writeln('== CONTENT STUDIO ENGAGEMENT (${contentEngagement.length} events) ==');
    for (final event in contentEngagement) {
      b.writeln('[${event['timestamp']}] ${event['action']} :: content ${event['content_id']}');
      b.writeln('  APP CONTEXT: ${event['app_context']}');
      b.writeln('  METADATA: ${event['metadata']}');
    }
    b.writeln();

    b.writeln('== CURATED FINE-TUNING DATASET (${trainingSamples.length} samples) ==');
    b.writeln('These are possible training data candidates only; no model weights are trained by this app yet.');
    for (final sample in trainingSamples) {
      b.writeln('SAMPLE: ${sample['id']}');
      b.writeln('  SOURCE: ${sample['source']}');
      b.writeln('  LABEL: ${sample['label']}');
      b.writeln('  CREATED: ${sample['created_at']}');
      final sampleMetadata = const JsonEncoder.withIndent('    ').convert(sample['metadata'] ?? {});
      b.writeln('  METADATA: $sampleMetadata');
      b.writeln('  CONTENT: ${sample['content']}');
    }

    b.writeln('\n== RAW EVENT OUTBOX (${rawEvents.length} events) ==');
    b.writeln('Append-only event records. Pending events have not yet been accepted by the authenticated backend.');
    for (final event in rawEvents) {
      b.writeln('[${event['occurred_at']}] ${event['event_name']} :: ${event['event_id']}');
      b.writeln('  SESSION: ${event['session_id']}');
      b.writeln('  ENTITY: ${event['entity_type']} / ${event['entity_id']}');
      b.writeln('  SUGGESTION: ${event['suggestion_id']}');
      b.writeln('  IMPRESSION: ${event['impression_id']}');
      b.writeln('  GENERATION: ${event['generation_id']}');
      b.writeln('  SYNC: ${event['sync_status']}');
      b.writeln('  PROPERTIES: ${event['properties']}');
    }

    b.writeln('\n== SUGGESTION INTERACTIONS ==');
    for (final e in await SuggestionService().getAll()) {
      b.writeln(jsonEncode(e));
    }

    final file = File(p.join(dir.path, 'data_audit.txt'));
    await file.writeAsString(b.toString());
    return file.path;
  }
}
