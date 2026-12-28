import 'dart:async';
import 'package:flutter/material.dart';
import 'package:visibility_detector/visibility_detector.dart';
import '../services/suggestion_service.dart';

class SuggestionStrip extends StatefulWidget {
  final ValueChanged<Suggestion> onUse;
  const SuggestionStrip({super.key, required this.onUse});
  @override
  State<SuggestionStrip> createState() => _SuggestionStripState();
}

class _SuggestionStripState extends State<SuggestionStrip> {
  final _service = SuggestionService();
  final _liked = <String>{};
  final Map<String, Timer> _timers = {};
  final Set<String> _visibleExposureImpressed = {};
  List<Suggestion> _items = [];

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final items = await _service.suggest();
    if (mounted) setState(() => _items = items);
  }

  void _visibilityChanged(Suggestion suggestion, VisibilityInfo info) {
    final id = suggestion.id;
    if (info.visibleFraction >= 0.5) {
      if (!_visibleExposureImpressed.contains(id) && !_timers.containsKey(id)) {
        _timers[id] = Timer(const Duration(seconds: 1), () async {
          _timers.remove(id);
          if (!mounted) return;
          _visibleExposureImpressed.add(id);
          suggestion.impressionId = _service.newImpressionId();
          await _service.record(suggestion, 'impression',
            impressionId: suggestion.impressionId);
        });
      }
    } else {
      _timers.remove(id)?.cancel();
      _visibleExposureImpressed.remove(id);
      // The next exposure must receive a new impression ID. A selected copy
      // passed to the generation form keeps its own immutable linkage values.
      suggestion.impressionId = null;
    }
  }

  @override
  void dispose() {
    for (final timer in _timers.values) { timer.cancel(); }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text('Idea starters for your niche',
          style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800))),
        IconButton(tooltip: 'Refresh ideas', onPressed: _load,
          icon: const Icon(Icons.refresh_rounded)),
      ]),
      const SizedBox(height: 4),
      Text('Ranked from your saved niches and feedback. A video-script idea is a script, not a finished video.',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant)),
      const SizedBox(height: 10),
      SizedBox(height: 164, child: ListView.separated(
        scrollDirection: Axis.horizontal, itemCount: _items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (_, i) {
          final suggestion = _items[i];
          return VisibilityDetector(
            key: Key('suggestion-${suggestion.id}'),
            onVisibilityChanged: (info) => _visibilityChanged(suggestion, info),
            child: Container(
              width: 230, padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(20)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(suggestion.type.toUpperCase(),
                  style: Theme.of(context).textTheme.labelSmall),
                const SizedBox(height: 6),
                Expanded(child: Text(suggestion.title, maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700))),
                Row(children: [
                  FilledButton(onPressed: () async {
                    final impressionId = suggestion.impressionId ?? _service.newImpressionId();
                    if (suggestion.impressionId == null) {
                      suggestion.impressionId = impressionId;
                      await _service.record(suggestion, 'impression',
                        impressionId: impressionId);
                    }
                    final selectionId = _service.newImpressionId();
                    await _service.record(suggestion, 'selected',
                      impressionId: impressionId, selectionId: selectionId);
                    final selected = Suggestion(
                      suggestion.id, suggestion.code, suggestion.title,
                      suggestion.niche, suggestion.topic, suggestion.type,
                    )..impressionId = impressionId
                     ..selectionId = selectionId;
                    widget.onUse(selected);
                  }, child: const Text('Use')),
                  const Spacer(),
                  IconButton(tooltip: 'Like',
                    icon: Icon(_liked.contains(suggestion.id)
                      ? Icons.favorite : Icons.favorite_border),
                    onPressed: () {
                      if (_liked.add(suggestion.id)) {
                        _service.record(suggestion, 'liked');
                        setState(() {});
                      }
                    }),
                  IconButton(tooltip: 'Not interested',
                    icon: const Icon(Icons.close),
                    onPressed: () async {
                      await _service.record(suggestion, 'dismissed',
                        impressionId: suggestion.impressionId,
                        selectionId: suggestion.selectionId,
                        abandonmentReason: 'explicit_dismissal');
                      if (mounted) setState(() => _items.remove(suggestion));
                    }),
                ]),
              ]),
            ),
          );
        },
      )),
    ]);
  }
}
