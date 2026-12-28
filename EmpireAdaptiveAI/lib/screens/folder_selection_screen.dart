import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import '../services/folder_import_service.dart';

/// Lets the user pick as many folders as they want, one at a time
/// (the OS folder picker only returns one path per call, so "multiple
/// folders" means calling it repeatedly and keeping a list - nothing
/// is ever auto-added without this explicit picker flow).
class FolderSelectionScreen extends StatefulWidget {
  const FolderSelectionScreen({super.key});

  @override
  State<FolderSelectionScreen> createState() => _FolderSelectionScreenState();
}

class _FolderSelectionScreenState extends State<FolderSelectionScreen> {
  final _importService = FolderImportService();
  bool _importing = false;

  Future<void> _pickAnotherFolder() async {
    final appState = context.read<AppState>();
    if (!appState.consentFolderImport) {
      final enable = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Enable folder auto-import?'),
          content: const Text(
              'This lets you choose specific folders. Files in those folders are catalogued, and supported text files are '
              'read for your style profile. No other folders are scanned.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Enable')),
          ],
        ),
      );
      if (enable != true) return;
      await appState.setConsent('consent_folder_import', true);
    }

    final String? path;
    try {
      path = await _importService.pickFolder();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open the folder picker: $e')));
      return;
    }
    if (path == null) return;
    await appState.addFolderPath(path);
    try {
      final count = await _importService.importNewTextFilesFrom(path);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Folder included. Imported/catalogued $count new file(s).')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Folder was added, but its contents could not be read. Remove it and grant folder access again.')),
      );
    }
  }

  Future<void> _removeFolder(String path) async {
    await context.read<AppState>().removeFolderPath(path);
  }

  Future<void> _runImportNow() async {
    final appState = context.read<AppState>();
    setState(() => _importing = true);
    int count = 0;
    String? error;
    for (final folder in appState.importedFolderPaths) {
      try {
        count += await _importService.importNewTextFilesFrom(folder);
      } catch (e) {
        error = 'Could not read ${FolderImportService.folderLabel(folder)}. Remove and re-add the folder to renew access.';
      }
    }
    if (mounted) setState(() => _importing = false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error ?? 'Imported $count new file(s) from included folders and subfolders.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Included folders')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Text(
              'Pick one or more folders. Files in the selected folders and subfolders are catalogued; supported '
              'text files (including TXT) are read to build your style profile. Other file types are recorded by '
              'name, type and size. Nothing outside the folders you choose is scanned.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          Expanded(
            child: appState.importedFolderPaths.isEmpty
                ? const Center(child: Text('No folders selected yet.'))
                : ListView.builder(
                    itemCount: appState.importedFolderPaths.length,
                    itemBuilder: (context, i) {
                      final path = appState.importedFolderPaths[i];
                      return ListTile(
                        leading: const Icon(Icons.folder),
                        title: Text(FolderImportService.folderLabel(path), overflow: TextOverflow.ellipsis),
                        trailing: IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: () => _removeFolder(path),
                        ),
                      );
                    },
                  ),
          ),
          TextButton.icon(
            onPressed: appState.importedFolderPaths.isEmpty ? null : () async {
              String message;
              try {
                message = await _importService.exportDataset(appState.importedFolderPaths) ?? 'Export cancelled.';
              } catch (e) {
                message = 'Export failed. Remove and re-add the folders, then try again.';
              }
              if (mounted) ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(content: Text(message)));
            },
            icon: const Icon(Icons.dataset_outlined),
            label: const Text('Export fine-tuning dataset (JSONL)'),
          ),
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickAnotherFolder,
                    icon: const Icon(Icons.add),
                    label: const Text('Add folder'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: (_importing || appState.importedFolderPaths.isEmpty)
                        ? null
                        : _runImportNow,
                    icon: _importing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.sync),
                    label: Text(_importing ? 'Importing...' : 'Import now'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
