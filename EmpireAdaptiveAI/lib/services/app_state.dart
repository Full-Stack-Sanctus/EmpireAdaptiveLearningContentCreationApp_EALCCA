import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'google_auth_service.dart';
import 'event_tracking_service.dart';
import 'training_data_service.dart';
import 'file_storage_service.dart';

/// Central, explicit record of what the user has consented to.
/// Every data source in this app is gated behind one of these flags,
/// each of which is only ever set to true from a visible, user-initiated
/// toggle or permission dialog - never silently.
class AppState extends ChangeNotifier {
  bool consentAnalytics = false; // suggestion, search and workflow event telemetry
  bool consentWritingHistory = false; // drafts/edits made inside this app
  bool consentFolderImport = false; // explicitly chosen folders only
  bool consentShareImport = false; // text the user shares in via OS share sheet
  bool consentImportReminders = false;
  bool consentTrainingData = false; // separate model-improvement consent

  List<String> importedFolderPaths = [];

  Future<void> loadFromPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    consentAnalytics = prefs.getBool('consent_analytics') ?? false;
    consentWritingHistory = prefs.getBool('consent_writing_history') ?? false;
    consentFolderImport = prefs.getBool('consent_folder_import') ?? false;
    consentShareImport = prefs.getBool('consent_share_import') ?? false;
    consentImportReminders = prefs.getBool('consent_import_reminders') ?? false;
    consentTrainingData = prefs.getBool('consent_training_data') ?? false;
    importedFolderPaths = prefs.getStringList('imported_folder_paths') ?? [];
    notifyListeners();
  }

  Future<void> setConsent(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, value);
    switch (key) {
      case 'consent_analytics':
        consentAnalytics = value;
        break;
      case 'consent_writing_history':
        consentWritingHistory = value;
        break;
      case 'consent_folder_import':
        consentFolderImport = value;
        break;
      case 'consent_share_import':
        consentShareImport = value;
        break;
      case 'consent_import_reminders':
        consentImportReminders = value;
        break;
      case 'consent_training_data':
        consentTrainingData = value;
        break;
    }
    notifyListeners();
    const consentMap = {
      'consent_analytics': 'analytics',
      'consent_writing_history': 'writing_history',
      'consent_training_data': 'model_improvement',
      'consent_folder_import': 'folder_import',
      'consent_share_import': 'share_import',
    };
    final consentType = consentMap[key];
    if (consentType != null) {
      await prefs.setBool('consent_sync_pending', true);
      try {
        final synced = await GoogleAuthService().syncSavedConsents();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('consent_sync_pending', !synced);
      } catch (_) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('consent_sync_pending', true);
      }
    }
    if (key == 'consent_training_data' && value) {
      await TrainingDataService().syncPending();
    }
    if (key == 'consent_analytics' && !value) {
      await EventTrackingService().wipeAnalyticsEvents();
    }
    if (key == 'consent_training_data' && !value) {
      await TrainingDataService().wipe();
    }
    if (key == 'consent_writing_history' && !value) {
      await FileStorageService().clearPending(consentType: 'writing_history');
      await EventTrackingService().stripWritingContentFromPending();
    }
    if (key == 'consent_folder_import' && !value) {
      await FileStorageService().clearPending(consentType: 'folder_import');
      await EventTrackingService().purgeSourceConsentEvents('folder_import');
    }
    if (key == 'consent_share_import' && !value) {
      await FileStorageService().clearPending(consentType: 'share_import');
      await EventTrackingService().purgeSourceConsentEvents('share_import');
    }
  }

  Future<void> addFolderPath(String path) async {
    if (importedFolderPaths.contains(path)) return;
    importedFolderPaths.add(path);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('imported_folder_paths', importedFolderPaths);
    notifyListeners();
  }

  Future<void> removeFolderPath(String path) async {
    importedFolderPaths.remove(path);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('imported_folder_paths', importedFolderPaths);
    notifyListeners();
  }

  Future<void> completeOnboarding() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('has_completed_onboarding', true);
  }

  /// Full local wipe - used by the "Reset everything" control in Settings.
  Future<void> wipeAllLearnedData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    consentAnalytics = false;
    consentWritingHistory = false;
    consentFolderImport = false;
    consentShareImport = false;
    consentImportReminders = false;
    consentTrainingData = false;
    importedFolderPaths = [];
    notifyListeners();
  }
}
