import 'package:flutter/material.dart';

import '../services/style_profile_service.dart';

/// Transparency screen: shows the user exactly what the app has learned
/// about them so far. Nothing here is hidden from the user who generated it.
class StyleProfileScreen extends StatefulWidget {
  const StyleProfileScreen({super.key});

  @override
  State<StyleProfileScreen> createState() => _StyleProfileScreenState();
}

class _StyleProfileScreenState extends State<StyleProfileScreen> {
  final _styleProfile = StyleProfileService();

  Map<String, dynamic>? _profile;

  @override
  void initState() {
    super.initState();
    _load();
  }


  Future<void> _load() async {
    final profile = await _styleProfile.getProfile(); // match your StyleProfileService method name
    if (!mounted) return;
    setState(() {
      _profile = profile;
    });
  }


  @override
  Widget build(BuildContext context) {
    final p = _profile;
    return Scaffold(
      appBar: AppBar(title: const Text('Your style profile')),
      body: p == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _statCard('Samples learned from', '${p['sample_count']}'),
                  _statCard('Avg. sentence length',
                      '${(p['avg_sentence_length'] as num).toStringAsFixed(1)} words'),
                  _statCard('Avg. word length',
                      '${(p['avg_word_length'] as num).toStringAsFixed(1)} chars'),
                  _statCard('Uses emoji', (p['uses_emoji'] as bool) ? 'Yes' : 'Not yet seen'),
                  _statCard('Uses questions as hooks',
                      (p['uses_questions'] as bool) ? 'Yes' : 'Not yet seen'),
                ],
              ),
            ),
    );
  }

  Widget _statCard(String label, String value) {
    return Card(
      child: ListTile(
        title: Text(label),
        trailing: Text(value, style: const TextStyle(fontWeight: FontWeight.bold)),
      ),
    );
  }
}
