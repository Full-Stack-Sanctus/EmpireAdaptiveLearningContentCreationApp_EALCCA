import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Builds a lightweight, human-readable style profile from text the user
/// has explicitly kept ("Keep & learn from this"). This is the piece that
/// gets injected into future generation prompts for personalization.
///
/// Deliberately simple heuristics here (sentence length, punctuation,
/// emoji use) rather than a full model - this is the "prompt conditioning"
/// approach described as the fast, stable option. Swap in a local LoRA
/// adapter fine-tune later if you want true weight-level personalization.
class StyleProfileService {
  static const _prefsKey = 'style_profile_v1';

  Future<Map<String, dynamic>> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null) {
      return {
        'sample_count': 0,
        'avg_sentence_length': 0.0,
        'uses_emoji': false,
        'uses_questions': false,
        'avg_word_length': 0.0,
      };
    }
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<void> _save(Map<String, dynamic> profile) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(profile));
  }

  Future<void> updateFromText(String text) async {
    final profile = await _load();
    final sentences =
        text.split(RegExp(r'[.!?]+')).where((s) => s.trim().isNotEmpty).toList();
    final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

    final avgSentenceLen = sentences.isEmpty
        ? 0.0
        : words.length / sentences.length;
    final avgWordLen = words.isEmpty
        ? 0.0
        : words.map((w) => w.length).reduce((a, b) => a + b) / words.length;
    final usesEmoji = RegExp(
            r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]',
            unicode: true)
        .hasMatch(text);
    final usesQuestions = text.contains('?');

    final n = (profile['sample_count'] as int);
    final newN = n + 1;

    profile['avg_sentence_length'] =
        ((profile['avg_sentence_length'] as num) * n + avgSentenceLen) / newN;
    profile['avg_word_length'] =
        ((profile['avg_word_length'] as num) * n + avgWordLen) / newN;
    profile['uses_emoji'] = (profile['uses_emoji'] as bool) || usesEmoji;
    profile['uses_questions'] = (profile['uses_questions'] as bool) || usesQuestions;
    profile['sample_count'] = newN;

    await _save(profile);
  }

  Future<Map<String, dynamic>> getProfile() => _load();

  /// A short string meant to be dropped into the generation prompt.
  Future<String> getStyleSummaryForPrompt() async {
    final p = await _load();
    if ((p['sample_count'] as int) == 0) return '';
    final sentenceLen = (p['avg_sentence_length'] as num).toStringAsFixed(1);
    final tone = (p['uses_emoji'] as bool) ? 'casual, uses emoji' : 'plain text';
    final questions = (p['uses_questions'] as bool) ? ', often uses questions' : '';
    return 'avg $sentenceLen words/sentence, $tone$questions';
  }

  Future<void> wipe() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
  }
}
