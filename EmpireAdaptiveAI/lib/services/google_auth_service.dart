import 'dart:convert';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';
import 'training_data_service.dart';
import 'file_storage_service.dart';
import 'event_tracking_service.dart';
import 'shared_inbox_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

/// Supabase Auth owns identity. The app only uses the public anon key;
/// the service-role key and database credentials stay on the server.
class GoogleAuthService {
  static const _consentUrl = String.fromEnvironment('CONSENT_URL');
  static const _redirectUrl = String.fromEnvironment(
    'SUPABASE_REDIRECT_URL',
    defaultValue: 'com.empireadaptiveai.app://login-callback/',
  );
  static const _secureStorage = FlutterSecureStorage();

  SupabaseClient get _client {
    try {
      return Supabase.instance.client;
    } catch (_) {
      throw StateError('Configure SUPABASE_URL and SUPABASE_ANON_KEY before sign-in.');
    }
  }

  Future<Map<String, dynamic>> signIn() async {
    final auth = _client.auth;
    final launched = await auth.signInWithOAuth(
      OAuthProvider.google,
      redirectTo: _redirectUrl,
      authScreenLaunchMode: LaunchMode.externalApplication,
    );
    if (!launched) throw Exception('Google sign-in could not be started.');

    var session = auth.currentSession;
    if (session == null) {
      final state = await auth.onAuthStateChange
          .firstWhere((event) => event.session != null)
          .timeout(const Duration(minutes: 2));
      session = state.session;
    }
    if (session == null) throw Exception('Supabase did not return an authenticated session.');
    final user = session.user;
    final allowUnowned = await EventTrackingService().bindUnownedEvents(user.id);
    await TrainingDataService().bindUnownedCandidates(user.id, allowUnowned: allowUnowned);
    await FileStorageService().bindUnownedUploads(user.id, allowUnowned: allowUnowned);
    await SharedInboxService().bindUnownedItems(user.id, allowUnowned: allowUnowned);
    final metadata = user.userMetadata ?? {};
    final name = '${metadata['full_name'] ?? metadata['name'] ?? ''}';
    final avatar = '${metadata['avatar_url'] ?? metadata['picture'] ?? ''}';
    await _secureStorage.write(key: 'empire_access_token', value: session.accessToken);
    await _secureStorage.write(key: 'empire_session_expiry',
      value: session.expiresAt == null
        ? DateTime.now().add(const Duration(hours: 1)).toIso8601String()
        : DateTime.fromMillisecondsSinceEpoch(session.expiresAt! * 1000).toIso8601String());
    await _secureStorage.write(key: 'empire_user_email', value: user.email ?? '');
    await _secureStorage.write(key: 'empire_user_name', value: name);
    if (avatar.isNotEmpty) {
      await _secureStorage.write(key: 'empire_user_avatar', value: avatar);
    }
    final consentsReady = await syncSavedConsents();
    if (consentsReady) {
      await TrainingDataService().syncPending();
      await FileStorageService().syncPending();
    }
    return {'email': user.email ?? '', 'name': name, 'user_id': user.id, 'backend_session': true};
  }

  Future<void> signOut() async {
    try { await _client.auth.signOut(); } catch (_) {}
    await _secureStorage.delete(key: 'empire_access_token');
    await _secureStorage.delete(key: 'empire_session_expiry');
    await _secureStorage.delete(key: 'empire_user_email');
    await _secureStorage.delete(key: 'empire_user_name');
    await _secureStorage.delete(key: 'empire_user_avatar');
  }

  Future<Map<String, String>?> restoredProfile() async {
    try {
      final session = _client.auth.currentSession;
      if (session == null) return null;
      final allowUnowned = await EventTrackingService().bindUnownedEvents(session.user.id);
      await TrainingDataService().bindUnownedCandidates(session.user.id, allowUnowned: allowUnowned);
      await FileStorageService().bindUnownedUploads(session.user.id, allowUnowned: allowUnowned);
      await SharedInboxService().bindUnownedItems(session.user.id, allowUnowned: allowUnowned);
      await _secureStorage.write(key: 'empire_access_token', value: session.accessToken);
      final metadata = session.user.userMetadata ?? {};
      return {
        'email': session.user.email ?? '',
        'name': '${metadata['full_name'] ?? metadata['name'] ?? ''}',
        'user_id': session.user.id,
      };
    } catch (_) {
      return null;
    }
  }

  Future<bool> syncSavedConsents() async {
    final prefs = await SharedPreferences.getInstance();
    const consents = {
      'consent_analytics': 'analytics',
      'consent_writing_history': 'writing_history',
      'consent_training_data': 'model_improvement',
      'consent_folder_import': 'folder_import',
      'consent_share_import': 'share_import',
    };
    for (final entry in consents.entries) {
      final choice = prefs.getBool(entry.key);
      if (choice != null) {
        try {
          await syncConsent(entry.value, choice);
        } catch (_) {
          await prefs.setBool('consent_sync_pending', true);
          return false;
        }
      }
    }
    await prefs.setBool('consent_sync_pending', false);
    return true;
  }

  Future<void> syncConsent(String consentType, bool isGranted) async {
    final token = await accessToken();
    if (token == null || token.isEmpty) return;
    if (_consentUrl.isEmpty) {
      throw StateError('CONSENT_URL is required to sync consent before analytics data.');
    }
    final client = HttpClient();
    try {
      final request = await client.postUrl(Uri.parse(_consentUrl));
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.write(jsonEncode({
        'consent_type': consentType, 'is_granted': isGranted,
        'policy_version': '2026-12-28',
      }));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('Consent sync failed (${response.statusCode}): $body');
      }
    } finally { client.close(force: true); }
  }

  String? currentUserId() => _client.auth.currentUser?.id;

  Future<String?> accessToken() async {
    try {
      final session = _client.auth.currentSession;
      if (session != null) return session.accessToken;
    } catch (_) {}
    return _secureStorage.read(key: 'empire_access_token');
  }

  Future<String?> avatarUrl() async {
    try {
      final metadata = _client.auth.currentUser?.userMetadata ?? {};
      final avatar = '${metadata['avatar_url'] ?? metadata['picture'] ?? ''}';
      if (avatar.isNotEmpty) return avatar;
    } catch (_) {}
    return _secureStorage.read(key: 'empire_user_avatar');
  }
}
