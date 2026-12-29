import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'training_data_service.dart';
import 'file_storage_service.dart';
import 'event_tracking_service.dart';
import 'shared_inbox_service.dart';

/// EmpireAdaptiveAI Authentication Service.
///
/// Responsibilities:
/// 1. Native Google authentication.
/// 2. Supabase identity and session management.
/// 3. User data ownership binding.
/// 4. Secure session persistence.
/// 5. Consent synchronization.
///
/// Supabase owns identity.
/// Google supplies the external identity tokens.
/// FastAPI remains responsible for protected backend operations.
///
/// NEVER place Google Client Secrets or Supabase service-role
/// keys inside this Flutter application.
class GoogleAuthService {
  // ------------------------------------------------------------
  // CONFIGURATION
  // ------------------------------------------------------------

  static const String _googleWebClientId =
      String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');

  static const String _consentUrl =
      String.fromEnvironment('CONSENT_URL');

  static const FlutterSecureStorage _secureStorage =
      FlutterSecureStorage();

  static const List<String> _googleScopes = <String>[
    'email',
    'profile',
  ];

  // ------------------------------------------------------------
  // GOOGLE INITIALIZATION
  // ------------------------------------------------------------

  static Future<void>? _googleInitialization;

  static bool _googleInitialized = false;

  /// Ensures GoogleSignIn is initialized exactly once.
  ///
  /// Multiple callers share the same initialization Future.
  /// This prevents simultaneous initialization attempts.
  Future<void> _initializeGoogle() async {
    if (_googleWebClientId.isEmpty) {
      throw StateError(
        'GOOGLE_WEB_CLIENT_ID is missing. '
        'Provide it during the Flutter build.',
      );
    }

    _googleInitialization ??=
        GoogleSignIn.instance.initialize(
      serverClientId: _googleWebClientId,
    );

    try {
      await _googleInitialization;
      _googleInitialized = true;
    } catch (_) {
      _googleInitialization = null;
      rethrow;
    }
  }

  // ------------------------------------------------------------
  // SUPABASE CLIENT
  // ------------------------------------------------------------

  SupabaseClient get _client {
    try {
      return Supabase.instance.client;
    } catch (_) {
      throw StateError(
        'Supabase is not initialized. '
        'Configure SUPABASE_URL and your Supabase '
        'publishable/anon key before authentication.',
      );
    }
  }

  // ------------------------------------------------------------
  // SIGN-IN CONCURRENCY PROTECTION
  // ------------------------------------------------------------

  /// Static because multiple GoogleAuthService instances
  /// must not initiate concurrent sign-in operations.
  static bool _signInInProgress = false;

  // ------------------------------------------------------------
  // GOOGLE SIGN-IN
  // ------------------------------------------------------------

