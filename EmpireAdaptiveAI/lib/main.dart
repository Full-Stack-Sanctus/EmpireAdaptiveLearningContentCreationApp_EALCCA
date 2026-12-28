import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'screens/onboarding_consent_screen.dart';
import 'screens/home_screen.dart';
import 'services/app_state.dart';
import 'services/event_tracking_service.dart';
import 'services/training_data_service.dart';
import 'services/google_auth_service.dart';
import 'services/file_storage_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  if (supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty) {
    await Supabase.initialize(url: supabaseUrl, anonKey: supabaseAnonKey);
  }
  final prefs = await SharedPreferences.getInstance();
  final hasConsented = prefs.getBool('has_completed_onboarding') ?? false;

  runApp(
    ChangeNotifierProvider(
      create: (_) => AppState()..loadFromPrefs(),
      child: EmpireAdaptiveAIApp(startAtHome: hasConsented),
    ),
  );
  // Flush previously queued events after app initialization; offline failures
  // leave the outbox intact for a later launch/retry.
  GoogleAuthService().restoredProfile().then((profile) async {
    if (profile == null) return;
    final consentsReady = await GoogleAuthService().syncSavedConsents();
    if (!consentsReady) return;
    EventTrackingService().syncIfConfigured().catchError((_) {});
    TrainingDataService().syncPending().catchError((_) {});
    FileStorageService().syncPending().catchError((_) {});
  });
}

class EmpireAdaptiveAIApp extends StatelessWidget {
  final bool startAtHome;
  const EmpireAdaptiveAIApp({super.key, required this.startAtHome});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'EmpireAdaptiveAI',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF7654E8),
        useMaterial3: true,
        brightness: Brightness.light,
        scaffoldBackgroundColor: const Color(0xFFFAF9FE),
        appBarTheme: const AppBarTheme(
          centerTitle: false,
          elevation: 0,
          scrolledUnderElevation: 0,
          backgroundColor: Color(0xFFFAF9FE),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
        ),
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: const Color(0xFF9A83F5),
        useMaterial3: true,
        brightness: Brightness.dark,
        appBarTheme: const AppBarTheme(elevation: 0, scrolledUnderElevation: 0),
      ),
      themeMode: ThemeMode.system,
      home: startAtHome ? const HomeScreen() : const OnboardingConsentScreen(),
    );
  }
}
