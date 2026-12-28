
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'dart:convert';
import '../services/generation_history_service.dart';
import '../services/content_download_service.dart';
import '../services/content_engagement_service.dart';
import '../services/training_data_service.dart';
import '../services/event_tracking_service.dart';

class ContentStudioScreen extends StatefulWidget {
  const ContentStudioScreen({super.key});

  @override
  State<ContentStudioScreen> createState() => _ContentStudioScreenState();
}

class _ContentStudioScreenState extends State<ContentStudioScreen> {
  final _history = GenerationHistoryService();
  late Future<List<Map<String, dynamic>>> _events;
  String _filter = 'All';
  final _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _events = _history.getAllEvents();
    GenerationHistoryService.revision.addListener(_refresh);
  }

  @override
  void dispose() {
    GenerationHistoryService.revision.removeListener(_refresh);
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final next = _history.getAllEvents();
    setState(() {
      _events = next;
    });
    await next;
  }

  List<Map<String, dynamic>> _latestContent(List<Map<String, dynamic>> events) {
    // The history records generation and later save/discard actions separately.
    // Keep only the newest state for each piece so the Studio does not show
    // the same draft twice.
    final latestByContent = <String, Map<String, dynamic>>{};
    for (final event in events) {
      final content = '${event['generated_text'] ?? ''}';
      if (content.isEmpty) continue;
      String lineage = content;
      try {
        final metadata = jsonDecode('${event['metadata']}') as Map;
        final contentLineageId = '${metadata['content_lineage_id'] ?? ''}';
        final generationId = '${metadata['generation_id'] ?? ''}';
        if (contentLineageId.isNotEmpty) {
          lineage = 'content:$contentLineageId';
        } else if (generationId.isNotEmpty) {
          lineage = 'generation:$generationId';
        }
      } catch (_) {}
      latestByContent.putIfAbsent(lineage, () => event);
    }
    return latestByContent.values
        .where((event) => event['action'] != 'rejected')
        .toList();
  }

  List<Map<String, dynamic>> _filtered(List<Map<String, dynamic>> events) {
    var latest = _latestContent(events);
    if (_filter == 'Saved') {
      latest = latest.where((event) => event['action'] == 'accepted').toList();
    } else if (_filter == 'Drafts') {
      latest = latest.where((event) => event['action'] == 'generated').toList();
    }
    final q = _searchQuery.trim().toLowerCase();
    if (q.isNotEmpty) {
      latest = latest.where((event) {
        final metadata = _meta(event, 'niche');
        return '${event['prompt'] ?? ''}'.toLowerCase().contains(q) ||
          '${event['generated_text'] ?? ''}'.toLowerCase().contains(q) ||
          metadata.toLowerCase().contains(q);
      }).toList();
    }
    return latest;
  }

  Future<void> _submitSearch(String query, List<Map<String, dynamic>> allEvents) async {
    final q = query.trim();
    setState(() => _searchQuery = q);
    if (q.isEmpty) return;
    final results = _filtered(allEvents);
    await EventTrackingService().record('search_submitted',
      entityType: 'studio_search',
      properties: {'query_text': q, 'query_length': q.length,
        'result_count': results.length, 'search_scope': 'user_content_studio'});
  }

  static String _meta(Map<String, dynamic> e, String key) {
    try {
      final v = '${(jsonDecode('${e['metadata']}') as Map)[key] ?? ''}'.trim();
      if (v.isNotEmpty) return v;
    } catch (_) {}
    return 'Uncategorised';
  }

  Map<String, List<Map<String, dynamic>>> _groupBy(List<Map<String, dynamic>> items, String key) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final e in items) {
      final value = _meta(e, key);
      final name = groups.keys.firstWhere((k) => k.toLowerCase() == value.toLowerCase(), orElse: () => value);
      (groups[name] ??= []).add(e);
    }
    return groups;
  }

  Widget _nichePage(String niche) => ValueListenableBuilder<int>(
    valueListenable: GenerationHistoryService.revision,
    builder: (context, revision, _) => FutureBuilder<List<Map<String, dynamic>>>(
      future: _history.getAllEvents(),
      builder: (context, snapshot) {
        final types = _groupBy(_filtered(snapshot.data ?? [])
            .where((e) => _meta(e, 'niche').toLowerCase() == niche.toLowerCase()).toList(), 'content_type');
        return Scaffold(
          appBar: AppBar(title: Text(niche)),
          body: ListView(padding: const EdgeInsets.all(16), children: [
            if (types.isEmpty) const Center(child: Text('Nothing left in this niche.')),
            for (final group in types.entries)
              ExpansionTile(
                key: PageStorageKey(group.key),
                initiallyExpanded: true,
                shape: const Border(),
                tilePadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_copy_outlined),
                title: Text(group.key, style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: Text('${group.value.length} item(s)'),
                children: group.value.map((e) => _card(context, e)).toList(),
              ),
          ]),
        );
      },
    ),
  );

  Future<void> _delete(Map<String, dynamic> event) async {
    final ok = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: const Text('Delete permanently?'),
      content: const Text('This removes the content from your Studio and dataset. It cannot be undone.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Delete')),
      ],
    ));
    if (ok != true) return;
    final text = '${event['generated_text']}';
    final lineage = _meta(event, 'content_lineage_id');
    if (lineage != 'Uncategorised') {
      try {
        await EventTrackingService().deleteLineage(lineage);
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Cloud history could not be deleted; content was not removed. $e')));
        return;
      }
    }
    final removedTexts = lineage == 'Uncategorised'
        ? <String>[text]
        : await _history.deleteLineage(lineage);
    if (lineage == 'Uncategorised') await _history.deleteContent(text);
    final training = TrainingDataService();
    final removed = removedTexts.map((value) => value.trim()).toSet();
    for (final sample in await training.getAll()) {
      if (removed.contains('${sample['content']}'.trim())) {
        await training.delete('${sample['id']}');
      }
    }
    await ContentEngagementService().record(contentId: '${event['id']}', action: 'deleted_permanently');
    await EventTrackingService().record('studio_content_deleted',
      entityType: 'content', entityId: '${event['id']}',
      generationId: _meta(event, 'generation_id').isEmpty ? null : _meta(event, 'generation_id'),
      properties: {'action': 'permanent_delete', 'niche': _meta(event, 'niche'),
        'content_type': _meta(event, 'content_type')});
  }

  Future<void> _markPublished(Map<String, dynamic> event) async {
    String platform = _meta(event, 'platform');
    if (platform == 'Uncategorised') platform = 'Other';
    final urlController = TextEditingController();
    final platforms = ['Instagram', 'TikTok', 'YouTube', 'Facebook', 'X',
      'LinkedIn', 'Website / Blog', 'Email', 'Podcast', 'Other'];
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) {
        String selected = platforms.contains(platform) ? platform : 'Other';
        return StatefulBuilder(builder: (context, setDialogState) => AlertDialog(
          title: const Text('Record publication'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('This records your confirmation. It does not publish the content or verify the external post.'),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: selected,
              decoration: const InputDecoration(labelText: 'Platform'),
              items: platforms.map((p) => DropdownMenuItem(value: p, child: Text(p))).toList(),
              onChanged: (v) { if (v != null) setDialogState(() => selected = v); },
            ),
            const SizedBox(height: 10),
            TextField(controller: urlController,
              decoration: const InputDecoration(labelText: 'Published URL (optional)')),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, {
              'platform': selected, 'url': urlController.text.trim()}),
              child: const Text('I published this')),
          ],
        ));
      });
    if (result == null) { urlController.dispose(); return; }
    await EventTrackingService().record('content_published',
      entityType: 'content', entityId: '${event['id']}',
      properties: {'platform': result['platform'], 'published_url': result['url'],
        'verification': 'user_self_reported',
        'niche': _meta(event, 'niche'),
        'content_type': _meta(event, 'content_type'),
        'content_lineage_id': _meta(event, 'content_lineage_id')});
    await ContentEngagementService().record(
      contentId: '${event['id']}', action: 'published_self_reported',
      metadata: result);
    urlController.dispose();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Publication activity recorded.')));
  }

  Widget _card(BuildContext context, Map<String, dynamic> event) {
    return _ContentCard(
                    event: event,
                    onCopy: () async {
                      await Clipboard.setData(ClipboardData(text: '${event['generated_text'] ?? ''}'));
                      await ContentEngagementService().record(
                        contentId: '${event['id']}', action: 'copied_from_studio');
                      await EventTrackingService().record('studio_content_copied',
                        entityType: 'content', entityId: '${event['id']}',
                        properties: {'niche': _meta(event, 'niche'),
                          'content_type': _meta(event, 'content_type'),
                          'content_lineage_id': _meta(event, 'content_lineage_id')});
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Content copied to clipboard.')),
                      );
                    },
                    onDownload: () async {
                      final path = await ContentDownloadService().saveTextContent(
                        id: '${event['id']}',
                        title: '${event['prompt'] ?? 'empire_content'}',
                        content: '${event['generated_text'] ?? ''}',
                      );
                      if (!context.mounted) return;
                      if (path == null) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Download cancelled.')),
                        );
                        return;
                      }
                      await ContentEngagementService().record(
                        contentId: '${event['id']}', action: 'downloaded_to_device',
                        metadata: {'path': path});
                      await EventTrackingService().record('studio_content_downloaded',
                        entityType: 'content', entityId: '${event['id']}',
                        properties: {'destination': 'user_selected_device_location',
                          'niche': _meta(event, 'niche'),
                          'content_type': _meta(event, 'content_type'),
                          'content_lineage_id': _meta(event, 'content_lineage_id')});
                                            ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Downloaded to your device: $path')),
                      );
                    },
      onDelete: () => _delete(event),
      onPublished: () => _markPublished(event),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Content Studio', style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            tooltip: 'Refresh library',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _events,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return _MessageState(
              icon: Icons.cloud_off_outlined,
              title: 'Could not load your studio',
              message: 'Your local content library could not be opened. Try refreshing.',
              action: TextButton(onPressed: _refresh, child: const Text('Try again')),
            );
          }

          final events = snapshot.data ?? [];
          final all = _latestContent(events);
          final items = _filtered(events);
          final savedCount = all.where((e) => e['action'] == 'accepted').length;
          final draftCount = all.where((e) => e['action'] == 'generated').length;

          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF25165D), Color(0xFF6845D5)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.auto_awesome_mosaic_rounded, color: Colors.white),
                          SizedBox(width: 9),
                          Text('YOUR CONTENT LIBRARY',
                            style: TextStyle(color: Colors.white, fontSize: 11,
                              letterSpacing: 1.2, fontWeight: FontWeight.w800)),
                        ],
                      ),
                      const SizedBox(height: 16),
                      const Text('Ideas become\\nassets here.',
                        style: TextStyle(color: Colors.white, fontSize: 27,
                          height: 1.12, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 8),
                      Text('Every generated draft and saved piece, gathered in one workspace.',
                        style: TextStyle(color: Colors.white.withOpacity(.78), height: 1.4)),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          _Metric(label: 'Saved', value: '$savedCount', icon: Icons.bookmark_rounded),
                          const SizedBox(width: 10),
                          _Metric(label: 'Drafts', value: '$draftCount', icon: Icons.edit_note_rounded),
                          const SizedBox(width: 10),
                          _Metric(label: 'Total', value: '${all.length}', icon: Icons.layers_rounded),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Text('Your content', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                    const Spacer(),
                    Text('${items.length} items', style: theme.textTheme.labelMedium?.copyWith(color: colors.onSurfaceVariant)),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _searchController,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (q) => _submitSearch(q, all),
                  onChanged: (q) => setState(() => _searchQuery = q),
                  decoration: InputDecoration(
                    hintText: 'Search your drafts, topics and niches',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _searchController.text.isEmpty ? null : IconButton(
                      tooltip: 'Clear search',
                      onPressed: () => setState(() {
                        _searchController.clear();
                        _searchQuery = '';
                      }),
                      icon: const Icon(Icons.close_rounded)),
                  ),
                ),
                const SizedBox(height: 12),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'All', label: Text('All')),
                    ButtonSegment(value: 'Saved', label: Text('Saved')),
                    ButtonSegment(value: 'Drafts', label: Text('Drafts')),
                  ],
                  selected: {_filter},
                  onSelectionChanged: (selection) => setState(() => _filter = selection.first),
                  showSelectedIcon: false,
                ),
                const SizedBox(height: 14),
                if (items.isEmpty)
                  _MessageState(
                    icon: Icons.note_add_outlined,
                    title: _filter == 'All' ? 'Your studio is ready' : 'Nothing here yet',
                    message: _filter == 'All'
                        ? 'Create your first piece from Home. Your content will appear here when writing history is enabled.'
                        : 'Content matching this filter will appear here after you generate or save it.',
                  )
                else
                  GridView.extent(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: EdgeInsets.zero,
                    maxCrossAxisExtent: 220,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    children: _groupBy(items, 'niche').entries.map((g) => _NicheTile(
                      name: g.key,
                      count: g.value.length,
                      types: _groupBy(g.value, 'content_type').length,
                      onTap: () async {
                        await EventTrackingService().record('studio_niche_opened',
                          entityType: 'niche', entityId: g.key,
                          properties: {'niche': g.key, 'item_count': g.value.length});
                        if (_searchQuery.trim().isNotEmpty) {
                          await EventTrackingService().record('search_result_selected',
                            entityType: 'studio_niche', entityId: g.key,
                            properties: {'query_text': _searchQuery, 'result_type': 'niche'});
                        }
                        if (!context.mounted) return;
                        Navigator.push(context, MaterialPageRoute(builder: (_) => _nichePage(g.key)));
                      },
                    )).toList(),
                  ),
                const SizedBox(height: 8),
                Text(
                  'Your library is stored locally on this device. Manage writing-history consent in Settings.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  const _Metric({required this.label, required this.value, required this.icon});

  @override
  Widget build(BuildContext context) => Expanded(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(.13),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(.12)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: Colors.white.withOpacity(.85), size: 17),
        const SizedBox(height: 7),
        Text(value, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 20)),
        Text(label, style: TextStyle(color: Colors.white.withOpacity(.75), fontSize: 11)),
      ]),
    ),
  );
}

