
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'dart:io';
import 'account_screen.dart';
import 'shared_inbox_screen.dart';
import '../services/folder_import_service.dart';
import '../services/training_data_service.dart';
import '../services/file_engagement_service.dart';

import '../services/app_state.dart';
import '../services/suggestion_service.dart';
import 'suggestion_strip.dart';
import '../services/generation_history_service.dart';
import '../services/style_profile_service.dart';
import '../services/event_tracking_service.dart';
import '../services/google_auth_service.dart';
import '../services/shared_inbox_service.dart';
import 'package:uuid/uuid.dart';

class GenerateScreen extends StatefulWidget {
  const GenerateScreen({super.key});

  @override
  State<GenerateScreen> createState() => _GenerateScreenState();
}

class _GenerateScreenState extends State<GenerateScreen> {
  bool _isEditingDraft = false;
  // ... your existing state fields (_isSaved, _draftFocus, controllers, etc.)
  
  final _promptController = TextEditingController();
  final _draftController = TextEditingController();
  final _draftFocus = FocusNode();
  final _nicheController = TextEditingController();
  final _topicController = TextEditingController();
  final _audienceController = TextEditingController();
  final _selectedFiles = <String>[];
  final _selectedResearchItems = <String>[];
  final _history = GenerationHistoryService();
  final _styleProfile = StyleProfileService();
  final _events = EventTrackingService();
  final _eventUuid = const Uuid();
  String? _activeGenerationId;
  String? _draftLineageId;
  Timer? _editDebounce;
  int _editCount = 0;
  int _lastRecordedEditLength = 0;
  String _lastRecordedEditText = '';
  int _generationAttempts = 0;

  String _format = 'Social media post';
  String _platform = 'Instagram';
  String _objective = 'Engagement';
  String _length = 'Medium';
  String _structure = 'Hook → Value → Call to action';
  String _tone = 'Engaging';
  bool _isGenerating = false;
  bool _hasDraft = false;
  bool _isSaved = false;
  Suggestion? _suggestion;
  String _lastGeneratedText = '';

  @override
  void dispose() {
    _promptController.dispose();
    _draftController.dispose();
    _draftFocus.dispose();
    _nicheController.dispose();
    _topicController.dispose();
    _audienceController.dispose();
    super.dispose();
  }


  String get _activePrompt => _topicController.text.trim().isNotEmpty ? _topicController.text.trim() : _promptController.text.trim();

  Map<String, dynamic> _contentMetadata() => {
    'content_type': _format,
    'tone': _tone,
    'niche': _nicheController.text.trim(),
    'topic': _topicController.text.trim(),
    'target_audience': _audienceController.text.trim(),
    'platform': _platform,
    'content_objective': _objective,
    'content_length': _length,
    'content_structure': _structure,
    'included_files': List<String>.from(_selectedFiles),
    'research_item_ids': List<String>.from(_selectedResearchItems),
    'content_formats_supported': ['text', 'image_brief', 'carousel', 'audio_script', 'video', 'video_script', 'video_storyboard'],
  };