  Future<Map<String, dynamic>> signIn() async {
    if (_signInInProgress) {
      throw StateError(
        'Google sign-in is already in progress.',
      );
    }

    _signInInProgress = true;

    try {
      // 1. Obtain initialized Supabase client.
      final auth = _client.auth;

      // 2. Initialize Google SDK.
      await _initializeGoogle();

      // 3. Ensure native authentication is supported.
      if (!GoogleSignIn.instance.supportsAuthenticate()) {
        throw UnsupportedError(
          'Native Google authentication is not supported '
          'on this platform.',
        );
      }

      // 4. Request Google's native account selector.
      //
      // This does not use Supabase browser-based OAuth.
      final googleUser =
          await GoogleSignIn.instance.authenticate();

      // 5. Retrieve Google authentication information.
      final googleAuthentication =
          googleUser.authentication;

      final idToken = googleAuthentication.idToken;

      if (idToken == null || idToken.isEmpty) {
        throw AuthException(
          'Google did not return an ID token.',
        );
      }

      // 6. Obtain the Google access token.
      //
      // In google_sign_in 7.x, authentication and
      // authorization are separate operations.
      final authorizationClient =
          googleUser.authorizationClient;

      final authorization =
          await authorizationClient.authorizationForScopes(
        _googleScopes,
      ) ??
        await authorizationClient.authorizeScopes(
          _googleScopes,
        );

      final googleAccessToken = authorization.accessToken;

      if (googleAccessToken.isEmpty) {
        throw AuthException(
          'Google did not return an access token.',
        );
      }

      // 7. Exchange Google's credentials with Supabase.
      //
      // IMPORTANT:
      // signInWithIdToken returns AuthResponse directly.
      // We use its session instead of subscribing to
      // onAuthStateChange after the authentication request.
      //
      // This eliminates the previous session-listener
      // race condition.
      final authResponse = await auth.signInWithIdToken(
        provider: OAuthProvider.google,
        idToken: idToken,
        accessToken: googleAccessToken,
      );

      // 8. Obtain the session directly from the response.
      final session =
          authResponse.session ?? auth.currentSession;

      if (session == null) {
        throw AuthException(
          'Supabase did not establish an authenticated session.',
        );
      }

      final user = session.user;

      // 9. Bind previously unowned application data.
      //
      // Only bind records that your existing ownership
      // and consent rules explicitly permit.
      final allowUnowned =
          await EventTrackingService()
              .bindUnownedEvents(user.id);

      await TrainingDataService()
          .bindUnownedCandidates(
        user.id,
        allowUnowned: allowUnowned,
      );

      await FileStorageService()
          .bindUnownedUploads(
        user.id,
        allowUnowned: allowUnowned,
      );

      await SharedInboxService()
          .bindUnownedItems(
        user.id,
        allowUnowned: allowUnowned,
      );

      // 10. Retrieve user profile information.
      final metadata = user.userMetadata ?? {};

      final name =
          '${metadata['full_name'] ?? metadata['name'] ?? ''}';

      final avatar =
          '${metadata['avatar_url'] ?? metadata['picture'] ?? ''}';

      // 11. Persist Supabase session information securely.
      await _persistSession(session);

      // 12. Persist user profile information.
      await _secureStorage.write(
        key: 'empire_user_email',
        value: user.email ?? '',
      );

      await _secureStorage.write(
        key: 'empire_user_name',
        value: name,
      );

      if (avatar.isNotEmpty) {
        await _secureStorage.write(
          key: 'empire_user_avatar',
          value: avatar,
        );
      }

      // 13. Synchronize saved user consents.
      final consentsReady = await syncSavedConsents();

      // 14. Synchronize pending data only when
      // consent synchronization succeeds.
      if (consentsReady) {
        await TrainingDataService().syncPending();

        await FileStorageService().syncPending();
      }

      // 15. Return authenticated user information.
      return {
        'email': user.email ?? '',
        'name': name,
        'user_id': user.id,
        'backend_session': true,
      };
    } finally {
      // Always release the sign-in lock, including
      // Google cancellation and network failures.
      _signInInProgress = false;
    }
  }

  // ------------------------------------------------------------
  // SESSION PERSISTENCE
  // ------------------------------------------------------------

  Future<void> _persistSession(Session session) async {
    await _secureStorage.write(
      key: 'empire_access_token',
      value: session.accessToken,
    );

    final expiry = session.expiresAt == null
        ? DateTime.now().add(
            const Duration(hours: 1),
          )
        : DateTime.fromMillisecondsSinceEpoch(
            session.expiresAt! * 1000,
          );

    await _secureStorage.write(
      key: 'empire_session_expiry',
      value: expiry.toIso8601String(),
    );
  }

  // ------------------------------------------------------------
  // SIGN-OUT
  // ------------------------------------------------------------

  Future<void> signOut() async {
    try {
      // Supabase session is the authoritative app session.
      await _client.auth.signOut();
    } finally {
      // Clear Google's cached account selection.
      if (_googleInitialized) {
        try {
          await GoogleSignIn.instance.signOut();
        } catch (_) {
          // Local Supabase logout must not depend
          // on Google's sign-out succeeding.
        }
      }

      // Clear application-level cached credentials.
      await _secureStorage.delete(
        key: 'empire_access_token',
      );

      await _secureStorage.delete(
        key: 'empire_session_expiry',
      );

      await _secureStorage.delete(
        key: 'empire_user_email',
      );

      await _secureStorage.delete(
        key: 'empire_user_name',
      );

      await _secureStorage.delete(
        key: 'empire_user_avatar',
      );
    }
  }

