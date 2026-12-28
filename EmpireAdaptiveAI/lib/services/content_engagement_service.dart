import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

class ContentEngagementService {
  static const _key = 'content_engagement_events_v1';
  final _uuid = const Uuid();

  Future<void> record({
    required String contentId,
    required String action,
    Map<String, dynamic>? metadata,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final events = prefs.getStringList(_key) ?? [];
    events.add(jsonEncode({
      'id': _uuid.v4(),
      'content_id': contentId,
      'action': action,
      'timestamp': DateTime.now().toIso8601String(),
      'app_context': 'EmpireAdaptiveAI Content Studio',
      'metadata': metadata ?? {},
    }));
    await prefs.setStringList(_key, events);
  }

  Future<List<Map<String, dynamic>>> getAll() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_key) ?? [])
      .map((e) => Map<String, dynamic>.from(jsonDecode(e) as Map))
      .toList();
  }

  Future<void> wipe() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}
