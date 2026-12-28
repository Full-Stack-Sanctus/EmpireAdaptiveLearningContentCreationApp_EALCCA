import 'package:flutter/material.dart';
import '../services/training_data_service.dart';

class TrainingDatasetScreen extends StatefulWidget {
  const TrainingDatasetScreen({super.key});
  @override
  State<TrainingDatasetScreen> createState() => _TrainingDatasetScreenState();
}

class _TrainingDatasetScreenState extends State<TrainingDatasetScreen> {
  final _service = TrainingDataService();
  late Future<List<Map<String, dynamic>>> _future;

  @override
  void initState() {
    super.initState();
    _future = _service.getAll();
  }

  Future<void> _refresh() async {
    setState(() => _future = _service.getAll());
    await _future;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Possible training data candidates')),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _future,
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final items = snapshot.data!;
          if (items.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.auto_awesome_rounded, size: 56, color: colors.primary),
                  const SizedBox(height: 14),
                  Text('No possible training data candidates yet',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  const Text('Only content covered by your separate model-improvement consent can appear here. These candidates do not affect live predictions.',
                    textAlign: TextAlign.center),
                ]),
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(colors: [Color(0xFF21164E), Color(0xFF7654D8)]),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('MODEL IMPROVEMENT',
                      style: TextStyle(color: Colors.white70, letterSpacing: 1.1, fontSize: 11, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Text('${items.length} possible candidates',
                      style: const TextStyle(color: Colors.white, fontSize: 23, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 8),
                    const Text('This candidate pool is separate from the dataset used for live prediction and personalization. Any future training pipeline must apply privacy, rights, provenance and quality checks.',
                      style: TextStyle(color: Colors.white70, height: 1.4)),
                  ]),
                ),
                const SizedBox(height: 14),
                ...items.map((item) => Card(
                  margin: const EdgeInsets.only(bottom: 12),
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                    side: BorderSide(color: colors.outlineVariant),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Text('${item['source']}',
                          style: const TextStyle(fontWeight: FontWeight.w800))),
                        IconButton(
                          tooltip: 'Delete candidate',
                          onPressed: () async {
                            await _service.delete('${item['id']}');
                            await _refresh();
                          },
                          icon: const Icon(Icons.delete_outline_rounded),
                        ),
                      ]),
                      Text('${item['created_at']}', style: Theme.of(context).textTheme.labelSmall),
                      const SizedBox(height: 8),
                      Text('${item['content']}', maxLines: 6, overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 10),
                      Wrap(spacing: 6, children: [
                        Chip(label: Text('${item['label']}')),
                        Chip(label: Text(item['cloud_sync_status'] == 'synced' ? 'Synced' : 'On device')),
                      ]),
                    ]),
                  ),
                )),
              ],
            ),
          );
        },
      ),
    );
  }
}