  // ------------------------------------------------------------
  // RESTORE AUTHENTICATED PROFILE
  // ------------------------------------------------------------

  Future<Map<String, String>?> restoredProfile() async {
    try {
      final session = _client.auth.currentSession;

      if (session == null) {
        return null;
      }

      final user = session.user;

      // Re-establish ownership bindings for this user.
      final allowUnowned =
          await EventTrackingService()
              .bindUnownedEvents(user.id);

      await TrainingDataService()
          .bindUnownedCandidates(
        user.id,
        allowUnowned: allowUnowned,
      );

      await FileStorageService()
          .bindUnownedUploads(
        user.id,
        allowUnowned: allowUnowned,
      );

      await SharedInboxService()
          .bindUnownedItems(
        user.id,
        allowUnowned: allowUnowned,
      );

      // Refresh persisted session information.
      await _persistSession(session);

      final metadata = user.userMetadata ?? {};

      final name =
          '${metadata['full_name'] ?? metadata['name'] ?? ''}';

      final avatar =
          '${metadata['avatar_url'] ?? metadata['picture'] ?? ''}';

      if (user.email != null) {
        await _secureStorage.write(
          key: 'empire_user_email',
          value: user.email!,
        );
      }

      await _secureStorage.write(
        key: 'empire_user_name',
        value: name,
      );

      if (avatar.isNotEmpty) {
        await _secureStorage.write(
          key: 'empire_user_avatar',
          value: avatar,
        );
      }

      return {
        'email': user.email ?? '',
        'name': name,
        'user_id': user.id,
      };
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------
  // CONSENT SYNCHRONIZATION
  // ------------------------------------------------------------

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

      if (choice == null) {
        continue;
      }

      try {
        await syncConsent(
          entry.value,
          choice,
        );
      } catch (_) {
        await prefs.setBool(
          'consent_sync_pending',
          true,
        );

        return false;
      }
    }

    await prefs.setBool(
      'consent_sync_pending',
      false,
    );

    return true;
  }

  Future<void> syncConsent(
    String consentType,
    bool isGranted,
  ) async {
    final token = await accessToken();

    if (token == null || token.isEmpty) {
      return;
    }

    if (_consentUrl.isEmpty) {
      throw StateError(
        'CONSENT_URL is required to sync consent '
        'before analytics data.',
      );
    }

    final client = HttpClient();

    try {
      final request = await client.postUrl(
        Uri.parse(_consentUrl),
      );

      request.headers.contentType = ContentType.json;

      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $token',
      );

      request.write(
        jsonEncode({
          'consent_type': consentType,
          'is_granted': isGranted,
          'policy_version': '2026-12-28',
        }),
      );

      final response = await request.close();

      final body = await response
          .transform(utf8.decoder)
          .join();

      if (response.statusCode < 200 ||
          response.statusCode >= 300) {
        throw HttpException(
          'Consent sync failed '
          '(${response.statusCode}): $body',
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  // ------------------------------------------------------------
  // CURRENT USER
  // ------------------------------------------------------------

  String? currentUserId() {
    return _client.auth.currentUser?.id;
  }

  // ------------------------------------------------------------
  // ACCESS TOKEN
  // ------------------------------------------------------------

  Future<String?> accessToken() async {
    try {
      final session = _client.auth.currentSession;

      if (session != null) {
        return session.accessToken;
      }
    } catch (_) {
      // Fall back to secure storage.
    }

    return _secureStorage.read(
      key: 'empire_access_token',
    );
  }

  // ------------------------------------------------------------
  // AVATAR
  // ------------------------------------------------------------

  Future<String?> avatarUrl() async {
    try {
      final metadata =
          _client.auth.currentUser?.userMetadata ?? {};

      final avatar =
          '${metadata['avatar_url'] ?? metadata['picture'] ?? ''}';

      if (avatar.isNotEmpty) {
        return avatar;
      }
    } catch (_) {
      // Fall back to secure storage.
    }

    return _secureStorage.read(
      key: 'empire_user_avatar',
    );
  }
}
