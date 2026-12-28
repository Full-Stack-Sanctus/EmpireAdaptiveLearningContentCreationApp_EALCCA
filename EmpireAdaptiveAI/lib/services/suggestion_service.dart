import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'generation_history_service.dart';
import 'event_tracking_service.dart';
import 'package:uuid/uuid.dart';

class Suggestion {
  final String id, code, title, niche, topic, type;
  String? impressionId;
  String? selectionId;
  Suggestion(this.id, this.code, this.title, this.niche, this.topic, this.type);
}

/// On-device suggestions, ranked by the user's saved niches and past reactions.
class SuggestionService {
  static const _key = 'suggestion_events_v1';
  static const _idsKey = 'suggestion_definition_ids_v1';
  static const _ideas = [
    ['mistakes', '5 common mistakes in {n}', 'Carousel'],
    ['beginner', 'A beginner’s guide to {n}', 'Thread'],
    ['myth', 'One {n} myth, debunked', 'Social media post'],
    ['story', 'A lesson I learned in {n}', 'Caption'],
    ['howto', 'A 60-second {n} how-to', 'Video script'],
    ['faq', 'Answer the top question about {n}', 'Newsletter'],
  ];

  Future<List<Map<String, dynamic>>> getAll() async {
    final prefs = await SharedPreferences.getInstance();
    final legacy = (prefs.getStringList(_key) ?? [])
        .map((e) => Map<String, dynamic>.from(jsonDecode(e) as Map)).toList();
    final actionByEvent = {
      'suggestion_shown': 'shown',
      'suggestion_selected': 'selected',
      'suggestion_liked': 'liked',
      'suggestion_dismissed': 'dismissed',
      'suggestion_used': 'used',
      'suggestion_generation_saved': 'saved',
      'suggestion_generation_discarded': 'discarded',
    };
    final tracked = <Map<String, dynamic>>[];
    for (final event in await EventTrackingService().getAll()) {
      final properties = jsonDecode('${event['properties']}') as Map<String, dynamic>;
      final suggestionCode = '${properties['suggestion_code'] ?? ''}';
      final action = actionByEvent['${event['event_name']}'];
      if (suggestionCode.isEmpty || action == null) continue;
      tracked.add({'suggestion_code': suggestionCode, 'action': action,
        'timestamp': event['occurred_at']});
    }
    return [...legacy, ...tracked];
  }

  Future<void> record(Suggestion s, String action, {
    String? impressionId, String? selectionId, String? generationId,
    String? abandonmentReason,
  }) async {
    final eventName = switch (action) {
      'impression' => 'suggestion_shown',
      'selected' => 'suggestion_selected',
      'liked' => 'suggestion_liked',
      'dismissed' => 'suggestion_dismissed',
      'used' => 'suggestion_used',
      'saved' => 'suggestion_generation_saved',
      'discarded' => 'suggestion_generation_discarded',
      _ => 'suggestion_$action',
    };
    await EventTrackingService().record(eventName,
      entityType: 'suggestion', entityId: s.id, suggestionId: s.id,
      impressionId: impressionId ?? s.impressionId,
      selectionId: selectionId ?? s.selectionId, generationId: generationId,
      properties: {'suggestion_code': s.code, 'title': s.title, 'niche': s.niche,
        'content_type': s.type, if (abandonmentReason != null) 'abandonment_reason': abandonmentReason});

    final prefs = await SharedPreferences.getInstance();
    if (action == 'impression') return;
    if (!(prefs.getBool('consent_writing_history') ?? false) ||
        (prefs.getBool('consent_analytics') ?? false)) return;
    await prefs.setStringList(_key, [...prefs.getStringList(_key) ?? [], jsonEncode({
      'suggestion_id': s.id, 'title': s.title, 'niche': s.niche, 'type': s.type,
      'action': action, 'timestamp': DateTime.now().toIso8601String(),
    })]);
  }

  Future<List<Suggestion>> suggest() async {
    final niches = <String, int>{};
    for (final e in await GenerationHistoryService().getAcceptedTexts()) {
      try {
        final n = '${(jsonDecode('${e['metadata']}') as Map)['niche'] ?? ''}'.trim();
        if (n.isNotEmpty) niches[n] = (niches[n] ?? 0) + 1;
      } catch (_) {}
    }
    final top = niches.keys.toList()..sort((a, b) => niches[b]!.compareTo(niches[a]!));
    if (top.isEmpty) top.addAll(['your field', 'technology', 'small business']);
    final events = await getAll();
    final dismissed = events.where((e) => e['action'] == 'dismissed').map((e) => e['suggestion_code']).toSet();
    int score(String idea) => events.where((e) => '${e['suggestion_code']}'.startsWith('$idea|')).fold(0,
        (t, e) => t + (const {'liked': 2, 'used': 1, 'saved': 3, 'dismissed': -2, 'discarded': -1}[e['action']] ?? 0));
    final ideas = [..._ideas]..sort((a, b) => score(b[0]).compareTo(score(a[0])));
    final out = <Suggestion>[];
    final prefs = await SharedPreferences.getInstance();
    final storedIds = Map<String, String>.from(
      jsonDecode(prefs.getString(_idsKey) ?? '{}') as Map);
    for (var i = 0; i < ideas.length * 3 && out.length < 6; i++) {
      final idea = ideas[i % ideas.length];
      final niche = top[(i + i ~/ ideas.length) % top.length];
      final code = '${idea[0]}|$niche';
      if (dismissed.contains(code) || out.any((s) => s.code == code)) continue;
      final id = storedIds.putIfAbsent(code, () => const Uuid().v4());
      final title = idea[1].replaceAll('{n}', niche);
      out.add(Suggestion(id, code, title, niche == 'your field' ? '' : niche, title, idea[2]));
    }
    return out;
  }
  
  String newImpressionId() => const Uuid().v4();

  Future<void> wipe() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }

}
