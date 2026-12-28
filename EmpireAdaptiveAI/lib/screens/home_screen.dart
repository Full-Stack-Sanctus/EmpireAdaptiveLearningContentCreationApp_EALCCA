import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'generate_screen.dart';
import 'content_studio_screen.dart';
import 'folder_selection_screen.dart';
import 'style_profile_screen.dart';
import 'settings_screen.dart';
import 'shared_inbox_screen.dart';
import '../services/app_state.dart';
import '../services/share_import_service.dart';
import '../services/import_reminder_service.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;
  final _shareImport = ShareImportService();
  bool _shareImportStarted = false;
  bool _remindersScheduled = false;
  bool _openingInboxForShare = false;

  static const _pages = <Widget>[
    GenerateScreen(),
    ContentStudioScreen(),
    FolderSelectionScreen(),
    StyleProfileScreen(),
    SettingsScreen(),
  ];

  @override
  void dispose() {
    if (_shareImportStarted) _shareImport.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Each background data source remains gated by its explicit Settings consent.
    final appState = context.watch<AppState>();

    if (appState.consentShareImport && !_shareImportStarted) {
      _shareImportStarted = true;
      _shareImport.start(onImported: (preview) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Added to Research Inbox: $preview')),
        );
        if (!_openingInboxForShare) {
          _openingInboxForShare = true;
          Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const SharedInboxScreen(autoCategorizeFirst: true),
          )).then((_) {
            if (mounted) _openingInboxForShare = false;
          });
        }
      });
    } else if (!appState.consentShareImport && _shareImportStarted) {
      _shareImportStarted = false;
      _shareImport.stop();
    }

    if (appState.consentImportReminders && !_remindersScheduled) {
      _remindersScheduled = true;
      ImportReminderService().requestPermission().then((granted) {
        if (granted) ImportReminderService().scheduleDaily();
      });
    } else if (!appState.consentImportReminders && _remindersScheduled) {
      _remindersScheduled = false;
      ImportReminderService().cancel();
    }

    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: IndexedStack(index: _index, children: _pages),
      bottomNavigationBar: NavigationBar(
        height: 72,
        elevation: 0,
        backgroundColor: colors.surface,
        indicatorColor: colors.primaryContainer,
        selectedIndex: _index,
        onDestinationSelected: (index) => setState(() => _index = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome_rounded),
            label: 'Create',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_mosaic_outlined),
            selectedIcon: Icon(Icons.auto_awesome_mosaic_rounded),
            label: 'Studio',
          ),
          NavigationDestination(
            icon: Icon(Icons.folder_open_outlined),
            selectedIcon: Icon(Icons.folder_rounded),
            label: 'Folders',
          ),
          NavigationDestination(
            icon: Icon(Icons.insights_outlined),
            selectedIcon: Icon(Icons.insights_rounded),
            label: 'Style',
          ),
          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune_rounded),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
