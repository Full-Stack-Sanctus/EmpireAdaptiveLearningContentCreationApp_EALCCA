import 'dart:async';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'shared_inbox_service.dart';

/// Captures only items deliberately sent through the operating-system share
/// sheet. URLs remain references; files shared as actual attachments are copied
/// into the app's private inbox. Third-party media is never scraped.
class ShareImportService {
  StreamSubscription? _mediaStreamSub;
  final _inbox = SharedInboxService();

  void start({required void Function(String preview) onImported}) {
    ReceiveSharingIntent.instance.getInitialMedia().then((files) async {
      await _handleFiles(files, onImported);
      ReceiveSharingIntent.instance.reset();
    }).catchError((_) {});
    _mediaStreamSub = ReceiveSharingIntent.instance.getMediaStream().listen(
      (files) => _handleFiles(files, onImported),
      onError: (_) {},
    );
  }

  void stop() {
    _mediaStreamSub?.cancel();
    _mediaStreamSub = null;
  }

  Future<void> _handleFiles(List<SharedMediaFile> files,
      void Function(String preview) onImported) async {
    for (final f in files) {
      final path = f.path.trim();
      if (path.isEmpty) continue;
      final isUrl = f.type == SharedMediaType.url ||
          Uri.tryParse(path)?.hasAbsolutePath == true &&
          (path.startsWith('http://') || path.startsWith('https://'));
      final kind = isUrl ? 'link' : f.type == SharedMediaType.text ? 'text' : 'media_file';
      await _inbox.add(
        kind: kind,
        source: 'OS share sheet (source app not exposed by share API)',
        payload: path,
        localPath: isUrl || f.type == SharedMediaType.text ? null : path,
        mimeType: f.mimeType,
        fileName: path.split('/').last,
      );
      final preview = path.length > 60 ? '${path.substring(0, 60)}…' : path;
      onImported(preview);
    }
  }
}
