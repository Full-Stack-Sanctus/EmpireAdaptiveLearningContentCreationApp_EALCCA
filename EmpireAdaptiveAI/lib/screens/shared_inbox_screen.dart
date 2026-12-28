import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/shared_inbox_service.dart';
import '../services/training_data_service.dart';
import 'package:provider/provider.dart';
import '../services/app_state.dart';

class SharedInboxScreen extends StatefulWidget {
  final bool autoCategorizeFirst;
  const SharedInboxScreen({super.key, this.autoCategorizeFirst = false});
  @override
  State<SharedInboxScreen> createState() => _SharedInboxScreenState();
}

class _SharedInboxScreenState extends State<SharedInboxScreen> {
  final _service = SharedInboxService();
  late Future<List<Map<String, dynamic>>> _items;
  bool _autoPrompted = false;
  static const _categories = [
    'Business', 'Technology', 'Education', 'Marketing', 'Personal brand',
    'Content inspiration', 'Research', 'Tutorial', 'Competitor reference',
    'Other',
  ];

  @override
  void initState() { super.initState(); _items = _service.getAll(); }
  Future<void> _refresh() async { setState(() => _items = _service.getAll()); await _items; }

  Future<void> _categorize(Map<String, dynamic> item) async {
    String? category = item['category'] as String?;
    String topic = '${item['topic'] ?? ''}';
    final topicController = TextEditingController(text: topic);
    await showDialog<void>(context: context, barrierDismissible: false, builder: (dialogContext) =>
      PopScope(canPop: false, child: StatefulBuilder(builder: (context, setDialogState) => AlertDialog(
        title: const Text('Categorize this research'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Choose a category before this reference can be used in content generation.'),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            value: category,
            decoration: const InputDecoration(labelText: 'Required category'),
            items: _categories.map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
            onChanged: (v) => setDialogState(() => category = v),
          ),
          const SizedBox(height: 10),
          TextField(controller: topicController,
            decoration: const InputDecoration(labelText: 'Topic (optional)')),
        ]),
        actions: [
          TextButton(onPressed: () async {
            await _service.delete('${item['id']}');
            if (dialogContext.mounted) Navigator.pop(dialogContext);
            await _refresh();
            if (widget.autoCategorizeFirst && mounted) {
              final remaining = await _service.getAll();
              final next = remaining.where((row) => row['archived'] != true &&
                '${row['category'] ?? ''}'.trim().isEmpty).toList();
              if (next.isNotEmpty) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _categorize(next.first);
                });
              }
            }
          }, child: const Text('Delete item')),
          FilledButton(
            onPressed: category == null ? null : () async {
              await _service.updateItem('${item['id']}',
                {'category': category, 'topic': topicController.text.trim()},
                eventAction: 'categorized');
              if (dialogContext.mounted) Navigator.pop(dialogContext);
              await _refresh();
              if (widget.autoCategorizeFirst && mounted) {
                final remaining = await _service.getAll();
                final next = remaining.where((row) => row['archived'] != true &&
                  '${row['category'] ?? ''}'.trim().isEmpty).toList();
                if (next.isNotEmpty) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _categorize(next.first);
                  });
                }
              }
            },
            child: const Text('Save category'),
          ),
        ],
      ))));
    topicController.dispose();
  }

  Future<void> _addNote(Map<String, dynamic> item) async {
    final controller = TextEditingController(text: '${item['note'] ?? ''}');
    await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Research note'),
      content: TextField(controller: controller, maxLines: 4,
        decoration: const InputDecoration(hintText: 'Why is this useful? What should the generator know?')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(onPressed: () async {
          await _service.updateItem('${item['id']}', {'note': controller.text.trim()},
            eventAction: 'note_added');
          if (dialogContext.mounted) Navigator.pop(dialogContext);
          await _refresh();
        }, child: const Text('Save note')),
      ],
    ));
    controller.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final canPromote = context.watch<AppState>().consentTrainingData;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Research inbox', style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [IconButton(onPressed: _refresh, icon: const Icon(Icons.refresh_rounded))],
      ),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _items,
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final items = snap.data!;
          final active = items.where((i) => i['archived'] != true).toList();
          final uncategorizedItems = active.where((i) => '${i['category'] ?? ''}'.isEmpty).toList();
          final uncategorized = uncategorizedItems.length;
          if (widget.autoCategorizeFirst && !_autoPrompted && uncategorizedItems.isNotEmpty) {
            _autoPrompted = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _categorize(uncategorizedItems.first);
            });
          }
          if (items.isEmpty) return Center(child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.inbox_rounded, size: 58, color: colors.primary),
              const SizedBox(height: 14),
              Text('Your research starts here', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text('Share a link, note or file from another app into EmpireAdaptiveAI. Categorize every item before using it in a generation.'),
            ]),
          ));
          return RefreshIndicator(onRefresh: _refresh, child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [Color(0xFF21164E), Color(0xFF7654D8)]),
                  borderRadius: BorderRadius.circular(24)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('YOUR RESEARCH LIBRARY', style: TextStyle(color: Colors.white70, letterSpacing: 1.1, fontSize: 11, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  const Text('Collect. Contextualize. Create.', style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Text('${active.length} active references  •  ${uncategorized} need categorization',
                    style: const TextStyle(color: Colors.white70)),
                  const SizedBox(height: 12),
                  const Text('Only items you deliberately share appear here. URLs remain references; the app does not scrape private social media content.',
                    style: TextStyle(color: Colors.white70, height: 1.4)),
                ]),
              ),
              const SizedBox(height: 16),
              ...active.map((item) {
                final payload = '${item['payload'] ?? ''}';
                final path = item['local_path'] as String?;
                final exists = path != null && File(path).existsSync();
                final categorized = '${item['category'] ?? ''}'.trim().isNotEmpty;
                final bookmarked = item['bookmarked'] == true;
                final wasPromoted = (item['engagement_events'] as List? ?? []).any((e) =>
                  e is Map && e['action'] == 'promoted_to_training_dataset');
                return Card(
                  margin: const EdgeInsets.only(bottom: 14),
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20),
                    side: BorderSide(color: colors.outlineVariant.withOpacity(.65))),
                  child: Padding(padding: const EdgeInsets.all(16), child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Container(width: 42, height: 42,
                          decoration: BoxDecoration(color: colors.primaryContainer, borderRadius: BorderRadius.circular(13)),
                          child: Icon(item['kind'] == 'link' ? Icons.link_rounded :
                            item['kind'] == 'media_file' ? Icons.perm_media_rounded : Icons.notes_rounded,
                            color: colors.onPrimaryContainer)),
                        const SizedBox(width: 10),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${item['file_name'] ?? item['kind']}'.toUpperCase(),
                            style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: .5)),
                          Text('Received ${'${item['received_at']}'.split('T').first}',
                            style: Theme.of(context).textTheme.labelSmall),
                        ])),
                        IconButton(tooltip: bookmarked ? 'Remove bookmark' : 'Bookmark',
                          onPressed: () async {
                            await _service.recordEngagement('${item['id']}', bookmarked ? 'unbookmarked' : 'bookmarked');
                            await _refresh();
                          }, icon: Icon(bookmarked ? Icons.bookmark_rounded : Icons.bookmark_border_rounded)),
                      ]),
                      const SizedBox(height: 12),
                      Text(payload, maxLines: 4, overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium),
                      if (exists) Padding(padding: const EdgeInsets.only(top: 8),
                        child: Text('Stored attachment: ${item['file_name'] ?? path}',
                          style: Theme.of(context).textTheme.labelMedium)),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: categorized ? colors.surfaceContainerHighest : colors.errorContainer.withOpacity(.55),
                          borderRadius: BorderRadius.circular(14)),
                        child: Row(children: [
                          Icon(categorized ? Icons.sell_outlined : Icons.warning_amber_rounded,
                            color: categorized ? colors.onSurfaceVariant : colors.error),
                          const SizedBox(width: 9),
                          Expanded(child: Text(categorized ? '${item['category']}${'${item['topic'] ?? ''}'.isNotEmpty ? ' • ${item['topic']}' : ''}' : 'Categorization required before generation',
                            style: TextStyle(fontWeight: FontWeight.w700,
                              color: categorized ? colors.onSurface : colors.error))),
                          TextButton(onPressed: () => _categorize(item),
                            child: Text(categorized ? 'Edit' : 'Categorize')),
                        ]),
                      ),
                      if ('${item['note'] ?? ''}'.isNotEmpty) Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text('Note: ${item['note']}', style: Theme.of(context).textTheme.bodySmall)),
                      const SizedBox(height: 10),
                      Wrap(spacing: 6, runSpacing: 4, children: [
                        if (item['kind'] == 'link')
                          OutlinedButton.icon(
                            onPressed: categorized ? () async {
                              final uri = Uri.tryParse(payload);
                              if (uri != null && await launchUrl(uri, mode: LaunchMode.externalApplication)) {
                                await _service.recordEngagement('${item['id']}', 'opened');
                                await _refresh();
                              }
                            } : null,
                            icon: const Icon(Icons.open_in_new_rounded), label: const Text('Open link'),
                          ),
                        OutlinedButton.icon(
                          onPressed: categorized ? () async {
                            await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
                              title: Text('${item['file_name'] ?? item['category']}'),
                              content: SingleChildScrollView(child: SelectableText(payload)),
                              actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
                            ));
                            await _service.recordEngagement('${item['id']}', 'opened');
                            await _refresh();
                          } : null,
                          icon: const Icon(Icons.visibility_outlined), label: const Text('View'),
                        ),
                        OutlinedButton.icon(
                          onPressed: categorized ? () async {
                            await Clipboard.setData(ClipboardData(text: payload));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Reference copied.')));
                          } : null,
                          icon: const Icon(Icons.copy_rounded), label: const Text('Copy'),
                        ),
                        OutlinedButton.icon(onPressed: () => _addNote(item),
                          icon: const Icon(Icons.edit_note_rounded), label: const Text('Add note')),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final rating = await showDialog<int>(context: context, builder: (ctx) =>
                              SimpleDialog(title: const Text('Rate relevance'),
                                children: [1,2,3,4,5].map((v) => SimpleDialogOption(
                                  onPressed: () => Navigator.pop(ctx, v),
                                  child: Text('$v / 5  ${v <= 2 ? 'Low' : v == 3 ? 'Useful' : 'High'}'),
                                )).toList()));
                            if (rating != null) {
                              await _service.updateItem('${item['id']}', {'rating': rating}, eventAction: 'rated');
                              await _refresh();
                            }
                          },
                          icon: const Icon(Icons.star_outline_rounded), label: Text('${item['rating'] ?? 'Rate'}')),
                        if (item['kind'] == 'text' && canPromote && !wasPromoted)
                          OutlinedButton.icon(onPressed: categorized ? () async {
                            await TrainingDataService().addSample(
                              content: payload, source: 'research_inbox_user_promoted',
                              metadata: {'inbox_item_id': item['id'], 'category': item['category']},
                              label: 'possible_candidate');
                            await _service.recordEngagement('${item['id']}', 'promoted_to_training_dataset');
                            await _refresh();
                          } : null, icon: const Icon(Icons.dataset_outlined), label: const Text('Consider for model improvement')),
                        TextButton.icon(onPressed: () async {
                          await _service.recordEngagement('${item['id']}', 'archived');
                          await _refresh();
                        }, icon: const Icon(Icons.archive_outlined), label: const Text('Archive')),
                        IconButton(onPressed: () async {
                          await _service.delete('${item['id']}');
                          await _refresh();
                        }, icon: const Icon(Icons.delete_outline_rounded)),
                      ]),
                    ],
                  )),
                );
              }),
              if (items.any((i) => i['archived'] == true)) ...[
                const SizedBox(height: 12),
                Text('Archived references are retained locally and excluded from generation.'),
              ],
            ],
          ));
        },
      ),
    );
  }
}