  Future<void> _chooseIncludedFiles() async {
    final folders = context.read<AppState>().importedFolderPaths;
    if (folders.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add a folder in the Folders tab first. Files can only be selected from included folders.')));
      return;
    }
    final candidates = <File>[];
    for (final folder in folders) {
      try {
        for (final row in await FolderImportService().syncFolder(folder)) {
          if ('${row['path']}'.isNotEmpty) candidates.add(File('${row['path']}'));
        }
      } catch (_) {}
    }
    if (!mounted) return;
    final selected = <String>{..._selectedFiles};
    await showDialog<void>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('Choose from included folders'),
        content: SizedBox(width: double.maxFinite, height: 360, child: candidates.isEmpty
          ? const Center(child: Text('No readable files found. Re-open the folder picker and grant access again.'))
          : ListView(children: candidates.map((file) => CheckboxListTile(
              dense: true, value: selected.contains(file.path),
              title: Text(file.path.split(Platform.pathSeparator).last, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(file.parent.path, maxLines: 1, overflow: TextOverflow.ellipsis),
              onChanged: (v) => setDialogState(() { if (v == true) { selected.add(file.path); } else { selected.remove(file.path); } }),
            )).toList())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () async {
            final newlyAdded = selected.difference(_selectedFiles.toSet());
            setState(() { _selectedFiles..clear()..addAll(selected); });
            for (final path in newlyAdded) {
              await FileEngagementService().record(path: path, action: 'attached_to_content_brief');
              await _events.record('reference_file_attached',
                entityType: 'reference_file',
                entityId: path.split(Platform.pathSeparator).last,
                generationId: _activeGenerationId,
                properties: {'file_name': path.split(Platform.pathSeparator).last,
                  'purpose': 'generation_reference'});
            }
            if (dialogContext.mounted) Navigator.pop(dialogContext);
          }, child: Text('Add ${selected.length} files')),
        ],
      ),
    ));
  }

  Future<void> _chooseResearchItems() async {
    final items = await SharedInboxService().categorizedForGeneration();
    if (!mounted) return;
    final selected = <String>{..._selectedResearchItems};
    await showDialog<void>(context: context, builder: (dialogContext) =>
      StatefulBuilder(builder: (context, setDialogState) => AlertDialog(
        title: const Text('Include research references'),
        content: SizedBox(width: double.maxFinite, height: 360,
          child: items.isEmpty
            ? const Center(child: Text('Categorize a research inbox item first. Only categorized, active references can be included.'))
            : ListView(children: items.map((item) => CheckboxListTile(
                value: selected.contains('${item['id']}'),
                title: Text('${item['file_name'] ?? item['payload'] ?? 'Research item'}', maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text('${item['category']} • ${item['kind']}'),
                onChanged: (value) => setDialogState(() {
                  if (value == true) { selected.add('${item['id']}'); }
                  else { selected.remove('${item['id']}'); }
                }),
              )).toList())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            setState(() { _selectedResearchItems..clear()..addAll(selected); });
            Navigator.pop(dialogContext);
          }, child: Text('Include ${selected.length}')),
        ],
      )));
  }

  Future<String> _creatorProfileContext() async {
    final prefs = await SharedPreferences.getInstance();
    String? userId;
    try { userId = Supabase.instance.client.auth.currentUser?.id; } catch (_) {}
    final raw = userId == null
      ? (prefs.getString('empire_user_profile_v1_local') ?? prefs.getString('empire_user_profile_v1'))
      : prefs.getString('empire_user_profile_v1_$userId');
    if (raw == null) return '';
    try {
      final profile = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final fields = <String, String>{
        'Creator name': '${profile['display_name'] ?? ''}',
        'Profession': '${profile['profession'] ?? ''}',
        'Primary niche': '${profile['primary_niche'] ?? ''}',
        'Target audience': '${profile['target_audience'] ?? ''}',
        'Bio': '${profile['bio'] ?? ''}',
        'Interests': (profile['interests'] as List? ?? []).join(', '),
      };
      return fields.entries.where((e) => e.value.trim().isNotEmpty)
          .map((e) => '${e.key}: ${e.value}').join('\n');
    } catch (_) {
      return '';
    }
  }

  Future<String> _selectedResearchContext() async {
    if (_selectedResearchItems.isEmpty) return '';
    final items = await SharedInboxService().getAll();
    final selected = items.where((item) =>
      _selectedResearchItems.contains('${item['id']}') &&
      (item['category'] as String?)?.trim().isNotEmpty == true &&
      item['archived'] != true).toList();
    final sections = <String>[];
    var remaining = 12000;
    for (final item in selected) {
      if (remaining <= 0) break;
      final kind = '${item['kind'] ?? 'other'}';
      final payload = '${item['payload'] ?? ''}';
      final body = kind == 'text' ? payload : (kind == 'link' ? 'Reference URL: $payload' : 'Attachment: ${item['file_name'] ?? 'shared file'}');
      final section = 'Category: ${item['category']}\nTopic: ${item['topic'] ?? ''}\n$body';
      final bounded = section.length > remaining ? section.substring(0, remaining) : section;
      sections.add(bounded);
      remaining -= bounded.length;
    }
    return sections.join('\n\n---\n\n');
  }

  Future<void> _generate() async {
    final prompt = _activePrompt;
    if (prompt.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add a topic or brief first.')),
      );
      return;
    }

    final appState = context.read<AppState>();
    if (_draftLineageId == null || _isSaved) {
      _draftLineageId = _eventUuid.v4();
      _generationAttempts = 0;
    }
    final generationId = _eventUuid.v4();
    _generationAttempts++;
    final startedAt = DateTime.now().toUtc();
    _activeGenerationId = generationId;
    _editCount = 0;
    _lastRecordedEditLength = 0;
    _lastRecordedEditText = '';
    setState(() => _isGenerating = true);

    await _events.record('generation_started',
      entityType: 'generation', entityId: generationId,
      generationId: generationId,
      suggestionId: _suggestion?.id,
      impressionId: _suggestion?.impressionId,
      selectionId: _suggestion?.selectionId,
      properties: {
        ..._contentMetadata(),
        'source': _suggestion != null ? 'suggestion' : (_selectedResearchItems.isNotEmpty ? 'research_inbox' : 'user_idea'),
        'generation_attempt': _generationAttempts,
        'content_lineage_id': _draftLineageId,
        'prompt': prompt,
        'attached_file_count': _selectedFiles.length,
        'research_item_ids': List<String>.from(_selectedResearchItems),
        'attached_files': _selectedFiles.map((p) => p.split(Platform.pathSeparator).last).toList(),
      });
    for (final researchId in _selectedResearchItems) {
      await SharedInboxService().recordEngagement(researchId, 'used_for_generation', generationId: generationId);
    }
    final importedMetadata = await FolderImportService().getImportedFileMeta();
    for (final selectedPath in _selectedFiles) {
      final match = importedMetadata.cast<Map<String, dynamic>?>().firstWhere(
        (row) => row?['path'] == selectedPath, orElse: () => null);
      final importedId = '${match?['id'] ?? ''}';
      if (importedId.isNotEmpty) {
        await _events.record('file_reference_used',
          entityType: 'imported_file', entityId: importedId,
          generationId: generationId,
          properties: {'file_name': match?['name'] ?? ''});
      }
    }
    if (_suggestion != null) {
      await _events.record('suggestion_used',
        entityType: 'suggestion', entityId: _suggestion!.id,
        suggestionId: _suggestion!.id, impressionId: _suggestion!.impressionId,
        selectionId: _suggestion!.selectionId, generationId: generationId,
        properties: {'usage_role': 'primary'});
    }
    if (_suggestion == null) {
      await _events.record('idea_submitted',
        entityType: 'idea', entityId: generationId,
        generationId: generationId,
        properties: {'idea_source': 'user_authored', 'prompt': prompt, ..._contentMetadata()});
    } else {
      await _events.record('suggestion_generation_started',
        entityType: 'suggestion', entityId: _suggestion!.id,
        suggestionId: _suggestion!.id, impressionId: _suggestion!.impressionId,
        selectionId: _suggestion!.selectionId, generationId: generationId,
        properties: {'prompt': prompt, ..._contentMetadata()});
      await _events.record('suggestion_edited',
        entityType: 'suggestion', entityId: _suggestion!.id,
        suggestionId: _suggestion!.id, generationId: generationId,
        properties: {'topic_changed': prompt != _suggestion!.topic,
          'niche_changed': _nicheController.text.trim() != _suggestion!.niche,
          'content_type_changed': _format != _suggestion!.type});
    }

    final styleContext = appState.consentWritingHistory
        ? await _styleProfile.getStyleSummaryForPrompt()
        : '';
    final creatorContext = await _creatorProfileContext();
    final researchContext = await _selectedResearchContext();

    // This is the full context payload to pass to the production inference API.
    // The current project still uses a demo generator below.
    final inferenceContext = [
      if (creatorContext.isNotEmpty) 'Creator profile:\n$creatorContext',
      if (styleContext.isNotEmpty) 'Writing style:\n$styleContext',
      if (researchContext.isNotEmpty) 'Research references:\n$researchContext',
    ].join('\n\n');

    // Demo response until the real model inference service is connected.
    await Future.delayed(const Duration(milliseconds: 650));
    if (!mounted) return;

    final generated = 'Your $_format is taking shape.\n\n'
        'Topic: $prompt\nDirection: $_tone\n\n'
        'This is a preview from the current demo generator. '
        'Connect the content-generation model to produce a complete, '
        'platform-ready draft.'
        '${inferenceContext.isNotEmpty ? '\n\nGeneration context:\n$inferenceContext' : ''}';

    final durationMs = DateTime.now().toUtc().difference(startedAt).inMilliseconds;
    setState(() {
      _draftController.text = generated;
      _lastGeneratedText = generated;
      _lastRecordedEditText = generated;
      _lastRecordedEditLength = generated.length;
      _hasDraft = true;
      _isSaved = false;
      _isEditingDraft = false;
      _isGenerating = false;
    });

    await _events.record('draft_created',
      entityType: 'generation', entityId: generationId,
      generationId: generationId, suggestionId: _suggestion?.id,
      properties: {'character_count': generated.length, 'is_demo_output': true, 'content_lineage_id': _draftLineageId});
    await _events.record('generation_completed',
      entityType: 'generation', entityId: generationId,
      generationId: generationId, suggestionId: _suggestion?.id,
      properties: {'duration_ms': durationMs, 'output_characters': generated.length,
        'is_demo_output': true, 'content_lineage_id': _draftLineageId,
        'attached_file_count': _selectedFiles.length});
    if (_suggestion != null) {
      await _events.record('suggestion_generation_completed',
        entityType: 'suggestion', entityId: _suggestion!.id,
        suggestionId: _suggestion!.id, generationId: generationId,
        properties: {'duration_ms': durationMs});
    }

    if (appState.consentWritingHistory) {
      await _history.logEvent(
        prompt: prompt,
        generatedText: generated,
        action: 'generated',
        metadata: {..._contentMetadata(), 'generation_id': generationId,
          'content_lineage_id': _draftLineageId,
          'generation_duration_ms': durationMs, 'suggestion_id': _suggestion?.id},
      );
    }
  }

  void _recordDraftEdit(String value) {
    _editDebounce?.cancel();
    _editDebounce = Timer(const Duration(milliseconds: 900), () async {
      if (!_hasDraft || _activeGenerationId == null) return;
      _editCount++;
      final delta = value.length - _lastRecordedEditLength;
      _lastRecordedEditLength = value.length;
      _lastRecordedEditText = value;
      await _events.record('draft_edited',
        entityType: 'generation', entityId: _activeGenerationId,
        generationId: _activeGenerationId, suggestionId: _suggestion?.id,
        properties: {'edit_sequence': _editCount, 'character_delta': delta,
          'current_character_count': value.length,
          'changed_from_original': value != _lastGeneratedText,
          'content_lineage_id': _draftLineageId,
          'revision_text': value});
    });
  }

  Future<void> _flushDraftEdit() async {
    _editDebounce?.cancel();
    final value = _draftController.text;
    if (!_hasDraft || _activeGenerationId == null ||
        value == _lastRecordedEditText) return;
    _editCount++;
    final delta = value.length - _lastRecordedEditLength;
    _lastRecordedEditLength = value.length;
    _lastRecordedEditText = value;
    await _events.record('draft_edited',
      entityType: 'generation', entityId: _activeGenerationId,
      generationId: _activeGenerationId, suggestionId: _suggestion?.id,
      properties: {'edit_sequence': _editCount, 'character_delta': delta,
        'current_character_count': value.length,
        'changed_from_original': value != _lastGeneratedText,
        'content_lineage_id': _draftLineageId,
        'revision_text': value});
  }

  Future<void> _accept() async {
    await _flushDraftEdit();
    final text = _draftController.text.trim();
    if (text.isEmpty) return;
    final appState = context.read<AppState>();
    await _events.record('draft_saved',
      entityType: 'generation', entityId: _activeGenerationId,
      generationId: _activeGenerationId, suggestionId: _suggestion?.id,
      properties: {'edited': text != _lastGeneratedText,
        'edit_count': _editCount, 'character_count': text.length,
        'content_lineage_id': _draftLineageId,
        'included_file_count': _selectedFiles.length,
        'title': _topicController.text.trim().isEmpty ? _activePrompt : _topicController.text.trim(),
        'content_snapshot': appState.consentWritingHistory ? text : null});
    if (appState.consentWritingHistory) {
      await _history.logEvent(
        prompt: _activePrompt,
        generatedText: text,
        action: 'accepted',
        metadata: {
          ..._contentMetadata(),
          'generation_id': _activeGenerationId,
          'content_lineage_id': _draftLineageId,
          'suggestion_id': _suggestion?.id,
          'user_edited_before_accept': text != _lastGeneratedText,
          'generated_character_count': _lastGeneratedText.length,
          'accepted_character_count': text.length,
        },
      );
      await _styleProfile.updateFromText(text);
      if (_suggestion != null) await SuggestionService().record(_suggestion!, 'saved');
    }
    if (appState.consentTrainingData) {
      await TrainingDataService().addSample(
        content: text,
        source: 'in_app_generated_and_user_accepted',
        metadata: {
          ..._contentMetadata(),
          'generation_id': _activeGenerationId,
          'content_lineage_id': _draftLineageId,
          'suggestion_id': _suggestion?.id,
          'user_edited_before_accept': text != _lastGeneratedText,
        },
        label: 'accepted',
      );
    }
    if (!mounted) return;
    if (mounted) setState(() {
      _isSaved = appState.consentWritingHistory;
      _isEditingDraft = false;
      _suggestion = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(appState.consentWritingHistory
            ? 'Saved to your Content Studio. Style profile updated.'
            : 'Draft kept for this session. Enable writing history to save it.'),
      ),
    );
  }

  Future<void> _startNewDraft() async {
    await _flushDraftEdit();
    setState(() {
      _draftController.clear();
      _hasDraft = false;
      _isSaved = false;
      _isEditingDraft = false;
      _draftLineageId = null;
      _activeGenerationId = null;
      _suggestion = null;
    });
  }

  Future<void> _discard() async {
    await _flushDraftEdit();
    final text = _draftController.text.trim();
    final appState = context.read<AppState>();
    await _events.record('draft_discarded',
      entityType: 'generation', entityId: _activeGenerationId,
      generationId: _activeGenerationId, suggestionId: _suggestion?.id,
      properties: {'edited': text != _lastGeneratedText,
        'edit_count': _editCount, 'character_count': text.length,
        'content_lineage_id': _draftLineageId});
    if (text.isNotEmpty && appState.consentTrainingData) {
      await TrainingDataService().addSample(
        content: text,
        source: 'in_app_generated_and_user_rejected',
        metadata: {
          ..._contentMetadata(),
          'generated_character_count': _lastGeneratedText.length,
        },
        label: 'rejected',
      );
    }
    if (text.isNotEmpty && appState.consentWritingHistory) {
      await _history.logEvent(
        prompt: _activePrompt,
        generatedText: text,
        action: 'rejected',
        metadata: {..._contentMetadata(),
          'generation_id': _activeGenerationId,
          'content_lineage_id': _draftLineageId,
          'suggestion_id': _suggestion?.id},
      );
    }
    if (_suggestion != null) await SuggestionService().record(_suggestion!, 'discarded');
    if (!mounted) return;
    setState(() {
      _draftController.clear();
      _hasDraft = false;
      _isEditingDraft = false;
      _draftLineageId = null;
      _activeGenerationId = null;
      _suggestion = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: colors.surface,
      appBar: AppBar(
        titleSpacing: 20,
        title: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF7757F5), Color(0xFFB35CF4)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.auto_awesome, color: Colors.white, size: 20),
            ),
            const SizedBox(width: 10),
            const Text('Empire AI', style: TextStyle(fontWeight: FontWeight.w800)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Research inbox',
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SharedInboxScreen())),
            icon: const Icon(Icons.inbox_outlined),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FutureBuilder<String?>(
              future: GoogleAuthService().avatarUrl(),
              builder: (context, snapshot) => IconButton(
                tooltip: 'Your creative profile',
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AccountScreen())),
                icon: CircleAvatar(
                  radius: 16,
                  backgroundImage: snapshot.data != null ? NetworkImage(snapshot.data!) : null,
                  child: snapshot.data == null ? const Icon(Icons.account_circle_outlined, size: 23) : null,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Your style profile',
            onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Open the Style tab to view your profile.')),
            ),
            icon: const Icon(Icons.insights_outlined),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          children: [
            Text(
              'CREATE WITHOUT\\nTHE CREATIVE BLOCK.',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w900,
                height: 1.08,
                letterSpacing: -1.1,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Turn your ideas into content that sounds like you.',
              style: theme.textTheme.bodyLarge?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 22),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF25165D), Color(0xFF5737B8), Color(0xFF8A52D6)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(26),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF6946C8).withOpacity(0.22),
                    blurRadius: 24,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(30),
                        ),
                        child: const Text(
                          '✦  YOUR CREATIVE SPACE',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            letterSpacing: 1.1,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const Spacer(),
                      const Icon(Icons.bolt_rounded, color: Color(0xFFFFD66B)),
                    ],
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'One idea.\nEndless possibilities.',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 27,
                      height: 1.12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.7,
                    ),
                  ),
                  const SizedBox(height: 9),
                  Text(
                    'Build posts, captions, scripts and more from a single brief.',
                    style: TextStyle(
                      color: Colors.white.withOpacity(0.78),
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: const [
                      _HeroTag(icon: Icons.edit_note_rounded, label: 'Write'),
                      SizedBox(width: 8),
                      _HeroTag(icon: Icons.movie_creation_outlined, label: 'Script'),
                      SizedBox(width: 8),
                      _HeroTag(icon: Icons.campaign_outlined, label: 'Publish'),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            SuggestionStrip(onUse: (s) async {
              final previous = _suggestion;
              if (previous != null && previous.selectionId != null) {
                await SuggestionService().record(previous, 'dismissed',
                  impressionId: previous.impressionId,
                  selectionId: previous.selectionId,
                  abandonmentReason: 'replaced_by_another_suggestion');
              }
              if (!mounted) return;
              setState(() {
                _suggestion = s;
                _nicheController.text = s.niche;
                _topicController.text = s.topic;
                _format = s.type;
              });
            }),
            if (_suggestion != null)
              Align(alignment: Alignment.centerLeft, child: TextButton.icon(
                onPressed: () async {
                  final selected = _suggestion!;
                  await SuggestionService().record(selected, 'dismissed',
                    impressionId: selected.impressionId,
                    selectionId: selected.selectionId,
                    abandonmentReason: 'user_chose_own_idea');
                  if (mounted) setState(() => _suggestion = null);
                },
                icon: const Icon(Icons.edit_note_rounded, size: 17),
                label: const Text('Do not use this suggestion'),
              )),
            const SizedBox(height: 25),
            Row(
              children: [
                Text('Start creating', style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                )),
                const Spacer(),
                Text('01 / 03', style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  letterSpacing: 1,
                )),
              ],
            ),
            const SizedBox(height: 13),
            Container(
              padding: const EdgeInsets.all(17),
              decoration: BoxDecoration(
                color: isDark ? colors.surfaceVariant : colors.surface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: colors.outlineVariant.withOpacity(0.65)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('WHAT ARE WE CREATING?', style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1,
                    color: colors.onSurfaceVariant,
                  )),
                  const SizedBox(height: 10),
                  TextField(controller: _nicheController, decoration: const InputDecoration(labelText: 'Niche', helperText: 'Establishes the industry or subject area.', hintText: 'e.g. Personal finance, fitness, technology')),
                  const SizedBox(height: 10),
                  TextField(controller: _topicController, decoration: const InputDecoration(labelText: 'Topic', helperText: 'Establishes the specific subject for this piece.', hintText: 'What should this content be about?')),
                  const SizedBox(height: 10),
                  TextField(controller: _audienceController, decoration: const InputDecoration(labelText: 'Target audience', hintText: 'e.g. Nigerian university students')),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _promptController,
                    minLines: 3,
                    maxLines: 5,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      hintText: 'Describe your idea, audience, niche or campaign...',
                      filled: true,
                      fillColor: colors.surfaceVariant.withOpacity(0.55),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(child: _ChoiceField(
                        label: 'CONTENT TYPE',
                        value: _format,
                        values: const ['Social media post', 'Caption', 'Image brief', 'Carousel', 'Video package (script + storyboard)', 'Video script', 'Video storyboard', 'Audio script', 'Podcast outline', 'Thread', 'Blog article', 'Email', 'Newsletter'],
                        onChanged: (value) => setState(() => _format = value),
                      )),
                      const SizedBox(width: 12),
                      Expanded(child: _ChoiceField(
                        label: 'TONE',
                        value: _tone,
                        values: const ['Engaging', 'Professional', 'Funny', 'Educational', 'Persuasive'],
                        onChanged: (value) => setState(() => _tone = value),
                      )),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(child: _ChoiceField(label: 'PLATFORM', value: _platform,
                      values: const ['Instagram','TikTok','YouTube','Facebook','X','LinkedIn','Website / Blog','Email','Podcast','Other'],
                      onChanged: (v) => setState(() => _platform = v))),
                    const SizedBox(width: 12),
                    Expanded(child: _ChoiceField(label: 'OBJECTIVE', value: _objective,
                      values: const ['Engagement','Awareness','Education','Lead generation','Sales','Community growth','Entertainment'],
                      onChanged: (v) => setState(() => _objective = v))),
                  ]),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(child: _ChoiceField(label: 'CONTENT LENGTH', value: _length,
                      values: const ['Very short','Short','Medium','Long','Long-form'],
                      onChanged: (v) => setState(() => _length = v))),
                    const SizedBox(width: 12),
                    Expanded(child: _ChoiceField(label: 'STRUCTURE', value: _structure,
                      values: const ['Hook → Value → Call to action','Problem → Solution','Storytelling','Listicle / Steps','Tutorial','Interview / Q&A','Narrative arc','Custom'],
                      onChanged: (v) => setState(() => _structure = v))),
                  ]),
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    onPressed: _chooseIncludedFiles,
                    icon: const Icon(Icons.attach_file_rounded),
                    label: Text(_selectedFiles.isEmpty ? 'Add files from included folders' : '${_selectedFiles.length} included file(s) attached'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _chooseResearchItems,
                    icon: const Icon(Icons.menu_book_rounded),
                    label: Text(_selectedResearchItems.isEmpty
                      ? 'Optionally include research inbox items'
                      : '${_selectedResearchItems.length} research item(s) included'),
                  ),
                  if (_selectedFiles.isNotEmpty)
                    ..._selectedFiles.map((path) => Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Row(children: [
                        const Icon(Icons.insert_drive_file_outlined, size: 16),
                        const SizedBox(width: 7),
                        Expanded(child: Text(path.split(Platform.pathSeparator).last, maxLines: 1, overflow: TextOverflow.ellipsis)),
                        IconButton(onPressed: () => setState(() => _selectedFiles.remove(path)), icon: const Icon(Icons.close, size: 17)),
                      ]),
                    )),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: FilledButton.icon(
                      onPressed: _isGenerating ? null : _generate,
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF6845D5),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                      ),
                      icon: _isGenerating
                          ? const SizedBox(width: 18, height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.auto_awesome_rounded),
                      label: Text(_isGenerating ? 'Creating your draft...' : 'Generate content'),
                    ),
                  ),
                  const SizedBox(height: 9),
                  Center(
                    child: Text(
                      'Your ideas stay on this device until you choose otherwise.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
            if (_hasDraft) ...[
              const SizedBox(height: 24),
              Row(
                children: [
                  Text('Your draft', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _startNewDraft,
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: const Text('New draft'),
                  ),
                  Text(_isEditingDraft ? 'Editing draft' : 'Tap pencil to edit',
                    style: theme.textTheme.labelMedium),
                  IconButton(
                    tooltip: _isEditingDraft ? 'Finish editing' : 'Edit generated content',
                    onPressed: _isSaved ? null : () {
                      setState(() => _isEditingDraft = !_isEditingDraft);
                      if (_isEditingDraft) FocusScope.of(context).requestFocus(_draftFocus);
                    },
                    icon: Icon(_isEditingDraft ? Icons.check_circle_outline : Icons.edit_outlined),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: colors.surfaceVariant,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: colors.outlineVariant),
                ),
                child: TextField(
                  controller: _draftController,
                  focusNode: _draftFocus,
                  readOnly: !_isEditingDraft || _isSaved,
                  onChanged: _recordDraftEdit,
                  minLines: 5,
                  maxLines: 12,
                  decoration: const InputDecoration(
                    border: InputBorder.none,
                    hintText: 'Your generated content will appear here...',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (_isSaved)
                const ListTile(
                  leading: Icon(Icons.check_circle, color: Color(0xFF238354)),
                  title: Text('Saved to Content Studio'),
                  subtitle: Text('Download or delete it from the Studio tab.'),
                )
              else
                Row(children: [
                  Expanded(child: OutlinedButton.icon(onPressed: _discard, icon: const Icon(Icons.delete_outline), label: const Text('Discard'))),
                  const SizedBox(width: 10),
                  Expanded(child: FilledButton.icon(onPressed: _accept, icon: const Icon(Icons.bookmark_add_outlined), label: const Text('Save to Studio'))),
                ]),
            ],
            const SizedBox(height: 24),
            Row(
              children: [
                const Icon(Icons.lightbulb_outline_rounded, color: Color(0xFFE5A52C)),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    'Better briefs create better content. Include your audience, goal and the action you want readers to take.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HeroTag extends StatelessWidget {
  final IconData icon;
  final String label;
  const _HeroTag({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: Colors.white.withOpacity(0.13),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: Colors.white.withOpacity(0.16)),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 14, color: Colors.white),
      const SizedBox(width: 5),
      Text(label, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
    ]),
  );
}

class _ChoiceField extends StatelessWidget {
  final String label;
  final String value;
  final List<String> values;
  final ValueChanged<String> onChanged;

  const _ChoiceField({
    required this.label,
    required this.value,
    required this.values,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w800, letterSpacing: .8, color: colors.onSurfaceVariant,
        )),
        const SizedBox(height: 7),
        DropdownButtonFormField<String>(
          key: ValueKey(value),
          value: value,
          isExpanded: true,
          decoration: InputDecoration(
            contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 12),
            filled: true,
            fillColor: colors.surfaceVariant.withOpacity(.55),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(13), borderSide: BorderSide.none),
          ),
          items: values.map((item) => DropdownMenuItem(
            value: item,
            child: Text(item, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
          )).toList(),
          onChanged: (next) { if (next != null) onChanged(next); },
        ),
      ],
    );
  }
}
