import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  private var pending: FlutterResult?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(name: "empire_adaptive_ai/folders",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "pickFolder": self?.pickFolder(result)
      case "syncFolder":
        let ref = (call.arguments as? [String: Any])?["ref"] as? String ?? ""
        DispatchQueue.global(qos: .userInitiated).async {
          let output: Any
          do { output = try AppDelegate.sync(ref) }
          catch { output = FlutterError(code: "FOLDER_READ_FAILED", message: error.localizedDescription, details: nil) }
          DispatchQueue.main.async { result(output) }
        }
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private func pickFolder(_ result: @escaping FlutterResult) {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    var top = (windows.first { $0.isKeyWindow } ?? window)?.rootViewController
    while let next = top?.presentedViewController { top = next }
    guard pending == nil, let host = top else {
      result(FlutterError(code: "BUSY", message: "Cannot open the folder picker", details: nil))
      return
    }
    pending = result
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.folder])
    picker.delegate = self
    host.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    defer { pending = nil }
    guard let url = urls.first, url.startAccessingSecurityScopedResource() else { pending?(nil); return }
    defer { url.stopAccessingSecurityScopedResource() }
    guard let data = try? url.bookmarkData() else { pending?(nil); return }
    pending?("ios-bookmark:\(url.lastPathComponent)|\(data.base64EncodedString())")
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pending?(nil)
    pending = nil
  }

  private static func sync(_ ref: String) throws -> [[String: Any]] {
    let lost = NSError(domain: "folders", code: 1, userInfo: [NSLocalizedDescriptionKey: "Folder access was lost. Add the folder again."])
    guard let encoded = ref.split(separator: "|").last, let data = Data(base64Encoded: String(encoded)) else { throw lost }
    var stale = false
    let folder = try URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
    guard folder.startAccessingSecurityScopedResource() else { throw lost }
    defer { folder.stopAccessingSecurityScopedResource() }
    let fm = FileManager.default
    let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("imports/\(folder.lastPathComponent)-\(encoded.suffix(12).filter { $0.isLetter || $0.isNumber })")
    var output: [[String: Any]] = []
    func visit(_ dir: URL, _ rel: String) throws {
      let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
      for item in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
        let values = try item.resourceValues(forKeys: Set(keys))
        let name = item.lastPathComponent
        if values.isDirectory == true { try visit(item, rel + name + "/"); continue }
        let size = values.fileSize ?? 0
        let target = base.appendingPathComponent(rel + name)
        var path = ""
        if size <= 50 * 1024 * 1024 {
          try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
          var error: NSError?
          NSFileCoordinator().coordinate(readingItemAt: item, options: [], error: &error) { source in
            try? fm.removeItem(at: target)
            if (try? fm.copyItem(at: source, to: target)) != nil { path = target.path }
          }
        }
        output.append(["path": path, "relPath": rel + name, "sizeBytes": size,
          "modifiedMs": Int((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)])
      }
    }
    try visit(folder, "")
    return output
  }
}
