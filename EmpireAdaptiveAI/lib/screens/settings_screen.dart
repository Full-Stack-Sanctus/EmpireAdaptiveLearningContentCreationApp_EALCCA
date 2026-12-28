import 'package:flutter/material.dart';
import '../services/suggestion_service.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import '../services/generation_history_service.dart';
import '../services/style_profile_service.dart';
import '../services/folder_import_service.dart';
import '../services/data_audit_export_service.dart';
import '../services/import_reminder_service.dart';
import '../services/training_data_service.dart';
import '../services/shared_inbox_service.dart';
import '../services/file_engagement_service.dart';
import '../services/content_engagement_service.dart';
import '../services/event_tracking_service.dart';
import 'training_dataset_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  Future<void> _confirmWipe(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Reset everything?'),
        content: const Text(
            'This permanently deletes your style profile, generation history, shared inbox, '
            'training candidates, file-engagement records, suggestion activity, and imported-folder list from this device. '
            'This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete everything'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    await GenerationHistoryService().wipeAll();
    await StyleProfileService().wipe();
    await FolderImportService().forgetImportHistory();
    await TrainingDataService().wipe();
    await FileEngagementService().wipe();
    await ContentEngagementService().wipe();
    await EventTrackingService().wipe();
    await SuggestionService().wipe();
    // Shared inbox metadata and file references are removed on full reset.
    await SharedInboxService().wipe();
    await ImportReminderService().cancel();
    await context.read<AppState>().wipeAllLearnedData();

    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('All learned data deleted.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Data sources', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          SwitchListTile(
            title: const Text('Product analytics and suggestion feedback'),
            subtitle: const Text('Suggestion impressions/actions, Studio search and workflow events. Draft text and prompts require writing-history consent too.'),
            value: appState.consentAnalytics,
            onChanged: (v) => appState.setConsent('consent_analytics', v),
          ),
          SwitchListTile(
            title: const Text('Writing history (in-app)'),
            subtitle: const Text('Drafts, edits and accept/reject decisions. If analytics is also enabled and you sign in, event history containing writing revisions can sync to your account.'),
            value: appState.consentWritingHistory,
            onChanged: (v) => appState.setConsent('consent_writing_history', v),
          ),
          SwitchListTile(
            title: const Text('Folder auto-import'),
            subtitle: const Text('Manage folders under the Folders tab'),
            value: appState.consentFolderImport,
            onChanged: (v) => appState.setConsent('consent_folder_import', v),
          ),
          SwitchListTile(
            title: const Text('Share-sheet import'),
            subtitle: const Text(
                'Lets you share text in from other apps via the system Share menu, '
                'one item at a time - nothing is read unless you actively share it'),
            value: appState.consentShareImport,
            onChanged: (v) => appState.setConsent('consent_share_import', v),
          ),
          SwitchListTile(
            title: const Text('Model improvement and fine-tuning'),
            subtitle: const Text('Separately allow eligible content to become possible training data candidates. Candidates do not affect live predictions and must pass privacy, rights and quality checks before training.'),
            value: appState.consentTrainingData,
            onChanged: (v) => appState.setConsent('consent_training_data', v),
          ),
          SwitchListTile(
            title: const Text('Daily import reminder'),
            subtitle: const Text(
                'A local notification nudging you to share or import new data'),
            value: appState.consentImportReminders,
            onChanged: (v) => appState.setConsent('consent_import_reminders', v),
          ),
          ListTile(
            leading: const Icon(Icons.notifications_active_outlined),
            title: const Text('Send test notification'),
            subtitle: const Text('Check notification permission and device delivery settings'),
            onTap: () async {
              final reminders = ImportReminderService();
              final granted = await reminders.requestPermission();
              if (granted) {
                await reminders.showTestNotification();
                if (context.read<AppState>().consentImportReminders) {
                  await reminders.scheduleDaily();
                }
              }
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(granted
                  ? 'Test notification sent. If it does not appear, check device notification settings.'
                  : 'Notification permission was not granted.')),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.dataset_outlined),
            title: const Text('View possible training data candidates'),
            subtitle: const Text('Inspect, approve or exclude examples collected with consent'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TrainingDatasetScreen())),
          ),
          const Divider(height: 32),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Export', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          ListTile(
            leading: const Icon(Icons.file_download_outlined),
            title: const Text('Export data audit (.txt)'),
            subtitle: const Text(
                'Writes one text file listing everything this app has stored'),
            onTap: () async {
              final path = await DataAuditExportService().exportAudit();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Saved to:\n$path')),
              );
            },
          ),
          const Divider(height: 32),
          ListTile(
            leading: const Icon(Icons.delete_forever, color: Colors.red),
            title: const Text('Reset everything', style: TextStyle(color: Colors.red)),
            subtitle: const Text('Deletes all local data and learned style'),
            onTap: () => _confirmWipe(context),
          ),
        ],
      ),
    );
  }
}
