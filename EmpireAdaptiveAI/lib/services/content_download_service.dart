import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'generation_history_service.dart';

class ContentDownloadService {
  /// Opens the native Save As picker so the user chooses a visible destination
  /// (Android Documents/Downloads provider or iOS Files). A cancelled picker
  /// is not marked as downloaded.
  Future<String?> saveTextContent({
    required String id,
    required String title,
    required String content,
  }) async {
    final safe = title.replaceAll(RegExp(r'[^a-zA-Z0-9_-]+'), '_');
    final name = '${safe.isEmpty ? 'empire_content' : safe}.txt';
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Save content to your device',
      fileName: name,
      type: FileType.custom,
      allowedExtensions: ['txt'],
      bytes: Uint8List.fromList(utf8.encode(content)),
    );
    if (uri == null) return null;

    final path = uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
    await GenerationHistoryService().markDownloaded(id, path);
    return path;
  }
}