class _ContentCard extends StatelessWidget {
  final Map<String, dynamic> event;
  final VoidCallback onCopy;
  final VoidCallback onDownload;
  final VoidCallback onDelete;
  final VoidCallback onPublished;
  const _ContentCard({required this.event, required this.onCopy, required this.onDownload,
    required this.onDelete, required this.onPublished});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final action = '${event['action'] ?? 'generated'}';
    final saved = action == 'accepted';
    final date = DateTime.tryParse('${event['created_at'] ?? ''}');
    final dateLabel = date == null
        ? 'Recently'
        : '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
    final prompt = '${event['prompt'] ?? 'Untitled content'}';
    final content = '${event['generated_text'] ?? ''}';

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(19),
        side: BorderSide(color: theme.colorScheme.outlineVariant.withOpacity(.7)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 38, height: 38,
              decoration: BoxDecoration(
                color: saved ? const Color(0xFFE8F6EF) : const Color(0xFFF0EBFF),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(saved ? Icons.bookmark_rounded : Icons.edit_note_rounded,
                color: saved ? const Color(0xFF238354) : const Color(0xFF6845D5)),
            ),
            const SizedBox(width: 11),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(saved ? 'Saved content' : 'Generated draft',
                style: const TextStyle(fontWeight: FontWeight.w800)),
              Text(dateLabel, style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant)),
            ])),
            IconButton(onPressed: onCopy, tooltip: 'Copy content',
              icon: const Icon(Icons.copy_rounded, size: 19)),
            IconButton(onPressed: saved ? onDownload : null, tooltip: 'Download saved content to device',
              icon: const Icon(Icons.download_rounded, size: 20)),
            PopupMenuButton<String>(
              tooltip: 'More content actions',
              onSelected: (value) {
                if (value == 'published') onPublished();
                if (value == 'delete') onDelete();
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'published', child: ListTile(
                  dense: true, leading: Icon(Icons.campaign_outlined),
                  title: Text('Record as published'))),
                PopupMenuItem(value: 'delete', child: ListTile(
                  dense: true, leading: Icon(Icons.delete_outline_rounded),
                  title: Text('Delete permanently'))),
              ],
            ),
          ]),
          const SizedBox(height: 13),
          Text(prompt, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 7),
          Text(content, maxLines: 4, overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(height: 1.45,
              color: theme.colorScheme.onSurfaceVariant)),
          if ((event['downloaded'] ?? 0) == 1)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(children: const [
                Icon(Icons.download_done_rounded, size: 15, color: Color(0xFF238354)),
                SizedBox(width: 5),
                Text('DOWNLOADED TO DEVICE', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFF238354))),
              ]),
            ),
          if (event['metadata'] != null)
            Builder(builder: (context) {
              try {
                final meta = jsonDecode('${event['metadata']}') as Map<String, dynamic>;
                final details = [
                  if ('${meta['niche'] ?? ''}'.isNotEmpty) 'Niche: ${meta['niche']}',
                  if ('${meta['platform'] ?? ''}'.isNotEmpty) 'Platform: ${meta['platform']}',
                  if ('${meta['content_type'] ?? ''}'.isNotEmpty) 'Type: ${meta['content_type']}',
                  if ('${meta['content_objective'] ?? ''}'.isNotEmpty) 'Goal: ${meta['content_objective']}',
                ];
                return Padding(padding: const EdgeInsets.only(top: 8), child: Text(details.join('  •  '), style: theme.textTheme.labelSmall));
              } catch (_) { return const SizedBox.shrink(); }
            }),
          const SizedBox(height: 12),
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: saved ? const Color(0xFFE8F6EF) : theme.colorScheme.surfaceVariant,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(saved ? 'SAVED' : 'DRAFT',
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800,
                  letterSpacing: .7,
                  color: saved ? const Color(0xFF238354) : theme.colorScheme.onSurfaceVariant)),
            ),
            const Spacer(),
            Text('${content.length} characters',
              style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ]),
        ]),
      ),
    );
  }
}

class _MessageState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;
  const _MessageState({required this.icon, required this.title, required this.message, this.action});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 38, horizontal: 18),
    child: Column(children: [
      Container(
        width: 72, height: 72,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceVariant,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 32, color: const Color(0xFF7957D5)),
      ),
      const SizedBox(height: 16),
      Text(title, textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 7),
      Text(message, textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant, height: 1.4)),
      if (action != null) ...[const SizedBox(height: 8), action!],
    ]),
  );
}

class _NicheTile extends StatelessWidget {
  final String name;
  final int count, types;
  final VoidCallback onTap;
  const _NicheTile({required this.name, required this.count, required this.types, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final hue = (name.toLowerCase().hashCode % 360).toDouble();
    return Material(
      borderRadius: BorderRadius.circular(22),
      clipBehavior: Clip.antiAlias,
      color: HSLColor.fromAHSL(1, hue, .45, .36).toColor(),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Icon(Icons.folder_rounded, color: Colors.white, size: 30),
            const Spacer(),
            Text(name, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text('$count item(s) • $types type(s)', style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}
