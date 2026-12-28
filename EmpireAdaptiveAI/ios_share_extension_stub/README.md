# iOS Share Extension - native setup notes

Like the keyboard, a Share Extension is a separate app-extension target
that Xcode must generate - it can't be created by editing text files or
`.dart` code alone. The `receive_sharing_intent` package (already added to
`pubspec.yaml`) handles the Flutter/Dart side once this target exists; this
is the one-time native step to wire it up.

Steps, in Xcode:

1. File > New > Target > Share Extension. Name it e.g. `ShareExtension`.
2. In **both** the `Runner` target and the new `ShareExtension` target,
   add the same App Group under Signing & Capabilities (e.g.
   `group.com.example.empireAdaptiveAi.share`) - this is how the two
   sandboxes exchange the shared text safely, the same mechanism used for
   the keyboard stub.
3. In `ShareExtension`'s `Info.plist`, under
   `NSExtension > NSExtensionAttributes > NSExtensionActivationRule`,
   restrict activation to plain text (and optionally URLs) - don't accept
   images/files here, since the folder-import feature already covers files
   the user explicitly picks.
4. In the extension's view controller, on `didSelectPost` (or your submit
   action), write the shared text into
   `UserDefaults(suiteName: "group.com.example.empireAdaptiveAi.share")`
   under a known key (e.g. `"pending_shared_text"`), then call
   `extensionContext?.completeRequest(...)`.
5. On the `receive_sharing_intent` package's recommended setup page, it
   documents how the main app (`Runner`) reads from that same App Group
   when it's relaunched or resumed - `ShareImportService` in
   `lib/services/share_import_service.dart` is already written against
   that package's stream/initial-media API, so no Dart changes should be
   needed once the native target and App Group exist.
6. No "Full Access"-style warning applies here (that's keyboard-specific);
   the user simply sees "EmpireAdaptiveAI" appear as a normal option in
   the system share sheet once the extension is installed with the app.

Nothing is auto-collected: the extension only ever receives the one item
the user explicitly chose to share, exactly like the Android intent-filter
added in `AndroidManifest.xml`.
