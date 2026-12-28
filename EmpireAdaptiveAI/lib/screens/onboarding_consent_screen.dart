import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import 'home_screen.dart';

/// Shown before any optional data collection happens. User-selected content
/// sources remain disabled until the matching consent is explicitly granted.
class OnboardingConsentScreen extends StatefulWidget {
  const OnboardingConsentScreen({super.key});

  @override
  State<OnboardingConsentScreen> createState() =>
      _OnboardingConsentScreenState();
}

class _OnboardingConsentScreenState extends State<OnboardingConsentScreen> {
  bool _analytics = false;
  bool _writingHistory = false;
  bool _folderImport = false;
  bool _trainingData = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Welcome to EmpireAdaptiveAI',
                  style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 8),
              Text(
                'Before anything else: here is exactly what this app can learn from, '
                'and every item below is off until you turn it on.',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 24),
              Expanded(
                child: ListView(
                  children: [
                    _consentTile(
                      title: 'Product analytics and suggestion feedback',
                      subtitle: 'Record product events such as suggestion impressions, selections, generation outcomes and Studio actions. Analytics consent does not automatically authorize fine-tuning: model-training use requires the separate consent below. Prompts and draft text require writing-history consent too.',
                      value: _analytics,
                      onChanged: (v) => setState(() => _analytics = v),
                    ),
                    _consentTile(
                      title: 'Your writing inside this app',
                      subtitle:
                          'Drafts, edits, and which suggestions you accept or reject. '
                          'This helps build your local writing-style profile. If analytics is also enabled and you sign in, associated event history can sync securely to your account. This permission does not automatically authorize model training.',
                      value: _writingHistory,
                      onChanged: (v) => setState(() => _writingHistory = v),
                    ),
                    _consentTile(
                      title: 'Folders you choose to auto-import from',
                      subtitle:
                          'You pick one or more specific folders. New text files saved there are '
                          'imported automatically so you don\'t have to do it manually each time. '
                          'No other folders or files are ever touched.',
                      value: _folderImport,
                      onChanged: (v) => setState(() => _folderImport = v),
                    ),
                    _consentTile(
                      title: 'Model improvement and fine-tuning',
                      subtitle: 'Separately allow eligible content and interaction signals to be considered for model improvement/fine-tuning. This is independent of analytics, does not automatically train a model, and can be withdrawn. Never include private or third-party material unless you have rights to use it.',
                      value: _trainingData,
                      onChanged: (v) => setState(() => _trainingData = v),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Nothing here records calls, reads other apps\' content, or scans your '
                      'phone\'s files in general. You can turn any of this off, and reset everything '
                      'learned, at any time from Settings.',
                      style: TextStyle(fontStyle: FontStyle.italic, fontSize: 13),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () async {
                    final appState = context.read<AppState>();
                    await appState.setConsent('consent_analytics', _analytics);
                    await appState.setConsent(
                        'consent_writing_history', _writingHistory);
                    await appState.setConsent(
                        'consent_folder_import', _folderImport);
                    await appState.setConsent('consent_training_data', _trainingData);
                    await appState.completeOnboarding();
                    if (context.mounted) {
                      Navigator.of(context).pushReplacement(
                        MaterialPageRoute(builder: (_) => const HomeScreen()),
                      );
                    }
                  },
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12.0),
                    child: Text('Continue with these choices'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _consentTile({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: SwitchListTile(
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle),
        value: value,
        onChanged: onChanged,
      ),
    );
  }
}
